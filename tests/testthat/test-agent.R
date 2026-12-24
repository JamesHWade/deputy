# Tests for Agent class
# Note: create_mock_chat is defined in helper-mocks.R

test_that("Agent initializes correctly", {
  mock_chat <- create_mock_chat()
  agent <- Agent$new(chat = mock_chat)

  expect_s3_class(agent, "Agent")
  expect_s7_class(agent$permissions, Permissions)
  expect_s3_class(agent$hooks, "HookRegistry")
  expect_equal(agent$working_dir, getwd())
})

test_that("Agent initializes with custom permissions", {
  mock_chat <- create_mock_chat()
  perms <- permissions_readonly()
  agent <- Agent$new(chat = mock_chat, permissions = perms)

  expect_equal(agent$permissions$mode, "readonly")
})

test_that("Agent core fields are immutable after construction", {
  mock_chat <- create_mock_chat()
  agent <- Agent$new(chat = mock_chat)

  original_permissions <- agent$permissions
  original_hooks <- agent$hooks
  original_working_dir <- agent$working_dir

  expect_error(
    agent$chat <- create_mock_chat(),
    "locked binding"
  )
  expect_error(
    agent$permissions <- permissions_readonly(),
    "immutable after construction"
  )
  expect_error(
    agent$working_dir <- tempdir(),
    "immutable after construction"
  )
  expect_error(
    agent$hooks <- HookRegistry$new(),
    "immutable after construction"
  )

  expect_true(is.function(agent$chat))
  expect_identical(agent$permissions, original_permissions)
  expect_identical(agent$hooks, original_hooks)
  expect_identical(agent$working_dir, original_working_dir)
})

test_that("Agent initializes with tools", {
  mock_chat <- create_mock_chat()
  agent <- Agent$new(
    chat = mock_chat,
    tools = tools_file()
  )

  tools <- mock_chat$get_tools()
  expect_true(length(tools) >= 3)
  expect_true("read_file" %in% names(tools))
})

test_that("Agent initializes with system prompt", {
  mock_chat <- create_mock_chat()
  agent <- Agent$new(
    chat = mock_chat,
    system_prompt = "You are a helpful assistant."
  )

  expect_equal(mock_chat$get_system_prompt(), "You are a helpful assistant.")
})

test_that("reinitializing an Agent starts with the supplied configuration", {
  skill_tool <- ellmer::tool(
    fun = function() "from skill",
    name = "skill_tool",
    description = "Return the skill value.",
    arguments = list()
  )
  supplied_tool <- ellmer::tool(
    fun = function() "from supplied chat",
    name = "supplied_chat_tool",
    description = "Return the supplied Chat value.",
    arguments = list()
  )
  chat <- create_mock_chat()
  agent <- Agent$new(chat, system_prompt = "Original prompt.")
  suppressMessages(agent$load_skill(Skill(
    "plain",
    prompt = "Use plain words.",
    tools = list(skill_tool)
  )))
  agent$add_hook(HookMatcher(
    event = "PreToolUse",
    callback = function(...) NULL
  ))

  agent$initialize(chat, system_prompt = "Fresh prompt.")

  expect_identical(agent$skills(), list())
  expect_identical(agent$get_system_prompt(), "Fresh prompt.")
  expect_named(agent$get_tools(), c("skill_tool", "deputy_read_tool_result"))
  expect_equal(agent$hooks$count(), 0L)

  agent$set_system_prompt("Replacement prompt.")
  expect_identical(agent$get_system_prompt(), "Replacement prompt.")

  supplied_chat <- create_mock_chat()
  supplied_chat$set_system_prompt("Supplied Chat prompt.")
  supplied_chat$register_tool(supplied_tool)
  agent$initialize(supplied_chat)

  expect_identical(agent$skills(), list())
  expect_identical(agent$get_system_prompt(), "Supplied Chat prompt.")
  expect_named(
    agent$get_tools(),
    c("supplied_chat_tool", "deputy_read_tool_result")
  )
})

