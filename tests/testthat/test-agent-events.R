test_that("content streams expose tool lifecycle before and after execution", {
  mock <- create_content_stream_chat()
  root <- withr::local_tempdir(pattern = "deputy-events-")
  agent <- Agent$new(
    chat = mock$chat,
    tools = list(mock$tool),
    permissions = permissions_standard(root),
    usage_limits = UsageLimits(max_requests = 5),
    working_dir = root
  )

  generator <- agent$run("Read input.txt")
  start <- generator()
  expect_identical(generator()$type, "request_start")
  tool_start <- generator()

  expect_identical(start$type, "start")
  expect_identical(tool_start$type, "tool_start")
  expect_identical(tool_start$tool_call_id, "tool-use-1")
  expect_false(mock$state$tool_executed)

  expect_identical(generator()$type, "permission")
  tool_end <- generator()
  expect_true(mock$state$tool_executed)
  expect_identical(tool_end$type, "tool_end")
  expect_identical(tool_end$tool_result, "contents")

  remaining <- collect_agent_events(generator)
  all_events <- c(list(start, tool_start, tool_end), remaining)
  run_ids <- vapply(all_events, function(event) event$run_id, character(1))
  expect_length(unique(run_ids), 1L)
  expect_true(all(
    c("text", "text_complete", "turn", "usage", "stop") %in%
      vapply(all_events, function(event) event$type, character(1))
  ))

  usage <- Filter(function(event) event$type == "usage", all_events)[[1]]$usage
  expect_identical(usage$requests, 2L)
  expect_identical(usage$tool_calls, 1L)
  expect_equal(usage$total_tokens, 18)
  expect_equal(usage$cost_usd, 0.015)
})

test_that("post-tool hooks can redact emitted tool results", {
  mock <- create_content_stream_chat(tool_result = "secret")
  root <- withr::local_tempdir(pattern = "deputy-events-")
  agent <- Agent$new(
    chat = mock$chat,
    tools = list(mock$tool),
    permissions = permissions_standard(root),
    working_dir = root
  )
  agent$add_hook(HookMatcher(
    event = "PostToolUse",
    timeout = 0,
    callback = function(tool_name, tool_result, tool_error, context) {
      HookResultPostToolUse(updated_tool_output = "[redacted]")
    }
  ))

  result <- agent$run_sync("Read input.txt")

  expect_length(result_tool_calls(result), 1L)
  expect_length(result_tool_results(result), 1L)
  expect_identical(result_tool_results(result)[[1]]$tool_result, "[redacted]")
  expect_false(result_tool_results(result)[[1]]$suppressed)
})

test_that("interrupt cooperatively stops an active run", {
  mock <- create_content_stream_chat()
  root <- withr::local_tempdir(pattern = "deputy-events-")
  agent <- Agent$new(
    chat = mock$chat,
    tools = list(mock$tool),
    permissions = permissions_standard(root),
    working_dir = root
  )

  generator <- agent$run("Read input.txt")
  expect_identical(generator()$type, "start")
  expect_true(agent$interrupt("user_interrupted"))

  events <- collect_agent_events(generator)
  stop <- Filter(function(event) event$type == "stop", events)[[1]]
  expect_identical(stop$reason, "user_interrupted")
  expect_false(mock$state$tool_executed)
  expect_false(agent$interrupt())
})

test_that("interrupt counts an already-dispatched request without an assistant turn", {
  chat <- create_mock_chat("unused")
  stream_async <- chat$stream_async
  dispatched <- 0L
  chat$stream_async <- function(...) {
    dispatched <<- dispatched + 1L
    stream_async(...)
  }
  agent <- Agent$new(chat = chat)
  generator <- agent$run("cancel")
  expect_identical(generator()$type, "start")
  expect_identical(dispatched, 1L)
  agent$.__enclos_env__$private$current_stream_controller <- NULL
  expect_true(agent$interrupt("cancelled"))

  events <- collect_agent_events(generator)
  stop <- Filter(function(event) event$type == "stop", events)[[1L]]
  expect_identical(stop$reason, "cancelled")
  expect_identical(stop$usage$requests, 1L)
})

