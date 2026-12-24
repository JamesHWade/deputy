# A chat whose provider ellmer prices as OpenAI, on the fixture server.
priced_chat <- function(server, model = "gpt-6-luna") {
  runtime_chat(server, model, name = "OpenAI")
}

unpriced_model <- "deputy-unpriced-fixture-model"

# The fixture's reply reports 10 input and 5 output tokens.
fixture_price <- c(input = 1000, output = 2000)
fixture_cost <- (10 * 1000 + 5 * 2000) / 1e6

fixture_prices <- function(price = fixture_price, model = unpriced_model) {
  stats::setNames(list(price), model)
}

server_events <- function(events, field = "type") {
  list(
    status = 200L,
    headers = list("Content-Type" = "text/event-stream"),
    body = paste0(
      vapply(
        events,
        function(event) {
          paste0(
            "event: ",
            event$type,
            "\ndata: ",
            jsonlite::toJSON(event, auto_unbox = TRUE, null = "null"),
            "\n\n"
          )
        },
        character(1)
      ),
      collapse = ""
    )
  )
}

claude_reply <- function(
  ...,
  model = "claude-opus-5-5",
  contents = list(),
  stop = "end_turn"
) {
  usage <- utils::modifyList(
    list(input_tokens = 10, output_tokens = 5),
    list(...)
  )
  contents <- c(contents, list(list(type = "text", text = "done")))
  blocks <- lapply(seq_along(contents), function(i) {
    list(
      type = "content_block_start",
      index = i - 1L,
      content_block = contents[[i]]
    )
  })
  server_events(c(
    list(list(
      type = "message_start",
      message = list(
        id = "msg",
        type = "message",
        role = "assistant",
        model = model,
        content = list(),
        usage = usage
      )
    )),
    blocks,
    list(
      list(
        type = "message_delta",
        delta = list(stop_reason = stop),
        usage = usage
      ),
      list(type = "message_stop")
    )
  ))
}

claude_agent <- function(server, ..., model = "claude-opus-5-5") {
  Agent$new(
    ellmer::chat_anthropic(
      model = model,
      base_url = server$url,
      credentials = function() "fixture",
      echo = "none"
    ),
    ...
  )
}

openai_reply <- function(tier, input = 1000) {
  text <- list(type = "output_text", text = "done")
  server_events(list(list(
    type = "response.completed",
    response = list(
      id = "resp",
      status = "completed",
      model = "fixture",
      service_tier = tier,
      usage = list(
        input_tokens = input,
        input_tokens_details = list(cached_tokens = 0),
        output_tokens = 5
      ),
      output = list(list(
        type = "message",
        id = "msg",
        role = "assistant",
        content = list(text)
      ))
    )
  )))
}

test_that("the price check knows each provider's models without a key or a request", {
  withr::local_envvar(
    ANTHROPIC_API_KEY = NA,
    DEEPSEEK_API_KEY = NA,
    GEMINI_API_KEY = NA,
    GOOGLE_API_KEY = NA,
    GOOGLE_CLOUD_LOCATION = NA,
    GOOGLE_CLOUD_PROJECT = NA,
    GROQ_API_KEY = NA,
    MISTRAL_API_KEY = NA,
    OPENAI_API_KEY = NA
  )
  priced <- c(
    "Anthropic" = "claude-opus-5-5",
    "Google/Gemini" = "gemini-4-argon",
    "Google/Vertex" = "gemini-3.8-flash",
    "Groq" = "openai/gpt-oss-120b",
    "Mistral" = "mistral-large-latest",
    "OpenAI" = "gpt-6.1-sol"
  )
  for (provider in names(priced)) {
    rates <- ellmer_model_rates(provider, priced[[provider]])
    expect_named(rates, c("input", "output", "cached_input"), info = provider)
    expect_true(all(rates > 0), info = provider)
  }
  for (provider in c(names(priced), "DeepSeek")) {
    rates <- ellmer_model_rates(provider, unpriced_model)
    expect_length(rates, 3L)
    expect_true(all(is.na(rates)), info = provider)
  }
  expect_null(ellmer_model_rates("Ollama", "llama3.2"))
})

