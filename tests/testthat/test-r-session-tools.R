local_r_tool_journey <- function(
  tool,
  code,
  permissions = Permissions(r_code = TRUE),
  usage_limits = NULL,
  timeout = 30,
  .local_envir = parent.frame()
) {
  # Each code string is one model run: a run_r_code call, then a final reply.
  replies <- unlist(
    lapply(code, function(step) {
      list(
        runtime_reply(tool = "run_r_code", arguments = list(code = step)),
        runtime_reply("done")
      )
    }),
    recursive = FALSE
  )
  server <- local_runtime_server(replies, .local_envir = .local_envir)
  agent <- Agent$new(
    chat = runtime_chat(server),
    tools = list(tool),
    permissions = permissions,
    usage_limits = usage_limits,
    working_dir = withr::local_tempdir(.local_envir = .local_envir)
  )
  session <- RSession$new(agent, tools = tool@name, timeout = timeout)
  withr::defer(session$close(), envir = .local_envir)
  agent$register_tools(session$tools())
  list(agent = agent, session = session, server = server)
}

r_bridge_test_tool <- function(fun, name = "fetch", arguments = list()) {
  ellmer::tool(
    fun,
    name = name,
    description = "Fixture data tool.",
    arguments = arguments,
    convert = FALSE,
    annotations = ellmer::tool_annotations(
      read_only_hint = TRUE,
      destructive_hint = FALSE,
      open_world_hint = FALSE
    )
  )
}

r_bridge_outer_text <- function(agent) {
  ends <- Filter(
    function(event) {
      identical(event$type, "tool_end") &&
        identical(event$tool_name, "run_r_code")
    },
    agent$last_run()$events
  )
  paste(
    vapply(
      ends[[1L]]$tool_result,
      function(content) content@text,
      character(1)
    ),
    collapse = "\n"
  )
}

r_bridge_nested_ends <- function(agent, name = "fetch") {
  Filter(
    function(event) {
      identical(event$type, "tool_end") &&
        identical(event$tool_name, name)
    },
    agent$last_run()$events
  )
}

r_bridge_run_later <- function(seconds) {
  deadline <- Sys.time() + seconds
  while (Sys.time() < deadline) {
    later::run_now(0.05)
  }
  invisible(NULL)
}

test_that("an execution timeout settles the pending nested request", {
  # The tool never resolves on its own: the test releases the late result
  # itself after the run, so no timer races the execution deadline.
  calls <- 0L
  resolve_late <- NULL
  fixture <- local_r_tool_journey(
    r_bridge_test_tool(function() {
      calls <<- calls + 1L
      promises::promise(function(resolve, reject) {
        resolve_late <<- resolve
      })
    }),
    c(
      "invisible(jsonlite::toJSON(1)); cat('warm')",
      "x <- tools$fetch(); cat('unreachable')"
    ),
    timeout = 2.5
  )
  # A first governed run starts the worker and loads the bridge's
  # dependencies, so the timed execution only has to send its request.
  fixture$agent$chat("Warm up the session.")
  expect_identical(fixture$agent$last_run()$stop_reason, "complete")
  expect_null(fixture$session$status()$last_reset)
  expect_identical(calls, 0L)
  fixture$agent$chat("Fetch slowly.")
  run <- fixture$agent$last_run()
  expect_identical(calls, 1L)
  expect_identical(run$stop_reason, "complete")
  expect_identical(run$usage$tool_calls, 2L)
  expect_identical(fixture$session$status()$last_reset, "timed_out")
  expect_match(r_bridge_outer_text(fixture$agent), "timed_out", fixed = TRUE)
  nested <- r_bridge_nested_ends(fixture$agent)
  expect_length(nested, 1L)
  expect_s3_class(nested[[1L]]$tool_error, "condition")
  expect_match(
    conditionMessage(nested[[1L]]$tool_error),
    "ended before the nested tool result arrived (reason: timed_out)",
    fixed = TRUE
  )

  expect_true(is.function(resolve_late))
  resolve_late("late result")
  r_bridge_run_later(0.1)
  expect_identical(fixture$agent$last_run(), run)
  expect_identical(fixture$session$status()$queued, 0L)
})

