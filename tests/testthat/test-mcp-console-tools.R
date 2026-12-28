# Agent tools called from MCP Console cells. The fixture emulates upstream's
# control socket; the last tests use a real MCP Console.

console_tool <- function(fun, name = "fetch_orders", ..., convert = FALSE) {
  arguments <- lapply(formals(fun), function(ignored) {
    ellmer::type_string("Argument.")
  })
  ellmer::tool(
    fun,
    name = name,
    description = paste("Runs", name, "on the host."),
    arguments = arguments,
    convert = convert,
    annotations = ellmer::tool_annotations(
      read_only_hint = TRUE,
      destructive_hint = FALSE,
      open_world_hint = FALSE
    )
  )
}

console_orders <- function(region) {
  data.frame(region = region, amount = c(10, 20, NA))
}

# An Agent whose model sends each of `cells` in turn, one run per cell unless
# `together`, connected to the fixture with `tools` offered to its cells.
console_tool_agent <- function(
  cells,
  tools,
  permissions = Permissions(bash = TRUE, web = TRUE),
  env = character(),
  bridged = names(tools),
  together = FALSE,
  .local_envir = parent.frame()
) {
  fixture <- mcp_console_fixture(.local_envir = .local_envir)
  replies <- unlist(
    lapply(cells, function(cell) {
      list(
        runtime_reply(tool = "send", arguments = cell),
        if (!together) runtime_reply("Done.")
      )
    }),
    recursive = FALSE
  )
  replies <- c(Filter(Negate(is.null), replies), list(runtime_reply("Done.")))
  server <- local_runtime_server(replies, .local_envir = .local_envir)
  agent <- Agent$new(
    chat = runtime_chat(server),
    tools = unname(tools),
    permissions = permissions,
    working_dir = fixture$workspace
  )
  connection <- mcp_console_connection(
    agent,
    fixture$command,
    env = mcp_console_tool_env(env),
    tools = bridged
  )
  withr::defer(connection$close(), envir = .local_envir)
  agent$register_tools(connection$tools())
  list(
    agent = agent,
    connection = connection,
    fixture = fixture,
    server = server
  )
}

# What the model was told by the latest `send`.
console_reply <- function(agent) {
  results <- unlist(
    lapply(agent$get_turns(), function(turn) {
      Filter(
        function(x) inherits(x, "ellmer::ContentToolResult"),
        turn@contents
      )
    }),
    recursive = FALSE
  )
  result <- results[[length(results)]]
  paste(
    if (is.null(result@error)) unlist(result@value) else result@error,
    collapse = "\n"
  )
}

console_events <- function(agent, tool, type = "tool_end") {
  Filter(
    function(event) {
      identical(event$type, type) && identical(event$tool_name, tool)
    },
    agent$last_run()$events
  )
}

test_that("a tool's return value becomes JSON that keeps its shape", {
  encode <- mcp_console_encode_value
  expect_identical(
    encode(data.frame(a = 1, b = "x")),
    "{\"a\":[1],\"b\":[\"x\"]}"
  )
  expect_identical(
    encode(data.frame(
      day = as.Date("2026-01-01"),
      f = factor("u"),
      n = NA_real_
    )),
    "{\"day\":[\"2026-01-01\"],\"f\":[\"u\"],\"n\":[null]}"
  )
  expect_identical(encode(c(mean = 1.5, sd = NA)), "{\"mean\":1.5,\"sd\":null}")
  expect_identical(encode(table(c("a", "b", "b"))), "{\"a\":1,\"b\":2}")
  expect_identical(encode(1:3), "[1,2,3]")
  expect_identical(encode("x"), "\"x\"")
  expect_identical(encode(NULL), "null")
  expect_identical(encode(Inf), "null")
  # Doubles survive the trip exactly, including 16-digit identifiers.
  values <- c(0.1 + 0.2, 1 / 3, 2^53 - 1, 1e-300)
  expect_identical(jsonlite::fromJSON(encode(values)), values)
  expect_identical(encode(1234567890123456), "1234567890123456")
  expect_identical(
    encode(as.POSIXct(0, tz = "UTC")),
    "\"1970-01-01T00:00:00.000Z\""
  )

  frame <- mcp_console_tool_result_frame("c1", value = "x")
  expect_identical(
    frame,
    "{\"event\":\"tool_result\",\"call_id\":\"c1\",\"value\":\"x\"}\n"
  )
  expect_match(
    mcp_console_tool_result_frame("c1", value = strrep("x", 1024^2)),
    "message_too_large",
    fixed = TRUE
  )
  expect_match(
    mcp_console_tool_result_frame("c1", value = globalenv()),
    "plain data",
    fixed = TRUE
  )
})

