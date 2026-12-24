test_that("ellmer exhausts its own HTTP retries before ordered Chat fallback", {
  server <- local_runtime_server(c(
    rep(list(runtime_failure()), 3),
    list(runtime_reply("recovered"))
  ))
  primary <- runtime_chat(
    server,
    model = "primary",
    params = ellmer::params(temperature = 0.1)
  )
  backup <- runtime_chat(
    server,
    model = "backup",
    params = ellmer::params(temperature = 0.2)
  )
  agent <- Agent$new(primary, fallback_chats = list(backup))
  result <- agent$run_sync("task")
  requests <- lapply(server$requests(), `[[`, "body")
  expect_identical(
    vapply(requests, `[[`, character(1), "model"),
    c("primary", "primary", "primary", "backup")
  )
  expect_equal(requests[[4]]$temperature, 0.2)
  expect_length(requests[[4]]$messages, 1L)
  expect_identical(trimws(result$response), "recovered")
  expect_identical(result$usage$requests, 2L)
  expect_identical(result$usage$cost_usd, NA_real_)
  expect_length(runtime_events(agent, "fallback"), 1L)
  expect_length(runtime_events(agent, "request_start"), 2L)
  expect_identical(agent$get_model(), "backup")
  expect_length(backup$get_turns(), 0L)
  # The Agent's Chat ownership moves with the fallback.
  expect_length(chat_owners(primary), 0L)
  expect_identical(
    chat_owners(agent$.__enclos_env__$private$.chat),
    list(agent)
  )
})

test_that("fallback honors ordering, terminal failures, and request limits", {
  withr::local_options(ellmer_max_tries = 1)
  server <- local_runtime_server(list(
    runtime_failure(),
    runtime_failure(),
    runtime_reply()
  ))
  agent <- Agent$new(
    runtime_chat(server, "a"),
    fallback_chats = list(runtime_chat(server, "b"), runtime_chat(server, "c"))
  )
  expect_identical(trimws(agent$run_sync("task")$response), "done")
  expect_identical(
    vapply(server$requests(), function(x) x$body$model, character(1)),
    c("a", "b", "c")
  )
  expect_identical(agent$last_run()$usage$requests, 3L)

  denied <- local_runtime_server(list(runtime_failure(401L)))
  agent <- Agent$new(
    runtime_chat(denied),
    fallback_chats = list(runtime_chat(server))
  )
  before <- length(server$requests())
  expect_error(agent$run_sync("task"), class = "httr2_http_401")
  expect_length(server$requests(), before)
  expect_identical(agent$last_run()$stop_reason, "error")

  unavailable <- local_runtime_server(list(runtime_failure()))
  agent <- Agent$new(
    runtime_chat(unavailable),
    fallback_chats = list(runtime_chat(server)),
    usage_limits = UsageLimits(max_requests = 1)
  )
  result <- agent$run_sync("task")
  expect_identical(result$stop_reason, "request_limit")
  expect_length(server$requests(), before)
  expect_identical(result$usage$requests, 1L)
})

test_that("a completed side effect is never replayed after a later provider error", {
  withr::local_options(ellmer_max_tries = 1)
  server <- local_runtime_server(list(
    runtime_reply(tool = "effect"),
    runtime_failure()
  ))
  backup <- local_runtime_server(list(runtime_reply("unexpected")))
  effects <- 0L
  tool <- ellmer::tool(
    function() {
      effects <<- effects + 1L
      "changed"
    },
    name = "effect",
    description = "effect"
  )
  agent <- Agent$new(
    runtime_chat(server),
    tools = list(tool),
    permissions = permissions_full(),
    fallback_chats = list(runtime_chat(backup))
  )
  expect_error(agent$run_sync("task"), class = "httr2_http_503")
  expect_identical(effects, 1L)
  expect_length(backup$requests(), 0L)
  expect_identical(agent$last_run()$usage$requests, 2L)
})