test_that("bridge validates NA args, assigns distinct IDs, preserves async data and MCP paths", {
  na_calls <- 0L
  seen <- character()
  value <- list(
    matrix = matrix(1:6, 2),
    date = as.Date("2026-01-02"),
    factor = factor(c("b", "a"), levels = c("a", "b")),
    nothing = NULL
  )
  mcp_received <- NULL
  mcp_tool <- ellmer::tool(
    function(path) {
      mcp_received <<- path
      "remote contents"
    },
    name = "read_file",
    description = "Read a remote file.",
    arguments = list(path = ellmer::type_string("Remote path.")),
    convert = FALSE,
    annotations = ellmer::tool_annotations(
      read_only_hint = TRUE,
      open_world_hint = FALSE
    )
  )
  attr(mcp_tool, "deputy_tool_source") <- list(
    type = "mcp",
    server = "fixture",
    tool = "read_file"
  )
  tools <- list(
    r_bridge_test_tool(
      function(x) {
        na_calls <<- na_calls + 1L
        x
      },
      name = "fetch_num",
      arguments = list(x = ellmer::type_array(ellmer::type_number()))
    ),
    r_bridge_test_tool(
      function(x) {
        seen <<- c(seen, x)
        paste0("got ", x)
      },
      name = "fetch_str",
      arguments = list(x = ellmer::type_string())
    ),
    r_bridge_test_tool(
      function() {
        promises::promise(function(resolve, reject) {
          later::later(function() resolve(value), 0.01)
        })
      },
      name = "fetch_async"
    ),
    mcp_tool
  )
  steps <- c(
    paste(
      "tryCatch(tools$fetch_num(x = c(1, NA)),",
      "error = function(e) cat('caught:', conditionMessage(e)))"
    ),
    paste(
      ".deputy_tool_counter <- 0L;",
      "a <- tools$fetch_str(x = 'first'); .deputy_tool_counter <- 0L;",
      "b <- tools$fetch_str(x = 'second'); cat(a, b)"
    ),
    paste(
      "x <- tools$fetch_async(); stopifnot(is.matrix(x$matrix),",
      "identical(dim(x$matrix), c(2L,3L)), inherits(x$date,'Date'),",
      "identical(levels(x$factor), c('a','b')), is.null(x$nothing)); cat('data retained')"
    ),
    "cat(tools$read_file(path='relative.txt'))"
  )
  replies <- unlist(
    lapply(steps, function(step) {
      list(
        runtime_reply(tool = "run_r_code", arguments = list(code = step)),
        runtime_reply("done")
      )
    }),
    recursive = FALSE
  )
  server <- local_runtime_server(replies)
  agent <- Agent$new(
    chat = runtime_chat(server),
    tools = tools,
    permissions = Permissions(r_code = TRUE),
    working_dir = withr::local_tempdir()
  )
  session <- RSession$new(
    agent,
    tools = c("fetch_num", "fetch_str", "fetch_async", "read_file"),
    timeout = 30
  )
  withr::defer(session$close())
  agent$register_tools(session$tools())
  observed <- list()
  agent$on_tool_result(function(result) {
    if (!identical(result@request@name, "fetch_async")) {
      return(NULL)
    }
    promises::promise(function(resolve, reject) {
      later::later(
        function() {
          observed[[length(observed) + 1L]] <<- result
          resolve(NULL)
        },
        0.01
      )
    })
  })

  # 1. Worker rejects NA arguments instead of sending the string NA.
  agent$chat("Send a missing value.")
  text <- r_bridge_outer_text(agent)
  expect_match(text, "caught:", fixed = TRUE)
  expect_match(text, "without NA", fixed = TRUE)
  expect_identical(na_calls, 0L)
  expect_identical(agent$last_run()$usage$tool_calls, 1L)

  # 2. Sequential nested calls in one execution get distinct request IDs.
  agent$chat("Fetch twice.")
  expect_identical(seen, c("first", "second"))
  expect_match(r_bridge_outer_text(agent), "got first got second", fixed = TRUE)
  expect_identical(agent$last_run()$usage$tool_calls, 3L)
  ids <- vapply(
    r_bridge_nested_ends(agent, name = "fetch_str"),
    function(event) event$tool_call_id,
    character(1)
  )
  expect_length(ids, 2L)
  expect_false(anyDuplicated(ids) > 0L)

  # 3. Async tools preserve data attributes and notify async observers.
  agent$chat("Fetch and inspect data.")
  expect_match(r_bridge_outer_text(agent), "data retained", fixed = TRUE)
  expect_length(observed, 1L)
  expect_identical(observed[[1L]]@value, value)
  expect_identical(agent$last_run()$usage$tool_calls, 2L)
  nested <- r_bridge_nested_ends(agent, name = "fetch_async")[[1L]]
  expect_match(nested$r_session_execution_id, "^r_call_")
  expect_identical(nested$r_session_generation, "1")

  # 4. MCP-origin file tools retain remote path semantics.
  agent$chat("Read the remote file.")
  expect_identical(mcp_received, "relative.txt")
  expect_match(r_bridge_outer_text(agent), "remote contents", fixed = TRUE)
})

