# Saving and restoring R data of MCP Console sessions. The fixture runs the
# host's code in an ordinary R process; the last tests use a real MCP Console.

checkpoint_console <- function(
  directory,
  owner = "team-a",
  agent = "analysis",
  session = "trial",
  tools = list(),
  .local_envir = parent.frame()
) {
  fixture <- mcp_console_fixture(.local_envir = .local_envir)
  connection <- mcp_console_connection(
    Agent$new(
      chat = create_mock_chat(),
      working_dir = fixture$workspace,
      agent_id = agent,
      session_id = session,
      tools = unname(tools)
    ),
    fixture$command,
    env = mcp_console_tool_env(),
    tools = names(tools) %||% character(),
    checkpoint_dir = directory,
    checkpoint_owner_id = owner
  )
  withr::defer(connection$close(), envir = .local_envir)
  connection
}

# Run code in the fixture's R process, as an earlier cell would have.
checkpoint_run <- function(connection, code) {
  bridge <- attr(connection, "deputy_mcp_adapter")$bridge
  replies <- mcp_test_await(bridge$evaluate(code, "default", 10))
  replies[[1L]]$content[[1L]]$text
}

expect_checkpoint_error <- function(promise, regexp = NULL) {
  force(regexp)
  expect_error(
    mcp_test_await(promise),
    regexp,
    class = "deputy_r_session_checkpoint"
  )
}

test_that("a new connection restores the saved variables and names the rest", {
  directory <- withr::local_tempdir()
  first <- checkpoint_console(directory)
  checkpoint_run(
    first,
    paste(
      "data <- data.frame(n = c(1L, NA), when = as.Date('2026-12-28'),",
      "f = factor(c('\u00e9', 'b')));",
      "`odd \"name` <- 0.1 + 0.2; scratch <- 17; lapply <- function(...) stop('masked')"
    )
  )
  receipt <- mcp_test_await(
    mcp_console_checkpoint(first, c("data", "odd \"name"))
  )
  expect_identical(receipt$bindings, c("data", "odd \"name"))
  expect_setequal(receipt$not_saved, c("scratch", "lapply"))
  expect_identical(receipt$generation, 1L)
  # Deputy's code leaves nothing behind in the session.
  expect_match(
    checkpoint_run(first, "cat(length(ls()))"),
    "4",
    fixed = TRUE
  )
  first$close()

  second <- checkpoint_console(directory)
  restored <- mcp_test_await(mcp_console_restore(second, receipt$id))
  expect_identical(restored[names(receipt)], receipt)
  expect_identical(restored$restored_generation, 1L)
  output <- checkpoint_run(
    second,
    paste(
      "cat(identical(data, data.frame(n = c(1L, NA), when = as.Date('2026-12-28'),",
      "f = factor(c('\u00e9', 'b')))), identical(`odd \"name`, 0.1 + 0.2),",
      "exists('scratch'))"
    )
  )
  expect_identical(output, "TRUE TRUE FALSE")
  # Existing variables are never replaced.
  expect_checkpoint_error(
    mcp_console_restore(second, receipt$id),
    "already exists"
  )
})

test_that("data that isn't plain R data saves nothing", {
  directory <- withr::local_tempdir()
  connection <- checkpoint_console(directory)
  checkpoint_run(
    connection,
    "ok <- 1; fun <- function() 1; big <- raw(9 * 1024^2)"
  )
  expect_checkpoint_error(
    mcp_console_checkpoint(connection, c("ok", "fun")),
    "ordinary R data"
  )
  expect_checkpoint_error(mcp_console_checkpoint(connection, "big"), "8 MiB")
  expect_checkpoint_error(mcp_console_checkpoint(connection, "gone"), "Missing")
  expect_length(list.files(directory, all.files = TRUE, no.. = TRUE), 0L)
  expect_identical(
    mcp_test_await(mcp_console_checkpoint(connection, "ok"))$bindings,
    "ok"
  )
})

