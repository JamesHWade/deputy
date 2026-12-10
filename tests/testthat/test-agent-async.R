test_that("run_async resolves to an AgentResult with the final turn's text", {
  chat <- create_mock_chat()
  chat$stream_async <- function(prompt, stream = "content", controller = NULL) {
    coro::async_generator(function() {
      coro::yield(ellmer::ContentText("Thinking... "))
      request <- ellmer::ContentToolRequest(
        id = "t1",
        name = "read_file",
        arguments = list(path = "a.txt")
      )
      coro::yield(request)
      coro::yield(ellmer::ContentToolResult(value = "ok", request = request))
      coro::yield(ellmer::ContentText("Final "))
      coro::yield(ellmer::ContentText("answer"))
    })()
  }
  agent <- Agent$new(chat = chat, agent_name = "worker")

  promise <- agent$run_async("do it", run_context = list(role = "worker"))
  expect_true(promises::is.promising(promise))

  result <- resolve_async_value(promise)
  expect_s7_class(result, AgentResult)
  # Text before the tool call is narration; only the last turn survives.
  expect_identical(result$response, "Final answer")
  expect_identical(result$stop_reason, "complete")
  expect_identical(result$agent_name, "worker")
  expect_identical(result$agent_id, agent$agent_id)
  expect_identical(result$session_id, agent$session_id())
  expect_match(result$run_id, "^run_")
  expect_identical(result$run_context$role, "worker")
  expect_s7_class(result$usage, AgentUsage)
  expect_true(is.numeric(result$duration))
  expect_false(agent$.__enclos_env__$private$run_active)
})

test_that("run_async accepts text chunks and never reuses a stale turn", {
  chat <- create_mock_chat(responses = list("from last turn"))
  chat$stream_async <- function(prompt, stream = "content", controller = NULL) {
    coro::async_generator(function() {
      coro::yield("plain ")
      coro::yield("text")
    })()
  }
  agent <- Agent$new(chat = chat)
  expect_identical(
    resolve_async_value(agent$run_async("x"))$response,
    "plain text"
  )

  silent <- create_mock_chat(responses = list("from last turn"))
  silent$stream_async <- function(
    prompt,
    stream = "content",
    controller = NULL
  ) {
    coro::async_generator(function() {
      if (FALSE) coro::yield("unreachable")
    })()
  }
  silent$last_turn <- function(role = "assistant") {
    create_mock_assistant_turn(text = "from last turn")
  }
  agent <- Agent$new(chat = silent)
  expect_null(resolve_async_value(agent$run_async("x"))$response)
})

test_that("run_async enforces tool-call limits and releases the run", {
  calls <- 0L
  chat <- create_mock_chat()
  request_cb <- NULL
  result_cb <- NULL
  chat$on_tool_request <- function(callback) request_cb <<- callback
  chat$on_tool_result <- function(callback) result_cb <<- callback
  chat$stream_async <- function(prompt, stream = "content", controller = NULL) {
    coro::async_generator(function() {
      for (i in 1:3) {
        request <- ellmer::ContentToolRequest(
          id = paste0("t", i),
          name = "read_file",
          arguments = list(path = "a.txt")
        )
        rejected <- tryCatch(
          {
            request_cb(request)
            FALSE
          },
          ellmer_tool_reject = function(e) TRUE
        )
        if (!rejected) {
          calls <<- calls + 1L
        }
        result_cb(ellmer::ContentToolResult(
          value = if (rejected) NULL else "ok",
          error = if (rejected) "limit" else NULL,
          request = request
        ))
        coro::yield(request)
      }
      coro::yield(ellmer::ContentText("done"))
    })()
  }
  agent <- Agent$new(chat = chat, tools = list(tool_read_file))

  result <- resolve_async_value(
    agent$run_async("x", usage_limits = UsageLimits(max_tool_calls = 2))
  )
  expect_equal(calls, 2L)
  expect_identical(result$stop_reason, "tool_call_limit")
  expect_false(agent$.__enclos_env__$private$run_active)
  expect_null(agent$.__enclos_env__$private$current_usage_limits)

  # Agent-level limits apply when no override is given.
  calls <- 0L
  agent <- Agent$new(
    chat = chat,
    usage_limits = UsageLimits(max_tool_calls = 1)
  )
  result <- resolve_async_value(agent$run_async("x"))
  expect_equal(calls, 1L)
  expect_identical(result$stop_reason, "tool_call_limit")
})