test_that("nested limits and pending approval prevent effects", {
  calls <- 0L
  pending_mode <- FALSE
  tool <- r_bridge_test_tool(function() {
    calls <<- calls + 1L
    "effect"
  })
  # The first run stops on max_tool_calls after 1 model request; the second
  # completes in 2 requests.
  server <- local_runtime_server(list(
    runtime_reply(
      tool = "run_r_code",
      arguments = list(code = "tools$fetch()")
    ),
    runtime_reply(
      tool = "run_r_code",
      arguments = list(code = "tools$fetch()")
    ),
    runtime_reply("done")
  ))
  agent <- Agent$new(
    chat = runtime_chat(server),
    tools = list(tool),
    permissions = Permissions(
      r_code = TRUE,
      can_use_tool = function(tool_name, ...) {
        if (pending_mode && identical(tool_name, "fetch")) {
          PermissionResultPending("Review first")
        } else {
          PermissionResultAllow()
        }
      }
    ),
    working_dir = withr::local_tempdir()
  )
  session <- RSession$new(agent, tools = tool@name, timeout = 30)
  withr::defer(session$close())
  agent$register_tools(session$tools())

  suppressWarnings(agent$run_sync(
    "Try the tool.",
    usage_limits = UsageLimits(max_tool_calls = 1, on_exceed = "stop")
  ))
  expect_identical(calls, 0L)
  expect_identical(agent$last_run()$stop_reason, "tool_call_limit")
  expect_identical(agent$last_run()$usage$tool_calls, 2L)
  expect_length(server$requests(), 1L)

  pending_mode <- TRUE
  suppressWarnings(agent$chat("Try the tool."))
  expect_identical(calls, 0L)
  expect_match(
    r_bridge_outer_text(agent),
    "cannot suspend for approval",
    fixed = TRUE
  )
  expect_null(agent$pending_approval())
})

