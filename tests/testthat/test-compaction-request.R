# Asking the model for the summary: first at the end of the conversation, then
# over a quoted excerpt when that gives none.

# An agent with three exchanges, whose next run compacts.
request_agent <- function(
  chat,
  tools = list(wire_tool()),
  fallback = "error",
  permissions = permissions_full(),
  ...
) {
  rlang::env_binding_unlock(chat, "token_count")
  chat$token_count <- function(...) 1000
  chat$set_turns(compaction_exchanges(3L))
  Agent$new(
    chat,
    tools = tools,
    permissions = permissions,
    context_policy = ContextPolicy(max_tokens = 50, fallback = fallback, ...)
  )
}

# A Chat whose context counts as large as it is.
counted_chat <- function(chat) {
  rlang::env_binding_unlock(chat, "token_count")
  chat$token_count <- function(...) {
    estimate_content_tokens(c(
      chat$get_turns(include_system_prompt = TRUE),
      list(...)
    ))
  }
  chat
}

attempt_forms <- function(compaction) {
  vapply(compaction$attempts, function(attempt) attempt$form, character(1))
}

unusable <- list(
  "a tool call" = list(
    reply = wire_call("look"),
    message = "asked for a tool"
  ),
  "nothing" = list(reply = " \n", message = "empty"),
  "a reply that was cut off" = list(
    reply = "Half a summ",
    stop = "max_tokens",
    message = "cut off or refused"
  ),
  "a refusal" = list(
    reply = "I can't help with that.",
    stop = "refusal",
    message = "cut off or refused"
  )
)

for (case in names(unusable)) {
  bad <- unusable[[case]]

  test_that(paste("a model that gives", case, "is asked once more, as text"), {
    for (manual in c(TRUE, FALSE)) {
      model <- local_wire_model(
        "claude",
        list(bad$reply, "THE SUMMARY", "Done."),
        stop_reasons = bad$stop
      )
      calls <- 0L
      tool <- ellmer::tool(
        function(q = "a") calls <<- calls + 1L,
        name = "look",
        description = "Look",
        arguments = list(q = ellmer::type_string(required = FALSE))
      )
      agent <- request_agent(model$chat(), tools = list(tool))
      result <- suppressWarnings(
        if (manual) agent$compact(keep_last = 1) else agent$run_sync("Next")
      )
      if (!manual) {
        expect_identical(result$usage$requests, 3L)
        expect_identical(result$usage$tool_calls, 0L)
        expect_length(runtime_events(agent, "fallback"), 0L)
      }
      compaction <- agent$last_compaction()
      expect_identical(compaction$method, "llm")
      expect_identical(trimws(compaction$summary), "THE SUMMARY")
      expect_identical(attempt_forms(compaction), c("conversation", "text"))
      expect_match(
        conditionMessage(compaction$attempts[[1L]]$condition),
        bad$message
      )
      expect_null(compaction$attempts[[2L]]$condition)
      # Both requests were paid for.
      expect_identical(compaction$usage$requests, 2L)
      expect_equal(compaction$usage$total_tokens, 30)
      expect_identical(calls, 0L)

      bodies <- model$bodies()
      expect_true(all(vapply(bodies[1:2], asks_for_summary, logical(1))))
      expect_length(bodies[[2]]$messages, 1L)
      expect_null(bodies[[2]]$tools)
      expect_match(wire_user_text(bodies[[2]]), "User: Q1", fixed = TRUE)
      expect_identical(agent$get_turns()[1:6], compaction_exchanges(3L))
    }
  })

  test_that(paste("a model that only gives", case, "changes nothing"), {
    for (manual in c(TRUE, FALSE)) {
      model <- local_wire_model(
        "claude",
        list(bad$reply),
        stop_reasons = bad$stop
      )
      agent <- request_agent(model$chat())
      error <- tryCatch(
        suppressWarnings(
          if (manual) agent$compact(keep_last = 1) else agent$run_sync("Next")
        ),
        error = identity
      )
      expect_s3_class(error, "deputy_compaction_error")
      expect_match(conditionMessage(error), bad$message)
      expect_length(model$bodies(), 2L)
      expect_identical(agent$get_turns(), compaction_exchanges(3L))
      expect_identical(agent$get_context_turns(), compaction_exchanges(3L))
      expect_null(agent$compaction_summary())
      expect_null(agent$last_compaction())
      expect_identical(agent$get_system_prompt(), "Base prompt.")

      agent <- request_agent(model$chat(), fallback = "text")
      result <- suppressWarnings(agent$compact(keep_last = 1))
      expect_identical(result$method, "text")
      expect_identical(result$usage$requests, 2L)
      expect_length(result$attempts, 2L)
    }
  })
}

