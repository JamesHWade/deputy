# MCP Console producer tests. The fixture serves the released 0.4.0 `send`
# schema and description over stdio; no network or MCP Console install needed.

console_agent <- function(fixture, ...) {
  Agent$new(chat = create_mock_chat(), working_dir = fixture$workspace, ...)
}

console_bare <- c(DEPUTY_CONSOLE_FIXTURE_BARE = "1")

# expect_match() evaluates its object twice; a Console call must run once.
expect_console <- function(object, ...) {
  force(object)
  expect_match(object, ...)
}

console_pid <- function(fixture) {
  start <- mcp_console_log(fixture, "start ")
  as.integer(sub("^start pid=([0-9]+) .*$", "\\1", start[[length(start)]]))
}

console_pid_alive <- function(pid, wait = 5) {
  until <- Sys.time() + wait
  repeat {
    alive <- isTRUE(tools::pskill(pid, 0L))
    if (!alive || Sys.time() >= until) {
      return(alive)
    }
    Sys.sleep(0.01)
  }
}

console_context <- function(tool) {
  list(tool_annotations = tool@annotations, tool_metadata = tool_metadata(tool))
}

test_that("MCP Console requires an explicit, qualified executable", {
  fixture <- mcp_console_fixture()
  agent <- console_agent(fixture)
  withr::local_envvar(DEPUTY_MCP_CONSOLE_BIN = NA)
  expect_error(
    mcp_console_connection(agent),
    "explicit MCP Console executable",
    class = "deputy_mcp_console"
  )
  expect_error(
    mcp_console_connection(agent, file.path(fixture$workspace, "missing")),
    "not an executable",
    class = "deputy_mcp_console"
  )
  versions <- c(
    "0.0.4",
    "0.3.0",
    "0.5.0",
    "0.3.0+dev.g0123456789ab",
    "0.4.0+local",
    "unknown"
  )
  for (version in versions) {
    expect_error(
      mcp_console_connection(
        agent,
        fixture$command,
        env = c(console_bare, DEPUTY_CONSOLE_FIXTURE_VERSION = version)
      ),
      "later development build is required",
      class = "deputy_mcp_console"
    )
  }
  expect_length(mcp_console_log(fixture, "start "), 0L)

  console_home <- withr::local_tempdir("deputy-console-home-")
  withr::local_envvar(DEPUTY_MCP_CONSOLE_BIN = fixture$command)
  connection <- mcp_console_connection(
    agent,
    env = c(console_bare, MCP_CONSOLE_HOME = console_home)
  )
  withr::defer(connection$close())
  execution <- connection$status()$execution
  expect_identical(execution$backend, "mcp-console")
  expect_identical(execution$version, "0.4.0")
  expect_identical(execution$sandbox, "read_only")
  expect_identical(execution$dependencies, "deny")
  expect_identical(execution$workspace, agent$working_dir)
  expect_identical(execution$recordings, file.path(console_home, "sessions"))
  expect_true(endsWith(
    mcp_console_log(fixture, "start "),
    paste0(
      "wd=",
      normalizePath(fixture$workspace),
      " args=serve --no-project-config ",
      paste(mcp_console_deny_dependencies_args, collapse = " ")
    )
  ))
  expect_identical(
    tool_metadata(connection$tools()$send)$source$execution,
    execution
  )
  connection$close()
})

