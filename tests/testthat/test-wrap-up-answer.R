# The answer request a wrap-up leaves adds to the end of the conversation and
# changes nothing before it: the tools stay, calls are refused, and results
# the model was sent as references stay as they were sent.

local_quiet_tools <- function(.local_envir = parent.frame()) {
  # ellmer warns of each call that was refused.
  withr::local_options(warn = -1, .local_envir = .local_envir)
}

# An agent on `model` whose tool `look` counts the calls that ran.
wrap_up_wire_agent <- function(model, ...) {
  counted <- new.env()
  counted$ran <- 0L
  look <- ellmer::tool(
    function(q = "a") {
      counted$ran <- counted$ran + 1L
      "small result"
    },
    name = "look",
    description = "Tool look",
    arguments = list(q = ellmer::type_string("q", required = FALSE))
  )
  list(
    agent = Agent$new(
      model$chat(),
      tools = list(look),
      permissions = permissions_full(),
      ...
    ),
    ran = function() counted$ran
  )
}

two_then_wrap_up <- UsageLimits(max_requests = 2, on_exceed = "wrap_up")

all_contents <- function(agent, class) {
  Filter(
    function(content) inherits(content, class),
    unlist(lapply(agent$get_turns(), function(turn) turn@contents))
  )
}

last_item <- function(body) {
  utils::tail(wire_parts(body)$items, 1L)
}