test_that("a request the provider refuses is made again as text", {
  withr::local_options(ellmer_max_tries = 1)
  for (status in c(400L, 413L, 422L)) {
    model <- local_wire_model(
      "openai",
      list(runtime_failure(status), "THE SUMMARY", "Done.")
    )
    agent <- request_agent(model$chat())
    result <- agent$run_sync("Next")
    expect_identical(trimws(result$response), "Done.")
    expect_identical(
      attempt_forms(agent$last_compaction()),
      c("conversation", "text")
    )
  }
  # One that a second form can't help is not.
  model <- local_wire_model("openai", list(runtime_failure(401L)))
  agent <- request_agent(model$chat())
  expect_error(agent$run_sync("Next"), class = "deputy_compaction_error")
  expect_length(model$bodies(), 1L)
})

test_that("a provider that can't be reached is left for the fallback Chats", {
  withr::local_options(ellmer_max_tries = 1)
  model <- local_wire_model("openai", list(runtime_failure(), "Done."))
  backup <- local_runtime_server(list(runtime_reply("BACKUP SUMMARY")))
  agent <- request_agent(
    model$chat(),
    summary_fallback_chats = list(runtime_chat(backup))
  )
  result <- agent$run_sync("Next")
  compaction <- agent$last_compaction()
  expect_identical(trimws(compaction$summary), "BACKUP SUMMARY")
  expect_identical(attempt_forms(compaction), c("conversation", "text"))
  expect_identical(
    vapply(compaction$attempts, `[[`, integer(1), "fallback_index"),
    0:1
  )
  # A fallback Chat is another conversation: it gets the turns as text.
  sent <- backup$requests()[[1L]]$body
  expect_length(sent$messages, 1L)
  expect_null(sent$tools)
  expect_length(runtime_events(agent, "fallback"), 1L)
})

test_that("a summary on another provider gets the exchange without thinking", {
  withr::local_options(ellmer_max_tries = 1)
  model <- local_wire_model("claude", list(runtime_failure(), "Done."))
  backup <- local_wire_model("openai", list("BACKUP SUMMARY"))
  agent <- request_agent(
    model$chat(),
    summary_fallback_chats = list(backup$chat())
  )
  turns <- compaction_exchanges(3L)
  turns[[2L]] <- ellmer::AssistantTurn(list(
    ellmer::ContentThinking(
      "private thought",
      extra = list(signature = "private-signature")
    ),
    ellmer::ContentText("A1")
  ))
  agent$set_turns(turns)
  agent$run_sync("Next")

  expect_identical(wire_signed(model$bodies()[[1L]]), "private-signature")
  expect_identical(agent$get_turns()[1:6], turns)
  body <- backup$bodies()[[1L]]
  sent <- wire_user_text(body)
  expect_match(sent, "User: Q1", fixed = TRUE)
  expect_match(sent, "Assistant: A1", fixed = TRUE)
  expect_no_match(
    wire_json(body),
    "private thought|private-signature|<thinking>"
  )
})

test_that("text retries and local summaries leave out thinking before a later switch", {
  withr::local_options(ellmer_max_tries = 1)
  model <- local_wire_model("claude", list(runtime_failure(400L)))
  agent <- Agent$new(model$chat())
  turns <- compaction_exchanges(3L)
  turns[[2L]] <- ellmer::AssistantTurn(list(
    ellmer::ContentThinking("private thought"),
    ellmer::ContentText("A1")
  ))
  agent$set_turns(turns)
  result <- agent$compact(keep_last = 1, fallback = "text")
  expect_identical(attempt_forms(result), c("conversation", "text"))
  expect_identical(result$method, "text")
  expect_identical(agent$get_turns(), turns)

  next_model <- local_wire_model("openai", list("Done."))
  agent$set_chat(next_model$chat())
  agent$run_sync("Next")
  for (text in c(
    wire_user_text(model$bodies()[[2L]]),
    result$summary,
    wire_user_text(next_model$bodies()[[1L]])[[1L]]
  )) {
    expect_match(text, "Assistant: A1", fixed = TRUE)
    expect_no_match(text, "private thought|<thinking>")
  }
})

