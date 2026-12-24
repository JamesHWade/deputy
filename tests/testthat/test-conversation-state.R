conversation_state_turns <- function() {
  request <- ellmer::ContentToolRequest(
    id = "conversation-state-tool",
    name = "search",
    arguments = list()
  )
  list(
    create_mock_user_turn("Earlier question"),
    ellmer::AssistantTurn(contents = list(request)),
    ellmer::UserTurn(
      contents = list(
        ellmer::ContentToolResult(
          value = "conversation state result",
          request = request
        )
      )
    ),
    create_mock_assistant_turn("Earlier answer"),
    create_mock_user_turn("Latest question")
  )
}

conversation_state_result_values <- function(turns) {
  unlist(lapply(turns, function(turn) {
    vapply(
      Filter(
        function(content) {
          S7::S7_inherits(content, ellmer::ContentToolResult)
        },
        turn@contents
      ),
      function(content) content@value,
      character(1)
    )
  }))
}

test_that("an agent without a system prompt never sends an empty one", {
  server <- local_runtime_server(rep(list(runtime_reply("Hello.")), 3L))
  agent <- Agent$new(runtime_chat(server))
  agent$run_sync("Go")
  # shinychat gives a reopened conversation back this way.
  agent$set_turns(agent$get_turns())
  expect_null(agent$get_system_prompt())
  agent$run_sync("Again")

  # A summary adds no system prompt, and neither does the new conversation
  # that drops it.
  agent$compact(keep_last = 0L, summary = "They said hello.")
  expect_match(agent$compaction_summary(), "They said hello.", fixed = TRUE)
  expect_null(agent$get_system_prompt())
  agent$set_turns(list())
  expect_null(agent$get_system_prompt())
  agent$run_sync("New")

  roles <- lapply(server$requests(), function(request) {
    vapply(request$body$messages, function(message) message$role, character(1))
  })
  expect_identical(
    roles,
    list("user", c("user", "assistant", "user"), "user")
  )
})

test_that("compaction after provider fallback uses the active Chat clone", {
  withr::local_options(ellmer_max_tries = 1)
  primary <- local_runtime_server(list(runtime_failure()))
  backup <- local_runtime_server(list(
    runtime_reply("Fallback task response"),
    runtime_reply("Second response"),
    runtime_reply("Fallback summary", stream = FALSE)
  ))
  agent <- Agent$new(
    runtime_chat(primary, "primary"),
    fallback_chats = list(runtime_chat(backup, "backup"))
  )

  result <- agent$run_sync("Continue the task")
  agent$run_sync("And then?")
  before <- agent$get_turns()
  compaction <- agent$compact(keep_last = 0L)

  expect_identical(trimws(result$response), "Fallback task response")
  expect_identical(agent$get_model(), "backup")
  expect_identical(compaction$method, "llm")
  expect_identical(trimws(compaction$summary), "Fallback summary")
  expect_length(primary$requests(), 1L)
  expect_length(backup$requests(), 3L)
  expect_length(agent$get_context_turns(), 2L)
  expect_identical(agent$get_turns(), before)
})

test_that("automatic compaction rejects a PreCompact prompt and history mutation", {
  server <- local_runtime_server(list(runtime_reply("Stale summary")))
  agent <- Agent$new(
    runtime_compaction_chat(server),
    context_policy = ContextPolicy(max_tokens = 50)
  )
  replacement <- list(ellmer::UserTurn("Host replacement"))
  agent$add_hook(HookMatcher(
    event = "PreCompact",
    timeout = 0,
    callback = function(...) {
      agent$set_system_prompt("Host replacement prompt")
      agent$set_turns(replacement)
      NULL
    }
  ))

  error <- tryCatch(agent$run_sync("Continue"), error = identity)

  expect_s3_class(error, "deputy_compaction_conflict")
  expect_identical(agent$get_system_prompt(), "Host replacement prompt")
  expect_identical(agent$get_turns(), replacement)
  expect_identical(agent$get_context_turns(), replacement)
  expect_null(agent$last_compaction())
  expect_identical(agent$last_run()$stop_reason, "error")
  expect_length(server$requests(), 1L)
})