test_that("fallback retains the permission ceiling and unknown cost fails closed", {
  withr::local_options(ellmer_max_tries = 1)
  server <- local_runtime_server(list(
    runtime_failure(),
    runtime_reply(tool = "effect"),
    runtime_reply()
  ))
  effects <- 0L
  tool <- ellmer::tool(
    function() {
      effects <<- effects + 1L
      "changed"
    },
    name = "effect",
    description = "effect"
  )
  agent <- Agent$new(
    runtime_chat(server),
    tools = list(tool),
    permissions = Permissions(mode = "readonly", tool_denylist = "effect"),
    fallback_chats = list(runtime_chat(server))
  )
  suppressWarnings(agent$run_sync("task"))
  expect_identical(effects, 0L)

  # An HTTP refusal before output is unbilled, so fallback is tried even with
  # max_cost_usd; if the backup itself has unknown cost, the run fails closed.
  source <- local_runtime_server(list(runtime_failure()))
  backup <- local_runtime_server(list(runtime_reply()))
  limited <- Agent$new(
    runtime_chat(source),
    fallback_chats = list(runtime_chat(backup)),
    usage_limits = UsageLimits(max_cost_usd = 1)
  )
  result <- limited$run_sync("task")
  expect_identical(result$stop_reason, "cost_unavailable")
  expect_length(backup$requests(), 1L)

  # A connection drop before a response may have been billed, so it still fails
  # closed before trying a fallback when max_cost_usd is set.
  unavailable <- list(
    url = paste0("http://127.0.0.1:", httpuv::randomPort(), "/v1")
  )
  backup2 <- local_runtime_server(list(runtime_reply()))
  limited_drop <- Agent$new(
    runtime_chat(unavailable),
    fallback_chats = list(runtime_chat(backup2)),
    usage_limits = UsageLimits(max_cost_usd = 1)
  )
  result_drop <- limited_drop$run_sync("task")
  expect_identical(result_drop$stop_reason, "cost_unavailable")
  expect_length(backup2$requests(), 0L)
})

test_that("cancellation and application callback errors never trigger fallback", {
  server <- local_runtime_server(list(runtime_reply()))
  backup <- local_runtime_server(list(runtime_reply()))
  chat <- runtime_chat(server)
  agent <- Agent$new(chat, fallback_chats = list(runtime_chat(backup)))
  chat$on_request_start(function(turns) agent$interrupt())
  expect_identical(agent$run_sync("task")$stop_reason, "interrupted")
  expect_length(backup$requests(), 0L)
  broken <- runtime_chat(server)
  broken$on_request_start(function(turns) cli::cli_abort("application failure"))
  agent <- Agent$new(broken, fallback_chats = list(runtime_chat(backup)))
  expect_error(agent$run_sync("task"), "application failure")
  expect_length(runtime_events(agent, "request_error"), 0L)
  expect_match(
    conditionMessage(runtime_events(agent, "run_error")[[1]]$condition),
    "application failure"
  )
  expect_length(backup$requests(), 0L)
})

test_that("a partial stream is retained without switching or replaying it", {
  server <- local_runtime_server(list(runtime_reply("partial output")))
  backup <- local_runtime_server(list(runtime_reply("unexpected")))
  chat <- runtime_chat(server)
  original <- chat$stream_async
  rlang::env_binding_unlock(chat, "stream_async")
  # Fail the consumer connection after a real producer has yielded content.
  chat$stream_async <- function(
    ...,
    tool_mode = "concurrent",
    stream = "content",
    controller = NULL
  ) {
    incoming <- original(
      ...,
      tool_mode = tool_mode,
      stream = stream,
      controller = controller
    )
    coro::async_generator(function() {
      chunk <- coro::await(incoming())
      coro::yield(chunk)
      controller$cancel()
      coro::await(incoming())
      rlang::abort("fixture connection lost", class = "httr2_failure")
    })()
  }
  agent <- Agent$new(chat, fallback_chats = list(runtime_chat(backup)))
  expect_error(agent$run_sync("task"), "connection lost")
  expect_match(agent$last_run()$response, "partial output")
  expect_length(backup$requests(), 0L)
  expect_identical(agent$last_run()$stop_reason, "error")
})