test_that("tools are checked before a server starts", {
  fixture <- mcp_console_fixture()
  agent <- Agent$new(
    chat = create_mock_chat(),
    working_dir = fixture$workspace,
    tools = list(
      console_tool(console_orders),
      console_tool(console_orders, name = "converts", convert = TRUE),
      console_tool(console_orders, name = "hyphen-ated"),
      tool_run_bash
    )
  )
  connect <- function(tools, env = mcp_console_tool_env()) {
    mcp_console_connection(agent, fixture$command, env = env, tools = tools)
  }
  expect_error(
    connect("fetch_orders", env = c(DEPUTY_CONSOLE_FIXTURE_BARE = "1")),
    "can't call the agent's tools",
    class = "deputy_mcp_console_tool"
  )
  for (case in list(
    list("missing", "not registered"),
    list("converts", "convert = FALSE"),
    list("hyphen-ated", "letters, digits and underscores"),
    list(c("fetch_orders", "fetch_orders"), "unique"),
    list("run_bash", "code execution")
  )) {
    expect_error(
      connect(case[[1L]]),
      case[[2L]],
      class = "deputy_mcp_console_tool"
    )
  }
  expect_length(mcp_console_log(fixture, "start "), 0L)

  # The model can't choose the socket, and a plain connection has none.
  expect_error(
    mcp_console_connection(
      agent,
      fixture$command,
      args = c("--control-socket", "/tmp/s")
    ),
    "Unsupported MCP Console launch argument",
    class = "deputy_mcp_console"
  )
  connection <- connect("fetch_orders")
  withr::defer(connection$close())
  expect_identical(connection$status()$execution$tools, "fetch_orders")
  start <- mcp_console_log(fixture, "start ")
  path <- sub("^.*--control-socket ([^ ]+) .*$", "\\1", start)
  expect_lte(nchar(path), 103L)
  expect_identical(
    as.character(file.info(dirname(path))$mode),
    "700"
  )
  description <- connection$tools()$send@description
  expect_match(description, "`fetch_orders(region)`", fixed = TRUE)
  expect_match(description, "py$tools$fetch_orders(...)", fixed = TRUE)
  connection$close()
  expect_false(dir.exists(dirname(path)))
})

test_that("a cell fetches data through a governed tool and later cells reuse it", {
  requested <- character()
  contexts <- list()
  fetch <- console_tool(function(region) {
    requested <<- c(requested, region)
    console_orders(region)
  })
  case <- console_tool_agent(
    list(
      list(r = "orders <- py$tools$fetch_orders(region = 'north')"),
      list(r = "sum(unlist(orders$amount))"),
      list(r = "py$tools$fetch_orders(region = 'south')$region[[1]]")
    ),
    list(fetch_orders = fetch)
  )
  case$agent$add_hook(HookMatcher(
    event = "PreToolUse",
    callback = function(tool_name, context, ...) {
      if (identical(tool_name, "fetch_orders")) {
        contexts[[length(contexts) + 1L]] <<- context
      }
      NULL
    }
  ))

  case$agent$chat("Fetch the northern orders.")
  expect_identical(case$agent$last_run()$stop_reason, "complete")
  expect_identical(requested, "north")
  # The nested call counts as a tool call and names the `send` that ran it.
  expect_identical(case$agent$last_run()$usage$tool_calls, 2L)
  nested <- console_events(case$agent, "fetch_orders")
  expect_length(nested, 1L)
  expect_null(nested[[1L]]$tool_error)
  expect_identical(nested[[1L]]$parent_tool_call_id, "call_fixture")
  expect_identical(contexts[[1L]]$parent_tool_call_id, "call_fixture")
  expect_match(
    nested[[1L]]$r_session_execution_id,
    "^console_evaluation_[0-9]+$"
  )

  case$agent$chat("Add them up.")
  expect_match(console_reply(case$agent), "[1] 30", fixed = TRUE)
  expect_identical(requested, "north")

  # A host restart withdraws the tools; the next cell gets them back.
  mcp_test_await(mcp_console_control(case$connection, "restart"))
  case$agent$chat("Now the southern ones.")
  expect_match(console_reply(case$agent), "south", fixed = TRUE)
  expect_identical(requested, c("north", "south"))
})