test_that("run_async leaves tool calls unbounded when no tool-call limit is set", {
  observed <- NULL
  chat <- create_mock_chat()
  chat$stream_async <- function(prompt, stream = "content", controller = NULL) {
    observed <<-
      agent$.__enclos_env__$private$current_usage_limits$max_tool_calls
    coro::async_generator(function() coro::yield("done"))()
  }
  agent <- Agent$new(chat = chat, usage_limits = UsageLimits(max_requests = 5))
  resolve_async_value(agent$run_async("x"))
  expect_null(observed)
})

test_that("run_async honors on_exceed = 'error' by rejecting the promise", {
  cost <- 0
  chat <- create_mock_chat()
  chat$get_tokens <- function() {
    data.frame(input = 1, output = 1, cached_input = 0, cost = cost)
  }
  chat$stream_async <- function(prompt, stream = "content", controller = NULL) {
    cost <<- 0.01
    coro::async_generator(function() coro::yield("over budget"))()
  }
  agent <- Agent$new(
    chat = chat,
    usage_limits = UsageLimits(max_cost_usd = 0.001, on_exceed = "error")
  )
  expect_error(
    resolve_async_value(agent$run_async("expensive")),
    class = "deputy_budget_exceeded"
  )
  expect_false(agent$.__enclos_env__$private$run_active)

  # With the default "stop", the same run resolves with a typed reason.
  cost <- 0
  agent <- Agent$new(
    chat = chat,
    usage_limits = UsageLimits(max_cost_usd = 0.001)
  )
  result <- resolve_async_value(agent$run_async("expensive"))
  expect_identical(result$stop_reason, "cost_limit")
  expect_gt(result$usage$cost_usd, 0)
})

test_that("run_async fires lifecycle hooks and records usage on the result", {
  fired <- character()
  chat <- create_mock_chat()
  chat$stream_async <- function(prompt, stream = "content", controller = NULL) {
    coro::async_generator(function() coro::yield("done"))()
  }
  agent <- Agent$new(chat = chat)
  for (event in c("SessionStart", "UserPromptSubmit", "Stop", "SessionEnd")) {
    local({
      name <- event
      agent$add_hook(HookMatcher(
        event = name,
        timeout = 0,
        callback = function(...) {
          fired <<- c(fired, name)
          NULL
        }
      ))
    })
  }

  result <- resolve_async_value(agent$run_async("x"))
  expect_identical(
    fired,
    c("SessionStart", "UserPromptSubmit", "Stop", "SessionEnd")
  )
  expect_s7_class(result$usage, AgentUsage)
  expect_identical(agent$.__enclos_env__$private$last_run_usage, result$usage)
})

test_that("run_async rejects on stream failure and releases the agent", {
  # The mock chat is a plain list, so the stream must consult mutable state
  # rather than being reassigned after the Agent captured it.
  mode <- new.env(parent = emptyenv())
  mode$fail <- TRUE
  chat <- create_mock_chat()
  chat$stream_async <- function(prompt, stream = "content", controller = NULL) {
    coro::async_generator(function() {
      if (mode$fail) {
        stop("stream failed")
      }
      coro::yield("ok")
    })()
  }
  agent <- Agent$new(chat = chat)
  expect_error(resolve_async_value(agent$run_async("x")), "stream failed")
  expect_false(agent$.__enclos_env__$private$run_active)

  # A failed run must not block the next one.
  mode$fail <- FALSE
  expect_identical(resolve_async_value(agent$run_async("y"))$response, "ok")
})

test_that("run_async refuses to start while another run is active", {
  chat <- create_mock_chat()
  chat$stream_async <- function(prompt, stream = "content", controller = NULL) {
    coro::async_generator(function() {
      coro::await(promises::promise(function(resolve, reject) {
        later::later(function() resolve(TRUE), 0.05)
      }))
      coro::yield("done")
    })()
  }
  agent <- Agent$new(chat = chat)
  first <- agent$run_async("x")
  expect_error(agent$run_async("y"), class = "deputy_run_active")
  expect_identical(resolve_async_value(first)$response, "done")
  expect_identical(resolve_async_value(agent$run_async("z"))$response, "done")
})

test_that("run_async resolves relative native-tool paths in the workspace", {
  dir <- withr::local_tempdir()
  writeLines("hello", file.path(dir, "note.txt"))
  read <- create_shiny_tool_chat(
    tool_name = "read_file",
    tool_input = list(path = "note.txt")
  )
  agent <- Agent$new(
    chat = read$chat,
    tools = list(tool_read_file),
    permissions = permissions_readonly(),
    working_dir = dir
  )

  result <- resolve_async_value(agent$run_async("read"))
  expect_true(read$state$executed)
  expect_false(read$state$rejected)
  expect_identical(result$response, "done")
})

