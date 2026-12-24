# A Claude reply for a request, as a stream or as JSON.
claude_reply <- function(text = "done", tool = NULL, arguments = list()) {
  block <- if (is.null(tool)) {
    list(type = "text", text = "")
  } else {
    list(
      type = "tool_use",
      id = "toolu_fixture",
      name = tool,
      input = structure(list(), names = character())
    )
  }
  delta <- if (is.null(tool)) {
    list(type = "text_delta", text = text)
  } else {
    list(
      type = "input_json_delta",
      partial_json = as.character(jsonlite::toJSON(
        arguments,
        auto_unbox = TRUE
      ))
    )
  }
  usage <- list(input_tokens = 10, output_tokens = 5)
  events <- list(
    list(
      type = "message_start",
      message = list(
        id = "msg_fixture",
        type = "message",
        role = "assistant",
        model = "claude-test",
        content = list(),
        usage = usage
      )
    ),
    list(type = "content_block_start", index = 0L, content_block = block),
    list(type = "content_block_delta", index = 0L, delta = delta),
    list(type = "content_block_stop", index = 0L),
    list(
      type = "message_delta",
      delta = list(
        stop_reason = if (is.null(tool)) "end_turn" else "tool_use"
      ),
      usage = usage
    ),
    list(type = "message_stop")
  )
  lines <- vapply(
    events,
    function(event) {
      json <- jsonlite::toJSON(event, auto_unbox = TRUE, null = "null")
      paste0("event: ", event$type, "\ndata: ", json, "\n\n")
    },
    character(1)
  )
  list(
    status = 200L,
    headers = list("Content-Type" = "text/event-stream"),
    body = paste0(lines, collapse = "")
  )
}

claude_chat <- function(server, ...) {
  ellmer::chat_anthropic(
    base_url = server$url,
    credentials = function() "host-key",
    model = "claude-lead",
    echo = "none",
    ...
  )
}

# The model requests a server received, without token counts.
model_requests <- function(server, model) {
  Filter(
    function(request) {
      isTRUE(request$body$stream) && identical(request$body$model, model)
    },
    server$requests()
  )
}

subagent_on <- function(model, ...) {
  agent_definition("helper", "Helps", "You help.", model = model, ...)
}

key <- function() "host-key"

test_that("a subagent on the lead's provider keeps its connection and account settings", {
  withr::local_options(rlib_warning_verbosity = "verbose")
  # Where a chat goes when nothing says otherwise: a stand-in for the
  # provider's public API.
  public <- local_runtime_server(list(claude_reply("from the public API")))
  withr::local_envvar(
    ANTHROPIC_BASE_URL = public$url,
    ANTHROPIC_API_KEY = "environment-key"
  )
  delegate <- claude_reply(
    tool = "delegate_to_agent",
    arguments = list(agent_name = "helper", task = "Check it")
  )
  answer <- claude_reply("answered")
  gateway <- local_runtime_server(function(request, count) {
    last <- request$messages[[length(request$messages)]]$content[[1]]
    if (request$model == "claude-lead" && last$type == "text") {
      delegate
    } else {
      answer
    }
  })
  lead <- LeadAgent$new(
    claude_chat(
      gateway,
      params = ellmer::params(max_tokens = 999, inference_geo = "us"),
      api_headers = c(`x-team` = "research"),
      api_args = list(
        metadata = list(user_id = "person-1"),
        thinking = list(type = "adaptive")
      )
    ),
    sub_agents = list(subagent_on(
      "anthropic/claude-small",
      params = ellmer::params(max_tokens = 50)
    ))
  )

  expect_warning(
    result <- lead$run_sync("Start"),
    "thinking",
    class = "deputy_settings_left_out"
  )
  expect_identical(result$stop_reason, "complete")
  suppressWarnings(lead$parallel_delegate(c(helper = "Check it")))

  expect_length(public$requests(), 0L)
  requests <- model_requests(gateway, "claude-small")
  expect_length(requests, 2L)
  for (request in requests) {
    expect_identical(request$headers[["x-api-key"]], "host-key")
    expect_identical(request$headers[["x-team"]], "research")
    expect_identical(request$body$inference_geo, "us")
    expect_identical(request$body$metadata, list(user_id = "person-1"))
    # The model's own settings come from the definition.
    expect_identical(request$body$max_tokens, 50L)
    expect_null(request$body$thinking)
  }

  # The record names the settings and never holds their values.
  manifest <- lead$get_subagent_contexts()[[1L]]
  settings <- manifest$policies$binding$chat_settings
  expect_setequal(
    settings$carried,
    c("base_url", "credentials", "api_headers", "inference_geo", "metadata")
  )
  expect_identical(settings$left_out, "thinking")
  redacted <- lead$get_subagent_contexts(redact = TRUE)[[1L]]
  expect_identical(redacted$policies$binding$chat_settings, settings)
  expect_no_match(
    jsonlite::toJSON(S7::props(manifest), auto_unbox = TRUE, force = TRUE),
    "host-key|person-1|research|127.0.0.1"
  )
})