test_that("launch arguments cannot widen the Console sandbox", {
  refused <- list(
    "--no-sandbox" = "--no-sandbox",
    "unrestricted" = c("-c", "sandbox.filesystem.read_write=[.]"),
    "tempdir" = c("-c", "sandbox.tempdir=read_write"),
    "whole sandbox" = c(
      "--config",
      "sandbox={profile: workspace, network: true}"
    ),
    "proxy" = c("-c", "sandbox.proxy.enabled=true"),
    "proxy object" = "-csandbox={proxy: {enabled: true}}",
    "network" = c("-c", "sandbox.network=enabled"),
    "network true" = c("-c", "sandbox.network=true"),
    "inherit codex" = c("-c", "sandbox.profile=inherit_codex"),
    "resolver" = c("-c", "resolver.sandbox.network=enabled"),
    "tool description" = c("-c", "tool.description=Evaluated code"),
    "target" = c("-c", "target.transport.kind=ssh"),
    "profile" = c("-c", "extends=:workspace"),
    "config file" = c("--config-file", "/tmp/config.yaml"),
    "control socket" = c("--control-socket", "/tmp/control.sock"),
    "sessions zero" = c("-c", "sessions.max=0"),
    "worker" = c("--worker", "/tmp/worker"),
    "subcommand" = "serve",
    "missing value" = "-c"
  )
  for (args in refused) {
    expect_error(
      validate_mcp_console_args(args),
      class = "deputy_mcp_console"
    )
  }
  expect_error(validate_mcp_console_args("--no-sandbox"), "no-sandbox")
  expect_error(
    validate_mcp_console_args(c("-c", "sandbox.filesystem.read_write=[.]")),
    "filesystem overrides"
  )
  expect_error(
    validate_mcp_console_args(c("-c", "sandbox.proxy.enabled=true")),
    "proxy"
  )
  expect_error(
    validate_mcp_console_args(c("-c", "tool.description=fake")),
    "tool.description"
  )
  expect_error(
    validate_mcp_console_args(c("-c", "resolver.sandbox.network=enabled")),
    "resolver overrides"
  )
  allowed <- c(
    "-c",
    "sandbox.profile=workspace",
    "--config=sandbox.profile='read_only'",
    "-csandbox.network=restricted",
    "-c",
    "sandbox.network=false",
    "-c",
    "r.resolution=disabled",
    "-c",
    "python.resolution=fixed",
    "-c",
    "tool.parameters.requirements.enabled=false",
    "-c",
    "sessions.max=2",
    "--writable-root",
    "/tmp/output",
    "--writable-root=/tmp/cache"
  )
  expect_identical(validate_mcp_console_args(allowed), allowed)

  fixture <- mcp_console_fixture()
  agent <- console_agent(fixture)
  expect_error(
    mcp_console_connection(agent, fixture$command, args = "--no-sandbox"),
    class = "deputy_mcp_console"
  )
  expect_length(mcp_console_log(fixture, "start "), 0L)
  connection <- mcp_console_connection(
    agent,
    fixture$command,
    args = c("-c", "sandbox.profile=workspace"),
    env = c(console_bare, DEPUTY_CONSOLE_FIXTURE_BOUNDARY = "workspace")
  )
  withr::defer(connection$close())
  expect_true(endsWith(
    mcp_console_log(fixture, "start "),
    paste0(
      "args=serve --no-project-config -c sandbox.profile=workspace ",
      paste(mcp_console_deny_dependencies_args, collapse = " ")
    )
  ))
  expect_identical(connection$status()$execution$sandbox, "workspace")
})

test_that("a workspace project configuration needs explicit host opt-in", {
  fixture <- mcp_console_fixture()
  agent <- console_agent(fixture)
  dir.create(
    file.path(fixture$workspace, ".agents", "console"),
    recursive = TRUE
  )
  writeLines(
    "sandbox: {filesystem: {kind: unrestricted}}",
    file.path(fixture$workspace, ".agents", "console", "config.yaml")
  )
  expect_error(
    mcp_console_connection(agent, fixture$command, env = console_bare),
    "project configuration",
    class = "deputy_mcp_console"
  )
  expect_error(
    mcp_console_connection(agent, fixture$command, project_config = NA),
    class = "deputy_mcp_console"
  )
  expect_length(mcp_console_log(fixture, "start "), 0L)
  # Opting in still requires the server to report a restricted boundary.
  expect_error(
    mcp_console_connection(
      agent,
      fixture$command,
      env = c(console_bare, DEPUTY_CONSOLE_FIXTURE_BOUNDARY = "unsandboxed"),
      project_config = TRUE
    ),
    "native sandbox",
    class = "deputy_mcp_console"
  )
  console_home <- withr::local_tempdir("deputy-console-home-")
  connection <- mcp_console_connection(
    agent,
    fixture$command,
    env = c(console_bare, MCP_CONSOLE_HOME = console_home),
    project_config = TRUE
  )
  withr::defer(connection$close())
  expect_identical(connection$status()$state, "idle")
  # When .agents/console already exists in the workspace, 0.4.0 stores
  # recordings there instead of under MCP_CONSOLE_HOME.
  expect_identical(
    connection$status()$execution$recordings,
    file.path(agent$working_dir, ".agents", "console", "sessions")
  )
})