test_that("failed reinitialization restores skills and conversation state", {
  chat <- create_mock_chat()
  original_turns <- list(
    create_mock_user_turn("Original question"),
    create_mock_assistant_turn("Original answer")
  )
  chat$set_turns(original_turns)
  agent <- Agent$new(chat, system_prompt = "Original prompt.")
  suppressMessages(agent$load_skill(Skill(
    "plain",
    prompt = "Use plain words."
  )))
  original_prompt <- agent$get_system_prompt()
  original_skills <- agent$skills()
  original_tools <- agent$get_tools()

  incoming_chat <- create_mock_chat()
  incoming_chat$set_system_prompt("Supplied prompt.")
  supplied_tool <- ellmer::tool(
    fun = function() "supplied",
    name = "supplied_tool",
    description = "Return the supplied value.",
    arguments = list()
  )
  incoming_chat$register_tool(supplied_tool)
  register_request <- incoming_chat$on_tool_request
  incoming_chat$on_tool_request <- function(callback) {
    stop("tool request registration failed")
  }

  expect_error(
    agent$initialize(incoming_chat, system_prompt = "Attempted prompt."),
    "tool request registration failed",
    class = "simpleError"
  )

  expect_identical(agent$skills(), original_skills)
  expect_identical(agent$get_system_prompt(), original_prompt)
  expect_identical(agent$get_turns(), original_turns)
  expect_identical(agent$get_tools(), original_tools)
  expect_identical(incoming_chat$get_system_prompt(), "Supplied prompt.")
  expect_named(incoming_chat$get_tools(), "supplied_tool")
  expect_identical(chat_owners(chat), list(agent))
  expect_length(chat_owners(incoming_chat), 0L)

  incoming_chat$on_tool_request <- register_request
  expect_no_error(Agent$new(incoming_chat))
})

test_that("Agent register_tool works", {
  mock_chat <- create_mock_chat()
  agent <- Agent$new(chat = mock_chat)

  agent$register_tool(tool_read_file)
  tools <- mock_chat$get_tools()
  expect_true("read_file" %in% names(tools))
})

test_that("Agent register_tools works", {
  mock_chat <- create_mock_chat()
  agent <- Agent$new(chat = mock_chat)

  agent$register_tools(tools_file())
  tools <- mock_chat$get_tools()
  expect_true(length(tools) >= 3)
})

test_that("Agent add_hook works", {
  mock_chat <- create_mock_chat()
  agent <- Agent$new(chat = mock_chat)

  expect_equal(agent$hooks$count(), 0)

  agent$add_hook(HookMatcher(
    event = "PreToolUse",
    callback = function(...) NULL
  ))

  expect_equal(agent$hooks$count(), 1)
})

test_that("Agent add_hook rejects non-HookMatcher", {
  mock_chat <- create_mock_chat()
  agent <- Agent$new(chat = mock_chat)

  expect_error(
    agent$add_hook("not a hook"),
    "HookMatcher"
  )
})

test_that("Agent cost returns correct structure", {
  mock_chat <- create_mock_chat()
  agent <- Agent$new(chat = mock_chat)

  cost <- agent$cost()

  expect_named(
    cost,
    c("input", "output", "cached", "total", "complete", "missing")
  )
  expect_identical(cost$complete, TRUE)
  expect_identical(cost$missing, 0L)
})

test_that("Agent cost reports incomplete provider records", {
  mock_chat <- create_mock_chat()
  mock_chat$get_tokens <- function() {
    data.frame(
      input = c(10, 20),
      output = c(2, 4),
      cached_input = c(0, 5),
      cost = c(0.01, NA_real_)
    )
  }
  agent <- Agent$new(chat = mock_chat)

  cost <- agent$cost()

  expect_identical(cost$total, NA_real_)
  expect_identical(cost$complete, FALSE)
  expect_identical(cost$missing, 1L)
})

