test_that("ellmer sends the schema and converts data through the governed API", {
  server <- local_runtime_server(list(runtime_reply(
    '{"status":"ok"}',
    stream = FALSE
  )))
  agent <- Agent$new(runtime_chat(server))
  type <- ellmer::type_from_schema(
    '{"type":"object","properties":{"status":{"type":"string"}},"required":["status"],"additionalProperties":false}'
  )
  expect_identical(
    agent$chat_structured("extract", type = type),
    list(status = "ok")
  )
  request <- server$requests()[[1]]$body
  expect_identical(request$response_format$type, "json_schema")
  expect_identical(
    request$response_format$json_schema$schema$properties$status$type,
    "string"
  )
  expect_null(request$tools)
  expect_identical(agent$last_run()$usage$requests, 1L)
  expect_length(runtime_events(agent, "structured_attempt"), 1L)
})

test_that("tool work, extraction, and corrections share one run without replay", {
  server <- local_runtime_server(list(
    runtime_reply(tool = "effect"),
    runtime_reply("work complete"),
    runtime_reply('{"count":0}', stream = FALSE),
    runtime_reply('{"count":1}', stream = FALSE)
  ))
  effects <- 0L
  tool <- ellmer::tool(
    function() {
      effects <<- effects + 1L
      "written"
    },
    name = "effect",
    description = "Perform effect"
  )
  agent <- Agent$new(
    runtime_chat(server),
    tools = list(tool),
    permissions = permissions_full()
  )
  starts <- 0L
  agent$add_hook(HookMatcher(
    "SessionStart",
    function(...) {
      starts <<- starts + 1L
      NULL
    },
    timeout = 0
  ))
  result <- agent$run_sync(
    "perform the task",
    type = ellmer::type_object(count = ellmer::type_integer()),
    validate = function(x) if (x$count == 1L) TRUE else "count must equal 1",
    max_corrections = 1
  )
  expect_identical(result$structured_output, list(count = 1L))
  expect_identical(trimws(result$response), "work complete")
  expect_identical(result$stop_reason, "complete")
  expect_identical(effects, 1L)
  expect_identical(starts, 1L)
  expect_identical(result$usage$requests, 4L)
  requests <- lapply(server$requests(), `[[`, "body")
  expect_length(requests[[1]]$tools, 2L)
  expect_null(requests[[3]]$tools)
  expect_null(requests[[4]]$tools)
  attempts <- runtime_events(agent, "structured_attempt")
  expect_identical(
    vapply(attempts, function(event) event@data$valid, logical(1)),
    c(FALSE, TRUE)
  )
  expect_identical(attempts[[1]]$value, list(count = 0L))
  expect_identical(
    unique(vapply(
      result$events,
      function(event) event@data$run_id,
      character(1)
    )),
    result$run_id
  )
})

test_that("corrections stop at finite attempt and shared request limits", {
  server <- local_runtime_server(list(runtime_reply(
    '{"count":0}',
    stream = FALSE
  )))
  agent <- Agent$new(
    runtime_chat(server),
    usage_limits = UsageLimits(max_requests = 2)
  )
  type <- ellmer::type_object(count = ellmer::type_integer())
  expect_error(
    agent$chat_structured(
      "extract",
      type = type,
      validate = function(x) FALSE,
      max_corrections = 1
    ),
    class = "deputy_structured_output_invalid"
  )
  expect_length(server$requests(), 2L)
  expect_identical(agent$last_run()$stop_reason, "error")
  expect_identical(agent$last_run()$usage$requests, 2L)
  expect_null(agent$chat_structured(
    "extract",
    type = type,
    validate = function(x) FALSE,
    max_corrections = 5
  ))
  expect_length(server$requests(), 4L)
  expect_identical(agent$last_run()$stop_reason, "request_limit")
  expect_false(agent$.__enclos_env__$private$run_active)
})