test_that("run_async reports clean interruption", {
  agent <- NULL
  chat <- create_mock_chat()
  chat$stream_async <- function(prompt, stream = "content", controller = NULL) {
    coro::async_generator(function() {
      agent$interrupt("user_cancelled")
      coro::yield("ignored")
    })()
  }
  agent <- Agent$new(chat = chat)
  result <- resolve_async_value(agent$run_async("cancel"))
  expect_identical(result$stop_reason, "user_cancelled")
})

test_that("a stopped run reports the cost of the requests that finished", {
  # The first reply calls a tool; the second is held until the run is
  # interrupted, so its cost is never reported.
  server <- local_runtime_server(list(
    runtime_reply(tool = "read_file", arguments = list(path = "a.txt")),
    fixture_gate(runtime_reply("never seen"), "second", open_after = 0.1)
  ))
  tool <- ellmer::tool(
    function(path) "contents",
    name = "read_file",
    description = "Read a file",
    arguments = list(path = ellmer::type_string("The file path"))
  )
  # The OpenAI name gives the model a price, so the finished request has a cost.
  agent <- Agent$new(
    runtime_chat(server, name = "OpenAI"),
    tools = list(tool),
    permissions = permissions_full()
  )
  timer <- server$when_gate("second", function() agent$interrupt())
  result <- resolve_async_value(agent$run_async("read a.txt"))
  timer()

  expect_identical(result$stop_reason, "interrupted")
  expect_identical(result$usage$requests, 2L)
  expect_identical(result$usage$tool_calls, 1L)
  expect_identical(result$usage$cost_usd, NA_real_)
  expect_gt(result$usage$known_cost_usd, 0)
})

test_that("stream_async records usage on the shared callback state", {
  chat <- create_mock_chat()
  chat$stream_async <- function(prompt, stream = "content", controller = NULL) {
    coro::async_generator(function() coro::yield("done"))()
  }
  agent <- Agent$new(chat = chat)
  expect_equal(collect_async_stream(agent$stream_async("x")), list("done"))
  expect_s7_class(agent$.__enclos_env__$private$last_run_usage, AgentUsage)
})

test_that("a stopped run closes the model stream it stopped reading", {
  # Left open, the stream's request (its connection, its partial turn and
  # its trace spans) ends whenever R collects it, which can be long after
  # the run.
  agent <- NULL
  seen <- new.env(parent = emptyenv())
  seen$closed <- FALSE
  seen$chunks <- character()
  chat <- create_mock_chat()
  chat$stream_async <- function(prompt, stream = "content", controller = NULL) {
    coro::async_generator(function() {
      on.exit(seen$closed <- TRUE)
      coro::yield("first words")
      coro::yield("never read")
    })()
  }
  agent <- Agent$new(chat = chat)
  stream <- agent$stream_async("go", stream = "text")
  resolve_async_value(coro::async(function() {
    for (chunk in coro::await_each(stream)) {
      seen$chunks <- c(seen$chunks, chunk)
      agent$interrupt()
    }
  })())
  expect_identical(seen$chunks, "first words")
  expect_identical(agent$last_run()$stop_reason, "interrupted")
  expect_true(seen$closed)
})

# A search tool whose calls wait until the test answers them: `calls$resolve`
# holds one resolver per call, in the order the calls started. `answer`, when
# given, answers a call at once instead.
stopped_search_tool <- function(calls, answer = NULL) {
  calls$started <- 0L
  calls$resolve <- list()
  ellmer::tool(
    function() {
      calls$started <- calls$started + 1L
      if (is.function(answer)) {
        value <- answer(calls$started)
        if (!is.null(value)) {
          return(value)
        }
      }
      promises::promise(function(resolve, reject) {
        calls$resolve[[length(calls$resolve) + 1L]] <- resolve
      })
    },
    name = "search",
    description = "A slow search"
  )
}