test_that("Agent usage and cost cover turns removed by compaction", {
  chat <- ellmer::chat_openai(
    model = "gpt-4o-mini",
    credentials = function() "unused"
  )
  turns <- list()
  for (i in 1:4) {
    turns <- c(
      turns,
      list(
        ellmer::UserTurn(list(ellmer::ContentText(paste("Question", i)))),
        ellmer::AssistantTurn(
          list(ellmer::ContentText(paste("Answer", i))),
          tokens = c(100, 20, 0),
          cost = 0.01
        )
      )
    )
  }
  chat$set_turns(turns)
  agent <- Agent$new(chat)
  before <- agent$usage()

  suppressMessages(agent$compact(keep_last = 2, summary = "Earlier answers."))

  expect_length(agent$get_context_turns(), 2L)
  after <- agent$usage()
  expect_equal(after$requests, 4)
  expect_equal(after$input_tokens, 400)
  expect_equal(after$output_tokens, 80)
  expect_equal(after$cost_usd, before$cost_usd)
  cost <- agent$cost()
  expect_equal(cost$total, 0.04)
  expect_identical(cost$complete, TRUE)
})

test_that("Agent usage counts the tool calls the model asked for", {
  request <- ellmer::ContentToolRequest(
    id = "call_1",
    name = "read_file",
    arguments = list(path = "notes.txt")
  )
  chat <- ellmer::chat_openai(
    model = "gpt-4o-mini",
    credentials = function() "unused"
  )
  chat$set_turns(list(
    ellmer::UserTurn(list(ellmer::ContentText("Read my notes"))),
    ellmer::AssistantTurn(list(request), tokens = c(10, 5, 0), cost = 0.001),
    ellmer::UserTurn(list(ellmer::ContentToolResult(
      value = "Buy milk",
      request = request
    ))),
    ellmer::AssistantTurn(
      list(ellmer::ContentText("Buy milk.")),
      tokens = c(20, 5, 0),
      cost = 0.001
    )
  ))
  agent <- Agent$new(chat)

  usage <- agent$usage()

  expect_equal(usage$requests, 2)
  expect_equal(usage$tool_calls, 1)
})

test_that("Agent provider returns correct structure", {
  mock_chat <- create_mock_chat()
  agent <- Agent$new(chat = mock_chat)

  provider <- agent$provider()

  expect_equal(provider$name, "mock")
  expect_equal(provider$model, "test-model")
})

test_that("Agent provider surfaces model access errors", {
  mock_chat <- create_mock_chat()
  mock_chat$get_model <- function() stop("no model available")
  agent <- Agent$new(chat = mock_chat)

  expect_error(agent$provider(), "no model available")
})

test_that("Agent turns returns list", {
  mock_chat <- create_mock_chat()
  agent <- Agent$new(chat = mock_chat)

  turns <- agent$turns()
  expect_type(turns, "list")
})

test_that("Agent validates chat argument", {
  expect_error(
    Agent$new(chat = "not a chat"),
    "ellmer Chat"
  )
})

test_that("Agent save_session creates file", {
  mock_chat <- create_mock_chat()
  agent <- Agent$new(chat = mock_chat)

  withr::local_tempdir(pattern = "deputy-test") -> temp_dir
  session_file <- file.path(temp_dir, "session.rds")

  agent$save_session(session_file)

  expect_true(file.exists(session_file))

  # Check session contents
  session <- readRDS(session_file)
  expect_identical(session$schema_version, 3L)
  expect_named(
    session,
    c(
      "schema_version",
      "turns",
      "compacted_turns",
      "cleared_tool_results",
      "system_prompt",
      "compaction_summary",
      "tool_result_envelopes",
      "run_context",
      "file_checkpoint_state",
      "metadata"
    )
  )
})