test_that("cancellation during run initialization makes no provider request", {
  chat <- create_mock_chat("unused")
  chat$stream_async <- function(...) cli::cli_abort("unexpected dispatch")
  agent <- Agent$new(chat = chat)
  agent$add_hook(HookMatcher(
    event = "SessionStart",
    timeout = 0,
    callback = function(...) {
      agent$interrupt("cancelled")
      NULL
    }
  ))
  result <- agent$run_sync("cancel")
  expect_identical(result$stop_reason, "cancelled")
  expect_identical(result$usage$requests, 0L)
})

test_that("an interrupt between stream_async() and its first pull stops the run when it starts", {
  chat <- create_mock_chat(list("never sent"))
  dispatched <- 0L
  stream_async <- chat$stream_async
  chat$stream_async <- function(...) {
    dispatched <<- dispatched + 1L
    stream_async(...)
  }
  agent <- Agent$new(chat = chat)

  stream <- agent$stream_async("go")
  expect_true(agent$interrupt("too late"))
  collect_async_stream(stream)

  expect_identical(dispatched, 0L)
  result <- agent$last_run()
  expect_identical(result$stop_reason, "too late")
  expect_s7_class(result$ending, RunEndingStopped)
  expect_identical(result$ending@by, "caller")
})

test_that("an interrupt with nothing running and no stream waiting still returns FALSE", {
  agent <- Agent$new(create_mock_chat(list("done")))
  expect_false(agent$interrupt("nothing to stop"))

  collect_async_stream(agent$stream_async("go"))
  expect_false(agent$interrupt("after the run"))
})

test_that("an interrupt before the first pull does not carry over to the next run", {
  # The stopped run never asks the model, so the first reply is the second run's.
  agent <- Agent$new(create_mock_chat(list("answer")))

  first <- agent$stream_async("one")
  expect_true(agent$interrupt("too late"))
  collect_async_stream(first)
  expect_identical(agent$last_run()$stop_reason, "too late")

  second <- agent$stream_async("two")
  expect_identical(
    paste(unlist(collect_async_stream(second)), collapse = ""),
    "answer"
  )
  expect_identical(agent$last_run()$stop_reason, "complete")
})

# A Chat that counts the requests it is asked to stream.
counting_chat <- function(responses) {
  chat <- create_mock_chat(responses)
  count <- 0L
  stream_async <- chat$stream_async
  chat$stream_async <- function(...) {
    count <<- count + 1L
    stream_async(...)
  }
  chat$dispatched <- function() count
  chat
}

test_that("an interrupt before any read stops every stream that is waiting to start", {
  chat <- counting_chat(list("first answer", "second answer"))
  agent <- Agent$new(chat = chat)

  first <- agent$stream_async("one")
  second <- agent$stream_async("two")
  expect_true(agent$interrupt("too late"))

  collect_async_stream(first)
  expect_identical(agent$last_run()$stop_reason, "too late")
  collect_async_stream(second)
  expect_identical(agent$last_run()$stop_reason, "too late")
  expect_identical(chat$dispatched(), 0L)
  expect_false(agent$interrupt("nothing left"))
})

test_that("a stream dropped unread leaves the other waiting streams to an interrupt", {
  chat <- counting_chat(list("first answer"))
  agent <- Agent$new(chat = chat)

  first <- agent$stream_async("one")
  second <- agent$stream_async("two")
  rm(second)
  invisible(gc())
  expect_true(agent$interrupt("too late"))

  collect_async_stream(first)
  expect_identical(agent$last_run()$stop_reason, "too late")
  expect_identical(chat$dispatched(), 0L)
})

test_that("a stream made after an interrupt starts as usual", {
  chat <- counting_chat(list("answer"))
  agent <- Agent$new(chat = chat)

  first <- agent$stream_async("one")
  expect_true(agent$interrupt("too late"))
  second <- agent$stream_async("two")

  expect_identical(
    paste(unlist(collect_async_stream(second)), collapse = ""),
    "answer"
  )
  expect_identical(agent$last_run()$stop_reason, "complete")
  collect_async_stream(first)
  expect_identical(agent$last_run()$stop_reason, "too late")
  expect_identical(chat$dispatched(), 1L)
})

