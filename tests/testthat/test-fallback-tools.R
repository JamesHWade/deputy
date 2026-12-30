# A chat on each provider, talking to a fixture server.
provider_chat <- function(provider, server, ...) {
  key <- function() "fixture"
  switch(
    provider,
    claude = ellmer::chat_anthropic(
      base_url = server$url,
      credentials = key,
      model = "claude-test",
      echo = "none",
      ...
    ),
    openai = ellmer::chat_openai(
      base_url = server$url,
      credentials = key,
      model = "gpt-test",
      echo = "none",
      ...
    ),
    gemini = ellmer::chat_google_gemini(
      base_url = paste0(server$url, "/"),
      credentials = key,
      echo = "none",
      ...
    )
  )
}

# Reasoning and a search as each provider's replies carry them.
provider_history <- function(provider) {
  contents <- switch(
    provider,
    claude = list(
      ellmer::ContentThinking(
        "private thought",
        extra = list(signature = "SIGNED-BY-CLAUDE")
      ),
      ellmer::ContentToolRequestSearch(
        query = "earlier search",
        extra = list(
          type = "server_tool_use",
          id = "srvtoolu_1",
          name = "web_search",
          input = list(query = "earlier search")
        )
      )
    ),
    openai = list(
      ellmer::ContentThinking(
        "private thought",
        extra = list(
          type = "reasoning",
          id = "rs_1",
          encrypted_content = "ENCRYPTED-BY-OPENAI",
          summary = list()
        )
      ),
      ellmer::ContentToolRequestSearch(
        query = "earlier search",
        extra = list(
          type = "web_search_call",
          id = "ws_1",
          status = "completed",
          action = list(type = "search", query = "earlier search")
        )
      )
    ),
    gemini = list(ellmer::ContentThinking(
      "private thought",
      extra = list(type = "thought", signature = "SIGNED-BY-GEMINI")
    ))
  )
  list(
    ellmer::UserTurn("Hello"),
    ellmer::AssistantTurn(c(contents, list(ellmer::ContentText("Hi there"))))
  )
}

lookup <- ellmer::tool(
  function() "found",
  name = "lookup",
  description = "Looks something up"
)

web_permissions <- function() {
  Permissions(
    web = TRUE,
    tool_allowlist = c("web_search", "web_fetch", "lookup")
  )
}

# An agent whose own chat is down.
failing_agent <- function(
  provider,
  tools,
  fallbacks,
  turns = provider_history(provider),
  ...,
  .local_envir = parent.frame()
) {
  down <- local_runtime_server(
    list(runtime_failure()),
    .local_envir = .local_envir
  )
  chat <- provider_chat(provider, down)
  chat$set_turns(turns)
  Agent$new(
    chat,
    tools = c(tools, list(lookup)),
    permissions = web_permissions(),
    fallback_chats = fallbacks,
    ...
  )
}

# The bodies of the model requests, without token counts.
streamed_bodies <- function(server) {
  bodies <- lapply(server$requests(), `[[`, "body")
  Filter(function(body) isTRUE(body$stream), bodies)
}

# Deputy's own tool for large results is not what these tests are about.
reader_name <- "deputy_read_tool_result"

own_tools <- function(agent) setdiff(names(agent$get_tools()), reader_name)

provider_tools <- function(body) {
  Filter(
    function(tool) !isTRUE(tool$name %in% c("lookup", reader_name)),
    body$tools
  )
}

as_text <- function(x) {
  as.character(jsonlite::toJSON(x, auto_unbox = TRUE, null = "null"))
}