test_that("Agent load_session restores chat state but preserves authority", {
  source_chat <- create_mock_chat()
  withr::local_tempdir(pattern = "deputy-test") -> temp_dir
  saved_working_dir <- file.path(temp_dir, "saved-session-dir")
  receiver_working_dir <- file.path(temp_dir, "receiver-dir")
  dir.create(saved_working_dir)
  dir.create(receiver_working_dir)
  saved_turns <- list(
    create_mock_user_turn("Remember this"),
    create_mock_assistant_turn("Conversation restored")
  )
  source_chat$set_turns(saved_turns)
  source <- Agent$new(
    chat = source_chat,
    system_prompt = "Test prompt",
    permissions = permissions_readonly(),
    working_dir = saved_working_dir
  )
  session_file <- file.path(temp_dir, "session.rds")
  suppressWarnings(suppressMessages(source$save_session(session_file)))

  receiver_chat <- create_mock_chat()
  receiver_permissions <- permissions_standard(receiver_working_dir)
  receiver_policy <- ContextPolicy(max_tokens = NULL, fallback = "text")
  receiver <- Agent$new(
    chat = receiver_chat,
    permissions = receiver_permissions,
    context_policy = receiver_policy,
    working_dir = receiver_working_dir
  )
  configured_working_dir <- receiver$working_dir
  suppressMessages(receiver$load_session(session_file))

  expect_equal(receiver_chat$get_system_prompt(), "Test prompt")
  expect_equal(receiver_chat$get_turns(), saved_turns)
  expect_identical(receiver$permissions, receiver_permissions)
  expect_identical(receiver$context_policy, receiver_policy)
  expect_identical(receiver$working_dir, configured_working_dir)
})

test_that("Agent sessions preserve cumulative compaction context", {
  root <- withr::local_tempdir(pattern = "deputy-session-compaction-")
  source_chat <- create_mock_chat()
  source_chat$set_turns(list(
    create_mock_user_turn("Original question"),
    create_mock_assistant_turn("Original answer"),
    create_mock_user_turn("Follow-up"),
    create_mock_assistant_turn("Follow-up answer")
  ))
  source <- Agent$new(chat = source_chat)
  source$compact(keep_last = 1L, summary = "Saved cumulative summary")
  session_file <- file.path(root, "session.rds")
  suppressMessages(source$save_session(session_file))

  probe <- new.env(parent = emptyenv())
  receiver <- Agent$new(
    chat = create_compaction_mock_chat(
      responses = list("Merged summary"),
      probe = probe
    )
  )
  suppressMessages(receiver$load_session(session_file))
  private <- receiver$.__enclos_env__$private
  turns <- c(
    receiver$get_context_turns(),
    list(create_mock_user_turn("New question"))
  )
  private$generate_compaction_summary(turns)
  expect_identical(probe$summary_call$turns, turns)
  expect_match(
    turns[[1L]]@contents[[1L]]@text,
    "Saved cumulative summary",
    fixed = TRUE
  )
  # Asked over text, the earlier summary is quoted apart.
  text <- private$compaction_summary_prompt(turns)
  expect_match(
    text,
    "Existing summary from earlier compactions:\nSaved cumulative summary",
    fixed = TRUE
  )
  expect_length(gregexpr("Saved cumulative summary", text)[[1L]], 1L)
})

test_that("Agent load_session validates payload before mutating conversation", {
  root <- withr::local_tempdir(pattern = "deputy-session-atomic-")
  session_file <- file.path(root, "malformed.rds")
  old_turns <- list(create_mock_user_turn("old turn"))
  chat <- create_mock_chat()
  chat$set_turns(old_turns)
  chat$set_system_prompt("old prompt")
  agent <- Agent$new(chat = chat, working_dir = root)

  saveRDS(
    list(
      schema_version = 3L,
      turns = list(create_mock_user_turn("new turn")),
      compacted_turns = list(),
      system_prompt = "new prompt",
      compaction_summary = NULL,
      tool_result_envelopes = list(),
      run_context = list(),
      hook_context = new.env(parent = emptyenv()),
      file_checkpoint_state = NULL,
      metadata = list(session_id = "malformed-session")
    ),
    session_file
  )

  expect_error(
    suppressMessages(agent$load_session(session_file)),
    class = "deputy_session_load"
  )
  expect_equal(chat$get_turns(), old_turns)
  expect_identical(chat$get_system_prompt(), "old prompt")

  saveRDS(
    list(
      schema_version = 1L,
      turns = list(create_mock_user_turn("unsafe session")),
      system_prompt = "unsafe prompt",
      run_context = list(),
      file_checkpoint_state = NULL,
      metadata = list()
    ),
    session_file
  )
  expect_error(
    suppressMessages(agent$load_session(session_file)),
    "expected version 3",
    class = "deputy_session_load"
  )
  expect_equal(chat$get_turns(), old_turns)
  expect_identical(chat$get_system_prompt(), "old prompt")
})