test_that("unavailable validators and cancellation do not initiate correction", {
  server <- local_runtime_server(list(runtime_reply(
    '{"count":0}',
    stream = FALSE
  )))
  agent <- Agent$new(runtime_chat(server))
  type <- ellmer::type_object(count = ellmer::type_integer())
  expect_error(
    agent$chat_structured(
      "extract",
      type = type,
      validate = function(x) NA,
      max_corrections = 5
    ),
    class = "deputy_validation_unavailable"
  )
  expect_length(server$requests(), 1L)
  expect_length(runtime_events(agent, "request_error"), 0L)
  expect_s3_class(
    runtime_events(agent, "run_error")[[1]]$condition,
    "deputy_validation_unavailable"
  )
  agent$chat_structured(
    "extract",
    type = type,
    validate = function(x) {
      agent$interrupt()
      FALSE
    },
    max_corrections = 5
  )
  expect_length(server$requests(), 2L)
  expect_identical(agent$last_run()$stop_reason, "interrupted")
})

test_that("invalid JSON has bounded evidence and terminal provider errors are not corrections", {
  server <- local_runtime_server(list(
    runtime_reply('{"count":', stream = FALSE),
    runtime_reply('{"count":1}', stream = FALSE)
  ))
  agent <- Agent$new(runtime_chat(server))
  type <- ellmer::type_object(count = ellmer::type_integer())
  expect_identical(
    agent$chat_structured("extract", type = type, max_corrections = 1),
    list(count = 1L)
  )
  expect_length(runtime_events(agent, "structured_attempt"), 2L)
  server2 <- local_runtime_server(list(runtime_failure(401L)))
  agent2 <- Agent$new(runtime_chat(server2))
  expect_error(
    agent2$chat_structured("extract", type = type, max_corrections = 5),
    class = "httr2_http_401"
  )
  expect_length(server2$requests(), 1L)
  expect_length(runtime_events(agent2, "request_error"), 1L)
})

test_that("structured streams reuse ellmer native support", {
  server <- local_runtime_server(list(runtime_reply('{"count":1}')))
  agent <- Agent$new(runtime_chat(server))
  chunks <- coro::collect(agent$stream(
    "extract",
    type = ellmer::type_object(count = ellmer::type_integer()),
    stream = "content"
  ))
  expect_true(all(vapply(chunks, inherits, logical(1), "ellmer::Content")))
  expect_s3_class(agent$get_turns()[[2]]@contents[[1]], "ellmer::ContentJson")
  expect_null(server$requests()[[1]]$body$tools)
  expect_identical(agent$last_run()$usage$requests, 1L)
})

test_that("ellmer's schema-tool fallback is governed without invoking ordinary tools", {
  response <- list(
    status = 200L,
    headers = list("Content-Type" = "application/json"),
    body = '{"id":"msg_fixture","type":"message","role":"assistant","model":"claude-3-5-haiku-20241022","content":[{"type":"tool_use","id":"toolu_fixture","name":"_structured_tool_call","input":{"data":{"count":1}}}],"stop_reason":"tool_use","usage":{"input_tokens":10,"output_tokens":5}}'
  )
  server <- local_runtime_server(list(response))
  chat <- ellmer::chat_anthropic(
    base_url = server$url,
    model = "claude-3-5-haiku-20241022",
    credentials = function() "fixture",
    echo = "none"
  )
  effects <- 0L
  tool <- ellmer::tool(
    function() {
      effects <<- effects + 1L
    },
    name = "effect",
    description = "effect"
  )
  agent <- Agent$new(chat, tools = list(tool))
  value <- agent$chat_structured(
    "extract",
    type = ellmer::type_object(count = ellmer::type_integer())
  )
  expect_identical(value, list(count = 1L))
  request <- server$requests()[[1]]$body
  expect_identical(request$tools[[1]]$name, "_structured_tool_call")
  expect_length(request$tools, 1L)
  expect_identical(effects, 0L)
  expect_identical(agent$last_run()$usage$requests, 1L)
})

test_that("truncated structured responses are terminal and budget errors retain results", {
  server <- local_runtime_server(list(runtime_reply(
    '{"count":',
    stream = FALSE,
    finish = "length"
  )))
  agent <- Agent$new(runtime_chat(server))
  type <- ellmer::type_object(count = ellmer::type_integer())
  expect_error(
    agent$chat_structured("extract", type = type, max_corrections = 2),
    "truncated"
  )
  expect_length(server$requests(), 1L)
  expect_identical(agent$last_run()$stop_reason, "error")
  limited <- Agent$new(
    runtime_chat(server),
    usage_limits = UsageLimits(max_requests = 0, on_exceed = "error")
  )
  expect_error(
    limited$chat_structured("extract", type = type),
    class = "deputy_request_limit"
  )
  expect_identical(limited$last_run()$stop_reason, "request_limit")
  expect_identical(limited$last_run()$usage$requests, 0L)
})