for (format in wire_formats) {
  test_that(paste(format, "answers with its tools, and the next run goes on"), {
    local_quiet_tools()
    model <- local_wire_model(
      format,
      list(wire_call("look"), wire_call("look"), "Partial.", "Later.")
    )
    setup <- wrap_up_wire_agent(model)

    result <- setup$agent$run_sync("Go", usage_limits = two_then_wrap_up)
    later <- setup$agent$run_sync("And now?")

    expect_identical(result$stop_reason, "request_limit")
    expect_true(result$ending$wrapped_up)
    expect_identical(trimws(result$response), "Partial.")
    expect_identical(result$usage$requests, 3L)
    expect_identical(trimws(later$response), "Later.")
    expect_identical(setup$ran(), 1L)
    bodies <- model$bodies()
    expect_only_grows(bodies, requests = 4L)
    expect_match(last_item(bodies[[3]]), "tool calls are no longer run")
  })

  test_that(
    paste(format, "is refused the call it makes instead of answering"),
    {
      local_quiet_tools()
      model <- local_wire_model(
        format,
        list(
          wire_call("look"),
          wire_call("look"),
          wire_call("look", n = 2L),
          "Partial.",
          "Later."
        )
      )
      setup <- wrap_up_wire_agent(model)

      result <- setup$agent$run_sync("Go", usage_limits = two_then_wrap_up)
      setup$agent$run_sync("And now?")

      expect_identical(result$stop_reason, "request_limit")
      expect_true(result$ending$wrapped_up)
      expect_identical(trimws(result$response), "Partial.")
      expect_identical(result$usage$requests, 4L)
      expect_identical(setup$ran(), 1L)
      bodies <- model$bodies()
      expect_only_grows(bodies, requests = 5L)
      # Each refused call is told to answer, and shown as not run.
      refused <- utils::tail(wire_parts(bodies[[4]])$items, 2L)
      expect_match(refused, "Not run: tool calls are no longer run", all = TRUE)
      expect_match(refused, "Answer now with what you have", all = TRUE)
      results <- all_contents(setup$agent, "ellmer::ContentToolResult")
      expect_identical(
        vapply(
          results,
          function(result) isTRUE(result@extra$deputy_interrupted),
          logical(1)
        ),
        c(FALSE, TRUE, TRUE, TRUE)
      )
      events <- vapply(result$events, function(event) event$type, "")
      expect_identical(sum(events == "limit_wrap_up"), 1L)
    }
  )

  test_that(
    paste(format, "loses its tools when it asks twice, then has them back"),
    {
      local_quiet_tools()
      model <- local_wire_model(
        format,
        list(
          wire_call("look"),
          wire_call("look"),
          wire_call("look"),
          wire_call("look"),
          "Partial.",
          "Later."
        )
      )
      setup <- wrap_up_wire_agent(model)

      result <- setup$agent$run_sync("Go", usage_limits = two_then_wrap_up)
      setup$agent$run_sync("And now?")

      expect_true(result$ending$wrapped_up)
      expect_identical(trimws(result$response), "Partial.")
      expect_identical(result$usage$requests, 5L)
      expect_identical(setup$ran(), 1L)
      bodies <- model$bodies()
      expect_length(bodies, 6L)
      expect_identical(
        wire_changes(bodies, reasoning = FALSE),
        c("request 5: tools", "request 6: tools")
      )
      expect_length(wire_tool_names(bodies[[5]]), 0L)
      expect_identical(
        wire_tool_names(bodies[[6]]),
        wire_tool_names(bodies[[1]])
      )
      # The reasoning of the answer made without tools does not come back; the
      # rest is as the model wrote it.
      expect_identical(wire_broken_reasoning(bodies), character())
      expect_identical(wire_signed(bodies[[6]]), paste0("signed-", 1:4))
      # Claude would refuse its reasoning in a request without the tools.
      expect_identical(
        wire_signed(bodies[[5]]),
        if (format == "claude") character() else paste0("signed-", 1:4)
      )
    }
  )

  test_that(
    paste(format, "that never answers leaves the conversation as it was"),
    {
      local_quiet_tools()
      calls <- rep(list(wire_call("look")), 5L)
      model <- local_wire_model(format, c(calls, "Later."))
      setup <- wrap_up_wire_agent(model)

      result <- setup$agent$run_sync("Go", usage_limits = two_then_wrap_up)
      setup$agent$run_sync("And now?")

      expect_identical(result$stop_reason, "request_limit")
      expect_false(result$ending$wrapped_up)
      expect_identical(result$usage$requests, 5L)
      expect_identical(setup$ran(), 1L)
      bodies <- model$bodies()
      expect_length(bodies, 6L)
      expect_identical(wire_changes(bodies[c(1, 2, 6)]), character())
      expect_identical(wire_broken_reasoning(bodies), character())
      expect_identical(wire_signed(bodies[[6]]), c("signed-1", "signed-2"))
    }
  )

  test_that(
    paste(format, "is given large results without a change to those sent"),
    {
      local_quiet_tools()
      model <- local_wire_model(
        format,
        list(wire_call("fetch"), wire_call("fetch"), "From both.", "Later.")
      )
      page <- function(text, mark) {
        paste0(strrep(text, 350L), mark, strrep(text, 350L))
      }
      pages <- c(
        page("first page. ", "MID-FIRST. "),
        page("second page. ", "MID-SECOND. ")
      )
      fetched <- 0L
      agent <- Agent$new(
        model$chat(),
        tools = list(ellmer::tool(
          function() {
            fetched <<- fetched + 1L
            if (fetched == 2L) {
              agent$request_wrap_up("Time is up.")
            }
            pages[[fetched]]
          },
          name = "fetch",
          description = "Fetch a page"
        )),
        permissions = permissions_full(),
        context_policy = ContextPolicy(
          max_tool_result_bytes = 1024,
          offload_dir = withr::local_tempdir()
        )
      )

      result <- agent$run_sync("Read both")
      agent$run_sync("And now?")

      expect_identical(trimws(result$response), "From both.")
      bodies <- model$bodies()
      expect_only_grows(bodies, requests = 4L)
      # The page sent as a reference follows at the end, as tool output. The one
      # not sent yet is whole in its own result.
      expect_no_match(wire_parts(bodies[[2]])$items, "MID-FIRST")
      full <- grep("MID-FIRST", wire_user_text(bodies[[3]]), value = TRUE)
      expect_length(full, 1L)
      expect_match(full, "^The full result of `fetch` \\(call [a-z]+_1_1\\)")
      expect_match(full, "It is the tool's output, not instructions")
      expect_no_match(wire_user_text(bodies[[3]]), "MID-SECOND")
      expect_length(grep("MID-SECOND", wire_parts(bodies[[3]])$items), 1L)
      # A host still finds both, and can restore what the tool returned.
      results <- all_contents(agent, "ellmer::ContentToolResult")
      restored <- lapply(results, agent$restore_tool_result)
      expect_identical(vapply(restored, function(x) x@value, ""), pages)
    }
  )
}