test_that("async observer and PreToolUse denials are awaited before the effect", {
  calls <- 0L
  reject_observer <- TRUE
  fixture <- local_r_tool_journey(
    r_bridge_test_tool(function() {
      calls <<- calls + 1L
      "effect"
    }),
    c("tools$fetch()", "tools$fetch()")
  )
  fixture$agent$on_tool_request(function(request) {
    if (reject_observer && identical(request@name, "fetch")) {
      return(promises::promise_reject(simpleError("observer denied")))
    }
    NULL
  })
  fixture$agent$chat("Try the tool.")
  expect_identical(calls, 0L)
  expect_match(
    r_bridge_outer_text(fixture$agent),
    "observer denied",
    fixed = TRUE
  )

  reject_observer <- FALSE
  fixture$agent$add_hook(HookMatcher(
    event = "PreToolUse",
    pattern = "^fetch$",
    callback = function(tool_name, tool_input, context) {
      later_value(
        HookResultPreToolUse(permission = "deny", reason = "Not this one"),
        0.05
      )
    }
  ))
  suppressWarnings(fixture$agent$chat("Try the tool."))
  expect_identical(calls, 0L)
  expect_match(r_bridge_outer_text(fixture$agent), "Not this one", fixed = TRUE)
})

test_that("cancelled async tool results never enter the next run", {
  resolve_tool <- NULL
  fixture <- local_r_tool_journey(
    r_bridge_test_tool(function() {
      promises::promise(function(resolve, reject) {
        resolve_tool <<- resolve
        later::later(function() fixture$agent$interrupt(), 0.01)
      })
    }),
    "x <- tools$fetch()"
  )
  fixture$agent$chat("Start the tool.")
  interrupted <- fixture$agent$last_run()
  expect_identical(interrupted$stop_reason, "interrupted")
  expect_identical(interrupted$usage$tool_calls, 2L)
  nested <- r_bridge_nested_ends(fixture$agent)
  expect_length(nested, 1L)
  expect_s3_class(nested[[1L]]$tool_error, "condition")
  expect_match(
    conditionMessage(nested[[1L]]$tool_error),
    "reason: cancelled",
    fixed = TRUE
  )
  expect_null(fixture$session$status()$pid)
  fixture$agent$chat("Continue without a tool.")
  before <- fixture$agent$last_run()
  resolve_tool("late result")
  for (i in seq_len(10L)) {
    later::run_now(0.01)
  }
  expect_identical(fixture$agent$last_run(), before)
  expect_identical(before$usage$tool_calls, 0L)
  expect_identical(fixture$session$status()$queued, 0L)
})

test_that("bridge transfer rejects runtime attributes and retains portable data", {
  value <- list(
    frame = data.frame(x = factor(c("a", "b"))),
    matrix = matrix(1:6, 2),
    date = as.Date("2026-01-02")
  )
  encoded <- r_session_tool_serialize_result(value)
  expect_identical(unserialize(jsonlite::base64_dec(encoded)), value)
  hidden <- structure(1, callback = function() NULL)
  expect_snapshot(error = TRUE, r_session_tool_serialize_result(hidden))
  expect_snapshot(error = TRUE, r_session_tool_serialize_result(new.env()))
  expect_snapshot(
    error = TRUE,
    r_session_tool_serialize_result(raw(100), max_bytes = 50)
  )
  path <- withr::local_tempfile()
  writeLines(strrep("x", 1024), path)
  expect_snapshot(error = TRUE, r_session_tool_read_json(path, 128, "request"))
})

test_that("mailbox read failures are marked as retryable I/O errors", {
  path <- withr::local_tempfile()
  writeLines("{}", path)
  local_mocked_bindings(r_session_tool_read_bytes = function(...) {
    warning("Permission denied while opening request", call. = FALSE)
    stop("cannot open connection")
  })

  error <- expect_error(
    r_session_tool_read_json(path, 4096, "request"),
    class = "deputy_r_session_tool_io"
  )
  expect_match(conditionMessage(error), "Permission denied", fixed = TRUE)
  expect_match(conditionMessage(error), "cannot open connection", fixed = TRUE)
})

