# Stdio MCP server that emulates MCP Console 0.4.0's `send` tool.
# `mcp-console-tools.json` is the tools/list result of the released 0.4.0
# server, so the schema and description are the real contract. Its MIT license
# is in `mcp-console-LICENSE.txt`.
# Arguments: a log path, followed by the launch arguments Deputy passes.
# Environment:
#   DEPUTY_CONSOLE_FIXTURE_BOUNDARY  default, workspace, unsandboxed, proxy, or inherit_codex
#   DEPUTY_CONSOLE_FIXTURE_BARE      "1" omits `requirements` (disabled requirements)
#   DEPUTY_CONSOLE_FIXTURE_RESTART   seconds a restart takes
#   DEPUTY_CONSOLE_FIXTURE_CONFLICT  "1" reports a Python variable named `tools`
# With `--control-socket PATH` it also emulates the tool commands of
# `docs/INTEGRATOR_CONTROL.md`, and `evaluate` in an R process of its own whose
# temporary directory looks like a sandbox's. Cells call `py$tools$name(...)`, and
# `later_tool("name", after, ...)` leaves the cell running while its call waits.
`%||%` <- function(x, y) if (is.null(x)) y else x
args <- commandArgs(trailingOnly = TRUE)
if (!"--control-socket" %in% args) {
  input <- file("stdin", open = "r")
}
log <- args[[1L]]
script <- sub("^--file=", "", grep("^--file=", commandArgs(), value = TRUE))
record <- function(...) {
  cat(paste0(..., collapse = ""), "\n", sep = "", file = log, append = TRUE)
}
record(
  "start pid=",
  Sys.getpid(),
  " wd=",
  getwd(),
  " args=",
  paste(args[-1L], collapse = " ")
)
send <- function(message) {
  cat(
    jsonlite::toJSON(message, auto_unbox = TRUE, null = "null", digits = NA),
    "\n",
    sep = ""
  )
  flush(stdout())
}
object <- structure(list(), names = character())
tools <- jsonlite::fromJSON(
  file.path(dirname(script), "mcp-console-tools.json"),
  simplifyVector = FALSE
)$tools
boundary <- Sys.getenv("DEPUTY_CONSOLE_FIXTURE_BOUNDARY", "default")
security <- switch(
  boundary,
  default = NULL,
  workspace = paste(
    "Evaluated code can read host files subject to configured restrictions and",
    "cannot directly access the network. Writable locations: private `TMPDIR`,",
    "workspace; subject to more specific read/deny rules. Package preparation",
    "may execute installation or build code with separate filesystem and",
    "network permissions; use only trusted dependencies."
  ),
  unsandboxed = paste(
    "Evaluated code runs without a sandbox, with the server's permissions,",
    "including filesystem and network access. Package preparation may execute",
    "installation or build code; use only trusted dependencies."
  ),
  proxy = paste(
    "Evaluated code can read host files subject to configured restrictions and",
    "can access the network subject to the launcher's proxy settings. Writable",
    "locations: private `TMPDIR`; subject to more specific read/deny rules."
  ),
  inherit_codex = paste(
    "The sandbox base comes from Codex metadata on the first send, or the",
    "configured fallback (default: read_only). Full access disables Console's",
    "sandbox."
  )
)
if (!is.null(security)) {
  parts <- strsplit(tools[[1L]]$description, "\n\n", fixed = TRUE)[[1L]]
  parts[[length(parts)]] <- security
  tools[[1L]]$description <- paste(parts, collapse = "\n\n")
}
if (identical(Sys.getenv("DEPUTY_CONSOLE_FIXTURE_BARE"), "1")) {
  tools[[1L]]$inputSchema$properties$requirements <- NULL
}
if (!identical(Sys.getenv("DEPUTY_CONSOLE_FIXTURE_IGNORE_DENY"), "1")) {
  if (any(grepl("tool\\.parameters\\.requirements\\.enabled=false", args))) {
    tools[[1L]]$inputSchema$properties$requirements <- NULL
  }
  if (any(grepl("languages=\\[r\\]", args))) {
    tools[[1L]]$inputSchema$properties$python <- NULL
    tools[[1L]]$inputSchema$properties$sql <- NULL
  }
}
restart_seconds <- as.numeric(Sys.getenv("DEPUTY_CONSOLE_FIXTURE_RESTART", "0"))
png <- paste0(
  "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAC",
  "hwGA60e6kgAAAABJRU5ErkJggg=="
)