test_that("denied, failed and malformed calls are errors the cell can catch", {
  effects <- 0L
  tools <- list(
    blocked = console_tool(
      function() {
        effects <<- effects + 1L
        "done"
      },
      name = "blocked"
    ),
    broken = console_tool(
      function() stop("the service is down"),
      name = "broken"
    ),
    huge = console_tool(function() strrep("x", 2 * 1024^2), name = "huge"),
    fetch_orders = console_tool(console_orders)
  )
  attempt <- function(code) {
    list(r = sprintf("tryCatch(%s, error = conditionMessage)", code))
  }
  case <- console_tool_agent(
    lapply(
      c(
        "py$tools$blocked()",
        "py$tools$broken()",
        "py$tools$huge()",
        "py$tools$fetch_orders('north')",
        "py$tools$not_offered()"
      ),
      attempt
    ),
    tools,
    permissions = Permissions(
      bash = TRUE,
      web = TRUE,
      tool_denylist = "blocked"
    ),
    bridged = c("blocked", "broken", "huge", "fetch_orders")
  )
  expected <- c(
    "ToolError \\(denied\\)",
    "ToolError \\(failed\\): .*the service is down",
    "ToolError \\(message_too_large\\)",
    "ToolError \\(invalid_arguments\\): Pass arguments to `fetch_orders` by name",
    "no tool named not_offered"
  )
  for (pattern in expected) {
    suppressWarnings(case$agent$chat("Next."))
    expect_match(console_reply(case$agent), pattern)
  }
  expect_identical(effects, 0L)
})

test_that("a slow tool finishes inside the send that started it", {
  finished <- 0L
  started <- withr::local_tempfile()
  answered <- withr::local_tempfile()
  slow <- console_tool(function(region) {
    file.create(started)
    promises::promise(function(resolve, reject) {
      later::later(
        function() {
          finished <<- finished + 1L
          resolve(region)
        },
        0.6
      )
    })
  })
  case <- console_tool_agent(
    list(
      list(
        r = sprintf(
          "later_tool('fetch_orders', after = %s, region = 'north')",
          encodeString(started, quote = "'")
        ),
        timeout_ms = 50
      ),
      list(timeout_ms = 2000),
      list(
        r = sprintf(
          "deferred_tool('fetch_orders', after = %s, region = 'south')",
          encodeString(answered, quote = "'")
        ),
        timeout_ms = 50
      ),
      list(timeout_ms = 2000)
    ),
    list(fetch_orders = slow)
  )
  case$agent$chat("Start.")
  # `send` answered first, but its result waited for the tool.
  expect_match(console_reply(case$agent), "[running", fixed = TRUE)
  expect_identical(finished, 1L)
  ends <- vapply(
    Filter(
      function(event) identical(event$type, "tool_end"),
      case$agent$last_run()$events
    ),
    function(event) event$tool_name,
    character(1)
  )
  expect_identical(ends, c("fetch_orders", "send"))
  case$agent$chat("Poll.")
  expect_match(console_reply(case$agent), "late: \"north\"", fixed = TRUE)

  # A call made between two sends waits for the next one.
  case$agent$chat("Start another.")
  file.create(answered)
  until <- Sys.time() + 1
  while (Sys.time() < until) {
    later::run_now(0.05)
  }
  expect_identical(finished, 1L)
  case$agent$chat("Poll again.")
  expect_match(console_reply(case$agent), "late: \"south\"", fixed = TRUE)
  expect_identical(finished, 2L)
  expect_length(console_events(case$agent, "fetch_orders"), 1L)
})