test_that("Agent load_session validates file exists", {
  mock_chat <- create_mock_chat()
  agent <- Agent$new(chat = mock_chat)

  expect_error(
    agent$load_session("/nonexistent/file.rds"),
    "not found"
  )
})

test_that("Agent print works", {
  mock_chat <- create_mock_chat()
  agent <- Agent$new(chat = mock_chat)

  output <- capture.output(print(agent))

  expect_true(any(grepl("Agent", output)))
  expect_true(any(grepl("provider", output)))
  expect_true(any(grepl("mock", output)))
})

# Compaction tests
test_that("compact method exists", {
  mock_chat <- create_mock_chat()
  agent <- Agent$new(chat = mock_chat)

  expect_true("compact" %in% names(agent))
  expect_true(is.function(agent$compact))
})

test_that("compact does nothing when not enough turns", {
  mock_chat <- create_mock_chat()
  agent <- Agent$new(chat = mock_chat)

  # With no turns, compact should do nothing
  output <- capture.output(
    result <- agent$compact(keep_last = 4),
    type = "message"
  )

  expect_s7_class(result, DeputyCompaction)
  expect_identical(result$method, "none")
})

test_that("compact accepts custom summary", {
  mock_chat <- create_mock_chat()
  agent <- Agent$new(chat = mock_chat)

  mock_turns <- list(
    create_mock_user_turn("Hello"),
    create_mock_assistant_turn("Hi"),
    create_mock_user_turn("Q1"),
    create_mock_assistant_turn("A1"),
    create_mock_user_turn("Q2"),
    create_mock_assistant_turn("A2")
  )
  mock_chat$set_turns(mock_turns)

  # Compact with custom summary
  suppressMessages({
    agent$compact(keep_last = 2, summary = "Custom summary here")
  })

  message <- compaction_message(agent)
  expect_match(message$summary, "Custom summary here", fixed = TRUE)
  # The question of the kept answer goes with the summary, as it was sent.
  expect_identical(message$request, mock_turns[[5L]]@contents)
  expect_identical(agent$get_context_turns()[-1L], mock_turns[6L])
  expect_null(mock_chat$get_system_prompt())
})

test_that("generate_fallback_summary creates text summary", {
  mock_chat <- create_mock_chat()
  agent <- Agent$new(chat = mock_chat)

  mock_turns <- list(
    create_mock_user_turn("User msg"),
    create_mock_assistant_turn("Asst msg")
  )

  # Access private method
  fallback <- agent$.__enclos_env__$private$generate_fallback_summary(
    mock_turns
  )

  expect_true(is.character(fallback))
  expect_true(grepl("Compacted", fallback))
  expect_true(grepl("2 earlier turns", fallback))
  expect_true(grepl("User msg", fallback))
  expect_true(grepl("Asst msg", fallback))
})

test_that("deterministic fallback carries prior compaction context forward", {
  chat <- create_compaction_mock_chat(chat_error = "provider failed")
  chat$set_turns(compaction_exchanges(2L))
  agent <- Agent$new(chat = chat)
  agent$compact(keep_last = 1L, summary = "Earlier compacted context")
  chat$set_turns(c(
    chat$get_turns(),
    list(create_mock_user_turn("Q3"), create_mock_assistant_turn("A3"))
  ))

  result <- suppressWarnings(suppressMessages(
    agent$compact(keep_last = 1L, fallback = "text")
  ))

  expect_identical(result$method, "text")
  expect_match(result$summary, "Earlier compacted context", fixed = TRUE)
  expect_match(result$summary, "User: Q2", fixed = TRUE)
  expect_match(result$summary, "Assistant: A2", fixed = TRUE)
})