test_that("a failed extraction retains its original condition after completed task work", {
  server <- local_runtime_server(list(
    runtime_reply("work complete"),
    runtime_failure(401L)
  ))
  agent <- Agent$new(runtime_chat(server))
  expect_error(
    agent$run_sync(
      "task",
      type = ellmer::type_object(count = ellmer::type_integer()),
      max_corrections = 5
    ),
    class = "httr2_http_401"
  )
  expect_identical(trimws(agent$last_run()$response), "work complete")
  expect_identical(agent$last_run()$stop_reason, "error")
  expect_identical(agent$last_run()$usage$requests, 2L)
  expect_length(runtime_events(agent, "request_error"), 1L)
  expect_s3_class(
    runtime_events(agent, "request_error")[[1]]$condition,
    "httr2_http_401"
  )
  expect_length(server$requests(), 2L)
})

test_that("an incomplete tool call prevents post-task extraction", {
  mock <- create_content_stream_chat()
  request <- ellmer::ContentToolRequest(
    id = "unfinished-tool",
    name = "read_file",
    arguments = list(path = "input.txt"),
    tool = mock$tool
  )
  mock$chat$stream_async <- function(...) {
    coro::async_generator(function() {
      mock$state$on_tool_request(request)
      coro::yield(request)
      # The producer ends without delivering this tool's result.
    })()
  }
  extractions <- 0L
  mock$chat$chat_structured_async <- function(...) {
    extractions <<- extractions + 1L
    promises::promise_resolve(list(status = "unexpected"))
  }
  agent <- Agent$new(mock$chat, tools = list(mock$tool))
  result <- agent$run_sync(
    "read the input",
    type = ellmer::type_object(status = ellmer::type_string())
  )
  expect_identical(result$stop_reason, "provider_error")
  expect_null(result$structured_output)
  expect_identical(extractions, 0L)
  expect_identical(result$usage$requests, 1L)
  expect_length(runtime_events(agent, "structured_attempt"), 0L)
  expect_identical(agent$last_run()$stop_reason, "provider_error")
})

test_that("application validation failures retain successful request evidence", {
  for (mode in c("direct", "extraction")) {
    responses <- list(runtime_reply('{"count":0}', stream = FALSE))
    if (mode == "extraction") {
      responses <- c(list(runtime_reply("task complete")), responses)
    }
    server <- local_runtime_server(responses)
    agent <- Agent$new(runtime_chat(server))
    run <- if (mode == "direct") agent$chat_structured else agent$run_sync
    expect_error(
      run(
        "task",
        type = ellmer::type_object(count = ellmer::type_integer()),
        validate = function(x) FALSE
      ),
      class = "deputy_structured_output_invalid"
    )
    expect_length(runtime_events(agent, "request_end"), length(responses))
    expect_length(runtime_events(agent, "request_error"), 0L)
    expect_false(runtime_events(agent, "structured_attempt")[[1]]$valid)
    expect_s3_class(
      runtime_events(agent, "run_error")[[1]]$condition,
      "deputy_structured_output_invalid"
    )
    expect_identical(agent$last_run()$stop_reason, "error")
  }
})

test_that("recovered structured dispatch errors do not become run failures", {
  server <- local_runtime_server(list(
    runtime_failure(),
    runtime_reply('{"count":1}', stream = FALSE)
  ))
  agent <- Agent$new(
    runtime_chat(server, "primary"),
    fallback_chats = list(runtime_chat(server, "backup"))
  )
  expect_identical(
    agent$chat_structured(
      "extract",
      type = ellmer::type_object(count = ellmer::type_integer())
    ),
    list(count = 1L)
  )
  expect_length(runtime_events(agent, "request_error"), 1L)
  expect_length(runtime_events(agent, "request_end"), 1L)
  expect_length(runtime_events(agent, "run_error"), 0L)
  expect_identical(agent$last_run()$usage$requests, 2L)
  expect_identical(agent$last_run()$stop_reason, "complete")
})