test_that("only an advertised native sandbox with restricted networking is used", {
  fixture <- mcp_console_fixture()
  agent <- console_agent(fixture)
  expect_error(
    mcp_console_connection(
      agent,
      fixture$command,
      env = c(console_bare, DEPUTY_CONSOLE_FIXTURE_BOUNDARY = "unsandboxed")
    ),
    "native sandbox with restricted networking",
    class = "deputy_mcp_console"
  )
  expect_false(console_pid_alive(console_pid(fixture)))
  expect_length(mcp_console_log(fixture, "call "), 0L)
  for (rejected in list(
    paste(
      "Evaluated code can read host files subject to configured restrictions and",
      "can access the network subject to the launcher's proxy settings. Writable",
      "locations: private `TMPDIR`; subject to more specific read/deny rules."
    ),
    paste(
      "The sandbox base comes from Codex metadata on the first send, or the",
      "configured fallback (default: read_only). Full access disables Console's",
      "sandbox."
    )
  )) {
    expect_error(
      mcp_console_sandbox_profile(rejected),
      "native sandbox with restricted networking",
      class = "deputy_mcp_console"
    )
  }
  expect_identical(
    mcp_console_sandbox_profile(paste(
      "Workbench.\n\nEvaluated code can read host files subject to configured",
      "restrictions and cannot directly access the network. Writable",
      "locations: private `TMPDIR`; subject to more specific read/deny rules."
    )),
    "read_only"
  )
  expect_identical(
    mcp_console_sandbox_profile(paste(
      "Evaluated code can read host files subject to configured restrictions",
      "and cannot directly access the network. Writable locations: private",
      "`TMPDIR`, workspace, `/tmp/out`; subject to more specific read/deny rules."
    )),
    "workspace"
  )
  expect_identical(
    mcp_console_sandbox_profile(paste(
      "Evaluated code can read host files subject to configured restrictions",
      "and cannot directly access the network. Writable locations: private",
      "`TMPDIR` (also `TEMP` and `TMP`); subject to more specific read/deny rules."
    )),
    "read_only"
  )
  expect_error(mcp_console_sandbox_profile("A new security sentence."))
  expect_error(mcp_console_sandbox_profile(paste(
    "Evaluated code can read host files subject to configured restrictions",
    "and cannot directly access the network. Writable locations: host",
    "temporary directories; subject to more specific read/deny rules."
  )))
})