test_that("a call the cell gives up on is recorded and its result dropped", {
  late <- NULL
  started <- withr::local_tempfile()
  case <- console_tool_agent(
    list(list(
      r = sprintf(
        "cancel_tool('fetch_orders', after = %s, region = 'north')",
        encodeString(started, quote = "'")
      )
    )),
    list(
      fetch_orders = console_tool(function(region) {
        file.create(started)
        promises::promise(function(resolve, reject) {
          late <<- resolve
        })
      })
    )
  )
  case$agent$chat("Start and cancel.")
  expect_identical(case$agent$last_run()$stop_reason, "complete")
  nested <- console_events(case$agent, "fetch_orders")
  expect_length(nested, 1L)
  expect_match(
    conditionMessage(nested[[1L]]$tool_error),
    "MCP Console cell ended .*cancelled"
  )
  late("too late")
  later::run_now(0.1)
  expect_length(mcp_console_log(case$fixture, "tool_result"), 0L)
})

test_that("closing the connection settles a tool call in progress", {
  started <- FALSE
  case <- console_tool_agent(
    list(list(r = "py$tools$fetch_orders(region = 'north')")),
    list(
      fetch_orders = console_tool(function(region) {
        started <<- TRUE
        later::later(function() case$connection$cancel(), 0.1)
        promises::promise(function(resolve, reject) NULL)
      })
    )
  )
  suppressWarnings(case$agent$chat("Fetch."))
  expect_true(started)
  expect_identical(case$connection$status()$reason, "cancelled")
  nested <- console_events(case$agent, "fetch_orders")
  expect_length(nested, 1L)
  expect_match(conditionMessage(nested[[1L]]$tool_error), "cancelled")
  expect_match(console_reply(case$agent), "MCP connection ended")
})

test_that("the host's own send can't borrow the agent's authority", {
  calls <- 0L
  fixture <- mcp_console_fixture()
  agent <- Agent$new(
    chat = create_mock_chat(),
    working_dir = fixture$workspace,
    tools = list(console_tool(function(region) {
      calls <<- calls + 1L
      region
    }))
  )
  connection <- mcp_console_connection(
    agent,
    fixture$command,
    env = mcp_console_tool_env(),
    tools = "fetch_orders"
  )
  withr::defer(connection$close())
  send <- connection$tools()$send
  value <- mcp_test_await(send(
    r = "tryCatch(py$tools$fetch_orders(region = 'x'), error = conditionMessage)"
  ))
  expect_match(value, "only while the agent runs `send`", fixed = TRUE)
  expect_identical(calls, 0L)

  # One request at a time, including while tools are being offered.
  first <- send(r = "1 + 1")
  expect_error(send(r = "2"), "active request", class = "deputy_mcp_busy")
  expect_match(mcp_test_await(first), "[1] 2", fixed = TRUE)
})

test_that("named sessions get the tools, and a conflict is reported", {
  case <- console_tool_agent(
    list(
      list(
        r = "py$tools$fetch_orders(region = 'north')$region[[1]]",
        session = "analysis"
      )
    ),
    list(fetch_orders = console_tool(console_orders))
  )
  case$agent$chat("Use a named session.")
  expect_match(console_reply(case$agent), "north", fixed = TRUE)
  expect_match(
    paste(mcp_console_log(case$fixture, "control "), collapse = "\n"),
    "\"op\":\"create\",\"session\":\"analysis\"",
    fixed = TRUE
  )

  conflict <- console_tool_agent(
    list(list(r = "1 + 1")),
    list(fetch_orders = console_tool(console_orders)),
    env = c(DEPUTY_CONSOLE_FIXTURE_CONFLICT = "1")
  )
  conflict$agent$chat("Go.")
  reply <- console_reply(conflict$agent)
  expect_match(reply, "[1] 2", fixed = TRUE)
  expect_match(
    reply,
    "[agent tools unavailable: Python already defines tools]",
    fixed = TRUE
  )
})