test_that("damaged, missing and other owners' checkpoints are refused", {
  directory <- withr::local_tempdir()
  connection <- checkpoint_console(directory)
  checkpoint_run(connection, "x <- 12L")
  receipt <- mcp_test_await(mcp_console_checkpoint(connection, "x"))
  refused <- function(connection, id = receipt$id) {
    expect_error(
      mcp_console_restore(connection, id),
      class = "deputy_r_session_checkpoint"
    )
  }
  refused(checkpoint_console(directory, owner = "team-b"))
  refused(checkpoint_console(directory, agent = "other"))
  refused(checkpoint_console(directory, session = "other"))
  refused(connection, "../unrelated")

  # Sandbox-made data is never decoded by the trusted R process.
  trusted <- RSession$new(
    Agent$new(
      chat = create_mock_chat(),
      working_dir = directory,
      agent_id = "analysis",
      session_id = "trial"
    ),
    checkpoint_dir = directory,
    checkpoint_owner_id = "team-a"
  )
  withr::defer(trusted$close())
  expect_error(
    r_session_await(trusted$restore_checkpoint(receipt$id)),
    "another kind of R session",
    class = "deputy_r_session_checkpoint"
  )
  expect_null(trusted$status()$pid)

  artifact <- list.files(directory, pattern = receipt$id, full.names = TRUE)
  bytes <- file_checkpoint_read_raw(artifact)
  last <- length(bytes)
  bytes[[last]] <- as.raw(bitwXor(as.integer(bytes[[last]]), 1L))
  file_checkpoint_write_raw(artifact, bytes)
  refused(connection)
  unlink(artifact)
  refused(connection)
})

test_that("a busy, crashed or closed session saves nothing and says so", {
  directory <- withr::local_tempdir()
  connection <- checkpoint_console(directory)
  checkpoint_run(connection, "x <- 1")
  mcp_test_await(connection$tools()$send(r = "work 30", timeout_ms = 10))
  expect_checkpoint_error(
    mcp_console_checkpoint(connection, "x"),
    "could not be saved"
  )
  mcp_test_await(mcp_console_control(connection, "interrupt"))

  first <- mcp_console_checkpoint(connection, "x")
  expect_error(
    mcp_console_checkpoint(connection, "x"),
    "Another checkpoint",
    class = "deputy_r_session_checkpoint"
  )
  connection$cancel()
  expect_checkpoint_error(first, "could not be saved")
  expect_error(
    mcp_console_checkpoint(connection, "x"),
    "closed",
    class = "deputy_mcp_connection"
  )
  expect_length(list.files(directory, all.files = TRUE, no.. = TRUE), 0L)
})

test_that("the host reads only checkpoint data from a sandbox's own storage", {
  # Checkpoints need the control socket, which Windows builds don't have, and
  # the check accepts only the paths of macOS and Linux sandboxes.
  skip_on_os("windows")
  root <- normalizePath(withr::local_tempdir())
  private <- file.path(root, "sandbox-abc", "data")
  dir.create(private, recursive = TRUE)
  path <- file.path(private, "deputy-checkpoint")
  refused <- function(path) {
    expect_error(
      mcp_console_checkpoint_collect(path),
      "valid checkpoint data",
      class = "deputy_r_session_checkpoint"
    )
  }
  secret <- file.path(root, "deputy-checkpoint")
  data <- c(as.raw(10L), serialize(1, NULL, version = 2L))
  writeBin(data, secret)
  refused(secret)
  file.symlink(secret, path)
  refused(path)
  unlink(path)
  writeLines(c("", "a secret, not R data"), path)
  refused(path)
  writeBin(data, path)
  expect_identical(
    mcp_console_checkpoint_collect(path)$payload,
    serialize(1, NULL, version = 2L)
  )
  refused(file.path(private, "..", "data", "deputy-checkpoint"))
  refused(NA_character_)
})

test_that("checkpoints need a directory, an owner and a build that has them", {
  fixture <- mcp_console_fixture()
  agent <- Agent$new(chat = create_mock_chat(), working_dir = fixture$workspace)
  directory <- withr::local_tempdir()
  expect_error(
    mcp_console_connection(agent, fixture$command, checkpoint_dir = directory),
    class = "deputy_r_session_checkpoint"
  )
  expect_error(
    mcp_console_connection(
      agent,
      fixture$command,
      checkpoint_dir = directory,
      checkpoint_owner_id = "one"
    ),
    "can't save checkpoints",
    class = "deputy_mcp_console"
  )
  plain <- mcp_console_connection(agent, fixture$command)
  withr::defer(plain$close())
  expect_error(
    mcp_console_checkpoint(plain, "x"),
    "checkpoint_dir",
    class = "deputy_r_session_checkpoint"
  )
})

# -- Real MCP Console ----------------------------------------------------------

# Processes of the server that holds this connection's control socket.
live_console_pids <- function(connection) {
  path <- attr(connection, "deputy_mcp_adapter")$bridge$path
  as.integer(suppressWarnings(
    system2("pgrep", c("-f", shQuote(path)), stdout = TRUE)
  ))
}