test_that("an interrupt during a run also stops a stream that is waiting to start", {
  chat <- create_mock_chat(list("unused"))
  dispatched <- 0L
  chat$stream_async <- function(prompt, stream = "content", controller = NULL) {
    dispatched <<- dispatched + 1L
    coro::async_generator(function() {
      coro::await(later_value(NULL, 0.05))
      coro::yield("answer")
    })()
  }
  agent <- Agent$new(chat = chat)

  running <- agent$stream_async("one")
  waiting <- agent$stream_async("two")
  first_chunk <- running()
  # Let the first run reach its model request before the interrupt.
  for (i in 1:20) {
    if (dispatched > 0L) {
      break
    }
    later::run_now(0.01)
  }
  expect_identical(dispatched, 1L)
  expect_true(agent$interrupt("enough"))
  resolve_async_value(first_chunk)
  collect_async_stream(running)
  expect_identical(agent$last_run()$stop_reason, "enough")

  collect_async_stream(waiting)
  expect_identical(agent$last_run()$stop_reason, "enough")
  expect_identical(agent$last_run()$usage$requests, 0L)
  expect_identical(dispatched, 1L)
})

test_that("a clone does not hold the original's waiting streams", {
  chat <- counting_chat(list("answer"))
  agent <- Agent$new(chat = chat)
  stream <- agent$stream_async("one")

  copy <- agent$clone()
  expect_false(copy$interrupt("not mine"))

  expect_identical(
    paste(unlist(collect_async_stream(stream)), collapse = ""),
    "answer"
  )
  expect_identical(agent$last_run()$stop_reason, "complete")
})

test_that("run_async() has no window before its first pull", {
  agent <- Agent$new(create_mock_chat(list("never sent")))
  promise <- agent$run_async("go")
  expect_true(agent$interrupt("too late"))
  result <- resolve_async_value(promise)
  expect_identical(result$stop_reason, "too late")
  expect_s7_class(result$ending, RunEndingStopped)
  expect_identical(result$ending@by, "caller")
  expect_identical(result$usage$requests, 0L)
})

test_that("an interrupt before the first pull stops a real provider run before any request", {
  server <- local_runtime_server(list(runtime_reply("never sent")))
  agent <- Agent$new(runtime_chat(server))

  stream <- agent$stream_async("go")
  expect_true(agent$interrupt("too late"))
  collect_async_stream(stream)

  expect_length(server$requests(), 0L)
  result <- agent$last_run()
  expect_identical(result$stop_reason, "too late")
  expect_s7_class(result$ending, RunEndingStopped)
  expect_identical(result$ending@by, "caller")
})

test_that("a stream dropped before it was read is no longer waiting to start", {
  agent <- Agent$new(chat = create_mock_chat())
  stream <- agent$stream_async("go")
  rm(stream)
  gc()

  expect_false(agent$interrupt("nothing is there"))
})

test_that("a stream that is never read does not leave an interrupt behind", {
  agent <- Agent$new(create_mock_chat(list("answer")))

  unread <- agent$stream_async("one")
  expect_true(agent$interrupt("too late"))
  rm(unread)
  invisible(gc())

  second <- agent$stream_async("two")
  expect_identical(
    paste(unlist(collect_async_stream(second)), collapse = ""),
    "answer"
  )
  expect_identical(agent$last_run()$stop_reason, "complete")
})

test_that("interrupt stops native streams that ignore their controller", {
  chat <- create_mock_chat("unused")
  chunks <- c("one", "two", "three")
  chat$stream <- function(
    prompt = NULL,
    stream = c("text", "content"),
    controller = NULL
  ) {
    index <- 0L
    function() {
      index <<- index + 1L
      if (index > length(chunks)) {
        return(coro::exhausted())
      }
      chunks[[index]]
    }
  }
  chat$last_turn <- function(role = "assistant") {
    create_mock_assistant_turn("one")
  }
  agent <- Agent$new(chat = chat)
  generator <- agent$run("stream")

  expect_identical(generator()$type, "start")
  expect_identical(generator()$type, "request_start")
  first <- generator()
  expect_identical(first$type, "text")
  expect_identical(first$text, "one")
  expect_true(agent$interrupt("user_cancelled"))
  remaining <- collect_agent_events(generator)

  text <- vapply(
    Filter(function(event) event$type == "text", remaining),
    function(event) event$text,
    character(1)
  )
  expect_false(any(text %in% c("two", "three")))
  stop <- Filter(function(event) event$type == "stop", remaining)[[1L]]
  expect_identical(stop$reason, "user_cancelled")
})