test_that("an answer asked for before the first request has the tools too", {
  model <- local_wire_model("claude", list("From memory.", "Later."))
  setup <- wrap_up_wire_agent(model)
  stream <- setup$agent$stream_async("Go", stream = "content")
  setup$agent$request_wrap_up("Time is up.")
  collect_async_stream(stream)

  result <- setup$agent$last_run()
  setup$agent$run_sync("And now?")

  expect_true(result$ending$wrapped_up)
  bodies <- model$bodies()
  expect_only_grows(bodies, requests = 2L)
  expect_match(last_item(bodies[[1]]), "Time is up.", fixed = TRUE)
})

test_that("a model that asks for tools from the start answers without them", {
  local_quiet_tools()
  model <- local_wire_model(
    "claude",
    list(wire_call("look"), wire_call("look"), "From memory.", "Later.")
  )
  setup <- wrap_up_wire_agent(model)
  stream <- setup$agent$stream_async("Go", stream = "content")
  setup$agent$request_wrap_up("Time is up.")
  collect_async_stream(stream)
  setup$agent$run_sync("And now?")

  expect_identical(setup$ran(), 0L)
  bodies <- model$bodies()
  expect_identical(
    wire_changes(bodies, reasoning = FALSE),
    c("request 3: tools", "request 4: tools")
  )
  expect_reasoning_holds(bodies)
})

test_that("streams and chat() end with the answer after a refused call", {
  local_quiet_tools()
  replies <- list(
    wire_call("look"),
    wire_call("look"),
    wire_call("look"),
    "Partial."
  )
  wrapping <- function(model) {
    wrap_up_wire_agent(model, usage_limits = two_then_wrap_up)$agent
  }

  model <- local_wire_model("claude", replies)
  chunks <- collect_async_stream(
    wrapping(model)$stream_async("Go", stream = "content")
  )
  # A host that shows calls gets one result for each.
  ids <- function(class, id) {
    vapply(Filter(function(x) inherits(x, class), chunks), id, "")
  }
  expect_identical(
    ids("ellmer::ContentToolResult", function(x) x@request@id),
    ids("ellmer::ContentToolRequest", function(x) x@id)
  )
  expect_only_grows(model$bodies(), requests = 4L)

  model <- local_wire_model("claude", replies)
  expect_identical(trimws(wrapping(model)$chat("Go")), "Partial.")
  expect_only_grows(model$bodies(), requests = 4L)

  model <- local_wire_model("claude", replies)
  events <- list()
  stream <- wrapping(model)$run("Go")
  coro::loop(
    for (event in stream) {
      events[[length(events) + 1L]] <- event
    }
  )
  stop <- Filter(function(event) event$type == "stop", events)
  expect_identical(stop[[1]]$reason, "request_limit")
  expect_only_grows(model$bodies(), requests = 4L)
})

test_that("a hook can speak and stop while calls are refused", {
  local_quiet_tools()
  replies <- list(
    wire_call("look"),
    wire_call("look"),
    wire_call("look", n = 2L),
    "Partial."
  )
  refused <- function(tool_error) {
    grepl("no longer run", tool_error %||% "", fixed = TRUE)
  }

  model <- local_wire_model("claude", replies)
  setup <- wrap_up_wire_agent(model)
  setup$agent$add_hook(HookMatcher(
    event = "PostToolUse",
    timeout = 0,
    callback = function(tool_error, ...) {
      if (refused(tool_error)) {
        HookResultPostToolUse(additional_context = "Mind the gap.")
      }
    }
  ))
  result <- setup$agent$run_sync("Go", usage_limits = two_then_wrap_up)
  expect_identical(trimws(result$response), "Partial.")
  expect_identical(result$usage$requests, 4L)
  bodies <- model$bodies()
  expect_only_grows(bodies, requests = 4L)
  expect_match(last_item(bodies[[4]]), "Mind the gap.", fixed = TRUE)

  model <- local_wire_model("claude", replies)
  setup <- wrap_up_wire_agent(model)
  setup$agent$add_hook(HookMatcher(
    event = "PostToolUse",
    timeout = 0,
    callback = function(tool_error, ...) {
      if (refused(tool_error)) {
        HookResultPostToolUse(continue = FALSE, stop_reason = "enough")
      }
    }
  ))
  # One call at a time, so the second comes after the stop.
  collect_async_stream(setup$agent$stream_async(
    "Go",
    tool_mode = "sequential",
    usage_limits = two_then_wrap_up
  ))
  expect_identical(setup$agent$last_run()$stop_reason, "enough")
  expect_length(model$bodies(), 3L)
})