test_that("observer removers follow the selected Chat and templates keep their callbacks", {
  withr::local_options(ellmer_max_tries = 1)
  server <- local_runtime_server(list(
    runtime_failure(),
    runtime_reply(tool = "effect"),
    runtime_reply(),
    runtime_reply(tool = "effect"),
    runtime_reply()
  ))
  template_calls <- 0L
  observer_calls <- 0L
  template <- runtime_chat(server)
  template$on_tool_request(function(request) {
    template_calls <<- template_calls + 1L
  })
  tool <- ellmer::tool(
    function() "done",
    name = "effect",
    description = "effect"
  )
  agent <- Agent$new(
    runtime_chat(server),
    tools = list(tool),
    permissions = permissions_full(),
    fallback_chats = list(template)
  )
  remove <- agent$on_tool_request(function(request) {
    observer_calls <<- observer_calls + 1L
  })
  agent$run_sync("task")
  remove()
  agent$run_sync("next task")
  expect_identical(observer_calls, 1L)
  expect_identical(template_calls, 2L)
})

test_that("synchronous fallback configuration failures cannot report completion", {
  withr::local_options(ellmer_max_tries = 1)
  server <- local_runtime_server(list(runtime_failure()))
  backup <- runtime_chat(server)
  rlang::env_binding_unlock(backup, "stream_async")
  backup$stream_async <- function(...) {
    cli::cli_abort("invalid backup configuration")
  }
  agent <- Agent$new(runtime_chat(server), fallback_chats = list(backup))
  expect_error(agent$run_sync("task"), "invalid backup configuration")
  expect_identical(agent$last_run()$stop_reason, "error")
  expect_false(agent$.__enclos_env__$private$run_active)
  expect_length(runtime_events(agent, "request_error"), 1L)
  expect_match(
    conditionMessage(runtime_events(agent, "run_error")[[1]]$condition),
    "invalid backup configuration"
  )
})

test_that("request-end callback errors are run failures regardless of callback order", {
  for (order in c("before", "after")) {
    server <- local_runtime_server(list(runtime_reply("response received")))
    backup <- local_runtime_server(list(runtime_reply("unexpected")))
    chat <- runtime_chat(server)
    callback <- function(turn) {
      rlang::abort(
        "application callback failed",
        class = "fixture_callback_error"
      )
    }
    if (order == "before") {
      chat$on_request_end(callback)
    }
    agent <- Agent$new(chat, fallback_chats = list(runtime_chat(backup)))
    if (order == "after") {
      agent$add_hook(HookMatcher(
        "SessionStart",
        function(...) {
          chat$on_request_end(callback)
          NULL
        },
        timeout = 0
      ))
    }
    expect_error(agent$run_sync("task"), class = "fixture_callback_error")
    expect_length(runtime_events(agent, "request_error"), 0L)
    # ellmer owns callback delivery order; verify the request actually ran
    # without requiring Deputy's end observer to precede the failing callback.
    expect_length(server$requests(), 1L)
    expect_s3_class(
      runtime_events(agent, "run_error")[[1]]$condition,
      "fixture_callback_error"
    )
    expect_identical(agent$last_run()$usage$requests, 1L)
    expect_identical(agent$last_run()$stop_reason, "error")
    expect_length(backup$requests(), 0L)
  }
})

test_that("automatic compaction uses its own summary failure policy", {
  withr::local_options(ellmer_max_tries = 1)
  source <- local_runtime_server(list(runtime_failure()))
  backup <- local_runtime_server(list(runtime_reply("unexpected")))
  chat <- runtime_chat(source, "primary")
  # Fix only the estimate so this boundary does not depend on a provider
  # tokenizer. Summary generation still uses the real ellmer HTTP transport.
  rlang::env_binding_unlock(chat, "token_count")
  chat$token_count <- function(...) 1000
  turns <- list(
    create_mock_user_turn("Earlier question"),
    create_mock_assistant_turn("Earlier answer"),
    create_mock_user_turn("Recent question"),
    create_mock_assistant_turn("Recent answer")
  )
  chat$set_turns(turns)
  agent <- Agent$new(
    chat,
    fallback_chats = list(runtime_chat(backup, "backup")),
    context_policy = ContextPolicy(max_tokens = 1)
  )
  expect_error(agent$run_sync("continue"), class = "deputy_compaction_error")
  expect_length(source$requests(), 1L)
  expect_length(backup$requests(), 0L)
  expect_identical(agent$get_turns(), turns)
  expect_identical(agent$get_model(), "primary")
  expect_identical(agent$last_run()$stop_reason, "error")
  expect_identical(agent$last_run()$usage$requests, 1L)
  expect_identical(runtime_events(agent, "run_error")[[1L]]$phase, "compaction")
})