# A content stream read to its end: every chunk, and how many had come when
# `on_chunk()` (called with each chunk and the chunks so far) first stopped
# the run, which it marks by returning TRUE.
read_stopped_stream <- function(stream, on_chunk) {
  seen <- new.env(parent = emptyenv())
  seen$chunks <- list()
  seen$stopped_at <- NA_integer_
  resolve_async_value(coro::async(function() {
    for (chunk in coro::await_each(stream)) {
      seen$chunks <- c(seen$chunks, list(chunk))
      if (is.na(seen$stopped_at) && isTRUE(on_chunk(chunk, seen$chunks))) {
        seen$stopped_at <- length(seen$chunks)
      }
    }
  })())
  seen
}

# Pressing Stop while a search runs: the host cuts the search off with its
# own result and the run is told to stop in the same tick, so the stop is in
# place before the result has come through ellmer.
cut_off_and_stop <- function(agent, calls) {
  later::later(
    function() {
      for (resolve in calls$resolve) {
        resolve(ellmer::ContentToolResult(
          error = "stopped by the user before it answered",
          extra = list(deputy_interrupted = TRUE)
        ))
      }
      agent$interrupt()
    },
    0.05
  )
}

kept_tool_results <- function(agent) {
  Filter(
    function(x) inherits(x, "ellmer::ContentToolResult"),
    unlist(lapply(agent$get_turns(), function(turn) turn@contents))
  )
}

chunks_of <- function(chunks, type) {
  Filter(function(x) inherits(x, type), chunks)
}

result_ids <- function(results) {
  vapply(results, function(x) x@request@id, character(1))
}

test_that("a search stopped in flight still reaches the stream that showed its request", {
  server <- local_runtime_server(list(
    runtime_reply(tool = "search"),
    runtime_reply("never asked")
  ))
  calls <- new.env(parent = emptyenv())
  agent <- Agent$new(
    runtime_chat(server),
    tools = list(stopped_search_tool(calls)),
    permissions = permissions_full()
  )

  seen <- read_stopped_stream(
    agent$stream_async("look it up", stream = "content"),
    function(chunk, chunks) {
      if (inherits(chunk, "ellmer::ContentToolRequest")) {
        cut_off_and_stop(agent, calls)
      }
      FALSE
    }
  )

  expect_identical(agent$last_run()$stop_reason, "interrupted")
  expect_length(chunks_of(seen$chunks, "ellmer::ContentToolRequest"), 1L)
  kept <- kept_tool_results(agent)
  expect_length(kept, 1L)
  # The stream carries the result the conversation keeps, once, and it is
  # the last thing the stream yields: the run asks the model nothing more.
  yielded <- chunks_of(seen$chunks, "ellmer::ContentToolResult")
  expect_length(yielded, 1L)
  expect_identical(yielded[[1L]], kept[[1L]])
  expect_identical(seen$chunks[[length(seen$chunks)]], kept[[1L]])
  expect_length(server$requests(), 1L)
})

test_that("parallel searches stopped together each reach the stream once", {
  server <- local_runtime_server(list(
    runtime_reply(tool = "search", calls = 2L),
    runtime_reply("never asked")
  ))
  calls <- new.env(parent = emptyenv())
  agent <- Agent$new(
    runtime_chat(server),
    tools = list(stopped_search_tool(calls)),
    permissions = permissions_full()
  )

  seen <- read_stopped_stream(
    agent$stream_async("look them up", stream = "content"),
    function(chunk, chunks) {
      requests <- chunks_of(chunks, "ellmer::ContentToolRequest")
      if (
        inherits(chunk, "ellmer::ContentToolRequest") && length(requests) == 2L
      ) {
        cut_off_and_stop(agent, calls)
      }
      FALSE
    }
  )

  expect_identical(agent$last_run()$stop_reason, "interrupted")
  expect_identical(calls$started, 2L)
  kept <- kept_tool_results(agent)
  expect_identical(result_ids(kept), c("call_fixture_1", "call_fixture_2"))
  yielded <- chunks_of(seen$chunks, "ellmer::ContentToolResult")
  expect_identical(yielded, kept)
  expect_length(server$requests(), 1L)
})