test_that("post-response structured application errors are terminal", {
  for (mode in c("direct", "extraction")) {
    responses <- list(runtime_reply('{"count":1}', stream = FALSE))
    if (mode == "extraction") {
      responses <- c(list(runtime_reply("task complete")), responses)
    }
    server <- local_runtime_server(responses)
    backup <- local_runtime_server(list(runtime_reply("unexpected")))
    chat <- runtime_chat(server)
    original <- chat$chat_structured_async
    # ellmer 0.5.0 bypasses request callbacks for structured values. Compose
    # a post-response application callback with its real public producer.
    failure <- rlang::error_cnd(
      "fixture_callback_error",
      message = "callback failed"
    )
    rlang::env_binding_unlock(chat, "chat_structured_async")
    chat$chat_structured_async <- function(...) {
      promises::then(original(...), function(value) rlang::cnd_signal(failure))
    }
    agent <- Agent$new(chat, fallback_chats = list(runtime_chat(backup)))
    run <- if (mode == "direct") agent$chat_structured else agent$run_sync
    caught <- expect_error(
      run(
        "task",
        type = ellmer::type_object(count = ellmer::type_integer()),
        max_corrections = 3
      ),
      class = "fixture_callback_error"
    )
    expect_length(server$requests(), length(responses))
    expect_length(backup$requests(), 0L)
    expect_length(runtime_events(agent, "structured_attempt"), 0L)
    expect_length(runtime_events(agent, "request_error"), 0L)
    expect_identical(runtime_events(agent, "run_error")[[1]]$condition, caught)
    expect_identical(agent$last_run()$stop_reason, "error")
    expect_null(agent$last_run()$structured_output)
  }
})

test_that("structured argument errors support Deputy class handlers", {
  agent <- Agent$new(create_mock_chat())
  expect_error(
    agent$run_sync("task", validate = identity),
    class = "deputy_error"
  )
  expect_error(
    agent$chat_structured("task", type = TRUE),
    class = "deputy_error"
  )
  type <- ellmer::type_object(count = ellmer::type_integer())
  expect_error(
    agent$chat_structured("task", type = type, validate = TRUE),
    class = "deputy_error"
  )
  expect_error(
    agent$chat_structured("task", type = type, max_corrections = Inf),
    class = "deputy_error"
  )
})

# A Chat on Anthropic's own address whose requests go to a fixture server.
direct_claude_chat <- function(
  server,
  model = "claude-opus-5-6",
  .local_envir = parent.frame()
) {
  address <- "https://api.anthropic.com/v1"
  httr2::local_mocked_responses(
    function(req) {
      req$url <- sub(address, server$url, req$url, fixed = TRUE)
      if (isTRUE(req$body$data$stream)) {
        httr2::req_perform_connection(req, mock = NULL)
      } else {
        httr2::req_perform(req, mock = NULL)
      }
    },
    env = .local_envir
  )
  ellmer::chat_anthropic(
    base_url = address,
    model = model,
    credentials = function() "fixture",
    echo = "none"
  )
}

claude_reply <- function(content) {
  list(
    status = 200L,
    headers = list("Content-Type" = "application/json"),
    body = as.character(jsonlite::toJSON(
      list(
        id = "msg_fixture",
        type = "message",
        role = "assistant",
        model = "claude-fixture",
        content = list(content),
        stop_reason = "end_turn",
        usage = list(input_tokens = 10, output_tokens = 5)
      ),
      auto_unbox = TRUE
    ))
  )
}

open_type <- function() {
  ellmer::TypeObject(
    properties = list(sample = ellmer::type_string()),
    additional_properties = TRUE,
    required = TRUE
  )
}