test_that("HTTP failures in application callbacks do not become model failures", {
  for (phase in c("start", "end")) {
    for (order in c("before", "after")) {
      server <- local_runtime_server(list(runtime_reply("response received")))
      service <- local_runtime_server(list(runtime_failure()))
      backup <- local_runtime_server(list(runtime_reply("unexpected")))
      chat <- runtime_chat(server, "primary")
      callback <- function(turns = NULL, turn = NULL) {
        httr2::request(service$url) |>
          httr2::req_body_json(list(operation = "application callback")) |>
          httr2::req_perform()
      }
      register <- chat[[paste0("on_request_", phase)]]
      if (order == "before") {
        register(callback)
      }
      agent <- Agent$new(chat, fallback_chats = list(runtime_chat(backup)))
      if (order == "after") {
        agent$add_hook(HookMatcher(
          "SessionStart",
          function(...) {
            register(callback)
            NULL
          },
          timeout = 0
        ))
      }
      expect_error(agent$run_sync("task"), class = "httr2_http_503")
      expect_length(service$requests(), 1L)
      expect_length(server$requests(), if (phase == "start") 0L else 1L)
      expect_length(backup$requests(), 0L)
      expect_length(runtime_events(agent, "request_error"), 0L)
      expect_length(runtime_events(agent, "fallback"), 0L)
      expect_s3_class(
        runtime_events(agent, "run_error")[[1]]$condition,
        "httr2_http_503"
      )
      expect_identical(agent$get_model(), "primary")
      expect_identical(agent$last_run()$stop_reason, "error")
    }
  }
})

test_that("fallback argument errors support Deputy class handlers", {
  chat <- create_mock_chat()
  expect_error(Agent$new(chat, fallback_chats = TRUE), class = "deputy_error")
  expect_error(
    Agent$new(chat, fallback_chats = list(TRUE)),
    class = "deputy_error"
  )
  expect_error(
    Agent$new(chat, fallback_chats = list(chat)),
    class = "deputy_error"
  )
})

test_that("a real connection failure retains dispatch evidence for fallback", {
  withr::local_options(ellmer_max_tries = 1)
  backup <- local_runtime_server(list(runtime_reply("recovered")))
  unavailable <- list(
    url = paste0("http://127.0.0.1:", httpuv::randomPort(), "/v1")
  )
  agent <- Agent$new(
    runtime_chat(unavailable, "primary"),
    fallback_chats = list(runtime_chat(backup, "backup"))
  )
  expect_identical(trimws(agent$run_sync("task")$response), "recovered")
  expect_length(runtime_events(agent, "request_error"), 1L)
  expect_s3_class(
    runtime_events(agent, "request_error")[[1]]$condition,
    "httr2_failure"
  )
  expect_length(runtime_events(agent, "fallback"), 1L)
  expect_identical(agent$last_run()$usage$requests, 2L)
})