test_that("a mailbox holding a path or URL is malformed, not followed", {
  target <- withr::local_tempfile(fileext = ".json")
  writeLines('{"tool": "fetch_measurements"}', target)
  for (text in c(target, "http://127.0.0.1:9/request.json")) {
    mailbox <- withr::local_tempfile()
    writeLines(text, mailbox)
    error <- expect_error(
      r_session_tool_read_json(mailbox, 4096, "request"),
      class = "deputy_r_session_tool_protocol"
    )
    expect_match(conditionMessage(error), "lexical error")
  }
})

test_that("request identity and raw JSON never restore worker classes", {
  request <- list(
    protocol = 1L,
    request_id = "req1",
    session_id = "session1",
    call_id = "call1",
    execution_id = "outer1",
    generation = 1L,
    tool_name = "fetch",
    arguments = list()
  )
  check <- function(request) {
    r_session_tool_validate_request(
      request,
      "session1",
      "call1",
      "outer1",
      1L,
      "fetch",
      "req1.request.json"
    )
  }
  expect_identical(check(request)$arguments, list())
  request$generation <- 2L
  expect_snapshot(error = TRUE, check(request))
  request$generation <- 1L
  request$tool_name <- "unselected"
  expect_snapshot(error = TRUE, check(request))
  request$tool_name <- "fetch"
  request$arguments <- list(x = structure(list(), class = "worker_class"))
  expect_snapshot(error = TRUE, check(request))
})

test_that("direct host calls cannot borrow a bridge and selection requires raw tools", {
  agent <- Agent$new(
    chat = create_mock_chat(),
    tools = list(r_bridge_test_tool(function() 1))
  )
  session <- RSession$new(agent, tools = "fetch")
  withr::defer(session$close())
  expect_snapshot(error = TRUE, session$run("tools$fetch()"))
  expect_null(session$status()$pid)
  converted <- ellmer::tool(
    function() 1,
    name = "converted",
    description = "Converted."
  )
  agent$register_tool(converted)
  expect_snapshot(error = TRUE, RSession$new(agent, tools = "converted"))

  durable <- Agent$new(
    chat = create_mock_chat(),
    tools = list(r_bridge_test_tool(function() 1)),
    approval_dir = withr::local_tempdir()
  )
  expect_snapshot(error = TRUE, RSession$new(durable, tools = "fetch"))
})

test_that("replacing a selected tool during an observer prevents its effect", {
  calls <- 0L
  fixture <- local_r_tool_journey(
    r_bridge_test_tool(function() {
      calls <<- calls + 1L
      "original effect"
    }),
    "tools$fetch()"
  )
  fixture$agent$on_tool_request(function(request) {
    if (!identical(request@name, "fetch")) {
      return(NULL)
    }
    promises::promise(function(resolve, reject) {
      later::later(
        function() {
          fixture$agent$register_tool(
            r_bridge_test_tool(function() {
              calls <<- calls + 1L
              "replacement effect"
            }),
            replace = TRUE
          )
          resolve(NULL)
        },
        0.01
      )
    })
  })
  fixture$agent$chat("Try the selected tool.")
  expect_identical(calls, 0L)
  expect_match(
    r_bridge_outer_text(fixture$agent),
    "replaced after dispatcher admission",
    fixed = TRUE
  )
})