test_that("a subagent that copies the lead's chat records every setting", {
  server <- local_runtime_server(list(claude_reply()))
  lead <- LeadAgent$new(
    claude_chat(
      server,
      api_args = list(inference_geo = "us", thinking = list(type = "adaptive"))
    ),
    sub_agents = list(subagent_on("claude-small"))
  )
  expect_no_warning(lead$parallel_delegate(c(helper = "Check it")))
  body <- model_requests(server, "claude-small")[[1L]]$body
  expect_identical(body$inference_geo, "us")
  expect_identical(body$thinking, list(type = "adaptive"))
  binding <- lead$get_subagent_contexts()[[1L]]$policies$binding
  expect_setequal(
    binding$chat_settings$carried,
    c("base_url", "credentials", "inference_geo", "thinking")
  )
  expect_length(binding$chat_settings$left_out, 0L)
})

test_that("settings another provider won't get are named once, without values", {
  # rlang shows a repeated warning once in a session, whatever the lead.
  withr::local_options(rlib_warning_verbosity = "default")
  replies <- local_runtime_server(list(runtime_reply()))
  local_mocked_bindings(
    chat = function(name, ...) runtime_chat(replies),
    .package = "ellmer"
  )
  new_lead <- function() {
    LeadAgent$new(
      ellmer::chat_openai(
        model = "gpt-lead",
        credentials = key,
        service_tier = "flex",
        api_headers = c(`x-team` = "research"),
        api_args = list(safety_identifier = "person-1")
      ),
      sub_agents = list(subagent_on("anthropic/claude-once"))
    )
  }
  lead <- new_lead()
  expect_snapshot(batch <- lead$parallel_delegate(c(helper = "Check it")))
  expect_no_warning(lead$parallel_delegate(c(helper = "Check it")))
  expect_no_warning(new_lead()$parallel_delegate(c(helper = "Check it")))
  settings <- lead$get_subagent_contexts()[[
    1L
  ]]$policies$binding$chat_settings
  expect_length(settings$carried, 0L)
  expect_setequal(
    settings$left_out,
    c("api_headers", "service_tier", "safety_identifier")
  )
})

test_that("another provider is refused when the lead's requests are confined", {
  local_mocked_bindings(
    chat = function(...) stop("a chat was built"),
    .package = "ellmer"
  )
  confined <- list(
    residency = ellmer::chat_anthropic(
      model = "claude-lead",
      base_url = "https://api.anthropic.com/v1",
      credentials = key,
      api_args = list(inference_geo = "us")
    ),
    regional = ellmer::chat_openai(
      model = "gpt-lead",
      base_url = "https://eu.api.openai.com/v1",
      credentials = key
    ),
    gateway = ellmer::chat_openai_compatible(
      "https://models.example.com/v1",
      name = "Example gateway",
      model = "lead",
      credentials = key
    ),
    router = ellmer::chat_openrouter(model = "lead", credentials = key),
    local = ellmer::chat_openai_compatible(
      "http://localhost:8000/v1",
      model = "lead",
      credentials = key
    )
  )
  definition <- subagent_on("google_gemini/gemini-4-neon")
  for (name in names(confined)) {
    chat <- function() confined[[name]]$clone(deep = TRUE)
    expect_error(
      LeadAgent$new(chat(), sub_agents = list(definition)),
      class = "deputy_delegation_binding",
      info = name
    )
    lead <- LeadAgent$new(chat())
    expect_error(
      lead$register_sub_agent(definition),
      class = "deputy_delegation_binding",
      info = name
    )
    expect_length(lead$sub_agent_defs, 0L)
    # A chat function is the host's decision.
    lead <- LeadAgent$new(
      chat(),
      sub_agents = list(definition),
      delegation_policy = DelegationPolicy(chat = function(...) NULL)
    )
    expect_length(lead$sub_agent_defs, 1L)
  }
  expect_snapshot(error = TRUE, {
    LeadAgent$new(confined$residency, sub_agents = list(definition))
    LeadAgent$new(
      confined$router,
      sub_agents = list(subagent_on("anthropic/claude-sonnet-5-5"))
    )
  })
})

test_that("a lead moved to a confined chat can't delegate past it", {
  local_mocked_bindings(
    chat = function(...) stop("a chat was built"),
    .package = "ellmer"
  )
  lead <- LeadAgent$new(
    ellmer::chat_openai(model = "gpt-lead", credentials = key),
    sub_agents = list(subagent_on("google_gemini/gemini-4-neon"))
  )
  lead$set_chat(ellmer::chat_openai(
    model = "gpt-lead",
    base_url = "https://eu.api.openai.com/v1",
    credentials = key
  ))
  expect_error(
    lead$parallel_delegate(c(helper = "Check it")),
    "limit on where",
    class = "deputy_delegation_binding"
  )
})

