# mcptools 1.0.2/1.0.3 read a stdio reply for about 4 s and do not check its
# JSON-RPC id. These producer tests use a real stdio server (no network).

test_that("a dropped stdio reply fails closed instead of answering a later call", {
  config <- mcp_slow_config()
  agent <- Agent$new(chat = create_mock_chat())
  connection <- McpConnection$new(
    config$path,
    "slow",
    agent,
    tools = "wait",
    timeout = 60
  )
  withr::defer(connection$close())
  wait <- connection$tools()$wait
  # mcptools waits for 20 polls 0.2 s apart, which a loaded runner has stretched
  # past 6 s; a 15 s wait stays outside that window and is killed once dropped.
  expect_error(
    mcp_test_await(wait(seconds = 15), timeout = 60),
    "did not respond within the client's response window",
    class = "deputy_mcp_desynchronized"
  )
  expect_identical(connection$status()$state, "closed")
  expect_identical(connection$status()$reason, "desynchronized")
  # The late "waited 15" reply must never become the next call's answer.
  expect_error(wait(seconds = 0), "closed", class = "deputy_mcp_connection")
  expect_length(mcp_slow_calls(config), 1L)

  fresh <- McpConnection$new(config$path, "slow", agent, tools = "wait")
  withr::defer(fresh$close())
  expect_match(
    mcp_test_await(fresh$tools()$wait(seconds = 0), timeout = 30),
    "^waited 0 for id [0-9]+$"
  )
})

test_that("a reply carrying another request's id is never returned", {
  config <- mcp_slow_config()
  agent <- Agent$new(chat = create_mock_chat())
  connection <- McpConnection$new(
    config$path,
    "slow",
    agent,
    tools = c("stale", "empty", "wait")
  )
  withr::defer(connection$close())
  tools <- connection$tools()
  # A legitimate result with no content is a result, not a lost reply.
  expect_identical(mcp_test_await(tools$empty(), timeout = 30), "")
  expect_error(
    mcp_test_await(tools$stale(), timeout = 30),
    "did not match the request",
    class = "deputy_mcp_desynchronized"
  )
  expect_identical(connection$status()$reason, "desynchronized")
  expect_error(
    tools$wait(seconds = 0),
    "closed",
    class = "deputy_mcp_connection"
  )
})

test_that("tools_mcp() stops a server whose reply was dropped", {
  config <- mcp_slow_config()
  tools <- suppressMessages(tools_mcp(config$path, servers = "slow"))
  expect_identical(tools$empty(), "")
  expect_error(
    tools$wait(seconds = 15),
    "did not respond within the client's response window",
    class = "deputy_mcp_desynchronized"
  )
  expect_error(
    tools$wait(seconds = 0),
    "not running",
    class = "deputy_mcp_server_exit"
  )
  expect_length(mcp_slow_calls(config), 2L)

  fresh <- suppressMessages(tools_mcp(config$path, servers = "slow"))
  withr::defer(asNamespace("mcptools")$mcp_transport_close(
    asNamespace("mcptools")$the$mcp_servers$slow$transport
  ))
  expect_match(fresh$wait(seconds = 0), "^waited 0 for id [0-9]+$")
  expect_error(tools$wait(seconds = 0), "reconnected")
})