test_that("a clone's cells use the clone's tools, hooks and records", {
  cell <- list(
    r = "tryCatch(py$tools$fetch_orders(region = 'north')$region[[1]], error = conditionMessage)"
  )
  case <- console_tool_agent(
    list(cell, cell, cell),
    list(fetch_orders = console_tool(console_orders))
  )
  clone <- case$agent$clone()
  clone$chat("Fetch.")
  expect_match(console_reply(clone), "north", fixed = TRUE)
  expect_length(console_events(clone, "fetch_orders"), 1L)
  expect_null(case$agent$last_run())

  # A restriction added to the clone applies to its cells only.
  clone$add_hook(HookMatcher(
    "PreToolUse",
    pattern = "^fetch_orders$",
    callback = function(...) {
      HookResultPreToolUse(permission = "deny", reason = "Not from the clone.")
    }
  ))
  clone$chat("Fetch again.")
  expect_match(console_reply(clone), "Not from the clone.", fixed = TRUE)
  case$agent$chat("Fetch.")
  expect_match(console_reply(case$agent), "north", fixed = TRUE)
  expect_length(console_events(case$agent, "fetch_orders"), 1L)
})

test_that("a cell still runs when the control socket has closed", {
  tools <- list(fetch_orders = console_tool(console_orders))
  agent <- Agent$new(chat = create_mock_chat(), tools = tools)
  bridge <- ConsoleToolBridge$new(agent, "fetch_orders")
  withr::defer(bridge$close())
  listener <- processx::conn_create_unix_socket(bridge$path)
  withr::defer(close(listener))
  channel <- bridge$.__enclos_env__$private$open_channel("default")
  close(channel$connection)

  sent <- NULL
  value <- mcp_test_await(bridge$call(
    list(r = "1 + 1"),
    execution_id = NULL,
    send = function(arguments) {
      sent <<- arguments
      promises::promise_resolve("[1] 2")
    }
  ))
  expect_identical(sent, list(r = "1 + 1"))
  expect_identical(
    value,
    "[1] 2\n[agent tools unavailable: the control socket closed]"
  )
  expect_false(bridge$is_active())
})

# -- Real MCP Console ----------------------------------------------------------

live_console <- function() {
  command <- Sys.getenv("DEPUTY_MCP_CONSOLE_BIN")
  version <- if (nzchar(command)) {
    tryCatch(
      mcp_console_version(command, character()),
      error = function(error) NULL
    )
  }
  skip_if_not(
    isTRUE(version %in% mcp_console_tool_versions),
    "DEPUTY_MCP_CONSOLE_BIN doesn't name a build that can call tools"
  )
  skip_if_mcptools_unqualified()
  skip_on_os("windows")
  command
}

# `runs` lists the cells of each run in turn.
live_console_agent <- function(
  runs,
  tools,
  permissions = Permissions(bash = TRUE, web = TRUE),
  env = character(),
  ...,
  .local_envir = parent.frame()
) {
  replies <- unlist(
    lapply(runs, function(cells) {
      c(
        lapply(cells, function(cell) {
          runtime_reply(tool = "send", arguments = cell)
        }),
        list(runtime_reply("Done."))
      )
    }),
    recursive = FALSE
  )
  server <- local_runtime_server(replies, .local_envir = .local_envir)
  agent <- Agent$new(
    chat = runtime_chat(server),
    tools = unname(tools),
    permissions = permissions,
    working_dir = withr::local_tempdir(.local_envir = .local_envir)
  )
  home <- withr::local_tempdir(.local_envir = .local_envir)
  connection <- mcp_console_connection(
    agent,
    live_console(),
    env = c(MCP_CONSOLE_HOME = home, env),
    tools = names(tools),
    ...
  )
  withr::defer(connection$close(), envir = .local_envir)
  agent$register_tools(connection$tools())
  list(agent = agent, connection = connection, server = server)
}

# An R-only Console that installs nothing: it starts in seconds and reaches the
# tools through an existing Python.
live_r_console_agent <- function(
  runs,
  tools,
  env = character(),
  ...,
  .local_envir = parent.frame()
) {
  live_console_agent(
    runs,
    tools,
    env = c(RETICULATE_PYTHON = live_python(), env),
    ...,
    .local_envir = .local_envir
  )
}

live_python <- function() {
  python <- Sys.getenv("DEPUTY_TEST_PYTHON", Sys.which("python3"))
  skip_if(!nzchar(python), "Needs an existing Python")
  unname(python)
}