test_that("a fallback doesn't change where a subagent's requests go", {
  withr::local_options(ellmer_max_tries = 1)
  public <- local_runtime_server(list(claude_reply("from the public API")))
  withr::local_envvar(
    ANTHROPIC_BASE_URL = public$url,
    ANTHROPIC_API_KEY = "environment-key"
  )
  reply <- claude_reply()
  failure <- runtime_failure()
  gateway <- local_runtime_server(function(request, count) {
    if (request$model == "claude-lead") failure else reply
  })
  backup <- local_runtime_server(list(runtime_reply()))
  lead <- LeadAgent$new(
    claude_chat(gateway, api_args = list(inference_geo = "us")),
    sub_agents = list(subagent_on("anthropic/claude-small")),
    fallback_chats = list(runtime_chat(backup))
  )
  lead$run_sync("Start")
  expect_length(runtime_events(lead, "fallback"), 1L)
  lead$parallel_delegate(c(helper = "Check it"))

  expect_length(public$requests(), 0L)
  requests <- model_requests(gateway, "claude-small")
  expect_length(requests, 1L)
  expect_identical(requests[[1L]]$body$inference_geo, "us")
  expect_identical(requests[[1L]]$headers[["x-api-key"]], "host-key")
})

test_that("a connection made for one model keeps the lead's endpoint or is refused", {
  # ellmer builds Azure and Bedrock connections for each model.
  server <- local_runtime_server(list(runtime_reply()))
  built <- NULL
  url <- NULL
  local_mocked_bindings(
    chat = function(name, ..., params = NULL) {
      built <<- list(...)
      chat <- runtime_chat(server)
      provider <- chat$get_provider()
      provider@base_url <- url
      ellmer::Chat$new(provider, ellmer::Model("small"))
    },
    .package = "ellmer"
  )
  lead_on <- function(name, url) {
    chat <- ellmer::Chat$new(
      ellmer::Provider(
        name = name,
        base_url = url,
        extra_headers = c(`x-team` = "research"),
        credentials = key
      ),
      ellmer::Model("lead", extra_args = list(user = "person-1"))
    )
    chat
  }
  build <- function(model, chat) {
    build_provider_model_chat(subagent_on(model), chat)
  }

  azure <- "https://a.openai.azure.com/openai/deployments/"
  chat <- lead_on("Azure/OpenAI", paste0(azure, "lead"))
  url <- paste0(azure, "small")
  result <- build("azure_openai/small", chat)
  expect_identical(built$api_args, list(user = "person-1"))
  expect_identical(built$api_headers, c(`x-team` = "research"))
  expect_setequal(result$carried, c("api_headers", "user"))
  expect_length(result$left_out, 0L)
  url <- "https://b.openai.azure.com/openai/deployments/small"
  expect_error(
    build("azure_openai/small", chat),
    "base_url",
    class = "deputy_delegation_binding"
  )

  # Bedrock has a host for each of its APIs in a region.
  chat <- lead_on(
    "AWS/Bedrock",
    "https://bedrock-runtime.eu-west-1.amazonaws.com"
  )
  url <- "https://bedrock-mantle.eu-west-1.api.aws/openai/v1"
  expect_no_error(build("aws_bedrock/openai.gpt-6.2-sol", chat))
  url <- "https://bedrock-runtime.us-east-1.amazonaws.com"
  expect_error(
    build("aws_bedrock/anthropic.claude-sonnet-5-5", chat),
    class = "deputy_delegation_binding"
  )
})

test_that("Deputy knows each provider by the name ellmer gives it", {
  local_mocked_bindings(is_interactive = function() FALSE, .package = "rlang")
  arguments <- list(
    anthropic = list(),
    claude = list(),
    cloudflare = list(account = "a"),
    deepseek = list(),
    google_gemini = list(),
    groq = list(),
    huggingface = list(),
    mistral = list(),
    openai = list(),
    openrouter = list(),
    perplexity = list(),
    portkey = list(),
    posit = list(),
    vllm = list(base_url = "http://localhost:8000/v1")
  )
  for (prefix in names(arguments)) {
    chat <- rlang::exec(
      ellmer::chat,
      paste0(prefix, "/@model"),
      credentials = key,
      !!!arguments[[prefix]]
    )
    expect_identical(
      chat$get_provider()@name,
      ellmer_provider_names[[prefix]],
      info = prefix
    )
  }
  azure <- ellmer::chat_azure_openai(
    endpoint = "https://a.openai.azure.com",
    model = "lead",
    credentials = key,
    api_version = "2024-10-21"
  )
  expect_identical(
    azure$get_provider()@name,
    ellmer_provider_names[["azure_openai"]]
  )
})