test_that("tool-call limits reject execution and return a typed stop", {
  mock <- create_content_stream_chat()
  root <- withr::local_tempdir(pattern = "deputy-events-")
  agent <- Agent$new(
    chat = mock$chat,
    tools = list(mock$tool),
    permissions = permissions_standard(root),
    usage_limits = UsageLimits(max_requests = 5, max_tool_calls = 0),
    working_dir = root
  )

  result <- agent$run_sync("Read input.txt")

  expect_identical(result$stop_reason, "tool_call_limit")
  expect_false(mock$state$tool_executed)
  expect_true(mock$state$tool_rejected)
  expect_identical(result$usage$tool_calls, 1L)
  expect_length(result_tool_calls(result), 1L)
  expect_length(result_tool_results(result), 1L)
  expect_match(
    result_tool_results(result)[[1]]$tool_error,
    "Not run: the limit on tool calls was reached.",
    fixed = TRUE
  )
})

test_that("error mode signals structured limit conditions", {
  agent <- Agent$new(chat = create_mock_chat("unused"))

  error <- tryCatch(
    agent$run_sync(
      "Do not call the provider",
      usage_limits = UsageLimits(max_requests = 0, on_exceed = "error")
    ),
    deputy_request_limit = function(error) error
  )

  expect_s3_class(error, "deputy_request_limit")
  expect_identical(error$current_requests, 0L)
  expect_identical(error$max_requests, 0L)
  expect_match(error$run_id, "^run_")
})

test_that("run-level usage overrides keep unspecified agent defaults", {
  mock <- create_content_stream_chat()
  root <- withr::local_tempdir(pattern = "deputy-events-")
  agent <- Agent$new(
    chat = mock$chat,
    tools = list(mock$tool),
    permissions = permissions_standard(root),
    usage_limits = UsageLimits(
      max_requests = 5,
      max_output_tokens = 200,
      max_cost_usd = 0.25,
      on_exceed = "error"
    ),
    working_dir = root
  )

  generator <- agent$run(
    "Read input.txt",
    usage_limits = UsageLimits(max_tool_calls = 2)
  )
  start <- generator()

  expect_identical(start$usage_limits$max_requests, 5L)
  expect_identical(start$usage_limits$max_tool_calls, 2L)
  expect_identical(start$usage_limits$max_output_tokens, 200L)
  expect_equal(start$usage_limits$max_cost_usd, 0.25)
  expect_identical(start$usage_limits$on_exceed, "wrap_up")

  collect_agent_events(generator)
})

test_that("lazy run generators cannot overlap", {
  mock <- create_content_stream_chat()
  root <- withr::local_tempdir(pattern = "deputy-events-")
  agent <- Agent$new(
    chat = mock$chat,
    tools = list(mock$tool),
    permissions = permissions_standard(root),
    working_dir = root
  )

  first <- agent$run("First run")
  second <- agent$run("Second run")

  expect_identical(first()$type, "start")
  expect_error(second(), class = "deputy_run_active")
  expect_error(agent$run("Third run"), class = "deputy_run_active")

  events <- collect_agent_events(first)
  expect_true(any(vapply(
    events,
    function(event) event$type == "stop",
    logical(1)
  )))
  expect_false(agent$.__enclos_env__$private$run_active)

  followup <- agent$run("Follow-up run")
  expect_identical(followup()$type, "start")
  collect_agent_events(followup)
})