test_that("failed session installation preserves compacted receiver state", {
  directory <- withr::local_tempdir(
    pattern = "deputy-session-install-rollback-"
  )
  policy <- ContextPolicy(
    max_tokens = NULL,
    max_tool_result_bytes = 32,
    offload_dir = directory
  )
  result_tool <- function(value) {
    ellmer::tool(
      fun = function() value,
      name = "large_result",
      description = "Return a large result.",
      arguments = list()
    )
  }

  # Leave an old result envelope in the receiver's session directory while
  # constructing the receiver without a reader. This makes reader installation
  # part of the session restore transaction rather than prior setup.
  stale_value <- paste(rep("stale receiver result", 100), collapse = " ")
  stale_owner <- Agent$new(
    chat = create_mock_chat(),
    tools = list(result_tool(stale_value)),
    context_policy = policy,
    session_id = "session-install-receiver"
  )
  stale_reference <- stale_owner$get_tools()[["large_result"]]()

  source_value <- paste(rep("loaded source result", 100), collapse = " ")
  source <- Agent$new(
    chat = create_mock_chat(),
    tools = list(result_tool(source_value)),
    context_policy = policy,
    session_id = "session-install-source",
    system_prompt = "Source prompt"
  )
  loaded_reference <- source$get_tools()[["large_result"]]()
  source$set_turns(list(create_mock_user_turn(loaded_reference)))
  session_file <- file.path(directory, "source-session.rds")
  suppressMessages(source$save_session(session_file))

  receiver_chat <- create_mock_chat()
  receiver <- Agent$new(
    chat = receiver_chat,
    context_policy = policy,
    session_id = "session-install-receiver"
  )
  stale_request <- ellmer::ContentToolRequest(
    id = "stale-call",
    name = "large_result",
    arguments = list()
  )
  receiver$set_system_prompt("Receiver prompt")
  receiver$set_turns(list(
    create_mock_user_turn("Old receiver question"),
    ellmer::AssistantTurn(contents = list(stale_request)),
    ellmer::UserTurn(
      contents = list(
        ellmer::ContentToolResult(
          value = stale_reference,
          request = stale_request
        )
      )
    ),
    create_mock_assistant_turn("Old receiver answer"),
    create_mock_user_turn("Recent receiver question")
  ))
  receiver$microcompact(keep_last = 1L, marker = "[receiver cleared]")
  receiver$compact(keep_last = 1L, summary = "Receiver summary")

  before_turns <- receiver$get_turns()
  before_context <- receiver$get_context_turns()
  before_prompt <- receiver$get_system_prompt()
  before_tools <- receiver$get_tools()
  expect_false(identical(before_turns, before_context))
  expect_identical(receiver$resolve_tool_result(stale_reference), stale_value)

  reject_reader <- TRUE
  original_set_tools <- receiver_chat$set_tools
  receiver_chat$set_tools <- function(tools) {
    original_set_tools(tools)
    if (reject_reader && "deputy_read_tool_result" %in% names(tools)) {
      stop("recovered reader registration failed")
    }
  }

  expect_error(
    suppressMessages(receiver$load_session(session_file)),
    "recovered reader registration failed",
    class = "deputy_session_load"
  )
  expect_identical(receiver$get_turns(), before_turns)
  expect_identical(receiver$get_context_turns(), before_context)
  expect_identical(receiver$get_system_prompt(), before_prompt)
  expect_identical(receiver$resolve_tool_result(stale_reference), stale_value)
  expect_error(receiver$resolve_tool_result(loaded_reference), "not found")
  expect_identical(receiver$get_tools(), before_tools)

  reject_reader <- FALSE
  suppressMessages(receiver$load_session(session_file))

  expect_identical(receiver$get_system_prompt(), source$get_system_prompt())
  expect_identical(
    lapply(receiver$get_turns(), ellmer::contents_record),
    lapply(source$get_turns(), ellmer::contents_record)
  )
  expect_identical(
    lapply(receiver$get_context_turns(), ellmer::contents_record),
    lapply(source$get_context_turns(), ellmer::contents_record)
  )
  expect_error(receiver$resolve_tool_result(stale_reference), "not found")
  expect_identical(receiver$resolve_tool_result(loaded_reference), source_value)
  expect_true("deputy_read_tool_result" %in% names(receiver$get_tools()))
  expect_match(
    receiver$get_tools()[["deputy_read_tool_result"]](
      loaded_reference,
      max_chars = 64L
    ),
    "loaded source result",
    fixed = TRUE
  )
})