test_that("a run with a cost limit sends nothing to a model without a price", {
  server <- local_runtime_server(list(runtime_reply()))
  notes <- list()
  agent <- Agent$new(
    priced_chat(server, unpriced_model),
    usage_limits = UsageLimits(max_cost_usd = 1)
  )
  agent$add_hook(HookMatcher(
    event = "Notification",
    timeout = 0,
    callback = function(message, context) {
      notes[[length(notes) + 1L]] <<- list(
        message = message,
        code = context$code
      )
      NULL
    }
  ))

  expect_warning(result <- agent$run_sync("task"), "No request was sent")

  expect_length(server$requests(), 0L)
  expect_identical(result$stop_reason, "cost_unavailable")
  expect_s7_class(result$ending, RunEndingLimit)
  expect_identical(result$ending$field, "max_cost_usd")
  expect_identical(result$usage$requests, 0L)
  # Nothing was spent, which is not the same as not knowing.
  expect_identical(result$usage$cost_usd, 0)
  expect_length(notes, 1L)
  expect_identical(notes[[1L]]$code, "cost_unavailable")
  for (way in c("models_update_prices", "`prices`", "on_unknown_cost")) {
    expect_match(notes[[1L]]$message, way, fixed = TRUE)
  }
})

test_that("every way to start a run checks the price first", {
  server <- local_runtime_server(list(runtime_reply()))
  new_agent <- function() {
    Agent$new(
      priced_chat(server, unpriced_model),
      usage_limits = UsageLimits(max_cost_usd = 1)
    )
  }
  starts <- list(
    run = function(agent) collect_agent_events(agent$run("task")),
    run_async = function(agent) resolve_async_value(agent$run_async("task")),
    chat = function(agent) agent$chat("task"),
    stream_async = function(agent) {
      collect_async_stream(agent$stream_async("task"))
    },
    structured = function(agent) {
      agent$chat_structured(
        "task",
        type = ellmer::type_object(x = ellmer::type_string())
      )
    }
  )
  for (name in names(starts)) {
    agent <- new_agent()
    suppressWarnings(try(starts[[name]](agent), silent = TRUE))
    expect_identical(
      agent$last_run()$stop_reason,
      "cost_unavailable",
      info = name
    )
  }
  expect_length(server$requests(), 0L)
})

test_that("the run signals the missing price as an error when asked to", {
  server <- local_runtime_server(list(runtime_reply()))
  agent <- Agent$new(
    priced_chat(server, unpriced_model),
    usage_limits = UsageLimits(max_cost_usd = 1, on_exceed = "error")
  )
  expect_no_warning(
    error <- expect_error(
      agent$run_sync("task"),
      class = "deputy_cost_unavailable"
    )
  )
  expect_match(conditionMessage(error), "No request was sent")
  expect_length(server$requests(), 0L)
})

test_that("a missing price stops nothing without a cost limit, or when told to go on", {
  server <- local_runtime_server(list(runtime_reply(), runtime_reply()))
  for (limits in list(
    UsageLimits(max_requests = 5),
    UsageLimits(max_cost_usd = 1, on_unknown_cost = "continue")
  )) {
    agent <- Agent$new(
      priced_chat(server, unpriced_model),
      usage_limits = limits
    )
    expect_no_warning(result <- agent$run_sync("task"))
    expect_identical(result$stop_reason, "complete")
    expect_identical(result$usage$cost_usd, NA_real_)
  }
  expect_length(server$requests(), 2L)
})

test_that("a model ellmer has only part of a price for counts as without a price", {
  # ellmer has no cached-input rate for gpt-4, which makes every cost unknown.
  server <- local_runtime_server(list(runtime_reply(), runtime_reply()))
  unlimited <- Agent$new(priced_chat(server, "gpt-4"))
  expect_identical(unlimited$run_sync("task")$usage$cost_usd, NA_real_)

  limited <- Agent$new(
    priced_chat(server, "gpt-4"),
    usage_limits = UsageLimits(max_cost_usd = 1)
  )
  expect_warning(limited$run_sync("task"), "No request was sent to gpt-4")
  expect_length(server$requests(), 1L)
})