test_that("dependency preparation needs both host and Agent permission", {
  fixture <- mcp_console_fixture()
  agent <- console_agent(fixture)
  # Conflicting resolution overrides are rejected before launch when denied.
  for (bad_args in list(
    c("-c", "r.resolution=explicit"),
    c("-c", "r.resolution=fixed"),
    c("-c", "python.resolution=fixed"),
    c("-c", "python.resolution=explicit")
  )) {
    expect_error(
      mcp_console_connection(agent, fixture$command, args = bad_args),
      "conflicts with",
      class = "deputy_mcp_console"
    )
  }
  expect_length(mcp_console_log(fixture, "start "), 0L)

  # If a server ignores the non-preparing overrides and still exposes
  # requirements, python, or sql, Deputy fails closed and stops it.
  expect_error(
    mcp_console_connection(
      agent,
      fixture$command,
      env = c(DEPUTY_CONSOLE_FIXTURE_IGNORE_DENY = "1")
    ),
    "did not disable dependency preparation",
    class = "deputy_mcp_console"
  )
  expect_false(console_pid_alive(console_pid(fixture)))
  expect_error(
    mcp_console_connection(
      agent,
      fixture$command,
      env = c(console_bare, DEPUTY_CONSOLE_FIXTURE_IGNORE_DENY = "1")
    ),
    "did not disable dependency preparation",
    class = "deputy_mcp_console"
  )
  expect_false(console_pid_alive(console_pid(fixture)))

  # Default dependencies = "deny" enforces non-preparing settings on launch.
  denied <- mcp_console_connection(agent, fixture$command)
  withr::defer(denied$close())
  expect_identical(denied$status()$execution$dependencies, "deny")
  send <- denied$tools()$send
  expect_false("requirements" %in% names(formals(send)))
  expect_false("python" %in% names(formals(send)))
  expect_false("sql" %in% names(formals(send)))

  # A connection that did not allow dependencies refuses them itself, even in
  # full permission mode.
  calls <- function() length(mcp_console_log(fixture, "call "))
  before <- calls()
  expect_error(
    attr(denied, "deputy_mcp_adapter")$arguments(list(
      r = "1",
      requirements = list(python = list("polars"))
    )),
    "not enabled for this connection",
    class = "deputy_permission_denied"
  )
  expect_identical(calls(), before)

  context <- console_context(send)
  input <- list(r = "1")
  expect_s7_class(
    permissions_check(permissions_readonly(), "send", input, context),
    PermissionResultDeny
  )
  expect_console(
    permissions_check(
      Permissions(mode = "plan", bash = TRUE, web = TRUE),
      "send",
      input,
      context
    )@reason,
    "plan mode"
  )
  expect_console(
    permissions_check(Permissions(web = TRUE), "send", input, context)@reason,
    "may not run shell commands"
  )
  expect_s7_class(
    permissions_check(
      Permissions(bash = TRUE, web = TRUE),
      "send",
      input,
      context
    ),
    PermissionResultAllow
  )
  expect_s7_class(
    permissions_check(
      Permissions(bash = TRUE, web = TRUE),
      "send",
      list(requirements = list(duckdb = list("fts"))),
      context
    ),
    PermissionResultDeny
  )
  denied$close()

  for (grant in c(FALSE, TRUE)) {
    runner <- NULL
    fixture_chat <- create_shiny_tool_chat(
      "send",
      list(r = "1", requirements = list(r = list("praise"))),
      execute = function(request) {
        mcp_test_await(do.call(runner$get_tools()$send, request@arguments))
      }
    )
    runner <- Agent$new(
      chat = fixture_chat$chat,
      working_dir = fixture$workspace,
      permissions = Permissions(
        bash = TRUE,
        web = TRUE,
        install_packages = grant
      )
    )
    connection <- mcp_console_connection(
      runner,
      fixture$command,
      dependencies = "allow"
    )
    withr::defer(connection$close())
    expect_identical(connection$status()$execution$dependencies, "allow")
    runner$register_tools(connection$tools())
    before <- calls()
    runner$run_sync("Prepare a package.")
    expect_identical(fixture_chat$state$executed, grant)
    expect_equal(calls() - before, as.integer(grant))
    if (!grant) {
      expect_console(
        conditionMessage(fixture_chat$state$rejection),
        "Package installation is not allowed"
      )
    } else {
      expect_console(
        tail(mcp_console_log(fixture, "call "), 1L),
        "\"requirements\":{\"r\":[\"praise\"]}",
        fixed = TRUE
      )
    }
    connection$close()
  }
})