test_that("abandoned native generators release their active run", {
  chat <- create_mock_chat("done")
  agent <- Agent$new(chat = chat)
  generator <- agent$run("first")

  expect_identical(generator()$type, "start")
  expect_true(agent$.__enclos_env__$private$run_active)
  expect_true(agent$interrupt("abandoned"))
  generator <- NULL
  invisible(gc())

  expect_false(agent$.__enclos_env__$private$run_active)
  next_run <- agent$run("next")
  expect_identical(next_run()$type, "start")
})

test_that("exhausting an old terminal generator cannot clear a newer run", {
  mock <- create_content_stream_chat()
  root <- withr::local_tempdir(pattern = "deputy-events-")
  agent <- Agent$new(
    chat = mock$chat,
    tools = list(mock$tool),
    permissions = permissions_standard(root),
    working_dir = root
  )

  first <- agent$run("First run")
  first_events <- collect_agent_events(first)
  expect_identical(tail(first_events, 1L)[[1]]$type, "stop")

  second <- agent$run("Second run")
  expect_identical(second()$type, "start")
  expect_true(agent$.__enclos_env__$private$run_active)

  expect_true(coro::is_exhausted(first()))
  expect_true(agent$.__enclos_env__$private$run_active)
  collect_agent_events(second)
})

test_that("relative native tool paths execute inside Agent working_dir", {
  root <- withr::local_tempdir(pattern = "deputy-workspace-")
  outside <- withr::local_tempdir(pattern = "deputy-process-cwd-")
  writeLines("before", file.path(root, "input.txt"))
  writeLines("outside", file.path(outside, "input.txt"))
  agent <- NULL
  mock <- create_content_stream_chat(
    tool_name = "write_file",
    tool_result = "input.txt",
    execute = function(request) {
      do.call(agent$get_tools()[["write_file"]], request@arguments)
    }
  )
  mock$tool <- mark_native_tool(ellmer::tool(
    fun = function(path) {
      writeLines("after", path)
      path
    },
    name = "write_file",
    description = "Write a test file.",
    arguments = list(path = ellmer::type_string("File path"))
  ))
  agent <- Agent$new(
    chat = mock$chat,
    tools = list(mock$tool),
    permissions = permissions_standard(root),
    enable_file_checkpointing = TRUE,
    working_dir = root
  )
  checkpoint_id <- agent$checkpoint("before relative write")
  withr::local_dir(outside)

  agent$run_sync("Write input.txt")

  expect_identical(
    normalizePath(getwd(), winslash = "/"),
    normalizePath(outside, winslash = "/")
  )
  expect_identical(readLines(file.path(root, "input.txt")), "after")
  expect_identical(readLines(file.path(outside, "input.txt")), "outside")

  agent$rewind_files(checkpoint_id)
  expect_identical(readLines(file.path(root, "input.txt")), "before")
})

test_that("cancellation before the first chunk never falls back", {
  fallback_calls <- 0L
  agent <- NULL
  chat <- create_mock_chat("fallback response")
  chat$chat <- function(prompt = NULL) {
    fallback_calls <<- fallback_calls + 1L
    "fallback response"
  }
  stale_turn <- create_mock_assistant_turn("stale prior turn")
  chat$get_turns <- function() list(stale_turn)
  chat$last_turn <- function(role = "assistant") stale_turn
  chat$stream <- function(
    prompt = NULL,
    stream = c("text", "content"),
    controller = NULL
  ) {
    function() {
      agent$interrupt("user_cancelled")
      stop("cancelled before first chunk")
    }
  }
  agent <- Agent$new(chat = chat)

  generator <- agent$run("Cancel immediately")
  expect_identical(generator()$type, "start")
  events <- collect_agent_events(generator)
  stop <- Filter(function(event) event$type == "stop", events)[[1]]

  expect_identical(fallback_calls, 0L)
  expect_false(any(vapply(
    events,
    function(event) identical(event$type, "turn"),
    logical(1)
  )))
  expect_false(any(vapply(
    events,
    function(event) identical(event$code, "stream_fallback"),
    logical(1)
  )))
  expect_identical(stop$reason, "user_cancelled")
})