# -- Control socket ----------------------------------------------------------
control_path <- if ("--control-socket" %in% args) {
  args[[match("--control-socket", args) + 1L]]
}
control <- new.env()
control$connections <- list()
control$catalog <- list()
control$calls <- 0L
control$results <- list()
if (!is.null(control_path)) {
  control$listener <- processx::conn_create_unix_socket(control_path)
}
control_write <- function(connection, message) {
  left <- charToRaw(paste0(
    jsonlite::toJSON(message, auto_unbox = TRUE, null = "null", digits = NA),
    "\n"
  ))
  while (length(left)) {
    left <- processx::conn_write(connection, left)
  }
}
control_evaluate <- function(request) {
  if (is.null(control$worker)) {
    private <- file.path(tempdir(), "sandbox-fixture", "data")
    dir.create(private, recursive = TRUE, showWarnings = FALSE)
    control$workers <- (control$workers %||% 0L) + 1L
    control$worker <- callr::r_session$new(
      callr::r_session_options(env = c(TMPDIR = private))
    )
  }
  output <- tryCatch(
    control$worker$run(
      function(code) {
        utils::capture.output(eval(parse(text = code), globalenv()))
      },
      list(request$code)
    ),
    error = function(error) NULL
  )
  if (!control$worker$is_alive()) {
    control$worker <- NULL
  }
  list(
    content = list(list(type = "text", text = paste(output, collapse = "\n")))
  )
}
control_command <- function(connection, request) {
  if (request$op %in% c("evaluate", "sessions")) {
    busy <- identical(request$op, "evaluate") && !is.null(job)
    reply <- if (busy) {
      list(error = list(code = "timeout", message = "worker is busy"))
    } else if (identical(request$op, "evaluate")) {
      list(result = control_evaluate(request))
    } else {
      list(
        result = list(
          sessions = list(
            list(name = "default", state = "idle", worker_id = control$workers)
          )
        )
      )
    }
    return(control_write(connection, c(list(id = request$id), reply)))
  }
  key <- paste0(request$session, "/", request$name)
  failure <- function(code, message) {
    list(id = request$id, error = list(code = code, message = message))
  }
  known <- c("default", control$sessions)
  reply <- if (identical(request$op, "create")) {
    control$sessions <- c(control$sessions, request$session)
    list(id = request$id, result = list(session = request$session))
  } else if (!request$session %in% known) {
    failure("unknown_session", "unknown session")
  } else if (identical(Sys.getenv("DEPUTY_CONSOLE_FIXTURE_CONFLICT"), "1")) {
    failure("name_conflict", "Python already defines tools")
  } else if (!is.null(control$catalog[[key]])) {
    failure("tool_exists", "already exists")
  } else {
    control$catalog[[key]] <- connection
    list(id = request$id, result = list(added = request$name))
  }
  control_write(connection, reply)
}
control_pump <- function() {
  if (is.null(control_path)) {
    return(invisible())
  }
  if (identical(processx::poll(list(control$listener), 0L)[[1L]], "connect")) {
    # Accepting turns the listener into the connection; listen again.
    accepted <- control$listener
    processx::conn_accept_unix_socket(accepted)
    control$connections <- c(control$connections, list(accepted))
    unlink(control_path)
    control$listener <- processx::conn_create_unix_socket(control_path)
  }
  for (connection in control$connections) {
    for (line in processx::conn_read_lines(connection)) {
      message <- jsonlite::parse_json(line)
      if (identical(message$event, "tool_result")) {
        record("tool_result ", substr(line, 1L, 400L))
        control$results[[message$call_id]] <- message
      } else {
        record("control ", line)
        control_command(connection, message)
      }
    }
  }
  invisible()
}
tool_send <- function(name, session, args = list(), kwargs = list()) {
  connection <- control$catalog[[paste0(session, "/", name)]]
  if (is.null(connection)) {
    stop("AttributeError: no tool named ", name)
  }
  control$calls <- control$calls + 1L
  id <- paste0("c", control$calls)
  control_write(
    connection,
    list(
      event = "tool_call",
      call_id = id,
      evaluation_id = control$evaluation,
      name = name,
      args = args,
      kwargs = if (length(kwargs)) kwargs else object
    )
  )
  id
}
tool_value <- function(id) {
  result <- control$results[[id]]
  if (!is.null(result$error)) {
    stop("ToolError (", result$error$code, "): ", result$error$message)
  }
  result$value
}
tool_wait <- function(id, connection) {
  while (is.null(control$results[[id]])) {
    control_pump()
    # Without this, a cell whose connection closed would keep the server alive.
    if (!processx::conn_is_incomplete(connection)) {
      stop("ToolError (unavailable): the control socket closed")
    }
    Sys.sleep(0.002)
  }
  tool_value(id)
}
control$evaluation <- 0L
control$session <- "default"