test_that("timeout_ms is capped and long work is polled, not resubmitted", {
  fixture <- mcp_console_fixture()
  agent <- console_agent(fixture)
  connection <- mcp_console_connection(
    agent,
    fixture$command,
    env = console_bare
  )
  withr::defer(connection$close())
  send <- connection$tools()$send
  expect_console(send@description, "caps `timeout_ms` at 2500 ms", fixed = TRUE)
  mcp_test_await(send(r = "1"))
  mcp_test_await(send(r = "1", timeout_ms = 60000))
  mcp_test_await(send(r = "1", timeout_ms = 100))
  timeouts <- sub(
    ".*\"timeout_ms\":([0-9]+).*",
    "\\1",
    mcp_console_log(fixture, "call ")
  )
  expect_identical(timeouts, c("2500", "2500", "100"))

  # The cap answers after 2.5 s; waiting for the work would take 4. The bound
  # leaves room for a loaded runner, which has taken 3.9 s to answer.
  started <- Sys.time()
  expect_console(
    mcp_test_await(send(r = "work 4"), timeout = 30),
    "[running; poll with an empty send]",
    fixed = TRUE
  )
  expect_lt(as.numeric(difftime(Sys.time(), started, units = "secs")), 6)
  calls <- length(mcp_console_log(fixture, "call "))
  for (poll in 1:10) {
    polled <- mcp_test_await(send(), timeout = 30)
    if (!grepl("[running; poll with an empty send]", polled, fixed = TRUE)) {
      break
    }
  }
  expect_console(polled, "work finished\n[done]", fixed = TRUE)
  expect_identical(connection$status()$state, "idle")
  # Every poll is an empty send at the cap; the cell is not sent again.
  polls <- utils::tail(mcp_console_log(fixture, "call "), -calls)
  expect_gte(length(polls), 1L)
  expect_match(polls, "\\{\"timeout_ms\":2500\\}$")

  # Interrupt and restart map onto send control on the same Console session.
  before_control <- length(mcp_console_log(fixture, "call "))
  expect_error(
    send(control = "restart"),
    "restart is a host control",
    class = "deputy_mcp_console"
  )
  expect_length(mcp_console_log(fixture, "call "), before_control)
  expect_error(mcp_console_control(NULL), class = "deputy_mcp_console")

  mcp_test_await(send(r = "deputy_value <- 42"))
  expect_console(
    mcp_test_await(send(r = "work 30", timeout_ms = 200), timeout = 30),
    "running",
    fixed = TRUE
  )
  interrupted <- mcp_test_await(mcp_console_control(connection, "interrupt"))
  expect_console(interrupted, "[idle]", fixed = TRUE)
  expect_console(
    tail(mcp_console_log(fixture, "call "), 1L),
    "\"control\":\"interrupt\"",
    fixed = TRUE
  )
  expect_console(
    mcp_test_await(send(r = "deputy_value")),
    "[1] 42",
    fixed = TRUE
  )

  restarted <- mcp_test_await(mcp_console_control(connection, "restart"))
  expect_console(restarted, "in-memory state lost", fixed = TRUE)
  expect_console(
    mcp_test_await(send(r = "exists('deputy_value')")),
    "[1] FALSE",
    fixed = TRUE
  )
  # The host flag does not leak into later model-facing calls.
  expect_error(send(control = "restart"), class = "deputy_mcp_console")
  expect_error(
    mcp_console_control(connection, "interrupt", session = ""),
    "non-empty string",
    class = "deputy_mcp_console"
  )
  mcp_test_await(mcp_console_control(
    connection,
    "restart",
    session = "analysis"
  ))
  expect_console(
    tail(mcp_console_log(fixture, "call "), 1L),
    "\"session\":\"analysis\"",
    fixed = TRUE
  )

  # Plot output is native ellmer content within rich-result bounds.
  result <- mcp_test_await(send(r = "plot"))
  expect_s3_class(result[[1L]], "ellmer::ContentText")
  expect_s3_class(result[[2L]], "ellmer::ContentImageInline")
  expect_identical(result[[2L]]@type, "image/png")
  policy <- ContextPolicy(
    max_tool_result_images = 0L,
    offload_dir = withr::local_tempdir()
  )
  bounded <- bound_rich_tool_result(
    ellmer::ContentToolResult(value = result),
    "send",
    policy,
    "session",
    "agent"
  )
  expect_false(any(vapply(
    bounded$result@value,
    inherits,
    logical(1),
    "ellmer::ContentImage"
  )))
  expect_console(
    r_session_text(bounded$result),
    "deputy://tool-result/",
    fixed = TRUE
  )
})

test_that("a restart that outlasts the response window is reported, not hidden", {
  fixture <- mcp_console_fixture()
  agent <- console_agent(fixture)
  connection <- mcp_console_connection(
    agent,
    fixture$command,
    # mcptools waits for 20 polls 0.2 s apart, which a loaded runner has
    # stretched past 6 s; a 15 s restart stays outside that window.
    env = c(console_bare, DEPUTY_CONSOLE_FIXTURE_RESTART = "15")
  )
  withr::defer(connection$close())
  send <- connection$tools()$send
  pid <- console_pid(fixture)
  expect_error(
    mcp_test_await(mcp_console_control(connection, "restart"), timeout = 60),
    "did not finish within the client's response window",
    class = "deputy_mcp_console_restart"
  )
  expect_identical(connection$status()$reason, "desynchronized")
  expect_false(console_pid_alive(pid))
  expect_error(send(r = "1"), "closed", class = "deputy_mcp_connection")
})