test_that("stream failures are surfaced without a second provider request", {
  for (failure_mode in c("stream_setup", "first_chunk")) {
    chat_calls <- 0L
    chat <- create_mock_chat("fallback response")
    chat$stream <- if (identical(failure_mode, "stream_setup")) {
      function(
        prompt = NULL,
        stream = c("text", "content"),
        controller = NULL
      ) {
        stop("stream setup failed")
      }
    } else {
      function(
        prompt = NULL,
        stream = c("text", "content"),
        controller = NULL
      ) {
        function() stop("first chunk failed")
      }
    }
    chat$chat <- function(prompt = NULL) {
      chat_calls <<- chat_calls + 1L
      "fallback response"
    }

    root <- withr::local_tempdir(pattern = "deputy-fallback-")
    agent <- Agent$new(
      chat = chat,
      permissions = permissions_standard(root),
      working_dir = root
    )

    expect_error(
      agent$run_sync("Read input.txt"),
      paste0(gsub("_", " ", failure_mode), " failed"),
      fixed = TRUE,
      info = failure_mode
    )
    expect_identical(chat_calls, 0L, info = failure_mode)
    expect_false(agent$.__enclos_env__$private$run_active)
  }
})

test_that("run_sync never returns a prior turn after an early stop", {
  mock <- create_content_stream_chat()
  mock$state$turns <- list(create_mock_assistant_turn("stale response"))
  agent <- Agent$new(chat = mock$chat)

  result <- agent$run_sync(
    "Do not call the provider",
    usage_limits = UsageLimits(max_requests = 0),
    type = ellmer::type_object(status = ellmer::type_string())
  )

  expect_null(result$response)
  expect_null(result$structured_output)
  expect_identical(result$stop_reason, "request_limit")
})

test_that("pre-tool effects are applied before a real hook rejection", {
  mock <- create_content_stream_chat()
  root <- withr::local_tempdir(pattern = "deputy-events-")
  agent <- Agent$new(
    chat = mock$chat,
    tools = list(mock$tool),
    permissions = permissions_standard(root),
    working_dir = root
  )
  agent$add_hook(HookMatcher(
    event = "PreToolUse",
    timeout = 0,
    callback = function(tool_name, tool_input, context) {
      HookResultPreToolUse(
        permission = "deny",
        reason = "Rejected after effects",
        continue = FALSE,
        additional_context = "Persist this hook context",
        stop_reason = "hook_policy_stop"
      )
    }
  ))
  request <- ellmer::ContentToolRequest(
    id = "hook-order",
    name = "read_file",
    arguments = list(path = file.path(root, "input.txt")),
    tool = mock$tool
  )

  rejection <- tryCatch(
    agent$.__enclos_env__$private$handle_tool_request(request),
    ellmer_tool_reject = function(error) error
  )

  expect_s3_class(rejection, "ellmer_tool_reject")
  expect_true(agent$.__enclos_env__$private$should_stop)
  expect_identical(
    agent$.__enclos_env__$private$stop_reason,
    "hook_policy_stop"
  )
  # The text waits for the next message; the system prompt stays as it was.
  expect_no_match(
    paste(mock$chat$get_system_prompt(), collapse = ""),
    "Persist this hook context"
  )
  expect_match(
    waiting_hook_context(agent)[[1]]@text,
    "Persist this hook context"
  )
})

test_that("malformed tool identity is rejected before permission checks", {
  checked <- new.env(parent = emptyenv())
  checked$value <- FALSE
  permissions <- Permissions(
    mode = "standard",
    can_use_tool = function(tool_name, tool_input, context) {
      checked$value <- TRUE
      PermissionResultAllow()
    }
  )
  agent <- Agent$new(
    chat = create_mock_chat(),
    permissions = permissions
  )
  request <- create_mock_tool_request(name = "run_bash")
  attr(request, "name") <- list("run_bash")

  expect_snapshot(
    agent$.__enclos_env__$private$handle_tool_request(request),
    error = TRUE
  )

  expect_false(checked$value)
  expect_identical(agent$.__enclos_env__$private$current_tool_calls, 0L)
})