test_that("compaction summary clone is isolated, callback-free, and silent", {
  request_calls <- 0L
  result_calls <- 0L
  probe <- new.env(parent = emptyenv())
  provider <- create_mock_provider(
    name = "private-gateway",
    model = "private-model",
    base_url = "https://gateway.invalid"
  )
  mock_chat <- create_compaction_mock_chat(
    responses = list("A summary."),
    provider = provider,
    request_callbacks = list(function(request) {
      request_calls <<- request_calls + 1L
    }),
    result_callbacks = list(function(result) {
      result_calls <<- result_calls + 1L
    }),
    simulate_tool_activity = TRUE,
    probe = probe
  )
  run_context <- list(
    product = "tempest",
    research_run_id = "research-123",
    stage = "expert-research"
  )
  agent <- Agent$new(
    chat = mock_chat,
    tools = list(tool_read_file),
    system_prompt = "KEEP ME",
    run_context = run_context,
    agent_id = "agent-compaction",
    session_id = "session-compaction"
  )
  original_turns <- list(
    create_mock_user_turn("Q"),
    create_mock_assistant_turn("A")
  )
  mock_chat$set_turns(original_turns)
  original_callback_counts <- mock_chat$callback_counts()
  original_run_context <- agent$run_context
  original_agent_id <- agent$agent_id
  original_session_id <- agent$session_id()

  summary <- agent$.__enclos_env__$private$generate_compaction_summary(
    original_turns
  )

  expect_equal(summary$summary, "A summary.")
  expect_identical(summary$method, "llm")
  expect_s7_class(summary$usage, AgentUsage)
  expect_identical(probe$clone_calls, 1L)
  expect_identical(probe$clone_deep, TRUE)
  # The conversation as the model knows it, with tools that do nothing.
  expect_identical(probe$summary_call$turns, original_turns)
  expect_identical(probe$summary_call$system_prompt, "KEEP ME")
  expect_named(
    probe$summary_call$tools,
    c("read_file", "deputy_read_tool_result")
  )
  stand_in <- probe$summary_call$tools$read_file
  expect_error(stand_in(path = "README.md"), class = "ellmer_tool_reject")
  expect_equal(
    probe$summary_call$callback_counts,
    c(request = 0L, result = 0L)
  )
  expect_identical(probe$summary_call$echo, "none")
  expect_identical(probe$summary_call$provider, provider)
  expect_equal(mock_chat$get_system_prompt(), "KEEP ME")
  expect_identical(mock_chat$get_turns(), original_turns)
  expect_named(mock_chat$get_tools(), c("read_file", "deputy_read_tool_result"))
  expect_equal(mock_chat$callback_counts(), original_callback_counts)
  expect_identical(agent$run_context, original_run_context)
  expect_identical(agent$agent_id, original_agent_id)
  expect_identical(agent$session_id(), original_session_id)
  expect_identical(request_calls, 0L)
  expect_identical(result_calls, 0L)
})

test_that("compaction does not select a new provider constructor", {
  mock_chat <- create_mock_chat(responses = list("A summary."))
  agent <- Agent$new(chat = mock_chat)
  compaction_code <- paste(
    c(
      deparse(body(clone_compaction_chat)),
      deparse(body(
        agent$.__enclos_env__$private$generate_compaction_summary
      ))
    ),
    collapse = "\n"
  )

  expect_no_match(compaction_code, "ellmer::chat_[[:alnum:]_]+")
})