test_that("a result the stream gave before the stop is not given again", {
  server <- local_runtime_server(list(
    runtime_reply(tool = "search", calls = 2L),
    runtime_reply("never asked")
  ))
  calls <- new.env(parent = emptyenv())
  agent <- Agent$new(
    runtime_chat(server),
    tools = list(stopped_search_tool(calls, function(n) paste("found", n))),
    permissions = permissions_full()
  )

  # Stop is pressed as the first result shows, before the second is read.
  seen <- read_stopped_stream(
    agent$stream_async("look them up", stream = "content"),
    function(chunk, chunks) {
      if (inherits(chunk, "ellmer::ContentToolResult")) {
        agent$interrupt()
        return(TRUE)
      }
      FALSE
    }
  )

  expect_identical(agent$last_run()$stop_reason, "interrupted")
  kept <- kept_tool_results(agent)
  expect_identical(result_ids(kept), c("call_fixture_1", "call_fixture_2"))
  yielded <- chunks_of(seen$chunks, "ellmer::ContentToolResult")
  expect_identical(result_ids(yielded), c("call_fixture_1", "call_fixture_2"))
  expect_identical(yielded[[2L]], kept[[2L]])
  # After the stop, only the result the stream still owed.
  after <- seen$chunks[-seq_len(seen$stopped_at)]
  expect_identical(after, list(kept[[2L]]))
  expect_length(server$requests(), 1L)
})

test_that("a call stopped before it returned reaches the stream as not finished", {
  server <- local_runtime_server(list(
    runtime_reply(tool = "search", calls = 2L),
    runtime_reply("never asked")
  ))
  calls <- new.env(parent = emptyenv())
  agent <- Agent$new(
    runtime_chat(server),
    tools = list(stopped_search_tool(
      calls,
      function(n) if (n == 1L) "found 1"
    )),
    permissions = permissions_full()
  )

  # One call at a time: Stop is pressed when the second call shows, so it
  # never returns.
  seen <- read_stopped_stream(
    agent$stream_async(
      "look them up",
      stream = "content",
      tool_mode = "sequential"
    ),
    function(chunk, chunks) {
      requests <- chunks_of(chunks, "ellmer::ContentToolRequest")
      if (
        inherits(chunk, "ellmer::ContentToolRequest") && length(requests) == 2L
      ) {
        agent$interrupt()
        return(TRUE)
      }
      FALSE
    }
  )

  expect_identical(agent$last_run()$stop_reason, "interrupted")
  expect_identical(calls$started, 1L)
  kept <- kept_tool_results(agent)
  expect_identical(result_ids(kept), c("call_fixture_1", "call_fixture_2"))
  expect_match(kept[[2L]]@error, "^Not finished")
  expect_true(kept[[2L]]@extra$deputy_interrupted)
  after <- seen$chunks[-seq_len(seen$stopped_at)]
  expect_length(after, 1L)
  expect_identical(after[[1L]], kept[[2L]])
  expect_length(
    chunks_of(seen$chunks, "ellmer::ContentToolResult"),
    2L
  )
  expect_length(server$requests(), 1L)
})

test_that("a text stream stopped in a search yields no tool content", {
  server <- local_runtime_server(list(
    runtime_reply(tool = "search"),
    runtime_reply("never asked")
  ))
  calls <- new.env(parent = emptyenv())
  agent <- Agent$new(
    runtime_chat(server),
    tools = list(stopped_search_tool(calls, function(n) {
      cut_off_and_stop(agent, calls)
      NULL
    })),
    permissions = permissions_full()
  )

  # ellmer warns of the cut-off search when a text stream ends.
  seen <- suppressWarnings(read_stopped_stream(
    agent$stream_async("look it up", stream = "text"),
    function(chunk, chunks) FALSE
  ))

  expect_identical(agent$last_run()$stop_reason, "interrupted")
  expect_true(all(vapply(seen$chunks, is.character, logical(1))))
  expect_length(kept_tool_results(agent), 1L)
  expect_length(server$requests(), 1L)
})

test_that("a stream owes a kept result only for a request it showed, once", {
  state <- new.env(parent = emptyenv())
  first <- ellmer::ContentToolRequest(id = "call_1", name = "search")
  second <- ellmer::ContentToolRequest(id = "call_2", name = "search")
  kept <- list(
    ellmer::ContentToolResult(value = "a", request = first),
    ellmer::ContentToolResult(value = "b", request = second),
    # A result without its request has no call to pair it with.
    ellmer::ContentToolResult(value = "c")
  )
  stream_note_tool_content(state, first)
  stream_note_tool_content(state, second)
  stream_note_tool_content(state, kept[[1L]])
  expect_no_error(stream_note_tool_content(state, kept[[3L]]))

  expect_identical(stream_owed_tool_results(state, kept), kept[2L])
  expect_identical(stream_owed_tool_results(state, kept), list())
  # A later round that reuses an ID shows a new request.
  stream_note_tool_content(state, first)
  expect_identical(stream_owed_tool_results(state, kept), kept[1L])
  expect_identical(stream_owed_tool_results(NULL, kept), list())
})