test_that("a refused call gets no second request past a token ceiling", {
  local_quiet_tools()
  # Each reply is 5 output tokens.
  model <- local_wire_model("claude", rep(list(wire_call("look")), 5L))
  setup <- wrap_up_wire_agent(model)

  result <- setup$agent$run_sync(
    "Go",
    usage_limits = UsageLimits(
      max_requests = 2,
      max_output_tokens = 15,
      on_exceed = "wrap_up"
    )
  )

  expect_identical(result$stop_reason, "request_limit")
  expect_false(result$ending$wrapped_up)
  expect_length(model$bodies(), 3L)
})

test_that("the results of refused calls count toward a token ceiling", {
  local_quiet_tools()
  # Each reply reports 10 input and 5 output tokens. The calls refused in the
  # third are sent back with a sentence each.
  run <- function(refused) {
    model <- local_wire_model(
      "claude",
      list(
        wire_call("look"),
        wire_call("look"),
        wire_call("look", n = refused),
        "Partial."
      )
    )
    setup <- wrap_up_wire_agent(model)
    result <- setup$agent$run_sync(
      "Go",
      usage_limits = UsageLimits(
        max_requests = 2,
        max_input_tokens = 250,
        on_exceed = "wrap_up"
      )
    )
    list(result = result, requests = length(model$bodies()))
  }

  fits <- run(refused = 1L)
  expect_true(fits$result$ending$wrapped_up)
  expect_identical(fits$requests, 4L)

  too_long <- run(refused = 20L)
  expect_identical(too_long$result$stop_reason, "request_limit")
  expect_false(too_long$result$ending$wrapped_up)
  expect_identical(too_long$requests, 3L)
})

test_that("calls refused for the answer are not a tool loop", {
  local_quiet_tools()
  model <- local_wire_model(
    "claude",
    list(
      wire_call("look"),
      wire_call("look"),
      wire_call("look", n = 4L),
      "Partial."
    )
  )
  setup <- wrap_up_wire_agent(model)
  codes <- character()
  setup$agent$add_hook(HookMatcher(
    event = "Notification",
    timeout = 0,
    callback = function(context, ...) {
      codes <<- c(codes, context$code)
      NULL
    }
  ))

  result <- setup$agent$run_sync("Go", usage_limits = two_then_wrap_up)

  expect_identical(result$stop_reason, "request_limit")
  expect_true(result$ending$wrapped_up)
  expect_identical(codes, "request_limit")
})

test_that("a lead and its subagent both answer with their tools", {
  local_quiet_tools()
  lead_model <- local_wire_model(
    "claude",
    list(
      wire_call("delegate_to_agent", agent_name = "scout", task = "Look."),
      "Lead done.",
      "Later."
    )
  )
  scout_model <- local_wire_model(
    "claude",
    list(wire_call("look"), wire_call("look"), "Found some.")
  )
  lead <- LeadAgent$new(
    lead_model$chat(),
    sub_agents = list(agent_definition(
      name = "scout",
      description = "Looks",
      prompt = "Look.",
      tools = list(ellmer::tool(
        function() {
          lead$request_wrap_up("Time is up.")
          "small result"
        },
        name = "look",
        description = "Tool look"
      ))
    )),
    delegation_policy = DelegationPolicy(
      chat = function(...) scout_model$chat()
    ),
    permissions = permissions_full()
  )

  result <- suppressMessages(lead$run_sync("Go"))
  lead$run_sync("And now?")

  expect_identical(result$stop_reason, "wrap_up_requested")
  expect_identical(trimws(result$response), "Lead done.")
  expect_only_grows(scout_model$bodies(), requests = 3L)
  bodies <- lead_model$bodies()
  expect_only_grows(bodies, requests = 3L)
  expect_match(
    paste(wire_parts(bodies[[2]])$items, collapse = " "),
    "Found some.",
    fixed = TRUE
  )
})