test_that("a provider ellmer can't be asked about is judged by its first response", {
  server <- local_runtime_server(list(runtime_reply()))
  agent <- Agent$new(
    runtime_chat(server, unpriced_model),
    usage_limits = UsageLimits(max_cost_usd = 1)
  )
  result <- agent$run_sync("task")
  expect_identical(result$stop_reason, "cost_unavailable")
  expect_identical(result$usage$cost_usd, NA_real_)
  expect_length(server$requests(), 1L)
})

test_that("neither a wrap-up answer nor a compaction pays for a model without a price", {
  server <- local_runtime_server(list(runtime_reply()))
  wrapping <- Agent$new(
    priced_chat(server, unpriced_model),
    usage_limits = UsageLimits(
      max_requests = 0,
      max_cost_usd = 1,
      on_exceed = "wrap_up"
    )
  )
  suppressWarnings(wrapping$run_sync("task"))

  compacting <- Agent$new(
    runtime_compaction_chat(server, unpriced_model, name = "OpenAI"),
    usage_limits = UsageLimits(max_cost_usd = 1),
    context_policy = ContextPolicy(max_tokens = 50)
  )
  before <- compacting$get_turns()
  expect_warning(result <- compacting$run_sync("task"), "No request was sent")
  expect_identical(result$stop_reason, "cost_unavailable")
  expect_identical(compacting$get_turns(), before)
  expect_length(server$requests(), 0L)
})

test_that("a subagent's model needs a price when the lead has a cost limit", {
  lead_server <- local_runtime_server(list(
    runtime_reply(
      tool = "delegate_to_agent",
      arguments = list(agent_name = "helper", task = "look")
    ),
    runtime_reply("lead answer"),
    runtime_reply(
      tool = "delegate_to_agent",
      arguments = list(agent_name = "helper", task = "look")
    ),
    runtime_reply("lead answer")
  ))
  helper_server <- local_runtime_server(list(runtime_reply("helper answer")))
  new_lead <- function(...) {
    LeadAgent$new(
      priced_chat(lead_server),
      sub_agents = list(agent_definition("helper", "Looks", "Look.")),
      usage_limits = UsageLimits(max_requests = 5, max_cost_usd = 1),
      delegation_policy = DelegationPolicy(
        chat = function(...) priced_chat(helper_server, unpriced_model)
      ),
      ...
    )
  }

  lead <- new_lead()
  expect_warning(result <- lead$run_sync("task"), "No request was sent")
  expect_length(helper_server$requests(), 0L)
  # The lead's own cost stays known, so it can go on.
  expect_identical(result$stop_reason, "complete")
  expect_false(is.na(result$usage$cost_usd))

  # The lead's prices are its subagents' too.
  lead <- new_lead(prices = fixture_prices())
  expect_no_warning(result <- lead$run_sync("task"))
  expect_identical(result$stop_reason, "complete")
  expect_length(helper_server$requests(), 1L)
  expect_gt(result$usage$cost_usd, fixture_cost)
})

test_that("a graph's cost limit covers a retained agent without a price", {
  server <- local_runtime_server(list(runtime_reply()))
  root <- Agent$new(priced_chat(server), permissions = permissions_full())
  member <- Agent$new(
    priced_chat(server, unpriced_model),
    permissions = permissions_full()
  )
  handles <- root$retain_agent_graph(
    agents = list(member = member),
    routes = list(),
    usage_limits = UsageLimits(max_requests = 4, max_cost_usd = 1),
    max_depth = 1,
    max_delegations = 4,
    max_concurrency = 1
  )
  expect_warning(
    result <- root$continue_agent(
      handles[[1L]],
      "look",
      UsageLimits(max_requests = 1)
    ),
    "No request was sent"
  )
  expect_identical(result$stop_reason, "cost_unavailable")
  expect_length(server$requests(), 0L)
  # The member spent nothing, so the graph's budget is still known.
  expect_identical(root$delegation_graph_usage()$cost_usd, 0)
  root$release_agent_graph()
})