test_that("compaction preserves run context and session identity", {
  mock_chat <- create_compaction_mock_chat(responses = list("A summary."))
  run_context <- list(product = "tempest", research_run_id = "research-123")
  agent <- Agent$new(
    chat = mock_chat,
    run_context = run_context,
    agent_id = "agent-compaction",
    session_id = "session-compaction"
  )
  mock_chat$set_turns(list(
    create_mock_user_turn("Q1"),
    create_mock_assistant_turn("A1"),
    create_mock_user_turn("Q2")
  ))
  original_callback_counts <- mock_chat$callback_counts()

  suppressMessages(agent$compact(keep_last = 1L))

  expect_identical(agent$run_context, run_context)
  expect_identical(agent$agent_id, "agent-compaction")
  expect_identical(agent$session_id(), "session-compaction")
  expect_equal(mock_chat$callback_counts(), original_callback_counts)
})

test_that("compaction falls back only after clone or summary runtime failure", {
  turns <- list(
    create_mock_user_turn("User msg"),
    create_mock_assistant_turn("Assistant msg")
  )
  clone_failure_chat <- create_mock_chat()
  clone_failure_agent <- Agent$new(chat = clone_failure_chat)
  clone_failure_chat$clone <- function(deep = FALSE) {
    stop("clone failed")
  }
  runtime_failure_agent <- Agent$new(
    chat = create_compaction_mock_chat(chat_error = "provider failed")
  )

  clone_fallback <- suppressWarnings(suppressMessages(
    clone_failure_agent$.__enclos_env__$private$generate_compaction_summary(
      turns,
      fallback = "text"
    )
  ))
  runtime_fallback <- suppressWarnings(suppressMessages(
    runtime_failure_agent$.__enclos_env__$private$generate_compaction_summary(
      turns,
      fallback = "text"
    )
  ))

  expect_match(clone_fallback$summary, "Compacted 2 earlier turns")
  expect_match(runtime_fallback$summary, "Compacted 2 earlier turns")
  expect_identical(clone_fallback$method, "text")
  expect_identical(runtime_fallback$method, "text")
})

# Tool data extraction tests
test_that("extract_tool_request_data handles NULL request", {
  mock_chat <- create_mock_chat()
  agent <- Agent$new(chat = mock_chat)

  # Access private method - should warn and return defaults
  result <- NULL
  expect_warning(
    result <- agent$.__enclos_env__$private$extract_tool_request_data(NULL),
    "NULL request"
  )

  expect_equal(result$tool_name, "unknown")
  expect_equal(result$tool_input, list())
  expect_null(result$tool_annotations)
})

test_that("extract_tool_result_data handles NULL result", {
  mock_chat <- create_mock_chat()
  agent <- Agent$new(chat = mock_chat)

  # Access private method - should warn and return defaults
  result <- NULL
  expect_warning(
    result <- agent$.__enclos_env__$private$extract_tool_result_data(NULL),
    "NULL result"
  )

  expect_equal(result$tool_name, "unknown")
  expect_null(result$tool_result)
  expect_equal(result$tool_error, "NULL result received")
})

test_that("provider tool call IDs distinguish absence from invalid values", {
  agent <- Agent$new(chat = create_mock_chat())

  absent_request <- create_mock_tool_request()
  attr(absent_request, "id") <- NULL
  expect_no_warning(
    absent <- agent$.__enclos_env__$private$extract_tool_request_data(
      absent_request
    )
  )
  expect_null(absent$provider_tool_call_id)

  invalid_request <- create_mock_tool_request()
  attr(invalid_request, "id") <- list("call_123")
  invalid_result <- ellmer::ContentToolResult(
    value = "ok",
    request = invalid_request
  )

  request_data <- result_data <- NULL
  expect_snapshot({
    request_data <- agent$.__enclos_env__$private$extract_tool_request_data(
      invalid_request
    )
    result_data <- agent$.__enclos_env__$private$extract_tool_result_data(
      invalid_result
    )
  })
  expect_null(request_data$provider_tool_call_id)
  expect_null(result_data$provider_tool_call_id)

  unreadable_request <- new.env(parent = emptyenv())
  unreadable_id <- NULL
  expect_snapshot(
    unreadable_id <- read_provider_tool_call_id(
      function() unreadable_request@id,
      source = "request",
      object = unreadable_request
    )
  )
  expect_null(unreadable_id)
})