test_that("two Agents own isolated Console servers and close/cancel cleanly", {
  fixture <- mcp_console_fixture()
  agent_a <- console_agent(fixture)
  agent_b <- console_agent(fixture)
  a <- mcp_console_connection(agent_a, fixture$command, env = console_bare)
  withr::defer(a$close())
  pid_a <- console_pid(fixture)
  b <- mcp_console_connection(agent_b, fixture$command, env = console_bare)
  withr::defer(b$close())
  pid_b <- console_pid(fixture)
  send_a <- a$tools()$send
  send_b <- b$tools()$send
  mcp_test_await(send_a(r = "deputy_value <- 'alpha'"))
  expect_console(
    mcp_test_await(send_b(r = "exists('deputy_value')")),
    "[1] FALSE",
    fixed = TRUE
  )
  expect_error(
    agent_b$register_tools(a$tools()),
    "different Agent",
    class = "deputy_tool_registration"
  )
  a$close()
  expect_identical(a$status()$reason, "closed")
  expect_identical(tail(readLines(fixture$log), 1L), "stdin closed")
  expect_false(console_pid_alive(pid_a))
  expect_error(send_a(r = "1"), "closed", class = "deputy_mcp_connection")
  expect_console(mcp_test_await(send_b(r = "1 + 1")), "[1] 2", fixed = TRUE)

  b$cancel()
  expect_identical(b$status()$reason, "cancelled")
  expect_false(console_pid_alive(pid_b))
})

test_that("any development build after the release counts as one", {
  expect_true(mcp_console_is_development("0.4.0+dev.g0123456789ab"))
  # Built without a Git checkout, and after a later release.
  expect_true(mcp_console_is_development("0.4.0+dev"))
  expect_true(mcp_console_is_development("0.10.0+dev.g0123456789ab"))

  expect_false(mcp_console_is_development("0.4.0"))
  expect_false(mcp_console_is_development("0.3.9+dev.g0123456789ab"))
  expect_false(mcp_console_is_development("0.4.0+dev.other"))
  expect_false(mcp_console_is_development(NA_character_))
})