test_that("failed same-Chat initialization preserves compacted state", {
  chat <- create_compaction_mock_chat()
  chat$set_turns(c(compaction_exchanges(1L), conversation_state_turns()))
  agent <- Agent$new(
    chat = chat,
    system_prompt = "Receiver prompt"
  )
  agent$microcompact(keep_last = 2L, marker = "[receiver cleared]")
  agent$compact(keep_last = 4L, summary = "Receiver summary")

  before_turns <- lapply(agent$get_turns(), ellmer::contents_record)
  before_context <- lapply(
    agent$get_context_turns(),
    ellmer::contents_record
  )
  before_prompt <- agent$get_system_prompt()
  before_values <- conversation_state_result_values(agent$get_turns())
  expect_identical(agent$compaction_summary(), "Receiver summary")
  expect_true(
    "[receiver cleared]" %in%
      conversation_state_result_values(agent$get_context_turns())
  )

  expect_error(
    agent$initialize(chat, context_policy = "not a policy"),
    "ContextPolicy"
  )

  expect_identical(
    lapply(agent$get_turns(), ellmer::contents_record),
    before_turns
  )
  expect_identical(
    lapply(agent$get_context_turns(), ellmer::contents_record),
    before_context
  )
  expect_identical(agent$get_system_prompt(), before_prompt)
  expect_identical(
    conversation_state_result_values(agent$get_turns()),
    before_values
  )

  expect_identical(
    agent$microcompact(keep_last = 0L, marker = "[second clear]")$cleared,
    0L
  )
  expect_identical(
    lapply(agent$get_turns(), ellmer::contents_record),
    before_turns
  )
  expect_identical(
    conversation_state_result_values(agent$get_turns()),
    before_values
  )

  agent$compact(keep_last = 2L, summary = "Retry summary")
  expect_identical(
    lapply(agent$get_turns(), ellmer::contents_record),
    before_turns
  )
  expect_identical(
    conversation_state_result_values(agent$get_turns()),
    before_values
  )
  expect_identical(agent$compaction_summary(), "Retry summary")
})

test_that("a stale automatic plan is rejected before catalogs are written", {
  reference <- paste0(
    "deputy://tool-result/result_",
    strrep("a", 64L),
    "?text_sha256=",
    strrep("b", 64L)
  )
  chat <- create_compaction_mock_chat()
  chat$set_turns(list(
    ellmer::UserTurn(paste("Keep", reference)),
    ellmer::AssistantTurn("Kept."),
    create_mock_user_turn("Latest question"),
    create_mock_assistant_turn("Latest answer")
  ))
  agent <- Agent$new(chat = chat)
  handles_called <- FALSE
  local_mocked_bindings(
    compaction_reference_handles = function(...) {
      handles_called <<- TRUE
      cli::cli_abort("Catalog written for a stale plan.")
    }
  )
  private <- agent$.__enclos_env__$private
  plan <- private$prepare_compaction(4L, NULL, TRUE, NULL)
  replacement <- list(ellmer::UserTurn("Host replacement"))
  agent$set_turns(replacement)

  error <- tryCatch(
    private$install_compaction(plan, "Stale summary", "text", AgentUsage()),
    error = identity
  )

  expect_s3_class(error, "deputy_compaction_conflict")
  expect_false(handles_called)
  expect_identical(agent$get_turns(), replacement)
})

test_that("re-initializing with a different Chat starts a new conversation", {
  chat <- create_compaction_mock_chat()
  chat$set_turns(conversation_state_turns())
  agent <- Agent$new(chat = chat, system_prompt = "First prompt")
  agent$microcompact(keep_last = 2L, marker = "[first cleared]")
  agent$compact(keep_last = 2L, summary = "First summary")

  other <- create_compaction_mock_chat()
  other_turns <- list(
    create_mock_user_turn("Other question"),
    create_mock_assistant_turn("Other answer")
  )
  other$set_turns(other_turns)
  agent$initialize(other, system_prompt = "Other prompt")

  expect_identical(
    lapply(agent$get_turns(), ellmer::contents_record),
    lapply(other_turns, ellmer::contents_record)
  )
  expect_identical(agent$get_context_turns(), agent$get_turns())
  expect_null(agent$compaction_summary())
})