test_that("a price the host gives is the run's cost, and the limit holds it to that", {
  server <- local_runtime_server(rep(
    list(runtime_reply(tool = "look")),
    10
  ))
  look <- ellmer::tool(
    function() paste("seen", length(server$requests())),
    name = "look",
    description = "Look",
    annotations = ellmer::tool_annotations(
      read_only_hint = TRUE,
      open_world_hint = FALSE
    )
  )
  agent <- Agent$new(
    priced_chat(server, unpriced_model),
    tools = list(look),
    prices = fixture_prices(),
    usage_limits = UsageLimits(max_cost_usd = 2.5 * fixture_cost)
  )
  spent <- numeric()
  agent$add_hook(HookMatcher(
    event = "PostModelRequest",
    timeout = 0,
    callback = function(context) {
      spent <<- c(spent, context$usage$cost_usd)
      NULL
    }
  ))
  result <- agent$run_sync("task")
  expect_equal(spent, 1:3 * fixture_cost)
  expect_identical(result$stop_reason, "cost_limit")
  expect_length(server$requests(), 3L)
  expect_equal(result$usage$cost_usd, 3 * fixture_cost)
  expect_equal(as.numeric(agent$get_cost()), 3 * fixture_cost)
  expect_equal(agent$cost()$total, 3 * fixture_cost)
})

test_that("the host's price replaces ellmer's and stays with a saved session", {
  server <- local_runtime_server(list(runtime_reply()))
  chat <- priced_chat(server)
  chat$set_system_prompt("Be brief.")
  agent <- Agent$new(
    chat,
    prices = fixture_prices(model = "gpt-6-luna")
  )
  collect_async_stream(agent$stream_async("task"))
  expect_equal(agent$last_run()$usage$cost_usd, fixture_cost)
  expect_identical(agent$get_system_prompt(), "Be brief.")

  path <- withr::local_tempfile(fileext = ".rds")
  agent$save_session(path)
  restored <- Agent$new(priced_chat(server))
  restored$load_session(path)
  expect_equal(restored$cost()$total, fixture_cost)
})

test_that("responses from before the run keep the cost they had", {
  server <- local_runtime_server(rep(list(runtime_reply()), 3))
  first <- Agent$new(priced_chat(server))
  first$run_sync("task")
  earlier <- first$get_turns()

  # The same conversation goes on with a model that has a host price.
  chat <- priced_chat(server, unpriced_model)
  chat$set_turns(earlier)
  agent <- Agent$new(chat, prices = fixture_prices())
  # Less than one response costs, so counting an earlier one would leave
  # nothing for this run.
  result <- agent$run_sync(
    "again",
    usage_limits = UsageLimits(max_cost_usd = fixture_cost / 2)
  )

  expect_equal(result$usage$requests, 1)
  expect_equal(result$usage$cost_usd, fixture_cost)
  expect_identical(agent$get_turns()[[2L]]@cost, earlier[[2L]]@cost)
  expect_length(server$requests(), 2L)
})

test_that("a structured run and a compaction summary are charged at the host's price", {
  server <- local_runtime_server(list(runtime_reply(
    '{"x":"a"}',
    stream = FALSE
  )))
  agent <- Agent$new(
    priced_chat(server, unpriced_model),
    prices = fixture_prices(),
    usage_limits = UsageLimits(max_cost_usd = 1)
  )
  agent$chat_structured(
    "task",
    type = ellmer::type_object(x = ellmer::type_string())
  )
  expect_equal(agent$last_run()$usage$cost_usd, fixture_cost)

  server <- local_runtime_server(list(
    runtime_reply("A summary."),
    runtime_reply("done")
  ))
  compacting <- Agent$new(
    runtime_compaction_chat(server, unpriced_model, name = "OpenAI"),
    prices = fixture_prices(),
    usage_limits = UsageLimits(max_cost_usd = 1),
    context_policy = ContextPolicy(max_tokens = 50)
  )
  result <- compacting$run_sync("task")
  expect_identical(result$stop_reason, "complete")
  expect_equal(result$usage$cost_usd, 2 * fixture_cost)
  expect_equal(compacting$last_compaction()$usage$cost_usd, fixture_cost)
})