helpers <- new.env(parent = globalenv())
globals <- new.env(parent = helpers)
helpers$py <- list(tools = structure(list(), class = "fixture_tools"))
registerS3method("$", "fixture_tools", function(x, name) {
  function(...) {
    given <- list(...)
    named <- nzchar(names(given) %||% rep("", length(given)))
    tool_wait(
      tool_send(name, control$session, unname(given[!named]), given[named]),
      control$catalog[[paste0(control$session, "/", name)]]
    )
  }
})
# Wait for a file the test creates, so that a call or a cancellation arrives
# at the point the test means, however slow the machine is.
await_file <- function(path) {
  until <- Sys.time() + 20
  while (!file.exists(path) && Sys.time() < until) {
    Sys.sleep(0.005)
  }
}
# This `send` is answered once the file `after` exists.
helpers$later_tool <- function(name, after, ...) {
  control$later <- tool_send(name, control$session, kwargs = list(...))
  await_file(after)
  invisible()
}
# The call reaches Deputy only once this `send` has been answered and the file
# `after` exists.
helpers$deferred_tool <- function(name, after, ...) {
  kwargs <- list(...)
  control$deferred <- function() {
    await_file(after)
    control$later <- tool_send(name, control$session, kwargs = kwargs)
    job$tool <<- control$later
  }
  control$later <- "deferred"
  invisible()
}
# The cell gives up on its call once the file `after` exists.
helpers$cancel_tool <- function(name, after, ...) {
  id <- tool_send(name, control$session, kwargs = list(...))
  await_file(after)
  control_write(
    control$catalog[[paste0(control$session, "/", name)]],
    list(event = "tool_cancel", call_id = id)
  )
  "cancelled"
}
started <- FALSE
job <- NULL
text <- function(value, error = FALSE) {
  result <- list(content = list(list(type = "text", text = value)))
  if (error) {
    result$isError <- TRUE
  }
  result
}
observe <- function(timeout) {
  if (!is.null(job$tool)) {
    until <- Sys.time() + timeout
    while (is.null(control$results[[job$tool]]) && Sys.time() < until) {
      control_pump()
      Sys.sleep(0.002)
    }
    if (is.null(control$results[[job$tool]])) {
      return(text("[running; poll with an empty send]"))
    }
    value <- tryCatch(tool_value(job$tool), error = conditionMessage)
    job <<- NULL
    return(text(paste(
      "late:",
      jsonlite::toJSON(value, auto_unbox = TRUE, null = "null"),
      "\n[done]"
    )))
  }
  remaining <- as.numeric(difftime(job$end, Sys.time(), units = "secs"))
  Sys.sleep(max(0, min(remaining, timeout)))
  if (Sys.time() >= job$end) {
    output <- job$output
    job <<- NULL
    text(paste0(output, "\n[done]"))
  } else {
    text("[running; poll with an empty send]")
  }
}
evaluate <- function(code) {
  started <<- TRUE
  if (grepl("^work [0-9.]+$", code)) {
    job <<- list(
      end = Sys.time() + as.numeric(sub("^work ", "", code)),
      output = "work finished"
    )
    return(NULL)
  }
  if (identical(code, "plot")) {
    return(list(
      content = list(
        list(type = "text", text = "plotted"),
        list(type = "image", data = png, mimeType = "image/png")
      )
    ))
  }
  output <- tryCatch(
    {
      control$later <- NULL
      value <- withVisible(eval(parse(text = code), globals))
      if (!is.null(control$later)) {
        job <<- list(tool = control$later)
        return(NULL)
      }
      if (value$visible) utils::capture.output(print(value$value)) else ""
    },
    error = function(error) paste("Error:", conditionMessage(error))
  )
  text(paste(output, collapse = "\n"))
}
call_send <- function(arguments) {
  cells <- arguments[intersect(c("r", "python", "sql"), names(arguments))]
  cells <- cells[!vapply(cells, is.null, logical(1))]
  if (length(cells) > 1L) {
    return(text("only one of `r`, `python`, or `sql` may be supplied", TRUE))
  }
  timeout <- (arguments$timeout_ms %||% 60000) / 1000
  action <- arguments$control
  if (identical(action, "interrupt")) {
    if (!started) {
      return(text("[worker is not running]", TRUE))
    }
    job <<- NULL
    return(text("^C\n[idle]"))
  }
  if (identical(action, "restart")) {
    control$catalog <- list()
    Sys.sleep(restart_seconds)
    rm(list = ls(globals, all.names = TRUE), envir = globals)
    job <<- NULL
    started <<- TRUE
    return(text(
      "[worker stopped: in-memory state lost]\n[starting new worker]\n[idle]"
    ))
  }
  if (!is.null(job)) {
    if (length(cells)) {
      return(text("[cell not run: an evaluation is active]", TRUE))
    }
    return(observe(timeout))
  }
  if (!length(cells)) {
    return(text(
      if (is.null(arguments$requirements)) "[idle]" else "[prepared]"
    ))
  }
  if (!is.null(cells$r)) {
    control$evaluation <- control$evaluation + 1L
    control$session <- arguments$session %||% "default"
    result <- evaluate(cells$r)
    return(result %||% observe(timeout))
  }
  started <<- TRUE
  text(paste(names(cells), cells[[1L]]))
}

