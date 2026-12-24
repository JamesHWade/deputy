# Text Deputy adds to a conversation as a user message is a
# ContentRunInstruction: still text for the model, typed for hosts.

run_instructions <- function(turns, kind = NULL) {
  found <- list()
  for (turn in turns) {
    for (content in turn@contents) {
      if (
        S7::S7_inherits(content, ContentRunInstruction) &&
          (is.null(kind) || identical(content@kind, kind))
      ) {
        found[[length(found) + 1L]] <- content
      }
    }
  }
  found
}

test_that("a run instruction is text with a kind", {
  x <- ContentRunInstruction("Answer now.", kind = "wrap_up")
  expect_true(S7::S7_inherits(x, ellmer::ContentText))
  expect_identical(x@text, "Answer now.")
  expect_identical(x@kind, "wrap_up")
  expect_identical(ellmer::contents_text(x), "Answer now.")
  expect_error(ContentRunInstruction("Answer now.", kind = ""), "kind")
  expect_error(
    ContentRunInstruction("Answer now.", kind = c("a", "b")),
    "kind"
  )
})

test_that("every provider sends a run instruction exactly as plain text", {
  text <- paste(
    "You were asked to stop working. No more tools are available.",
    "Answer now with what you have gathered so far,",
    "and say what you could not check or finish."
  )
  typed <- ContentRunInstruction(text, kind = "wrap_up")
  plain <- ellmer::ContentText(text)
  as_json <- getFromNamespace("as_json", "ellmer")
  # Each provider's text method is the one a run instruction dispatches to.
  for (name in names(as_json@methods)) {
    provider_class <- get(sub("^ellmer::", "", name), asNamespace("ellmer"))
    for_text <- tryCatch(
      S7::method(as_json, list(provider_class, ellmer::ContentText)),
      error = function(error) NULL
    )
    if (is.null(for_text)) {
      next
    }
    expect_identical(
      S7::method(as_json, list(provider_class, ContentRunInstruction)),
      for_text,
      label = name
    )
  }
  # And whole request bodies are the same, for the providers that can be
  # made without a server.
  chat_body <- getFromNamespace("chat_body", "ellmer")
  chats <- list(
    openai = ellmer::chat_openai(credentials = function() "x", model = "m"),
    openai_compatible = ellmer::chat_openai_compatible(
      base_url = "http://127.0.0.1:9/v1",
      credentials = function() "x",
      model = "m"
    ),
    anthropic = ellmer::chat_anthropic(
      credentials = function() "x",
      model = "m"
    ),
    gemini = ellmer::chat_google_gemini(
      credentials = function() "x",
      model = "m"
    ),
    groq = ellmer::chat_groq(credentials = function() "x", model = "m"),
    openrouter = ellmer::chat_openrouter(
      credentials = function() "x",
      model = "m"
    )
  )
  body <- function(chat, content) {
    private <- chat$.__enclos_env__$private
    chat_body(
      chat$get_provider(),
      private$model,
      stream = TRUE,
      turns = list(
        ellmer::UserTurn(list(ellmer::ContentText("Compare them"))),
        ellmer::AssistantTurn(list(ellmer::ContentText("Working on it"))),
        ellmer::UserTurn(list(content))
      )
    )
  }
  for (name in names(chats)) {
    expect_identical(
      body(chats[[name]], typed),
      body(chats[[name]], plain),
      label = name
    )
  }
})

test_that("a run instruction survives ellmer's record and replay", {
  turn <- ellmer::UserTurn(list(
    ellmer::ContentText("Your background tasks ended."),
    ContentRunInstruction("Answer now.", kind = "wrap_up")
  ))
  replayed <- ellmer::contents_replay(ellmer::contents_record(turn))
  instruction <- replayed@contents[[2]]
  expect_true(S7::S7_inherits(instruction, ContentRunInstruction))
  expect_identical(instruction@kind, "wrap_up")
  expect_identical(instruction@text, "Answer now.")
  expect_false(S7::S7_inherits(replayed@contents[[1]], ContentRunInstruction))
})