test_that("failed run initialization retains an error outcome before any dispatch", {
  server <- local_runtime_server(list(runtime_reply()))
  agent <- Agent$new(
    runtime_chat(server),
    enable_file_checkpointing = TRUE,
    file_checkpoint_max_journal_bytes = 1
  )
  expect_error(agent$run_sync("task"), class = "deputy_file_checkpoint_error")
  expect_identical(agent$last_run()$stop_reason, "error")
  expect_identical(agent$last_run()$usage$requests, 0L)
  expect_length(server$requests(), 0L)
  expect_false(agent$.__enclos_env__$private$run_active)
  expect_s3_class(
    runtime_events(agent, "run_error")[[1]]$condition,
    "deputy_file_checkpoint_error"
  )
})

# A caller that passes its own stream controller stops the run by cancelling
# it. shinychat's Stop button does exactly that and nothing else.

waiting_stream_chat <- function(wait = 3) {
  chat <- create_mock_chat("unused")
  chat$stream_async <- function(prompt, stream = "content", controller = NULL) {
    coro::async_generator(function() {
      coro::yield("one")
      # What a run looks like while it waits on a tool or a specialist:
      # nothing arrives, and ellmer does not read the controller.
      coro::await(promises::promise(function(resolve, reject) {
        later::later(function() resolve(TRUE), wait)
      }))
      coro::yield("two")
    })()
  }
  chat
}

pump_until <- function(done, timeout = 2) {
  deadline <- Sys.time() + timeout
  while (!done() && Sys.time() < deadline) {
    later::run_now(0.05)
  }
  done()
}

test_that("cancelling the caller's stream controller stops a waiting run", {
  agent <- Agent$new(chat = waiting_stream_chat())
  private <- agent$.__enclos_env__$private
  controller <- ellmer::stream_controller()

  collected <- coro::async_collect(
    agent$stream_async("go", controller = controller)
  )
  expect_true(pump_until(function() isTRUE(private$run_active)))
  expect_false(isTRUE(private$should_stop))

  controller$cancel()

  expect_true(pump_until(function() isTRUE(private$should_stop), timeout = 1.5))
  expect_identical(private$stop_requested_by, "caller")
  await_promise(collected, timeout = 10, label = "Cancelled stream")
  expect_false(isTRUE(private$run_active))
})

test_that("a run that stops itself is not credited to the caller's controller", {
  agent <- Agent$new(chat = waiting_stream_chat())
  private <- agent$.__enclos_env__$private
  controller <- ellmer::stream_controller()

  collected <- coro::async_collect(
    agent$stream_async("go", controller = controller)
  )
  expect_true(pump_until(function() isTRUE(private$run_active)))
  private$request_stream_stop("output_token_limit")
  expect_true(controller$cancelled)

  await_promise(collected, timeout = 10, label = "Limited stream")
  expect_identical(agent$last_run()$stop_reason, "output_token_limit")
})

test_that("a run with the caller's controller left alone finishes as usual", {
  agent <- Agent$new(chat = waiting_stream_chat(wait = 0.05))
  controller <- ellmer::stream_controller()

  expect_equal(
    collect_async_stream(agent$stream_async("go", controller = controller)),
    list("one", "two")
  )
  expect_identical(agent$last_run()$stop_reason, "complete")
  expect_false(controller$cancelled)
})

test_that("a cancel that ends the stream before the watcher looks still counts", {
  agent <- Agent$new(chat = waiting_stream_chat(wait = 0.05))
  private <- agent$.__enclos_env__$private
  controller <- ellmer::stream_controller()

  collected <- coro::async_collect(
    agent$stream_async("go", controller = controller)
  )
  expect_true(pump_until(function() isTRUE(private$run_active)))
  controller$cancel()

  await_promise(collected, timeout = 10, label = "Cancelled stream")
  expect_false(identical(agent$last_run()$stop_reason, "complete"))
  expect_identical(
    agent$last_run()$stop_reason,
    caller_controller_reason(controller)
  )
})

test_that("the controller watcher does not keep its agent alive", {
  finalized <- FALSE
  agent <- new.env()
  reg.finalizer(agent, function(e) finalized <<- TRUE)
  state <- new.env()
  state$active_run_id <- "run-1"

  watch_caller_controller(
    agent,
    state,
    ellmer::stream_controller(),
    interval = 30
  )
  rm(agent, state)
  gc()
  expect_true(finalized)
})