# Run the agent's next scripted run and return what its cells showed the model.
# Assign the result first: `expect_match()` evaluates its argument twice.
live_console_run <- function(agent) {
  seen <- length(live_console_output(agent))
  suppressWarnings(agent$chat("Next."))
  output <- live_console_output(agent)
  paste(output[seq_along(output) > seen], collapse = "\n")
}

# Everything the model was shown, in order.
live_console_output <- function(agent) {
  contents <- unlist(lapply(agent$get_turns(), function(turn) turn@contents))
  results <- Filter(
    function(x) inherits(x, "ellmer::ContentToolResult"),
    contents
  )
  vapply(
    results,
    function(x) {
      paste(
        if (is.null(x@error)) unlist(x@value) else x@error,
        collapse = "\n"
      )
    },
    character(1)
  )
}

test_that("real R and Python cells call the agent's tools", {
  live_console()
  effects <- 0L
  tools <- list(
    fetch_orders = console_tool(function(region) {
      data.frame(region = region, amount = seq_len(20000) + 0.5)
    }),
    slow_double = console_tool(
      function(n) {
        promises::promise(function(resolve, reject) {
          later::later(function() resolve(n * 2), 0.8)
        })
      },
      name = "slow_double"
    ),
    delete_orders = console_tool(
      function() effects <<- effects + 1L,
      name = "delete_orders"
    )
  )
  poll <- list(timeout_ms = 2500)
  cells <- list(
    list(
      r = "orders <- as.data.frame(py$tools$fetch_orders(region = 'north')); nrow(orders)"
    ),
    list(r = "sum(orders$amount)"),
    list(
      python = "d = tools.fetch_orders(region='south'); (len(d['amount']), d['region'][0])"
    ),
    list(
      r = "tryCatch(py$tools$delete_orders(), error = function(e) 'refused')"
    ),
    list(r = "py$tools$slow_double(n = 21)", timeout_ms = 200),
    poll,
    list(
      python = paste(
        "from concurrent.futures import ThreadPoolExecutor",
        "with ThreadPoolExecutor(4) as pool:",
        "    r = list(pool.map(lambda n: tools.slow_double(n=n), range(4)))",
        "r",
        sep = "\n"
      )
    ),
    poll
  )
  case <- live_console_agent(
    list(cells),
    tools,
    permissions = Permissions(
      bash = TRUE,
      web = TRUE,
      tool_denylist = "delete_orders"
    ),
    dependencies = "allow"
  )
  # Preparing the runtimes can take a while, so the host does it first.
  send <- case$connection$tools()$send
  prepared <- mcp_test_await(send(python = "'python is ready'"))
  for (attempt in seq_len(40L)) {
    if (any(grepl("python is ready'", unlist(prepared), fixed = TRUE))) {
      break
    }
    prepared <- mcp_test_await(send(timeout_ms = 2500))
  }
  suppressWarnings(case$agent$chat("Analyze the orders."))
  expect_identical(case$agent$last_run()$stop_reason, "complete")
  output <- live_console_output(case$agent)
  expect_length(output, 8L)
  expect_match(output[[1L]], "[1] 20000", fixed = TRUE)
  expect_match(output[[2L]], "[1] 200020000", fixed = TRUE)
  expect_match(output[[3L]], "(20000, 'south')", fixed = TRUE)
  expect_match(output[[4L]], "refused", fixed = TRUE)
  expect_identical(effects, 0L)
  expect_match(paste(output[5:6], collapse = "\n"), "[1] 42", fixed = TRUE)
  expect_match(
    paste(output[7:8], collapse = "\n"),
    "[0, 2, 4, 6]",
    fixed = TRUE
  )
  nested <- Filter(
    function(event) {
      identical(event$type, "tool_end") && !identical(event$tool_name, "send")
    },
    case$agent$last_run()$events
  )
  expect_length(nested, 8L)
  expect_true(all(vapply(
    nested,
    function(event) is_nonempty_string(event$parent_tool_call_id),
    logical(1)
  )))
})