wrapped_up_agent <- function(server) {
  agent <- Agent$new(
    runtime_chat(server),
    tools = list(ellmer::tool(
      function() {
        agent$request_wrap_up("Please stop here.")
        "export-0042"
      },
      name = "export_findings",
      description = "Export the findings"
    )),
    permissions = permissions_full(),
    usage_limits = UsageLimits(max_requests = 5)
  )
  agent
}

test_that("the wrap-up instruction is a run instruction with today's words", {
  server <- local_runtime_server(list(
    runtime_reply(tool = "export_findings"),
    runtime_reply("Exported once.")
  ))
  agent <- wrapped_up_agent(server)

  result <- agent$run_sync("Export the findings")

  expect_identical(result$stop_reason, "wrap_up_requested")
  found <- run_instructions(agent$get_turns(), "wrap_up")
  expect_length(found, 1L)
  expect_identical(
    found[[1]]@text,
    limit_wrap_up_message(wrap_up_request_status("Please stop here."))
  )
  # The model reads the same words, as text.
  messages <- server$requests()[[2]]$body$messages
  last <- messages[[length(messages)]]
  expect_identical(last$role, "user")
  expect_identical(
    unlist(lapply(last$content, `[[`, "text")),
    found[[1]]@text
  )
})

test_that("a saved session keeps its run instructions", {
  server <- local_runtime_server(list(
    runtime_reply(tool = "export_findings"),
    runtime_reply("Exported once.")
  ))
  agent <- wrapped_up_agent(server)
  agent$run_sync("Export the findings")
  path <- withr::local_tempfile(fileext = ".rds")
  suppressMessages(agent$save_session(path))

  restored <- Agent$new(runtime_chat(server))
  suppressMessages(restored$load_session(path))

  found <- run_instructions(restored$get_turns(), "wrap_up")
  expect_length(found, 1L)
  expect_identical(
    found[[1]]@text,
    run_instructions(agent$get_turns(), "wrap_up")[[1]]@text
  )
})

test_that("a Stop hook's message is a run instruction", {
  server <- local_runtime_server(list(
    runtime_reply("First answer."),
    runtime_reply("Second answer.")
  ))
  agent <- Agent$new(runtime_chat(server))
  agent$add_hook(HookMatcher(
    event = "Stop",
    timeout = 0,
    callback = function(reason, context, ...) {
      if (isTRUE(context$stop_hook_active)) {
        return(NULL)
      }
      HookResultStop("Fix the table.")
    }
  ))

  agent$run_sync("Make a table.")

  found <- run_instructions(agent$get_turns(), "stop_hook")
  expect_length(found, 1L)
  expect_identical(found[[1]]@text, "Fix the table.")
  expect_match(
    jsonlite::toJSON(server$requests()[[2]]$body$messages, auto_unbox = TRUE),
    "Fix the table.",
    fixed = TRUE
  )
})

test_that("structured extraction and corrections are run instructions", {
  server <- local_runtime_server(list(
    runtime_reply("work complete"),
    runtime_reply('{"count":0}', stream = FALSE),
    runtime_reply('{"count":1}', stream = FALSE)
  ))
  agent <- Agent$new(runtime_chat(server))

  agent$run_sync(
    "perform the task",
    type = ellmer::type_object(count = ellmer::type_integer()),
    validate = function(x) if (x$count == 1L) TRUE else "count must equal 1",
    max_corrections = 1
  )

  turns <- agent$get_turns()
  extraction <- run_instructions(turns, "structured_extraction")
  expect_length(extraction, 1L)
  expect_match(extraction[[1]]@text, "Extract the requested structured")
  correction <- run_instructions(turns, "structured_correction")
  expect_length(correction, 1L)
  expect_match(correction[[1]]@text, "count must equal 1", fixed = TRUE)
  # The person's task stays plain text.
  expect_false(S7::S7_inherits(turns[[1]]@contents[[1]], ContentRunInstruction))
})