test_that("cached input and Claude's cache writes have their own rates", {
  reply <- claude_reply(
    input_tokens = 100,
    output_tokens = 10,
    cache_creation_input_tokens = 1000,
    cache_read_input_tokens = 10000,
    model = "claude-opus-5-6"
  )
  server <- local_runtime_server(list(reply, reply))
  price <- c(cache_write = 5, input = 4, output = 20, cached_input = 0.2)
  agent <- claude_agent(
    server,
    model = "claude-opus-5-6",
    prices = list("claude-opus-5-6" = price)
  )
  expect_equal(
    agent$run_sync("task")$usage$cost_usd,
    (100 * 4 + 1000 * 5 + 10000 * 0.2 + 10 * 20) / 1e6
  )

  # A rate left out is the input rate.
  agent <- claude_agent(
    server,
    model = "claude-opus-5-6",
    prices = list("claude-opus-5-6" = list(input = 4, output = 20))
  )
  expect_equal(
    agent$run_sync("task")$usage$cost_usd,
    (11100 * 4 + 10 * 20) / 1e6
  )
})

test_that("an adopted chat uses its owner's prices", {
  server <- local_runtime_server(list(runtime_reply()))
  owner <- Agent$new(
    priced_chat(server),
    permissions = permissions_full(),
    prices = fixture_prices()
  )
  handle <- adopt_chat(
    priced_chat(server, unpriced_model),
    owner,
    permissions = permissions_full(),
    usage_limits = UsageLimits(max_requests = 2, max_cost_usd = 1),
    history = "fresh",
    callbacks = "replace"
  )
  result <- owner$continue_agent(handle, "look", UsageLimits(max_requests = 1))
  expect_identical(result$stop_reason, "complete")
  expect_equal(result$usage$cost_usd, fixture_cost)
  owner$release_agent(handle)
})

test_that("prices must be complete, named and not negative", {
  chat <- create_mock_chat()
  bad <- list(
    c(input = 1, output = 2),
    list(c(input = 1, output = 2)),
    list(m = c(1, 2)),
    list(m = c(input = 1)),
    list(m = c(input = 1, output = -1)),
    list(m = c(input = 1, output = NA)),
    list(m = c(input = 1, output = 2, cached = 0.1)),
    list(m = "1")
  )
  for (prices in bad) {
    expect_error(Agent$new(chat, prices = prices), "prices")
  }
  expect_no_error(Agent$new(chat, prices = list(m = c(input = 0, output = 0))))
})

test_that("a run with a cost limit warns when ellmer's price leaves something out", {
  search <- list(
    list(
      type = "server_tool_use",
      id = "srv",
      name = "web_search",
      input = list(query = "x")
    ),
    list(
      type = "web_search_tool_result",
      tool_use_id = "srv",
      content = list()
    )
  )
  cases <- list(
    "fast mode" = list(reply = claude_reply(speed = "fast")),
    "US-only inference" = list(reply = claude_reply(inference_geo = "us")),
    "one-hour cache writes" = list(
      reply = claude_reply(
        cache_creation_input_tokens = 50,
        cache_creation = list(ephemeral_1h_input_tokens = 50)
      )
    ),
    "web search fees" = list(reply = claude_reply(contents = search)),
    "prompts over 100,000 tokens" = list(
      reply = claude_reply(
        cache_read_input_tokens = 1e5,
        model = "claude-haiku-5-5"
      ),
      model = "claude-haiku-5-5"
    )
  )
  for (left_out in names(cases)) {
    case <- cases[[left_out]]
    server <- local_runtime_server(list(case$reply, case$reply, case$reply))
    model <- case$model %||% "claude-opus-5-5"
    limited <- claude_agent(
      server,
      model = model,
      usage_limits = UsageLimits(max_cost_usd = 100)
    )
    expect_warning(result <- limited$run_sync("task"), left_out, fixed = TRUE)
    expect_identical(result$stop_reason, "complete")

    unlimited <- claude_agent(server, model = model)
    expect_no_warning(unlimited$run_sync("task"))

    # The host's own price covers all but the search fees, which aren't
    # charged by the token.
    own <- claude_agent(
      server,
      model = model,
      prices = fixture_prices(model = model),
      usage_limits = UsageLimits(max_cost_usd = 1000)
    )
    if (identical(left_out, "web search fees")) {
      expect_warning(own$run_sync("task"), left_out, fixed = TRUE)
    } else {
      expect_no_warning(own$run_sync("task"))
    }
  }

  server <- local_runtime_server(list(claude_reply(
    cache_read_input_tokens = 9e4,
    speed = "standard",
    inference_geo = "global",
    model = "claude-haiku-5-5"
  )))
  ordinary <- claude_agent(
    server,
    model = "claude-haiku-5-5",
    usage_limits = UsageLimits(max_cost_usd = 100)
  )
  expect_no_warning(ordinary$run_sync("task"))
})