test_that("fallback works when max_cost_usd is set and the first chat returns 5xx/429 (#359)", {
  withr::local_options(ellmer_max_tries = 1)
  for (status in c(503L, 429L)) {
    source <- local_runtime_server(list(runtime_failure(status)))
    backup <- local_runtime_server(list(runtime_reply("answered by backup")))
    agent <- Agent$new(
      runtime_chat(source, "primary"),
      fallback_chats = list(runtime_chat(backup, "backup")),
      usage_limits = UsageLimits(max_cost_usd = 5),
      prices = list(
        primary = c(input = 1, output = 2),
        backup = c(input = 1, output = 2)
      )
    )
    result <- agent$run_sync("task")
    expect_identical(
      result$stop_reason,
      "complete",
      info = paste("HTTP", status)
    )
    expect_identical(trimws(result$response), "answered by backup")
    expect_identical(result$usage$requests, 2L)
    expect_true(is.finite(result$usage$cost_usd))
    expect_true(isTRUE(result$cost$complete))
    expect_length(runtime_events(agent, "fallback"), 1L)
    expect_length(backup$requests(), 1L)
  }
})

test_that("fallback_attempt_usage preserves prior priced cost on an unbilled HTTP failure (#359)", {
  source <- local_runtime_server(list(runtime_reply("first reply")))
  priced_agent <- Agent$new(
    runtime_chat(source, "primary"),
    usage_limits = UsageLimits(max_cost_usd = 5),
    prices = list(primary = c(input = 1000, output = 1000))
  )
  priv <- priced_agent$.__enclos_env__$private
  baseline <- agent_usage_snapshot(priv$.chat)
  first <- priced_agent$run_sync("first")
  expect_true(is.finite(first$usage$cost_usd) && first$usage$cost_usd > 0)

  # Simulate a second request in the same run failing with HTTP 429 before any
  # response is recorded: 1 completed priced request, 2 outer requests.
  priv$current_usage_baseline <- baseline
  priv$current_outer_requests <- 2L
  priv$current_external_usage <- AgentUsage()

  http_429 <- structure(
    list(message = "HTTP 429 Too Many Requests"),
    class = c(
      "httr2_http_429",
      "httr2_http",
      "httr2_error",
      "error",
      "condition"
    )
  )
  usage_429 <- fallback_attempt_usage(priv, http_429)
  expect_identical(usage_429$requests, 2L)
  expect_equal(usage_429$cost_usd, first$usage$cost_usd)
  expect_null(usage_limit_status(
    usage_429,
    UsageLimits(max_cost_usd = 5),
    require_followup = TRUE
  ))

  # A dropped connection still stays fail-closed (unknown cost).
  conn_err <- structure(
    list(message = "Connection reset"),
    class = c("httr2_failure", "httr2_error", "error", "condition")
  )
  usage_conn <- fallback_attempt_usage(priv, conn_err)
  expect_true(is.na(usage_conn$cost_usd))

  # An earlier unpriced completed request stays fail-closed even on HTTP 429.
  unpriced_source <- local_runtime_server(list(runtime_reply("unpriced reply")))
  unpriced_agent <- Agent$new(
    runtime_chat(unpriced_source, "unpriced-model"),
    usage_limits = UsageLimits(max_cost_usd = 5, on_unknown_cost = "continue")
  )
  unpriced_priv <- unpriced_agent$.__enclos_env__$private
  unpriced_baseline <- agent_usage_snapshot(unpriced_priv$.chat)
  unpriced_first <- unpriced_agent$run_sync("first")
  expect_true(is.na(unpriced_first$usage$cost_usd))

  unpriced_priv$current_usage_baseline <- unpriced_baseline
  unpriced_priv$current_outer_requests <- 2L
  unpriced_priv$current_external_usage <- AgentUsage()
  usage_unpriced <- fallback_attempt_usage(unpriced_priv, http_429)
  expect_true(is.na(usage_unpriced$cost_usd))
})

test_that("$initialize() resets fallback position after a fallback has been used (#363)", {
  withr::local_options(ellmer_max_tries = 1)
  source1 <- local_runtime_server(list(runtime_failure(503L)))
  backup1 <- local_runtime_server(list(runtime_reply("first backup")))
  agent <- Agent$new(
    runtime_chat(source1, "primary"),
    fallback_chats = list(runtime_chat(backup1, "backup"))
  )
  expect_identical(trimws(agent$run_sync("first")$response), "first backup")

  source2 <- local_runtime_server(list(runtime_failure(503L)))
  backup2 <- local_runtime_server(list(runtime_reply("second backup")))
  agent$initialize(
    runtime_chat(source2, "primary"),
    fallback_chats = list(runtime_chat(backup2, "backup"))
  )
  result <- agent$run_sync("second")
  expect_identical(result$stop_reason, "complete")
  expect_identical(trimws(result$response), "second backup")
  expect_length(backup2$requests(), 1L)
})