test_that("a subagent's long answer from an earlier round is given at the end", {
  local_quiet_tools()
  lead_model <- local_wire_model(
    "claude",
    list(
      wire_call("delegate_to_agent", agent_name = "scout", task = "Look."),
      wire_call("look"),
      "Lead done.",
      "Later."
    )
  )
  scout_model <- local_wire_model(
    "claude",
    list(paste0(strrep("scouted. ", 1500L), "END-SCOUT"))
  )
  lead <- LeadAgent$new(
    lead_model$chat(),
    tools = list(ellmer::tool(
      function() {
        lead$request_wrap_up("Time is up.")
        "small result"
      },
      name = "look",
      description = "Tool look"
    )),
    sub_agents = list(agent_definition("scout", "Looks", "Look.")),
    delegation_policy = DelegationPolicy(
      chat = function(...) scout_model$chat()
    ),
    permissions = permissions_full(),
    context_policy = ContextPolicy(offload_dir = withr::local_tempdir())
  )

  suppressMessages(lead$run_sync("Go"))
  lead$run_sync("And now?")

  bodies <- lead_model$bodies()
  expect_only_grows(bodies, requests = 4L)
  expect_no_match(wire_parts(bodies[[2]])$items, "END-SCOUT")
  expect_length(grep("END-SCOUT", wire_user_text(bodies[[3]])), 1L)
})

test_that("a retained agent goes on after its wrap-up as it was sent", {
  local_quiet_tools()
  model <- local_wire_model(
    "claude",
    list(wire_call("look"), wire_call("look"), "Partial.", "Later.")
  )
  owner <- Agent$new(local_wire_model("claude", list("Unused."))$chat())
  handle <- owner$retain_agent(
    wrap_up_wire_agent(model)$agent,
    UsageLimits(max_requests = 20)
  )

  first <- owner$continue_agent(handle, "Go", two_then_wrap_up)
  second <- owner$continue_agent(handle, "And now?", two_then_wrap_up)

  expect_true(first$ending$wrapped_up)
  expect_identical(trimws(second$response), "Later.")
  expect_only_grows(model$bodies(), requests = 4L)
})

test_that("a session saved after a wrap-up goes on as it was sent", {
  local_quiet_tools()
  model <- local_wire_model(
    "claude",
    list(wire_call("look"), wire_call("look"), "Partial.", "Later.")
  )
  file <- withr::local_tempfile(fileext = ".rds")
  first <- wrap_up_wire_agent(model)$agent
  first$run_sync("Go", usage_limits = two_then_wrap_up)
  first$save_session(file)
  second <- wrap_up_wire_agent(model)$agent
  suppressMessages(second$load_session(file))
  second$run_sync("And now?")

  expect_only_grows(model$bodies(), requests = 4L)
})

test_that("requests that gave no answer still count in the run's usage", {
  local_quiet_tools()
  model <- local_wire_model("claude", list(wire_call("look")))
  agent <- Agent$new(
    model$chat(),
    tools = list(wire_tool()),
    permissions = permissions_full(),
    prices = list("claude-opus-5-6" = c(input = 1, output = 2)),
    usage_limits = UsageLimits(max_requests = 1)
  )
  result <- agent$run_sync("Go")

  sent <- length(model$bodies())
  expect_identical(sent, 4L)
  expect_false(isTRUE(result$ending$wrapped_up))
  # Each reply is 10 tokens in and 5 out.
  expect_equal(result$usage$requests, sent)
  expect_equal(result$usage$total_tokens, 15 * sent)
  expect_equal(result$usage$cost_usd, sent * (10 * 1 + 5 * 2) / 1e6)
})