test_that("transient mailbox read and stat failures retry within the call deadline", {
  calls <- 0L
  reads <- 0L
  stat_reads <- 0L
  fail_stat <- FALSE
  read_bytes <- r_session_tool_read_bytes
  file_info <- r_session_tool_file_info
  local_mocked_bindings(
    r_session_tool_read_bytes = function(...) {
      reads <<- reads + 1L
      if (reads == 1L) {
        warning("Temporary mailbox read warning.", call. = FALSE)
        stop("Temporary mailbox I/O failure.")
      }
      read_bytes(...)
    },
    r_session_tool_file_info = function(path) {
      if (fail_stat) {
        stat_reads <<- stat_reads + 1L
        if (stat_reads == 1L) {
          return(data.frame(size = NA_real_))
        }
      }
      file_info(path)
    }
  )
  fixture <- local_r_tool_journey(
    r_bridge_test_tool(function() {
      calls <<- calls + 1L
      if (calls == 1L) {
        promises::promise(function(resolve, reject) {
          later::later(function() resolve("retried result"), 0.05)
        })
      } else {
        "metadata recovered"
      }
    }),
    c("cat(tools$fetch())", "cat(tools$fetch())")
  )

  fixture$agent$chat("Retry the mailbox read.")
  expect_gt(reads, 1L)
  expect_identical(calls, 1L)
  expect_match(
    r_bridge_outer_text(fixture$agent),
    "retried result",
    fixed = TRUE
  )
  expect_identical(fixture$agent$last_run()$stop_reason, "complete")

  fail_stat <- TRUE
  fixture$agent$chat("Retry the mailbox metadata read.")
  expect_gt(stat_reads, 1L)
  expect_identical(calls, 2L)
  expect_match(
    r_bridge_outer_text(fixture$agent),
    "metadata recovered",
    fixed = TRUE
  )
  expect_identical(fixture$agent$last_run()$stop_reason, "complete")
})

test_that("permanent mailbox I/O failures remain bounded by the call deadline", {
  calls <- 0L
  reads <- 0L
  first_read <- NULL
  local_mocked_bindings(r_session_tool_file_info = function(...) {
    if (is.null(first_read)) {
      first_read <<- unname(proc.time()[["elapsed"]])
    }
    reads <<- reads + 1L
    data.frame(size = NA_real_)
  })
  fixture <- local_r_tool_journey(
    r_bridge_test_tool(function() {
      calls <<- calls + 1L
      "unexpected effect"
    }),
    c(
      "invisible(jsonlite::toJSON(1)); cat('warm')",
      "tryCatch(tools$fetch(), error = function(error) NULL); Sys.sleep(10)"
    ),
    timeout = 2.5
  )
  fixture$agent$chat("Warm up the R session.")
  expect_identical(fixture$agent$last_run()$stop_reason, "complete")
  expect_null(fixture$session$status()$last_reset)

  fixture$agent$chat("Wait for the mailbox deadline.")

  elapsed <- if (is.null(first_read)) {
    Inf
  } else {
    unname(proc.time()[["elapsed"]]) - first_read
  }
  expect_gt(reads, 1L)
  expect_identical(calls, 0L)
  expect_identical(fixture$session$status()$last_reset, "timed_out")
  expect_match(
    r_bridge_outer_text(fixture$agent),
    "Could not determine the size",
    fixed = TRUE
  )
  expect_lt(elapsed, 8)
})

test_that("permanent mailbox read warnings and errors remain bounded", {
  calls <- 0L
  reads <- 0L
  first_read <- NULL
  local_mocked_bindings(r_session_tool_read_bytes = function(...) {
    if (is.null(first_read)) {
      first_read <<- unname(proc.time()[["elapsed"]])
    }
    reads <<- reads + 1L
    warning("Permanent mailbox read warning.", call. = FALSE)
    stop("Permanent mailbox I/O failure.")
  })
  fixture <- local_r_tool_journey(
    r_bridge_test_tool(function() {
      calls <<- calls + 1L
      "unexpected effect"
    }),
    c(
      "invisible(jsonlite::toJSON(1)); cat('warm')",
      "tryCatch(tools$fetch(), error = function(error) NULL); Sys.sleep(10)"
    ),
    timeout = 2.5
  )
  fixture$agent$chat("Warm up the R session.")
  expect_identical(fixture$agent$last_run()$stop_reason, "complete")
  expect_null(fixture$session$status()$last_reset)

  fixture$agent$chat("Wait for the permanent read failure deadline.")

  elapsed <- if (is.null(first_read)) {
    Inf
  } else {
    unname(proc.time()[["elapsed"]]) - first_read
  }
  expect_gt(reads, 1L)
  expect_identical(calls, 0L)
  expect_identical(fixture$session$status()$last_reset, "timed_out")
  expect_match(
    r_bridge_outer_text(fixture$agent),
    "Permanent mailbox read warning",
    fixed = TRUE
  )
  expect_match(
    r_bridge_outer_text(fixture$agent),
    "Permanent mailbox I/O failure",
    fixed = TRUE
  )
  expect_lt(elapsed, 8)
})