test_that("a bad argument to initialize() keeps the previous conversation", {
  chat <- create_compaction_mock_chat()
  chat$set_turns(conversation_state_turns())
  agent <- Agent$new(chat = chat, system_prompt = "First prompt")
  agent$compact(keep_last = 2L, summary = "First summary")
  before_turns <- lapply(agent$get_turns(), ellmer::contents_record)
  before_prompt <- agent$get_system_prompt()

  other <- create_compaction_mock_chat()
  expect_error(
    agent$initialize(other, context_policy = "not a policy"),
    "ContextPolicy"
  )
  expect_error(
    agent$initialize(other, tools = list("not a tool")),
    class = "deputy_tool_registration"
  )
  # A trusted-results policy is checked against the registry after the
  # switch; its failure switches back.
  expect_error(
    agent$initialize(
      other,
      tools = list(tool_run_r_code),
      trusted_results = TrustedResults(forecast = "get_forecast")
    ),
    "must remain registered"
  )

  expect_identical(
    lapply(agent$get_turns(), ellmer::contents_record),
    before_turns
  )
  expect_identical(agent$get_system_prompt(), before_prompt)
  expect_identical(agent$compaction_summary(), "First summary")
})

test_that("a failed switch to another Chat keeps ownership of the first", {
  first <- ellmer::chat_openai(credentials = function() "unused", echo = "none")
  second <- ellmer::chat_openai(
    credentials = function() "unused",
    echo = "none"
  )
  agent <- Agent$new(first)

  expect_error(
    agent$initialize(
      second,
      tools = list(tool_run_r_code),
      trusted_results = TrustedResults(forecast = "get_forecast")
    ),
    "must remain registered"
  )

  expect_length(chat_owners(second), 0L)
  expect_length(chat_owners(first), 1L)
  expect_identical(chat_owners(first)[[1L]], agent)
})

test_that("a failed reinitialization keeps the Agent's settings", {
  chat <- ellmer::chat_openai(credentials = function() "unused", echo = "none")
  agent <- Agent$new(chat, permissions = permissions_readonly())
  agent$add_hook(HookMatcher(event = "Stop", callback = function(...) NULL))
  permissions <- agent$permissions
  hooks <- agent$hooks
  agent_id <- agent$agent_id

  # The same Chat and a different one: the trusted-results check runs last.
  for (target in list(
    chat,
    ellmer::chat_openai(
      credentials = function() "unused",
      echo = "none"
    )
  )) {
    expect_error(
      agent$initialize(
        target,
        tools = list(tool_run_r_code),
        permissions = permissions_full(),
        agent_id = "agent_other",
        trusted_results = TrustedResults(forecast = "get_forecast")
      ),
      "must remain registered"
    )
    expect_identical(agent$permissions, permissions)
    expect_identical(agent$hooks, hooks)
    expect_identical(agent$agent_id, agent_id)
    expect_null(agent$trusted_results)
  }
})

test_that("a rejected Chat keeps none of the Agent's tools or callbacks", {
  first <- ellmer::chat_openai(credentials = function() "unused", echo = "none")
  second <- ellmer::chat_openai(
    credentials = function() "unused",
    echo = "none"
  )
  agent <- Agent$new(first)
  unlockBinding("on_tool_result", second)
  second$on_tool_result <- function(...) cli::cli_abort("Injected failure")
  lockBinding("on_tool_result", second)

  expect_error(
    agent$initialize(second, tools = list(tool_read_file)),
    "Injected failure"
  )

  callbacks <- second$.__enclos_env__$private$callback_on_tool_request
  expect_identical(callbacks$count(), 0L)
  expect_length(second$get_tools(), 0L)
  expect_length(chat_owners(second), 0L)
  expect_identical(chat_owners(first)[[1L]], agent)
  expect_false("read_file" %in% names(first$get_tools()))
})

test_that("a failed same-Chat reinitialization leaves its tools and callbacks", {
  chat <- ellmer::chat_openai(credentials = function() "unused", echo = "none")
  agent <- Agent$new(chat, tools = list(tool_read_file))
  tools <- chat$get_tools()
  callbacks <- chat$.__enclos_env__$private$callback_on_tool_request
  count <- callbacks$count()
  unlockBinding("on_tool_result", chat)
  original <- chat$on_tool_result
  chat$on_tool_result <- function(...) cli::cli_abort("Injected failure")
  lockBinding("on_tool_result", chat)
  withr::defer({
    unlockBinding("on_tool_result", chat)
    chat$on_tool_result <- original
    lockBinding("on_tool_result", chat)
  })

  expect_error(
    agent$initialize(chat, tools = list(tool_list_files)),
    "Injected failure"
  )

  expect_identical(callbacks$count(), count)
  expect_identical(names(chat$get_tools()), names(tools))
  expect_identical(chat_owners(chat)[[1L]], agent)
})
