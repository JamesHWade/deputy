# Tools for Console cells, and agents connected to a real MCP Console. The live
# helpers skip unless DEPUTY_MCP_CONSOLE_BIN names a build that can call tools.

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

console_events <- function(agent, tool, type = "tool_end") {
  Filter(
    function(event) {
      identical(event$type, type) && identical(event$tool_name, tool)
    },
    agent$last_run()$events
  )
}

live_console <- function() {
  command <- Sys.getenv("DEPUTY_MCP_CONSOLE_BIN")
  version <- if (nzchar(command)) {
    tryCatch(
      mcp_console_version(command, character()),
      error = function(error) NULL
    )
  }
  skip_if_not(
    !is.null(version) && mcp_console_is_development(version),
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

# One run: a cell, then a poll in case the cell outlasts the first `send`.
live_cell <- function(r) {
  list(list(r = r), list(timeout_ms = 2500))
}