test_that("real data survives losing the worker and then the server", {
  live_console()
  directory <- withr::local_tempdir()
  ledger <- withr::local_tempfile()
  hung <- FALSE
  connection <- NULL
  tools <- list(
    save_order = console_tool(
      function(id) {
        cat(id, "\n", file = ledger, append = TRUE)
        "written"
      },
      name = "save_order"
    ),
    hang = console_tool(
      function() {
        cat("started\n", file = ledger, append = TRUE)
        hung <<- TRUE
        later::later(
          function() tools::pskill(live_console_pids(connection), 9L),
          0.2
        )
        promises::promise(function(resolve, reject) NULL)
      },
      name = "hang"
    )
  )
  state <- "paste('state:', exists('orders'), exists('scratch'))"
  case <- live_r_console_agent(
    list(
      live_cell(
        "orders <- data.frame(id = 'a1', status = py$tools$save_order(id = 'a1')); scratch <- 1; orders$status"
      ),
      live_cell("tools::pskill(Sys.getpid(), 9); Sys.sleep(5)"),
      live_cell(state),
      list(list(r = "py$tools$hang()")),
      live_cell(paste0(state, "; orders$status"))
    ),
    tools,
    checkpoint_dir = directory,
    checkpoint_owner_id = "team-a"
  )
  connection <- case$connection
  output <- live_console_run(case$agent)
  expect_match(output, "written", fixed = TRUE)
  receipt <- mcp_test_await(mcp_console_checkpoint(connection, "orders"), 60)
  expect_true("scratch" %in% receipt$not_saved)

  # The worker dies.
  output <- live_console_run(case$agent)
  expect_match(output, "state lost", fixed = TRUE)
  restored <- mcp_test_await(mcp_console_restore(connection, receipt$id), 60)
  expect_gt(restored$restored_generation, receipt$generation)
  output <- live_console_run(case$agent)
  expect_match(output, "state: TRUE FALSE", fixed = TRUE)

  # The server dies while a tool call has an unknown outcome.
  live_console_run(case$agent)
  expect_true(hung)
  nested <- console_events(case$agent, "hang")
  expect_length(nested, 1L)
  expect_match(conditionMessage(nested[[1L]]$tool_error), "ended before")
  connection$close()

  reopened <- mcp_console_connection(
    case$agent,
    live_console(),
    env = c(
      MCP_CONSOLE_HOME = withr::local_tempdir(),
      RETICULATE_PYTHON = live_python()
    ),
    tools = names(tools),
    checkpoint_dir = directory,
    checkpoint_owner_id = "team-a"
  )
  withr::defer(reopened$close())
  case$agent$register_tools(reopened$tools(), replace = TRUE)
  mcp_test_await(mcp_console_restore(reopened, receipt$id), 60)
  output <- live_console_run(case$agent)
  expect_match(output, "written", fixed = TRUE)
  # Neither the finished write nor the interrupted one ran again.
  expect_identical(trimws(readLines(ledger)), c("a1", "started"))
})

test_that("losing the real worker or server during a checkpoint saves nothing", {
  live_console()
  directory <- withr::local_tempdir()
  open <- function() {
    connection <- mcp_console_connection(
      Agent$new(
        chat = create_mock_chat(),
        working_dir = withr::local_tempdir(.local_envir = parent.frame(2))
      ),
      live_console(),
      env = c(
        MCP_CONSOLE_HOME = withr::local_tempdir(
          .local_envir = parent.frame(2)
        )
      ),
      checkpoint_dir = directory,
      checkpoint_owner_id = "team-a"
    )
    withr::defer(connection$close(), envir = parent.frame(2))
    connection
  }
  # The checkpoint waits behind a running cell when its session goes away.
  blocked <- function(connection) {
    send <- connection$tools()$send
    mcp_test_await(send(r = "x <- 1; Sys.sleep(20)", timeout_ms = 200), 60)
    promises::catch(mcp_console_checkpoint(connection, "x"), identity)
  }
  connection <- open()
  pending <- blocked(connection)
  tools::pskill(live_console_pids(connection), 9L)
  expect_s3_class(
    mcp_test_await(pending, 60),
    "deputy_r_session_checkpoint"
  )

  connection <- open()
  pending <- blocked(connection)
  mcp_test_await(mcp_console_control(connection, "restart"), 60)
  expect_s3_class(
    mcp_test_await(pending, 130),
    "deputy_r_session_checkpoint"
  )
  expect_length(list.files(directory, all.files = TRUE, no.. = TRUE), 0L)
})