test_that("bare subagent model falls back to lead's current model after provider switch (#363)", {
  withr::local_options(ellmer_max_tries = 1)
  anthropic_down <- local_runtime_server(list(runtime_failure(503L)))
  openai_server <- local_runtime_server(list(
    runtime_reply(
      tool = "delegate_to_agent",
      arguments = list(agent_name = "helper", task = "check")
    ),
    runtime_reply("helper reply"),
    runtime_reply("lead final")
  ))
  primary <- ellmer::chat_anthropic(
    base_url = anthropic_down$url,
    model = "claude-sonnet-5-5",
    credentials = function() "fixture",
    echo = "none"
  )
  backup <- runtime_chat(openai_server, "openai-backup-model")
  helper <- agent_definition(
    name = "helper",
    description = "Helper agent",
    prompt = "Help.",
    model = "claude-haiku-5-5"
  )
  lead <- LeadAgent$new(
    primary,
    sub_agents = list(helper),
    fallback_chats = list(backup),
    permissions = permissions_full()
  )

  expect_warning(
    result <- lead$run_sync("delegate"),
    class = "deputy_subagent_model_fallback"
  )
  expect_identical(result$stop_reason, "complete")
  expect_identical(trimws(result$response), "lead final")
  models <- vapply(
    openai_server$requests(),
    function(req) req$body$model,
    character(1)
  )
  expect_identical(models, rep("openai-backup-model", 3L))
})