test_that("a fallback on another provider gets a request it can read", {
  withr::local_options(ellmer_max_tries = 1)
  claude_search <- list(name = "web_search", type = "web_search_20250305")
  cases <- list(
    list(
      from = "claude",
      to = "openai",
      tools = list(ellmer::claude_tool_web_search()),
      expected = list(list(type = "web_search", external_web_access = TRUE)),
      run = function(agent) agent$run_sync("Again")
    ),
    list(
      from = "openai",
      to = "claude",
      tools = list(ellmer::openai_tool_web_search()),
      expected = list(claude_search),
      run = function(agent) agent$chat("Again", echo = "none")
    ),
    list(
      from = "gemini",
      to = "claude",
      tools = list(
        ellmer::google_tool_web_search(),
        ellmer::google_tool_web_fetch()
      ),
      expected = list(claude_search, ellmer::claude_tool_web_fetch()@json),
      run = function(agent) {
        stream <- agent$stream_async("Again")
        await_promise(coro::async_collect(stream))
      }
    )
  )
  replies <- list(claude = claude_reply(), openai = openai_reply())
  for (case in cases) {
    label <- paste(case$from, "to", case$to)
    backup <- local_runtime_server(replies[case$to])
    agent <- failing_agent(
      case$from,
      case$tools,
      list(provider_chat(case$to, backup))
    )
    expect_no_warning(case$run(agent))
    expect_identical(agent$last_run()$stop_reason, "complete", info = label)

    body <- streamed_bodies(backup)[[1L]]
    expect_equal(provider_tools(body), case$expected, info = label)
    expect_length(
      Filter(function(tool) identical(tool$name, "lookup"), body$tools),
      1L
    )
    # Nothing in the history is in the first provider's format.
    history <- as_text(body[c("messages", "input")])
    expect_match(history, "Hi there", info = label)
    expect_no_match(
      history,
      "private thought|SIGNED-BY|ENCRYPTED-BY|earlier search|signature",
      info = label
    )

    expect_setequal(
      own_tools(agent),
      c(vapply(case$tools, function(tool) tool@name, ""), "lookup")
    )
    event <- runtime_events(agent, "fallback")[[1L]]
    expect_identical(event$tools_left_out, character())
  }
})

test_that("a web tool with settings is left out of another provider's fallback", {
  withr::local_options(ellmer_max_tries = 1)
  backup <- local_runtime_server(list(openai_reply()))
  agent <- failing_agent(
    "claude",
    list(
      ellmer::claude_tool_web_search(allowed_domains = "intranet.example"),
      ellmer::claude_tool_web_fetch()
    ),
    list(provider_chat("openai", backup))
  )
  # The message names the tools and not their settings.
  expect_snapshot(result <- agent$run_sync("Again"))
  expect_identical(result$stop_reason, "complete")
  body <- streamed_bodies(backup)[[1L]]
  expect_length(provider_tools(body), 0L)
  expect_identical(own_tools(agent), "lookup")
  event <- runtime_events(agent, "fallback")[[1L]]
  expect_identical(event$tools_left_out, c("web_search", "web_fetch"))

  # The agent stays on the fallback chat, so it says this once.
  expect_no_warning(agent$run_sync("Once more"))
})

test_that("a fallback at another address keeps the provider's tools but drops reasoning", {
  withr::local_options(ellmer_max_tries = 1)
  backup <- local_runtime_server(list(claude_reply()))
  tool <- ellmer::claude_tool_web_search(allowed_domains = "intranet.example")
  agent <- failing_agent(
    "claude",
    list(tool),
    list(provider_chat("claude", backup))
  )
  expect_no_warning(agent$run_sync("Again"))
  body <- streamed_bodies(backup)[[1L]]
  expect_equal(provider_tools(body), list(as.list(tool@json)))
  expect_match(as_text(body$messages), "Hi there")
  expect_no_match(as_text(body$messages), "private thought|SIGNED-BY-CLAUDE")
})

test_that("only a fallback with the same credentials gets earlier reasoning", {
  withr::local_options(ellmer_max_tries = 1)
  for (key in c("fixture", "another account")) {
    server <- local_runtime_server(list(runtime_failure(), claude_reply()))
    chat <- provider_chat("claude", server)
    chat$set_turns(provider_history("claude"))
    backup <- ellmer::chat_anthropic(
      model = "another-model",
      base_url = server$url,
      credentials = function() key,
      echo = "none"
    )
    agent <- Agent$new(
      chat,
      fallback_chats = list(backup),
      context_policy = ContextPolicy(max_tokens = NULL)
    )
    agent$set_model("changed-model")
    agent$run_sync("Again")

    bodies <- streamed_bodies(server)
    expect_length(bodies, 2L)
    expect_identical(bodies[[1L]]$model, "changed-model")
    expect_match(as_text(bodies[[1L]]$messages), "SIGNED-BY-CLAUDE")
    expect_identical(bodies[[2L]]$model, "another-model")
    history <- as_text(bodies[[2L]]$messages)
    expect_match(history, "Hi there")
    if (key == "fixture") {
      expect_match(history, "SIGNED-BY-CLAUDE")
    } else {
      expect_no_match(history, "private thought|SIGNED-BY-CLAUDE")
    }
  }
})