test_that("a type Claude can't return stops every kind of run before it sends anything", {
  server <- local_runtime_server(list(runtime_failure(400L)))
  agent <- Agent$new(direct_claude_chat(server))
  hooks <- character()
  for (event in c("SessionStart", "UserPromptSubmit", "Stop", "SessionEnd")) {
    agent$add_hook(HookMatcher(event, function(...) {
      hooks <<- c(hooks, event)
      NULL
    }))
  }
  type <- open_type()
  runs <- list(
    run = function() coro::collect(agent$run("measure", type = type)),
    run_sync = function() agent$run_sync("measure", type = type),
    run_async = function() agent$run_async("measure", type = type),
    chat_structured = function() agent$chat_structured("measure", type = type),
    chat_structured_async = function() {
      agent$chat_structured_async("measure", type = type)
    },
    stream = function() coro::collect(agent$stream("measure", type = type)),
    stream_async = function() agent$stream_async("measure", type = type)
  )
  for (name in names(runs)) {
    expect_error(
      runs[[name]](),
      "allows properties it doesn't list.*claude-opus-5-6.*name and value pairs",
      class = "deputy_error",
      info = name
    )
  }
  expect_length(server$requests(), 0L)
  expect_identical(hooks, character())
  expect_null(agent$last_run())
})

test_that("the array the error suggests works on the same agent", {
  server <- local_runtime_server(list(claude_reply(list(
    type = "text",
    text = '[{"name":"ph","value":"7.1"}]'
  ))))
  agent <- Agent$new(direct_claude_chat(server))
  expect_error(
    agent$chat_structured("measure", type = open_type()),
    "name and value pairs"
  )
  value <- agent$chat_structured(
    "measure",
    type = ellmer::type_array(ellmer::type_object(
      name = ellmer::type_string(),
      value = ellmer::type_string()
    ))
  )
  expect_identical(as.list(value), list(name = "ph", value = "7.1"))
  request <- server$requests()[[1]]$body
  expect_identical(request$output_config$format$type, "json_schema")
  expect_null(request$tool_choice)
})

test_that("unlisted properties count wherever the type allows them", {
  server <- local_runtime_server(list(claude_reply(list(
    type = "text",
    text = "{}"
  ))))
  agent <- Agent$new(direct_claude_chat(server))
  schema <- function(text) ellmer::type_from_schema(text = text)
  refused <- list(
    nested = ellmer::type_object(inner = open_type()),
    items = ellmer::type_array(open_type()),
    deep = ellmer::type_object(
      inner = ellmer::type_array(ellmer::type_object(last = open_type()))
    ),
    schema = schema('{"type":"object","additionalProperties":true}'),
    schema_typed = schema(
      '{"type":"object","additionalProperties":{"type":"string"}}'
    ),
    schema_nested = schema(
      '{"type":"object","additionalProperties":false,"properties":{"a":{"type":"array","items":{"type":"object","additionalProperties":true}}}}'
    ),
    schema_definition = schema(
      '{"$defs":{"a":{"type":"object","additionalProperties":true}},"$ref":"#/$defs/a"}'
    )
  )
  for (name in names(refused)) {
    expect_error(
      agent$chat_structured("measure", type = refused[[name]]),
      "allows properties it doesn't list",
      info = name
    )
  }
  expect_length(server$requests(), 0L)

  # A property can itself be named "additionalProperties".
  agent$chat_structured(
    "measure",
    type = schema(
      '{"type":"object","additionalProperties":false,"properties":{"additionalProperties":{"type":"string"}}}'
    )
  )
  expect_length(server$requests(), 1L)
})