test_that("session saved after fallback strips foreign thinking when loaded on original provider (#381)", {
  withr::local_options(ellmer_max_tries = 1)
  claude_sse_reply <- paste0(
    'event: message_start\ndata: {"type":"message_start","message":{"id":"msg_1","type":"message","role":"assistant","model":"claude-sonnet-5-5","content":[],"stop_reason":null,"usage":{"input_tokens":10,"output_tokens":0}}}\n\n',
    'event: content_block_start\ndata: {"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":""}}\n\n',
    'event: content_block_delta\ndata: {"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"private claude thought"}}\n\n',
    'event: content_block_delta\ndata: {"type":"content_block_delta","index":0,"delta":{"type":"signature_delta","signature":"signed-1"}}\n\n',
    'event: content_block_stop\ndata: {"type":"content_block_stop","index":0}\n\n',
    'event: content_block_start\ndata: {"type":"content_block_start","index":1,"content_block":{"type":"text","text":""}}\n\n',
    'event: content_block_delta\ndata: {"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"claude answer"}}\n\n',
    'event: content_block_stop\ndata: {"type":"content_block_stop","index":1}\n\n',
    'event: message_delta\ndata: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":5}}\n\n',
    'event: message_stop\ndata: {"type":"message_stop"}\n\n'
  )
  openai_responses_sse <- paste0(
    'event: response.created\ndata: {"type":"response.created","response":{"id":"resp_1","model":"gpt-6.2-sol","status":"in_progress","output":[]}}\n\n',
    'event: response.output_item.added\ndata: {"type":"response.output_item.added","output_index":0,"item":{"id":"msg_1","type":"message","role":"assistant","status":"in_progress","content":[]}}\n\n',
    'event: response.content_part.added\ndata: {"type":"response.content_part.added","item_id":"msg_1","output_index":0,"content_index":0,"part":{"type":"output_text","text":""}}\n\n',
    'event: response.output_text.delta\ndata: {"type":"response.output_text.delta","item_id":"msg_1","output_index":0,"content_index":0,"delta":"openai follow-up"}\n\n',
    'event: response.output_text.done\ndata: {"type":"response.output_text.done","item_id":"msg_1","output_index":0,"content_index":0,"text":"openai follow-up"}\n\n',
    'event: response.completed\ndata: {"type":"response.completed","response":{"id":"resp_1","model":"gpt-6.2-sol","status":"completed","output":[{"id":"msg_1","type":"message","role":"assistant","status":"completed","content":[{"type":"output_text","text":"openai follow-up"}]}],"usage":{"input_tokens":15,"output_tokens":5,"input_tokens_details":{"cached_tokens":0}}}}\n\n'
  )

  openai_server <- local_runtime_server(list(
    runtime_failure(503L),
    list(
      status = 200L,
      headers = list("Content-Type" = "text/event-stream"),
      body = openai_responses_sse
    ),
    list(
      status = 200L,
      headers = list("Content-Type" = "text/event-stream"),
      body = openai_responses_sse
    )
  ))
  claude_server <- local_runtime_server(list(
    list(
      status = 200L,
      headers = list("Content-Type" = "text/event-stream"),
      body = claude_sse_reply
    )
  ))

  make_openai <- function() {
    ellmer::chat_openai(
      base_url = openai_server$url,
      model = "gpt-6.2-sol",
      credentials = function() "fixture",
      echo = "none"
    )
  }
  make_claude <- function() {
    ellmer::chat_anthropic(
      base_url = claude_server$url,
      model = "claude-sonnet-5-5",
      credentials = function() "fixture",
      echo = "none"
    )
  }

  agent <- Agent$new(make_openai(), fallback_chats = list(make_claude()))
  first <- agent$run_sync("first question")
  expect_identical(first$stop_reason, "complete")
  expect_identical(trimws(first$response), "claude answer")

  session_path <- withr::local_tempfile(fileext = ".rds")
  suppressMessages(agent$save_session(session_path))

  # Reload into a fresh OpenAI agent: Claude thinking must be stripped.
  reloaded <- Agent$new(make_openai(), fallback_chats = list(make_claude()))
  suppressMessages(reloaded$load_session(session_path))
  second <- reloaded$run_sync("follow up")
  expect_identical(second$stop_reason, "complete")
  req_body <- openai_server$requests()[[2L]]$body
  req_json <- as.character(jsonlite::toJSON(req_body, auto_unbox = TRUE))
  expect_false(grepl("signed-1", req_json, fixed = TRUE))
  expect_false(grepl("private claude thought", req_json, fixed = TRUE))

  # Legacy session without provider_identity also strips foreign thinking.
  legacy <- readRDS(session_path)
  legacy$metadata$provider_identity <- NULL
  legacy$metadata$provider <- list(name = "OpenAI", model = "gpt-6.2-sol")
  legacy_path <- withr::local_tempfile(fileext = ".rds")
  saveRDS(legacy, legacy_path)

  reloaded_legacy <- Agent$new(make_openai())
  suppressMessages(reloaded_legacy$load_session(legacy_path))
  third <- reloaded_legacy$run_sync("legacy follow up")
  expect_identical(third$stop_reason, "complete")
  legacy_json <- as.character(jsonlite::toJSON(
    openai_server$requests()[[3L]]$body,
    auto_unbox = TRUE
  ))
  expect_false(grepl("signed-1", legacy_json, fixed = TRUE))

  # Reverse direction: OpenAI reasoning saved and loaded into Claude must not
  # leak as <thinking> text.
  openai_agent <- Agent$new(make_openai())
  openai_agent$set_turns(list(
    ellmer::UserTurn("q"),
    ellmer::AssistantTurn(list(
      ellmer::ContentThinking(
        thinking = "openai secret",
        extra = list(type = "reasoning", id = "rs_1")
      ),
      ellmer::ContentText("openai answer")
    ))
  ))
  reverse_path <- withr::local_tempfile(fileext = ".rds")
  suppressMessages(openai_agent$save_session(reverse_path))

  claude_loaded <- Agent$new(make_claude())
  suppressMessages(claude_loaded$load_session(reverse_path))
  has_thinking <- any(vapply(
    claude_loaded$get_turns()[[2L]]@contents,
    inherits,
    logical(1),
    what = "ellmer::ContentThinking"
  ))
  expect_false(has_thinking)
})
