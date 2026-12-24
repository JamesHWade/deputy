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

  source <- local_runtime_server(list(runtime_failure()))
  backup <- local_runtime_server(list(runtime_reply()))
  limited <- Agent$new(
    runtime_chat(source),
    fallback_chats = list(runtime_chat(backup)),
    usage_limits = UsageLimits(max_cost_usd = 1)
  )
  result <- limited$run_sync("task")
  expect_identical(result$stop_reason, "cost_unavailable")
  expect_length(backup$requests(), 0L)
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

test_that("a fallback model isn't sent another model's reasoning", {
  withr::local_options(ellmer_max_tries = 1)
  for (formats in list(
    c("claude", "openai"),
    c("openai", "claude"),
    c("claude", "gemini")
  )) {
    down <- local_wire_model(
      formats[[1]],
      list("First answer.", runtime_failure())
    )
    up <- local_wire_model(
      formats[[2]],
      list("Second answer.", "Third answer.")
    )
    agent <- Agent$new(down$chat(), fallback_chats = list(up$chat()))
    agent$run_sync("One")
    expect_identical(trimws(agent$run_sync("Two")$response), "Second answer.")
    first <- wire_json(up$bodies()[[1]])
    expect_match(first, "First answer.", fixed = TRUE)
    expect_no_match(first, "Reasoning 1|signed-1|thinking>")
    # Its own reasoning goes with its next request.
    agent$run_sync("Three")
    expect_only_grows(up$bodies(), 2L)
  }
})

test_that("a fallback keeps track of turns when one held only reasoning", {
  withr::local_options(ellmer_max_tries = 1)
  down <- local_wire_model("claude", list(runtime_failure()))
  up <- local_wire_model("openai", list("An answer."))
  agent <- Agent$new(
    down$chat(),
    fallback_chats = list(up$chat()),
    notes = function(content) {
      inherits(content, "ellmer::ContentImageRemote")
    }
  )
  agent$set_turns(list(
    ellmer::UserTurn(list(ellmer::ContentText("First"))),
    ellmer::AssistantTurn(list(ellmer::ContentThinking("stopped thinking"))),
    ellmer::UserTurn(list(ellmer::ContentText("Second"))),
    ellmer::AssistantTurn(list(ellmer::ContentText("Before.")))
  ))
  agent$add_note(4, ellmer::content_image_url("https://example.org/note.png"))

  result <- agent$run_sync("Third")
  expect_identical(trimws(result$response), "An answer.")
  turns <- agent$get_turns()
  expect_length(turns, 5L)
  expect_identical(turns[[3]]@contents[[1]]@text, "Before.")
  expect_identical(
    turns[[3]]@contents[[2]]@url,
    "https://example.org/note.png"
  )
})