test_that("a service tier warns only when ellmer charged the standard price for it", {
  run <- function(tier, model, input = 1000) {
    server <- local_runtime_server(list(openai_reply(tier, input)))
    agent <- Agent$new(
      ellmer::chat_openai(
        model = model,
        base_url = server$url,
        credentials = function() "fixture",
        echo = "none"
      ),
      usage_limits = UsageLimits(max_cost_usd = 100)
    )
    agent$run_sync("task")
  }
  expect_warning(run("fast", "gpt-6.1-sol"), "\"fast\" service tier")
  # ellmer has this tier's price for one of these models only.
  expect_warning(run("ultrafast", "gpt-6-sol"), "\"ultrafast\" service tier")
  expect_no_warning(run("ultrafast", "gpt-6.1-sol"))
  expect_no_warning(run("priority", "gpt-6.1-sol"))
  expect_no_warning(run("default", "gpt-6.1-sol"))
  expect_warning(run("default", "gpt-6.1-sol", 3e5), "over 272,000 tokens")
})

test_that("a run warns once about what its cost leaves out, and tells its hooks", {
  tool_call <- list(list(
    type = "tool_use",
    id = "call",
    name = "look",
    input = structure(list(), names = character())
  ))
  server <- local_runtime_server(list(
    claude_reply(speed = "fast", contents = tool_call, stop = "tool_use"),
    claude_reply(speed = "fast", inference_geo = "us")
  ))
  agent <- claude_agent(
    server,
    tools = list(ellmer::tool(
      function() "seen",
      name = "look",
      description = "Look",
      annotations = ellmer::tool_annotations(
        read_only_hint = TRUE,
        open_world_hint = FALSE
      )
    )),
    usage_limits = UsageLimits(max_cost_usd = 100)
  )
  notes <- list()
  agent$add_hook(HookMatcher(
    event = "Notification",
    timeout = 0,
    callback = function(message, context) {
      notes[[length(notes) + 1L]] <<- context
      NULL
    }
  ))
  warnings <- capture_warnings(result <- agent$run_sync("task"))
  expect_identical(result$usage$requests, 2L)
  expect_length(warnings, 1L)
  expect_match(warnings, "at least")
  expect_length(notes, 1L)
  expect_identical(notes[[1L]]$code, "cost_too_low")
  expect_identical(notes[[1L]]$left_out, c("fast mode", "US-only inference"))
})

test_that("the CLI refuses --max-cost before the first prompt when it can't be checked", {
  unpriced <- ellmer::chat_openai(
    model = unpriced_model,
    credentials = function() "fixture"
  )
  expect_error(
    cli_check_max_cost(1, unpriced),
    "models_update_prices",
    class = "deputy_cli_config_error"
  )
  expect_no_error(cli_check_max_cost(NULL, unpriced))
  priced <- ellmer::chat_openai(
    model = "gpt-6-luna",
    credentials = function() "fixture"
  )
  expect_no_error(cli_check_max_cost(1, priced))
})