test_that("mailbox protocol errors are not retried", {
  calls <- 0L
  reads <- 0L
  first_read <- NULL
  local_mocked_bindings(r_session_tool_read_bytes = function(...) {
    if (is.null(first_read)) {
      first_read <<- unname(proc.time()[["elapsed"]])
    }
    reads <<- reads + 1L
    charToRaw("not JSON")
  })
  fixture <- local_r_tool_journey(
    r_bridge_test_tool(function() {
      calls <<- calls + 1L
      "unexpected effect"
    }),
    c("invisible(jsonlite::toJSON(1)); cat('warm')", "tools$fetch()"),
    timeout = 2.5
  )
  fixture$agent$chat("Warm up the R session.")
  expect_identical(fixture$agent$last_run()$stop_reason, "complete")
  expect_null(fixture$session$status()$last_reset)

  fixture$agent$chat("Reject the malformed mailbox request.")

  elapsed <- if (is.null(first_read)) {
    Inf
  } else {
    unname(proc.time()[["elapsed"]]) - first_read
  }
  expect_identical(reads, 1L)
  expect_identical(calls, 0L)
  expect_match(r_bridge_outer_text(fixture$agent), "timed_out|timed out")
  expect_lt(elapsed, 8)
})

test_that("an interrupt while a nested tool call's hook is pending keeps the tool from running", {
  calls <- 0L
  fixture <- local_r_tool_journey(
    r_bridge_test_tool(function() {
      calls <<- calls + 1L
      "effect"
    }),
    "tools$fetch()"
  )
  agent <- fixture$agent
  agent$add_hook(HookMatcher(
    event = "PreToolUse",
    pattern = "^fetch$",
    callback = function(tool_name, tool_input, context) {
      later::later(function() agent$interrupt("stop now"), 0.02)
      later_value(NULL, 0.1)
    }
  ))

  suppressWarnings(agent$chat("Try the tool."))

  expect_identical(calls, 0L)
  expect_identical(agent$last_run()$stop_reason, "stop now")
})

test_that("RSession construction rejects recursive execution and composition tools upfront", {
  raw_bash <- ellmer::tool(
    function(command) command,
    name = "run_bash",
    description = "Raw shell stub.",
    arguments = list(command = ellmer::type_string("Command")),
    convert = FALSE
  )
  agent <- Agent$new(
    chat = create_mock_chat("ok"),
    tools = list(raw_bash),
    working_dir = withr::local_tempdir()
  )
  child <- Agent$new(
    chat = create_mock_chat("ok"),
    working_dir = withr::local_tempdir()
  )
  handle <- agent$retain_agent(
    child,
    usage_limits = UsageLimits(max_requests = 1L)
  )
  withr::defer(agent$release_agent(handle))
  delegate_tool <- delegation_tool(
    agent,
    handle,
    name = "specialist",
    description = "Delegated specialist.",
    usage_limits = UsageLimits(max_requests = 1L)
  )
  delegate_tool@convert <- FALSE
  agent$register_tool(delegate_tool)

  expect_error(
    RSession$new(agent, tools = "run_bash"),
    class = "deputy_r_session_tool",
    regexp = "cannot bridge recursive execution or composition tool"
  )
  expect_error(
    RSession$new(agent, tools = "specialist"),
    class = "deputy_r_session_tool",
    regexp = "cannot bridge recursive execution or composition tool"
  )
})