test_that("a real MCP Console keeps governed state across R, SQL and Python", {
  command <- Sys.getenv("DEPUTY_MCP_CONSOLE_BIN")
  skip_if(
    !nzchar(command),
    "Set DEPUTY_MCP_CONSOLE_BIN to an MCP Console executable"
  )
  skip_if_mcptools_unqualified()
  skip_on_os("windows")
  running <- "[running; poll with an empty send]"
  # The first cell can prepare the managed environment for minutes; poll it.
  cell <- function(send, ..., patience = 900) {
    output <- character()
    value <- mcp_test_await(send(...), timeout = 60)
    until <- Sys.time() + patience
    repeat {
      text <- if (is.character(value)) {
        paste(value, collapse = "\n")
      } else if (inherits(value, "ellmer::ContentToolResult")) {
        paste("Error:", paste(value@error, collapse = "\n"))
      } else {
        paste(
          vapply(
            Filter(function(x) inherits(x, "ellmer::ContentText"), value),
            function(x) x@text,
            character(1)
          ),
          collapse = "\n"
        )
      }
      output <- c(output, text)
      if (
        !grepl(running, text, fixed = TRUE) &&
          !grepl("[worker starting]", text, fixed = TRUE)
      ) {
        return(paste(output, collapse = "\n"))
      }
      if (Sys.time() > until) {
        stop("MCP Console did not finish the cell in time.")
      }
      value <- mcp_test_await(send(), timeout = 60)
    }
  }
  workspace_a <- withr::local_tempdir("deputy-console-a-")
  workspace_b <- withr::local_tempdir("deputy-console-b-")
  agent_a <- Agent$new(chat = create_mock_chat(), working_dir = workspace_a)
  agent_b <- Agent$new(chat = create_mock_chat(), working_dir = workspace_b)
  console_home <- withr::local_tempdir("deputy-console-real-home-")
  a <- mcp_console_connection(
    agent_a,
    command,
    env = c(MCP_CONSOLE_HOME = console_home),
    dependencies = "allow"
  )
  withr::defer(a$close())
  b <- mcp_console_connection(
    agent_b,
    command,
    env = c(MCP_CONSOLE_HOME = console_home),
    dependencies = "allow"
  )
  withr::defer(b$close())
  expect_identical(a$status()$execution$sandbox, "read_only")
  send_a <- a$tools()$send
  send_b <- b$tools()$send

  expect_console(
    cell(
      send_a,
      r = "deputy_df <- data.frame(g = c('a', 'b', 'a'), v = c(1, 2, 3)); nrow(deputy_df)"
    ),
    "[1] 3",
    fixed = TRUE
  )
  sql <- cell(
    send_a,
    sql = "SELECT g, SUM(v) AS total FROM deputy_df GROUP BY g ORDER BY g"
  )
  expect_console(sql, "a")
  expect_console(sql, "4")
  expect_console(
    cell(send_a, python = "int(r.deputy_df['v'].sum() * 2)"),
    "12",
    fixed = TRUE
  )
  expect_console(
    cell(send_b, r = "exists('deputy_df')"),
    "[1] FALSE",
    fixed = TRUE
  )

  # Agent permissions deny code without shell capability, and dependency
  # preparation without the package-installation grant.
  for (case in list(
    list(
      input = list(r = "deputy_df$v <- 0"),
      permissions = Permissions(web = TRUE)
    ),
    list(
      input = list(r = "1", requirements = list(r = list("praise"))),
      permissions = Permissions(bash = TRUE, web = TRUE)
    )
  )) {
    governed <- NULL
    chat <- create_shiny_tool_chat(
      "send",
      case$input,
      execute = function(request) {
        mcp_test_await(do.call(governed$get_tools()$send, request@arguments))
      }
    )
    governed <- Agent$new(
      chat = chat$chat,
      working_dir = workspace_a,
      permissions = case$permissions
    )
    connection <- mcp_console_connection(
      governed,
      command,
      dependencies = "allow"
    )
    governed$register_tools(connection$tools())
    governed$run_sync("Run the cell.")
    connection$close()
    expect_true(chat$state$rejected)
    expect_false(chat$state$executed)
  }
  expect_console(cell(send_a, r = "sum(deputy_df$v)"), "[1] 6", fixed = TRUE)

  busy <- mcp_test_await(send_a(r = "Sys.sleep(30); 'late'"), timeout = 60)
  expect_console(paste(busy), running, fixed = TRUE)
  interrupted <- mcp_test_await(
    mcp_console_control(a, "interrupt"),
    timeout = 60
  )
  expect_false(grepl("late", paste(interrupted), fixed = TRUE))
  expect_console(cell(send_a, r = "nrow(deputy_df)"), "[1] 3", fixed = TRUE)

  restarted <- tryCatch(
    mcp_test_await(mcp_console_control(a, "restart"), timeout = 60),
    deputy_mcp_console_restart = identity
  )
  if (inherits(restarted, "deputy_mcp_console_restart")) {
    expect_identical(a$status()$state, "closed")
    expect_error(send_a(r = "1"), "closed", class = "deputy_mcp_connection")
  } else {
    expect_console(
      paste(restarted),
      "[worker stopped: in-memory state lost]",
      fixed = TRUE
    )
    expect_console(
      cell(send_a, r = "exists('deputy_df')"),
      "[1] FALSE",
      fixed = TRUE
    )
  }
  a$close()
  expect_identical(a$status()$state, "closed")
  expect_error(send_a(r = "1"), "closed", class = "deputy_mcp_connection")
  expect_true(dir.exists(a$status()$execution$recordings))
  expect_console(cell(send_b, r = "1 + 1"), "[1] 2", fixed = TRUE)
  b$close()

  # Default dependencies = "deny" enforces non-preparing R-only mode: no
  # requirements/python/sql fields and missing packages fail without installing.
  denied <- mcp_console_connection(
    agent_a,
    command,
    env = c(MCP_CONSOLE_HOME = console_home)
  )
  withr::defer(denied$close())
  expect_identical(denied$status()$execution$dependencies, "deny")
  denied_send <- denied$tools()$send
  expect_false("requirements" %in% names(formals(denied_send)))
  expect_false("python" %in% names(formals(denied_send)))
  expect_false("sql" %in% names(formals(denied_send)))
  expect_console(cell(denied_send, r = "2 + 2"), "[1] 4", fixed = TRUE)
  expect_console(
    cell(
      denied_send,
      r = "tryCatch(library(fortunes), error = function(e) conditionMessage(e))"
    ),
    "there is no package called",
    fixed = TRUE
  )
  denied$close()
})