test_that("unverifiable credentials never establish a match for reasoning", {
  key <- "fixture"
  chat <- function() {
    ellmer::chat_anthropic(
      base_url = "http://127.0.0.1:1",
      model = "claude-test",
      credentials = function() key %||% stop("expired")
    )
  }
  first <- chat()
  second <- chat()
  key <- ""
  expect_false(shares_reasoning(first, second))
  key <- function(req) req
  expect_false(shares_reasoning(first, second))
  key <- NULL
  expect_false(shares_reasoning(first, second))
})

test_that("web tools return with a later fallback to the first provider", {
  withr::local_options(ellmer_max_tries = 1)
  down <- local_runtime_server(list(runtime_failure()))
  backup <- local_runtime_server(list(claude_reply()))
  agent <- failing_agent(
    "claude",
    list(ellmer::claude_tool_web_search()),
    list(provider_chat("openai", down), provider_chat("claude", backup))
  )
  expect_no_warning(agent$run_sync("Again"))
  body <- streamed_bodies(backup)[[1L]]
  expect_equal(
    provider_tools(body),
    list(list(name = "web_search", type = "web_search_20250305"))
  )
  expect_no_match(as_text(body$messages), "private thought|SIGNED-BY-CLAUDE")
  expect_length(runtime_events(agent, "fallback"), 2L)
})

test_that("Gemini gets web tools only where it takes them beside functions", {
  withr::local_options(ellmer_max_tries = 1)
  # The reply doesn't matter: the request is what is under test.
  refused <- local_runtime_server(list(runtime_failure(400L)))
  request_tools <- function(model) {
    agent <- failing_agent(
      "claude",
      list(ellmer::claude_tool_web_search()),
      list(provider_chat("gemini", refused, model = model))
    )
    expect_error(suppressWarnings(agent$run_sync("Again")))
    list(
      sent = utils::tail(refused$requests(), 1L)[[1L]]$body$tools,
      left_out = runtime_events(agent, "fallback")[[1L]]$tools_left_out
    )
  }
  current <- request_tools("gemini-4-neon")
  expect_match(as_text(current$sent), "google_search")
  expect_identical(current$left_out, character())

  older <- request_tools("gemini-2.5-flash")
  expect_no_match(as_text(older$sent), "google_search")
  expect_match(as_text(older$sent), "lookup")
  expect_identical(older$left_out, "web_search")
})

test_that("notes stay with their turns when a fallback drops one", {
  withr::local_options(ellmer_max_tries = 1)
  Note <- S7::new_class(
    "FallbackNote",
    parent = ellmer::ContentText,
    package = NULL
  )
  turns <- list(
    ellmer::UserTurn("First"),
    # A reply stopped while thinking holds only reasoning.
    ellmer::AssistantTurn(list(ellmer::ContentThinking(
      "private thought",
      extra = list(signature = "SIGNED-BY-CLAUDE")
    ))),
    ellmer::UserTurn("Second"),
    ellmer::AssistantTurn("Answer")
  )
  backup <- local_runtime_server(list(openai_reply("recovered")))
  agent <- failing_agent(
    "claude",
    list(),
    list(provider_chat("openai", backup)),
    turns = turns,
    notes = function(content) S7::S7_inherits(content, Note)
  )
  agent$add_note(4, Note("Checked"))
  result <- agent$run_sync("Third")

  expect_identical(trimws(result$response), "recovered")
  shown <- agent$get_turns()
  expect_identical(
    vapply(shown, function(turn) trimws(turn@text), character(1)),
    c("First", "Second", "AnswerChecked", "Third", "recovered")
  )
})