serve <- function(line) {
  request <- jsonlite::fromJSON(line, simplifyVector = FALSE)
  if (is.null(request$id)) {
    return(invisible())
  }
  arguments <- request$params$arguments
  if (identical(request$method, "tools/call")) {
    record(
      "call ",
      request$params$name,
      " ",
      jsonlite::toJSON(arguments, auto_unbox = TRUE, null = "null")
    )
  }
  result <- switch(
    request$method,
    initialize = list(
      protocolVersion = request$params$protocolVersion,
      capabilities = list(tools = object),
      serverInfo = list(name = "mcp-console", version = "0.4.0")
    ),
    `tools/list` = list(tools = tools),
    `tools/call` = call_send(arguments),
    object
  )
  send(list(jsonrpc = "2.0", id = request$id, result = result))
  if (is.function(control$deferred)) {
    deferred <- control$deferred
    control$deferred <- NULL
    deferred()
  }
}

if (is.null(control_path)) {
  repeat {
    line <- readLines(input, 1L, warn = FALSE)
    if (!length(line)) {
      record("stdin closed")
      break
    }
    serve(line)
  }
} else {
  stdin_pipe <- processx::conn_create_fd(0L, close = FALSE)
  while (processx::conn_is_incomplete(stdin_pipe)) {
    control_pump()
    # Reading a pipe with nothing in it would block.
    if (processx::poll(list(stdin_pipe), 5L)[[1L]] %in% c("ready", "closed")) {
      for (line in processx::conn_read_lines(stdin_pipe)) {
        serve(line)
      }
    }
  }
  record("stdin closed")
}