test_that("a Chat with a tool of the provider's own is asked over text", {
  model <- local_wire_model("claude", list("THE SUMMARY"))
  search <- ellmer::claude_tool_web_search()
  agent <- request_agent(
    model$chat(),
    tools = list(wire_tool(), search),
    permissions = Permissions(
      web = TRUE,
      tool_allowlist = c("look", search@name)
    )
  )
  agent$compact(keep_last = 1)
  expect_identical(attempt_forms(agent$last_compaction()), "text")
  expect_null(model$bodies()[[1L]]$tools)
})

test_that("a manual compaction asks in the conversation too", {
  for (format in c(wire_formats, "gemini")) {
    model <- local_wire_model(
      format,
      list(
        wire_call("look"),
        "First answer.",
        wire_call("look"),
        "Second answer.",
        "THE SUMMARY"
      )
    )
    agent <- Agent$new(model$chat(), tools = list(wire_tool()))
    agent$run_sync("First question")
    agent$run_sync("Second question")
    result <- agent$compact(keep_last = 1)

    bodies <- model$bodies()
    expect_length(bodies, 5L)
    expect_identical(wire_changes(bodies[4:5]), character())
    expect_true(asks_for_summary(bodies[[5]]))
    expect_identical(attempt_forms(result), "conversation")
    expect_identical(result$usage$requests, 1L)
    expect_equal(result$usage$total_tokens, 15)
  }
})

test_that("cached tokens and cost of the summary request count for the run", {
  cached <- function(text) {
    reply <- runtime_reply(text)
    reply$body <- gsub(
      '"prompt_tokens":10,',
      '"prompt_tokens":10,"prompt_tokens_details":{"cached_tokens":8},',
      reply$body,
      fixed = TRUE
    )
    reply
  }
  server <- local_runtime_server(list(cached("THE SUMMARY"), cached("Done.")))
  agent <- request_agent(runtime_chat(server, name = "OpenAI"))
  result <- agent$run_sync("Next")
  summary <- agent$last_compaction()$usage
  expect_equal(summary$cached_tokens, 8)
  expect_equal(summary$input_tokens, 2)
  expect_equal(summary$output_tokens, 5)
  expect_gt(summary$cost_usd, 0)
  expect_equal(result$usage$cached_tokens, 16)
  expect_equal(result$usage$cost_usd, 2 * summary$cost_usd)
})

test_that("a run that keeps asking for tools compacts and goes on", {
  request <- "Check all 60 items. Keep \u201cthis\u201d  exactly:\n\t{x: 1}"
  model <- local_wire_model(
    "openai",
    c(
      lapply(1:60, function(i) wire_call("look", q = paste("item", i))),
      "All done."
    ),
    summary = "Items were checked."
  )
  agent <- Agent$new(
    counted_chat(model$chat()),
    tools = list(wire_tool(value = strrep("found ", 50))),
    context_policy = ContextPolicy(max_tokens = 3000)
  )

  result <- agent$run_sync(
    request,
    usage_limits = UsageLimits(max_requests = 200)
  )

  expect_identical(trimws(result$response), "All done.")
  expect_identical(result$usage$tool_calls, 60L)
  compactions <- runtime_events(agent, "compaction")
  # Often enough to stay small, but not on every request.
  expect_gte(length(compactions), 2L)
  expect_lte(length(compactions), 8L)
  expect_identical(result$usage$requests, 61L + length(compactions))
  bodies <- model$bodies()
  for (body in bodies) {
    expect_true(request %in% wire_user_text(body))
  }
  expect_lt(length(agent$get_context_turns()), 60L)
  expect_length(agent$get_turns(), 122L)
  expect_identical(agent$get_turns()[[1L]]@text, request)
})

test_that("a long system prompt doesn't make every request compact", {
  model <- local_wire_model(
    "openai",
    c(
      lapply(1:12, function(i) wire_call("look", q = paste("item", i))),
      "All done."
    ),
    summary = "Items were checked."
  )
  # The system prompt alone is above the ceiling, so no compaction can bring
  # the context below it.
  agent <- Agent$new(
    counted_chat(model$chat(system_prompt = strrep("Rules. ", 1000))),
    tools = list(wire_tool(value = strrep("found ", 20))),
    context_policy = ContextPolicy(max_tokens = 1000, compact_to = 0.4)
  )
  result <- agent$run_sync("Check all items.")
  expect_identical(trimws(result$response), "All done.")
  compactions <- runtime_events(agent, "compaction")
  expect_gte(length(compactions), 1L)
  expect_lte(length(compactions), 3L)
})