test_that("a real R-only Console installs nothing and can't reach the socket", {
  live_console()
  case <- live_r_console_agent(
    list(list(
      list(r = "py$tools$fetch_orders(region = 'west')$region[[1]]"),
      list(timeout_ms = 2500)
    )),
    list(fetch_orders = console_tool(console_orders))
  )
  case$agent$chat("Fetch without installing.")
  expect_match(
    paste(live_console_output(case$agent), collapse = "\n"),
    "[1] \"west\"",
    fixed = TRUE
  )

  adapter <- attr(case$connection, "deputy_mcp_adapter")
  reach <- paste(
    c(
      "import socket",
      "def reach(path):",
      "    try:",
      "        socket.socket(socket.AF_UNIX).connect(path)",
      "    except PermissionError:",
      "        return 'refused'",
      "    return 'connected'"
    ),
    collapse = "\\n"
  )
  expect_match(
    mcp_test_await(case$connection$tools()$send(
      r = sprintf(
        "reticulate::py_run_string(\"%s\"); py$reach('%s')",
        reach,
        adapter$bridge$path
      )
    )),
    "refused",
    fixed = TRUE
  )
})

# One run: a cell, then a poll in case the cell outlasts the first `send`.
live_cell <- function(r) {
  list(list(r = r), list(timeout_ms = 2500))
}

test_that("a real sandbox blocks what a cell can only get through a tool", {
  live_console()
  # The service answers this process, so a cell that can't reach it is blocked.
  service <- local_runtime_server(list(runtime_reply("unused")))
  port <- as.integer(httr2::url_parse(service$url)$port)
  probe <- socketConnection("127.0.0.1", port, open = "r+b", timeout = 5)
  close(probe)
  outside <- withr::local_tempdir()
  withr::local_envvar(DEPUTY_TEST_SERVICE_TOKEN = "host-service-token")
  used <- NULL
  case <- live_r_console_agent(
    list(
      live_cell(sprintf(
        "tryCatch({ writeLines('x', '%s'); 'file: written' }, error = function(e) 'file: blocked')",
        file.path(outside, "from-cell")
      )),
      live_cell(sprintf(
        "tryCatch({ socketConnection('127.0.0.1', %d, open = 'r+b', timeout = 5); 'network: reached' }, error = function(e) 'network: blocked')",
        port
      )),
      live_cell(
        "paste0('token: <', Sys.getenv('DEPUTY_TEST_SERVICE_TOKEN'), '>')"
      ),
      live_cell("py$tools$save_note(text = 'hello')")
    ),
    list(
      save_note = console_tool(
        function(text) {
          used <<- Sys.getenv("DEPUTY_TEST_SERVICE_TOKEN")
          writeLines(text, file.path(outside, "from-tool"))
          "saved"
        },
        name = "save_note"
      )
    )
  )
  output <- live_console_run(case$agent)
  expect_match(output, "file: blocked", fixed = TRUE)
  output <- live_console_run(case$agent)
  expect_match(output, "network: blocked", fixed = TRUE)
  output <- live_console_run(case$agent)
  expect_match(output, "token: <>", fixed = TRUE)
  output <- live_console_run(case$agent)
  expect_match(output, "saved", fixed = TRUE)
  expect_identical(used, "host-service-token")
  expect_identical(list.files(outside), "from-tool")
})

test_that("real conversations keep their own tools and data", {
  live_console()
  agents <- lapply(c(first = "first", second = "second"), function(owner) {
    live_r_console_agent(
      list(
        live_cell(sprintf(
          "%s_data <- py$tools$fetch_orders(region = 'north'); %s_data$owner[[1]]",
          owner,
          owner
        )),
        live_cell("paste('sees:', toString(ls(pattern = '_data$')))")
      ),
      list(
        fetch_orders = console_tool(function(region) data.frame(owner = owner))
      ),
      .local_envir = parent.frame(2)
    )$agent
  })
  for (owner in names(agents)) {
    output <- live_console_run(agents[[owner]])
    expect_match(output, owner, fixed = TRUE)
    expect_length(console_events(agents[[owner]], "fetch_orders"), 1L)
  }
  for (owner in names(agents)) {
    output <- live_console_run(agents[[owner]])
    expect_match(
      output,
      sprintf("sees: %s_data\"", owner),
      fixed = TRUE
    )
  }
})