test_that("a subagent's transcript with a run instruction can be inspected", {
  lead_server <- local_runtime_server(list(
    runtime_reply(
      tool = "ask_specialist",
      arguments = list(task = "Find the evidence")
    ),
    runtime_reply("Lead answer.")
  ))
  specialist_server <- local_runtime_server(list(
    runtime_reply(tool = "search_evidence"),
    runtime_reply("Specialist partial answer.")
  ))
  owner <- Agent$new(
    runtime_chat(lead_server),
    permissions = permissions_full(),
    usage_limits = UsageLimits(max_requests = 5),
    delegation_disclosure = DelegationDisclosure(authorize = function(...) TRUE)
  )
  child <- Agent$new(
    runtime_chat(specialist_server),
    tools = list(ellmer::tool(
      function() {
        owner$request_wrap_up("The time limit was reached.")
        "source-1"
      },
      name = "search_evidence",
      description = "Search for evidence"
    )),
    permissions = permissions_full()
  )
  handle <- owner$retain_agent(child, UsageLimits(max_requests = 5))
  owner$register_tool(delegation_tool(
    owner,
    handle,
    "ask_specialist",
    "Ask the specialist",
    UsageLimits(max_requests = 5)
  ))
  owner$run_sync("Answer the question")

  view <- owner$inspect_subagents("owner", transcript = TRUE)[[1]]
  found <- run_instructions(view$turns, "wrap_up")
  expect_length(found, 1L)
  expect_match(found[[1]]@text, "The time limit was reached.", fixed = TRUE)
})

test_that("shinychat::contents_shinychat omits ContentRunInstruction (#365)", {
  skip_if_not_installed("shinychat")

  instr <- ContentRunInstruction(
    "Hook says mind the gap.",
    kind = "hook_context"
  )
  expect_null(shinychat::contents_shinychat(instr))

  # Mixed turn keeps user text and drops the instruction.
  mixed_turn <- ellmer::UserTurn(list(
    ContentRunInstruction("Summary text.", kind = "compaction_summary"),
    ellmer::ContentText("Real question")
  ))
  expect_identical(
    shinychat::contents_shinychat(mixed_turn),
    list("Real question")
  )

  # On an Agent (and LeadAgent), instruction-only turns are dropped completely
  # with no empty user bubbles and no leaked instruction text.
  for (agent in list(
    Agent$new(create_mock_chat()),
    LeadAgent$new(create_mock_chat())
  )) {
    agent$set_turns(list(
      ellmer::UserTurn("Real question"),
      ellmer::AssistantTurn("Looking"),
      ellmer::UserTurn(list(instr)),
      ellmer::AssistantTurn("Final.")
    ))
    messages <- shinychat::contents_shinychat(agent)
    expect_length(messages, 2L)
    expect_identical(messages[[1L]]$role, "user")
    expect_identical(messages[[1L]]$content, "Real question")
    expect_identical(messages[[2L]]$role, "assistant")
    expect_match(messages[[2L]]$content, "Looking", fixed = TRUE)
    expect_match(messages[[2L]]$content, "Final.", fixed = TRUE)
    expect_false(grepl(
      "mind the gap",
      paste(unlist(messages), collapse = " "),
      fixed = TRUE
    ))
  }

  # Instruction beside a tool result keeps the tool result in the assistant turn.
  req <- ellmer::ContentToolRequest(
    id = "c1",
    name = "look",
    arguments = list()
  )
  res <- ellmer::ContentToolResult(value = "found", request = req)
  agent <- Agent$new(create_mock_chat())
  agent$set_turns(list(
    ellmer::UserTurn("Check"),
    ellmer::AssistantTurn(list(req)),
    ellmer::UserTurn(list(res, instr)),
    ellmer::AssistantTurn("Done.")
  ))
  messages <- shinychat::contents_shinychat(agent)
  expect_length(messages, 2L)
  expect_identical(
    vapply(messages, `[[`, character(1), "role"),
    c("user", "assistant")
  )
})