test_that("only Claude models that refuse forced tool calls refuse the type", {
  # Documented, then versions that follow the same families.
  refusing <- c(
    "claude-fable-5-1",
    "claude-fable-5-2",
    "claude-mythos-5-1",
    "claude-mythos-5-2",
    "claude-opus-5-5",
    "claude-opus-5-6",
    "claude-sonnet-5-5",
    "claude-sonnet-5-6",
    "claude-opus-5-5-20261001",
    "claude-opus-5-7",
    "claude-sonnet-6",
    "claude-opus-10-1"
  )
  server <- local_runtime_server(list(claude_reply(list(
    type = "tool_use",
    id = "toolu_fixture",
    name = "_structured_tool_call",
    input = list(data = list(sample = "a", ph = 7.1))
  ))))
  for (model in refusing) {
    agent <- Agent$new(direct_claude_chat(server, model))
    expect_error(
      agent$chat_structured("measure", type = open_type()),
      model,
      class = "deputy_error"
    )
  }
  expect_length(server$requests(), 0L)

  accepting <- c(
    "claude-fable-5",
    "claude-mythos-preview",
    "claude-opus-5",
    "claude-sonnet-5",
    "claude-sonnet-5-20260601",
    "claude-haiku-5-5",
    "claude-opus-4-8",
    "claude-haiku-4-5-20251001",
    "claude-3-5-haiku-20241022"
  )
  for (model in accepting) {
    agent <- Agent$new(direct_claude_chat(server, model))
    expect_identical(
      agent$chat_structured("measure", type = open_type()),
      list(sample = "a", ph = 7.1),
      info = model
    )
  }
  requests <- server$requests()
  expect_length(requests, length(accepting))
  for (request in requests) {
    expect_identical(request$body$tool_choice$type, "tool")
  }
})

test_that("a gateway serving the same Claude model still gets the request", {
  server <- local_runtime_server(list(claude_reply(list(
    type = "tool_use",
    id = "toolu_fixture",
    name = "_structured_tool_call",
    input = list(data = list(sample = "a", ph = 7.1))
  ))))
  agent <- Agent$new(ellmer::chat_anthropic(
    base_url = server$url,
    model = "claude-opus-5-6",
    credentials = function() "fixture",
    echo = "none"
  ))
  expect_identical(
    agent$chat_structured("measure", type = open_type()),
    list(sample = "a", ph = 7.1)
  )
  expect_length(server$requests(), 1L)
})

test_that("OpenAI, Gemini, Vertex and strict providers refuse open types before the first request (#347)", {
  server <- local_runtime_server(list(runtime_reply(
    '{"sample":"a","ph":7.1}',
    stream = FALSE
  )))
  refusing_chats <- list(
    openai = ellmer::chat_openai(
      base_url = server$url,
      model = "gpt-6.2-sol",
      credentials = function() "fixture",
      echo = "none"
    ),
    gemini = ellmer::chat_google_gemini(
      base_url = server$url,
      model = "gemini-4-neon",
      credentials = function() "fixture",
      echo = "none"
    ),
    vertex = ellmer::Chat$new(
      provider = get(
        "ProviderGoogleGenerateContent",
        envir = asNamespace("ellmer")
      )(
        name = "Google/Vertex",
        base_url = server$url
      ),
      model = ellmer::Model(name = "gemini-4-neon")
    ),
    strict_compat = ellmer::chat_openai_compatible(
      base_url = server$url,
      model = "strict-model",
      credentials = function() "fixture",
      strict = TRUE,
      echo = "none"
    )
  )

  for (name in names(refusing_chats)) {
    agent <- Agent$new(refusing_chats[[name]])
    expect_error(
      agent$run_sync("measure", type = open_type()),
      "allows properties it doesn't list.*name and value pairs",
      class = "deputy_error",
      info = name
    )
    expect_error(
      agent$chat_structured("measure", type = open_type()),
      "allows properties it doesn't list.*name and value pairs",
      class = "deputy_error",
      info = paste(name, "chat_structured")
    )
  }
  expect_length(server$requests(), 0L)

  # Ollama also refuses open types.
  ollama_provider <- get("ProviderOllama", envir = asNamespace("ellmer"))(
    name = "Ollama",
    base_url = server$url
  )
  ollama_chat <- ellmer::Chat$new(
    provider = ollama_provider,
    model = ellmer::Model(name = "llama3.2")
  )
  expect_error(
    Agent$new(ollama_chat)$run_sync("measure", type = open_type()),
    "allows properties it doesn't list.*llama3.2.*name and value pairs",
    class = "deputy_error"
  )
  expect_length(server$requests(), 0L)

  # Non-strict OpenAI-compatible servers still accept open types.
  compat_agent <- Agent$new(ellmer::chat_openai_compatible(
    base_url = server$url,
    model = "compat-model",
    credentials = function() "fixture",
    echo = "none"
  ))
  expect_identical(
    compat_agent$chat_structured("measure", type = open_type()),
    list(sample = "a", ph = 7.1)
  )
  expect_length(server$requests(), 1L)
})