test_that("a real crash or restart is reported and the tools come back", {
  live_console()
  fetch <- "kept <- py$tools$fetch_orders(region = 'north'); kept$region[[1]]"
  again <- paste0(
    "had <- exists('kept'); ",
    fetch,
    "; paste('had state:', had)"
  )
  case <- live_r_console_agent(
    list(
      live_cell(fetch),
      live_cell("tools::pskill(Sys.getpid(), 9); Sys.sleep(5)"),
      live_cell(again),
      live_cell(again)
    ),
    list(fetch_orders = console_tool(console_orders))
  )
  output <- live_console_run(case$agent)
  expect_match(output, "north", fixed = TRUE)
  output <- live_console_run(case$agent)
  expect_match(output, "state lost", fixed = TRUE)
  output <- live_console_run(case$agent)
  expect_match(output, "had state: FALSE", fixed = TRUE)
  expect_length(console_events(case$agent, "fetch_orders"), 1L)

  restarted <- mcp_test_await(mcp_console_control(case$connection, "restart"))
  expect_match(paste(restarted), "state lost", fixed = TRUE)
  output <- live_console_run(case$agent)
  expect_match(output, "had state: FALSE", fixed = TRUE)
  expect_length(console_events(case$agent, "fetch_orders"), 1L)
})

test_that("cancelling a real tool call leaves nothing the next connection reuses", {
  live_console()
  connection <- NULL
  late <- NULL
  tools <- list(
    fetch_orders = console_tool(console_orders),
    hang = console_tool(
      function() {
        later::later(function() connection$cancel(), 0.2)
        promises::promise(function(resolve, reject) late <<- resolve)
      },
      name = "hang"
    )
  )
  case <- live_r_console_agent(
    list(
      live_cell("kept <- py$tools$fetch_orders(region = 'north'); 'fetched'"),
      list(list(r = "py$tools$hang()")),
      live_cell(
        "paste(exists('kept'), py$tools$fetch_orders(region = 'south')$region[[1]])"
      )
    ),
    tools
  )
  connection <- case$connection
  old_send <- connection$tools()$send
  old_socket <- attr(connection, "deputy_mcp_adapter")$bridge$path
  output <- live_console_run(case$agent)
  expect_match(output, "fetched", fixed = TRUE)

  output <- live_console_run(case$agent)
  expect_match(output, "MCP connection ended")
  nested <- console_events(case$agent, "hang")
  expect_length(nested, 1L)
  expect_match(conditionMessage(nested[[1L]]$tool_error), "cancelled")
  late("too late")
  later::run_now(0.1)
  expect_length(console_events(case$agent, "hang"), 1L)
  expect_identical(connection$status()$reason, "cancelled")
  expect_false(file.exists(old_socket))

  reconnected <- mcp_console_connection(
    case$agent,
    live_console(),
    env = c(
      MCP_CONSOLE_HOME = withr::local_tempdir(),
      RETICULATE_PYTHON = live_python()
    ),
    tools = names(tools)
  )
  withr::defer(reconnected$close())
  expect_error(old_send(r = "1"), "closed", class = "deputy_mcp_connection")
  case$agent$register_tools(reconnected$tools(), replace = TRUE)
  output <- live_console_run(case$agent)
  expect_match(output, "FALSE south", fixed = TRUE)
})

test_that("real cells follow a replaced tool and a tighter policy", {
  live_console()
  calls <- character()
  version <- function(label) {
    console_tool(function(region) {
      calls <<- c(calls, label)
      label
    })
  }
  fetch <- "tryCatch(py$tools$fetch_orders(region = 'north'), error = conditionMessage)"
  case <- live_r_console_agent(
    rep(list(live_cell(fetch)), 3L),
    list(fetch_orders = version("old tool"))
  )
  output <- live_console_run(case$agent)
  expect_match(output, "old tool", fixed = TRUE)
  case$agent$register_tool(version("new tool"), replace = TRUE)
  output <- live_console_run(case$agent)
  expect_match(output, "new tool", fixed = TRUE)
  case$agent$add_hook(HookMatcher(
    "PreToolUse",
    pattern = "^fetch_orders$",
    callback = function(...) {
      HookResultPreToolUse(permission = "deny", reason = "Access withdrawn.")
    }
  ))
  output <- live_console_run(case$agent)
  expect_match(output, "Access withdrawn.", fixed = TRUE)
  expect_identical(calls, c("old tool", "new tool"))
})
