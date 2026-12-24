token_counting_chat <- function(responses = list("done")) {
  chat <- create_mock_chat(responses)
  add_counter <- function(target) {
    target$token_count <- function(..., include = c("new", "complete")) {
      length(target$get_turns()) * 20 + 10
    }
    target
  }
  chat <- add_counter(chat)
  chat$clone <- function(deep = FALSE) {
    cloned <- add_counter(create_mock_chat(responses))
    cloned$set_turns(chat$get_turns())
    cloned
  }
  chat
}

test_that("ContextPolicy validates context and offload thresholds", {
  policy <- ContextPolicy()
  expect_s7_class(policy, ContextPolicy)
  expect_identical(policy$max_tokens, 32000L)
  expect_identical(policy$fallback, "error")

  expect_error(ContextPolicy(max_tokens = 0), "positive whole number")
  expect_error(ContextPolicy(max_tokens = 1e20), "positive whole number")
  expect_error(ContextPolicy(compact_to = 1), "between 0 and 1")
  expect_error(ContextPolicy(offload_dir = ""), "non-empty path")
})

test_that("ContextPolicy anchors relative offload roots at construction", {
  first <- withr::local_tempdir(pattern = "deputy-policy-first-")
  second <- withr::local_tempdir(pattern = "deputy-policy-second-")
  withr::local_dir(first)
  policy <- ContextPolicy(
    max_tokens = NULL,
    max_tool_result_bytes = 32,
    offload_dir = "tool-results"
  )
  expected_root <- policy$offload_dir
  expect_true(is_absolute_path(expected_root))

  value <- paste(rep("anchored result", 100), collapse = " ")
  tool <- ellmer::tool(
    fun = function() value,
    name = "large_result",
    description = "Return a large value.",
    arguments = list()
  )
  agent <- Agent$new(
    chat = create_mock_chat(),
    tools = list(tool),
    context_policy = policy
  )
  reference <- agent$get_tools()[["large_result"]]()

  withr::local_dir(second)
  chunk <- agent$get_tools()[["deputy_read_tool_result"]](
    reference,
    max_chars = 64L
  )

  expect_match(chunk, "anchored result", fixed = TRUE)
  expect_true(dir.exists(expected_root))
  expect_false(dir.exists(file.path(second, "tool-results")))
})

test_that("the run kernel compacts automatically before the provider call", {
  chat <- token_counting_chat()
  chat$set_turns(list(
    create_mock_user_turn("Q1"),
    create_mock_assistant_turn("A1"),
    create_mock_user_turn("Q2"),
    create_mock_assistant_turn("A2")
  ))
  post_compact <- NULL
  agent <- Agent$new(
    chat = chat,
    context_policy = ContextPolicy(
      max_tokens = 50,
      compact_to = 0.5,
      fallback = "text"
    )
  )
  agent$add_hook(HookMatcher(
    event = "PostCompact",
    timeout = 0,
    callback = function(result, context) {
      post_compact <<- result
      NULL
    }
  ))

  result <- suppressWarnings(agent$run_sync("Continue"))
  compaction <- agent$last_compaction()

  expect_s7_class(result, AgentResult)
  expect_s7_class(compaction, DeputyCompaction)
  expect_true(compaction$automatic)
  expect_identical(compaction$method, "text")
  expect_identical(compaction$turns_compacted, 4L)
  expect_identical(compaction$estimated_tokens, 90)
  expect_identical(post_compact, compaction)
  expect_match(agent$get_system_prompt(), "Previous Conversation Summary")
})

test_that("automatic compaction does not spend an exhausted run budget", {
  probe <- new.env(parent = emptyenv())
  chat <- create_compaction_mock_chat(
    responses = list("Summary that must not be requested"),
    probe = probe
  )
  chat$token_count <- function(..., include = c("new", "complete")) 100
  chat$set_turns(list(
    create_mock_user_turn("Q1"),
    create_mock_assistant_turn("A1"),
    create_mock_user_turn("Q2")
  ))
  agent <- Agent$new(
    chat = chat,
    usage_limits = UsageLimits(max_requests = 0),
    context_policy = ContextPolicy(max_tokens = 50)
  )

  result <- suppressWarnings(agent$run_sync("Continue"))

  expect_identical(result$stop_reason, "request_limit")
  expect_identical(result$usage$requests, 0L)
  expect_null(probe$summary_call)
  expect_null(agent$last_compaction())
})

test_that("automatic compaction fails closed unless fallback is configured", {
  chat <- token_counting_chat()
  chat$set_turns(list(
    create_mock_user_turn("Q1"),
    create_mock_assistant_turn("A1"),
    create_mock_user_turn("Q2"),
    create_mock_assistant_turn("A2")
  ))
  agent <- Agent$new(
    chat = chat,
    context_policy = ContextPolicy(max_tokens = 50)
  )

  expect_error(
    agent$run_sync("Continue"),
    class = "deputy_compaction_error"
  )
  expect_false(agent$.__enclos_env__$private$run_active)
})

test_that("LLM compaction reports its own usage", {
  chat <- create_compaction_mock_chat(responses = list("Summary"))
  chat$set_turns(list(
    create_mock_user_turn("Q1"),
    create_mock_assistant_turn("A1"),
    create_mock_user_turn("Q2")
  ))
  agent <- Agent$new(chat = chat)

  compaction <- agent$compact(keep_last = 1L)

  expect_identical(compaction$method, "llm")
  expect_s7_class(compaction$usage, AgentUsage)
  expect_equal(compaction$usage$total_tokens, 150)
  expect_equal(compaction$usage$cost_usd, 0.001)
})

test_that("large tool results become durable integrity-checked references", {
  directory <- withr::local_tempdir(pattern = "deputy-results-")
  value <- paste(rep("large result", 100), collapse = " ")
  tool <- ellmer::tool(
    fun = function() value,
    name = "large_result",
    description = "Return a large test value.",
    arguments = list(),
    annotations = ellmer::tool_annotations(
      read_only_hint = TRUE,
      open_world_hint = FALSE
    )
  )
  agent <- Agent$new(
    chat = create_mock_chat(),
    tools = list(tool),
    context_policy = ContextPolicy(
      max_tokens = NULL,
      max_tool_result_bytes = 32,
      offload_dir = directory
    )
  )

  reference <- agent$get_tools()[["large_result"]]()

  expect_match(reference, "deputy://tool-result/result_")
  expect_match(reference, "preview:")
  expect_identical(agent$resolve_tool_result(reference), value)
  expect_true("deputy_read_tool_result" %in% names(agent$get_tools()))
  model_chunk <- agent$get_tools()[["deputy_read_tool_result"]](
    reference,
    max_chars = 64L
  )
  expect_match(model_chunk, "next_offset:")
  expect_match(model_chunk, "large result")
  expect_length(list.files(directory, recursive = TRUE), 3L)
})

test_that("tool-result reader pages through persisted text", {
  directory <- withr::local_tempdir(pattern = "deputy-chunked-results-")
  value <- c(strrep("a", 20000), "marker", rep("tail", 10000))
  tool <- ellmer::tool(
    fun = function() value,
    name = "large_result",
    description = "Return a large character vector.",
    arguments = list()
  )
  agent <- Agent$new(
    chat = create_mock_chat(),
    tools = list(tool),
    context_policy = ContextPolicy(
      max_tokens = NULL,
      max_tool_result_bytes = 32,
      offload_dir = directory
    )
  )

  reference <- agent$get_tools()[["large_result"]]()
  result_path <- list.files(
    directory,
    pattern = "^result_[a-f0-9]{64}\\.rds$",
    recursive = TRUE,
    full.names = TRUE
  )
  backup_path <- paste0(result_path, ".backup")
  expect_true(file.rename(result_path, backup_path))
  chunk <- agent$get_tools()[["deputy_read_tool_result"]](
    reference,
    offset = 19998L,
    max_chars = 16L
  )
  expect_true(file.rename(backup_path, result_path))

  expect_match(chunk, "marker", fixed = TRUE)
  expect_match(chunk, "next_offset: 20014", fixed = TRUE)
  expect_length(
    list.files(directory, pattern = "\\.(rds|txt)$", recursive = TRUE),
    3L
  )
})

test_that("non-character tool results use chunkable sidecars", {
  directory <- withr::local_tempdir(pattern = "deputy-list-results-")
  value <- rep(list(list(payload = strrep("nested", 100))), 1000)
  tool <- ellmer::tool(
    fun = function() value,
    name = "large_list",
    description = "Return a large nested list.",
    arguments = list()
  )
  agent <- Agent$new(
    chat = create_mock_chat(),
    tools = list(tool),
    context_policy = ContextPolicy(
      max_tokens = NULL,
      max_tool_result_bytes = 32,
      offload_dir = directory
    )
  )

  reference <- agent$get_tools()[["large_list"]]()
  chunk <- agent$get_tools()[["deputy_read_tool_result"]](
    reference,
    max_chars = 128L
  )

  expect_match(chunk, "payload", fixed = TRUE)
  expect_match(chunk, "complete: FALSE", fixed = TRUE)
})

test_that("post-tool hooks inspect original offloaded results", {
  directory <- withr::local_tempdir(pattern = "deputy-hook-results-")
  value <- paste(rep("sensitive large result", 100), collapse = " ")
  tool <- ellmer::tool(
    fun = function() value,
    name = "large_result",
    description = "Return a large test value.",
    arguments = list(),
    annotations = ellmer::tool_annotations(
      read_only_hint = TRUE,
      open_world_hint = FALSE
    )
  )
  captured <- NULL
  agent <- Agent$new(
    chat = create_mock_chat(),
    tools = list(tool),
    context_policy = ContextPolicy(
      max_tokens = NULL,
      max_tool_result_bytes = 32,
      offload_dir = directory
    )
  )
  agent$add_hook(HookMatcher(
    event = "PostToolUse",
    timeout = 0,
    callback = function(tool_name, tool_result, tool_error, context) {
      captured <<- tool_result
      NULL
    }
  ))
  wrapped <- agent$get_tools()[["large_result"]]
  request <- ellmer::ContentToolRequest(
    id = "large-result-call",
    name = wrapped@name,
    arguments = list(),
    tool = wrapped
  )
  private <- agent$.__enclos_env__$private

  private$handle_tool_request(request)
  model_result <- wrapped()
  private$handle_tool_result(ellmer::ContentToolResult(
    value = model_result,
    request = request
  ))

  expect_match(model_result, "deputy://tool-result/result_")
  expect_identical(captured, value)
  expect_length(private$original_tool_results, 0L)
})

test_that("tool-result previews render bounded slices", {
  character_value <- c(
    strrep("a", 1000),
    rep("middle should not be rendered", 100000),
    strrep("z", 1000)
  )
  nested_value <- rep(
    list(list(payload = strrep("nested", 1000))),
    10000
  )
  wide_frame <- structure(
    rep(list(strrep("column", 1000)), 10000),
    names = paste0("column_", seq_len(10000)),
    row.names = 1L,
    class = "data.frame"
  )

  character_preview <- tool_result_preview(character_value, max_chars = 400L)
  nested_preview <- tool_result_preview(nested_value, max_chars = 256L)
  frame_preview <- tool_result_preview(wide_frame, max_chars = 256L)

  # The beginning, the end, and where to read on from.
  expect_match(
    character_preview,
    paste0(
      "^a{150}\n\\[\\.\\.\\. 3001701 characters left out here, ",
      "from offset 150 \\.\\.\\.\\]\nz{150}$"
    )
  )
  expect_lte(nchar(character_preview), 400L)
  expect_identical(tool_result_preview(c("a", NA, "b"), 10L), "a\nNA\nb")
  expect_lte(nchar(nested_preview), 276L)
  expect_lte(nchar(frame_preview), 276L)
})

test_that("the internal result reader remains available behind an allowlist", {
  directory <- withr::local_tempdir(pattern = "deputy-results-allowlist-")
  value <- paste(rep("large result", 100), collapse = " ")
  large_tool <- ellmer::tool(
    fun = function() value,
    name = "large_result",
    description = "Return a large test value.",
    arguments = list(),
    annotations = ellmer::tool_annotations(
      read_only_hint = TRUE,
      open_world_hint = FALSE
    )
  )
  other_tool <- ellmer::tool(
    fun = function() "other",
    name = "other_tool",
    description = "Return another value.",
    arguments = list()
  )
  permissions <- Permissions(
    mode = "standard",
    file_read = FALSE,
    file_write = FALSE,
    bash = FALSE,
    r_code = FALSE,
    web = FALSE,
    install_packages = FALSE,
    tool_allowlist = "large_result"
  )
  agent <- Agent$new(
    chat = create_mock_chat(),
    tools = list(large_tool, other_tool),
    permissions = permissions,
    context_policy = ContextPolicy(
      max_tokens = NULL,
      max_tool_result_bytes = 32,
      offload_dir = directory
    )
  )
  reference <- agent$get_tools()[["large_result"]]()
  reader <- agent$get_tools()[["deputy_read_tool_result"]]
  reader_request <- ellmer::ContentToolRequest(
    id = "reader-call",
    name = reader@name,
    arguments = list(reference = reference, offset = 0L),
    tool = reader
  )
  other <- agent$get_tools()[["other_tool"]]
  other_request <- ellmer::ContentToolRequest(
    id = "other-call",
    name = other@name,
    arguments = list(),
    tool = other
  )

  expect_no_error(
    agent$.__enclos_env__$private$handle_tool_request(reader_request)
  )
  expect_error(
    agent$.__enclos_env__$private$handle_tool_request(other_request),
    class = "ellmer_tool_reject"
  )
})

test_that("the internal result reader preserves explicit permission vetoes", {
  directory <- withr::local_tempdir(pattern = "deputy-reader-vetoes-")
  value <- paste(rep("private result", 100), collapse = " ")
  large_tool <- ellmer::tool(
    fun = function() value,
    name = "large_result",
    description = "Return a large private value.",
    arguments = list()
  )
  make_reader_request <- function(permissions, session_id) {
    agent <- Agent$new(
      chat = create_mock_chat(),
      tools = list(large_tool),
      permissions = permissions,
      context_policy = ContextPolicy(
        max_tokens = NULL,
        max_tool_result_bytes = 32,
        offload_dir = directory
      ),
      session_id = session_id
    )
    reference <- agent$get_tools()[["large_result"]]()
    reader <- agent$get_tools()[["deputy_read_tool_result"]]
    list(
      agent = agent,
      request = ellmer::ContentToolRequest(
        id = paste0(session_id, "-reader"),
        name = reader@name,
        arguments = list(reference = reference, offset = 0L),
        tool = reader
      )
    )
  }

  denied <- make_reader_request(
    Permissions(
      tool_allowlist = "large_result",
      tool_denylist = "DEPUTY_READ_TOOL_RESULT"
    ),
    "denylisted-reader"
  )
  expect_error(
    denied$agent$.__enclos_env__$private$handle_tool_request(denied$request),
    "denylist",
    class = "ellmer_tool_reject"
  )

  vetoed <- make_reader_request(
    Permissions(
      tool_allowlist = "large_result",
      can_use_tool = function(tool_name, tool_input, context) {
        if (identical(tool_name, "deputy_read_tool_result")) {
          return(PermissionResultDeny("Reader vetoed"))
        }
        PermissionResultAllow()
      }
    ),
    "callback-vetoed-reader"
  )
  expect_error(
    vetoed$agent$.__enclos_env__$private$handle_tool_request(vetoed$request),
    "Reader vetoed",
    class = "ellmer_tool_reject"
  )
})

test_that("saved sessions carry offloaded tool results to a new Agent", {
  directory <- withr::local_tempdir(pattern = "deputy-portable-results-")
  value <- paste(rep("portable result", 100), collapse = " ")
  large_tool <- ellmer::tool(
    fun = function() value,
    name = "large_result",
    description = "Return a portable result.",
    arguments = list()
  )
  policy <- ContextPolicy(
    max_tokens = NULL,
    max_tool_result_bytes = 32,
    offload_dir = directory
  )
  source <- Agent$new(
    chat = create_mock_chat(),
    tools = list(large_tool),
    context_policy = policy,
    session_id = "source-results-session"
  )
  reference <- source$get_tools()[["large_result"]]()
  source$set_turns(list(create_mock_user_turn(reference)))
  session_file <- file.path(directory, "session.rds")
  suppressMessages(source$save_session(session_file))

  receiver <- Agent$new(
    chat = create_mock_chat(),
    context_policy = policy,
    session_id = "receiver-results-session"
  )
  suppressMessages(receiver$load_session(session_file))

  expect_identical(receiver$session_id(), "receiver-results-session")
  expect_identical(receiver$resolve_tool_result(reference), value)
  expect_true("deputy_read_tool_result" %in% names(receiver$get_tools()))
  expect_match(
    receiver$get_tools()[["deputy_read_tool_result"]](
      reference,
      max_chars = 64L
    ),
    "portable result"
  )
})

test_that("loading a session replaces stale offloaded tool results", {
  directory <- withr::local_tempdir(pattern = "deputy-replaced-results-")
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

  receiver <- Agent$new(
    chat = create_mock_chat(),
    tools = list(result_tool(paste(rep("stale", 100), collapse = " "))),
    context_policy = policy,
    session_id = "replaced-results-receiver"
  )
  stale_reference <- receiver$get_tools()[["large_result"]]()

  loaded_value <- paste(rep("loaded", 100), collapse = " ")
  source <- Agent$new(
    chat = create_mock_chat(),
    tools = list(result_tool(loaded_value)),
    context_policy = policy,
    session_id = "replaced-results-source"
  )
  loaded_reference <- source$get_tools()[["large_result"]]()
  source$set_turns(list(create_mock_user_turn(loaded_reference)))
  session_file <- file.path(directory, "session.rds")
  suppressMessages(source$save_session(session_file))

  suppressMessages(receiver$load_session(session_file))

  expect_error(
    receiver$resolve_tool_result(stale_reference),
    "not found"
  )
  expect_identical(
    receiver$resolve_tool_result(loaded_reference),
    loaded_value
  )

  roundtrip_file <- file.path(directory, "roundtrip.rds")
  suppressMessages(receiver$save_session(roundtrip_file))
  roundtrip <- readRDS(roundtrip_file)
  expect_identical(
    names(roundtrip$tool_result_envelopes),
    parse_tool_result_reference(loaded_reference)
  )
  expect_length(roundtrip$tool_result_envelopes, 1L)

  empty_source <- Agent$new(
    chat = create_mock_chat(),
    context_policy = policy,
    session_id = "replaced-results-empty-source"
  )
  empty_session_file <- file.path(directory, "empty-session.rds")
  suppressMessages(empty_source$save_session(empty_session_file))
  suppressMessages(receiver$load_session(empty_session_file))
  expect_error(
    receiver$resolve_tool_result(loaded_reference),
    "not found"
  )
  suppressMessages(receiver$save_session(roundtrip_file))
  expect_length(readRDS(roundtrip_file)$tool_result_envelopes, 0L)
})

test_that("failed session loads restore the previous offloaded result set", {
  directory <- withr::local_tempdir(pattern = "deputy-rollback-results-")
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

  receiver_chat <- create_mock_chat()
  stale_value <- paste(rep("stale", 100), collapse = " ")
  receiver <- Agent$new(
    chat = receiver_chat,
    tools = list(result_tool(stale_value)),
    context_policy = policy,
    session_id = "rollback-results-receiver"
  )
  stale_reference <- receiver$get_tools()[["large_result"]]()

  source <- Agent$new(
    chat = create_mock_chat(),
    tools = list(result_tool(paste(rep("loaded", 100), collapse = " "))),
    context_policy = policy,
    session_id = "rollback-results-source"
  )
  loaded_reference <- source$get_tools()[["large_result"]]()
  source$set_turns(list(create_mock_user_turn(loaded_reference)))
  session_file <- file.path(directory, "session.rds")
  suppressMessages(source$save_session(session_file))

  receiver_chat$set_turns <- function(new_turns) {
    stop("turn replacement failed")
  }
  expect_error(
    suppressMessages(receiver$load_session(session_file)),
    "turn replacement failed",
    class = "deputy_session_load"
  )

  expect_identical(
    receiver$resolve_tool_result(stale_reference),
    stale_value
  )
  expect_error(
    receiver$resolve_tool_result(loaded_reference),
    "not found"
  )
})

test_that("session tool-result integrity failures are atomic", {
  directory <- withr::local_tempdir(pattern = "deputy-corrupt-results-")
  large_tool <- ellmer::tool(
    fun = function() paste(rep("large result", 100), collapse = " "),
    name = "large_result",
    description = "Return a large result.",
    arguments = list()
  )
  policy <- ContextPolicy(
    max_tokens = NULL,
    max_tool_result_bytes = 32,
    offload_dir = directory
  )
  source <- Agent$new(
    chat = create_mock_chat(),
    tools = list(large_tool),
    context_policy = policy,
    session_id = "corrupt-source-session"
  )
  source$get_tools()[["large_result"]]()
  session_file <- file.path(directory, "session.rds")
  suppressMessages(source$save_session(session_file))
  payload <- readRDS(session_file)
  payload$tool_result_envelopes[[1L]]$value <- "tampered"
  saveRDS(payload, session_file)

  old_turns <- list(create_mock_user_turn("Keep this turn"))
  receiver_chat <- create_mock_chat()
  receiver_chat$set_turns(old_turns)
  receiver_chat$set_system_prompt("Keep this prompt")
  receiver <- Agent$new(
    chat = receiver_chat,
    context_policy = policy,
    session_id = "corrupt-receiver-session"
  )

  expect_error(
    suppressMessages(receiver$load_session(session_file)),
    class = "deputy_session_load"
  )
  expect_equal(receiver$get_turns(), old_turns)
  expect_identical(receiver$get_system_prompt(), "Keep this prompt")
  expect_false(dir.exists(tool_result_offload_dir(
    policy,
    "corrupt-receiver-session"
  )))
})

test_that("tool replacement restores the model result reader when needed", {
  directory <- withr::local_tempdir(pattern = "deputy-tool-results-")
  large_tool <- ellmer::tool(
    fun = function() paste(rep("large result", 20), collapse = " "),
    name = "large_result",
    description = "Return a large result."
  )
  agent <- Agent$new(
    chat = create_mock_chat(),
    tools = list(large_tool),
    context_policy = ContextPolicy(
      max_tool_result_bytes = 64,
      offload_dir = directory
    )
  )
  agent$get_tools()[["large_result"]]()
  agent$set_tools(list(large_tool))

  expect_true("deputy_read_tool_result" %in% names(agent$get_tools()))
})

test_that("Agent clones retain model access to offloaded results", {
  directory <- withr::local_tempdir(pattern = "deputy-tool-results-")
  large_tool <- ellmer::tool(
    fun = function() paste(rep("large result", 20), collapse = " "),
    name = "large_result",
    description = "Return a large result."
  )
  agent <- Agent$new(
    chat = create_mock_chat(),
    tools = list(large_tool),
    context_policy = ContextPolicy(
      max_tool_result_bytes = 64,
      offload_dir = directory
    )
  )
  reference <- agent$get_tools()[["large_result"]]()

  cloned <- agent$clone()
  chunk <- cloned$get_tools()[["deputy_read_tool_result"]](
    reference,
    max_chars = 64L
  )

  expect_match(chunk, "large result")
})

test_that("tools already on the Chat are rebound to the Agent workspace", {
  root <- withr::local_tempdir(pattern = "deputy-preloaded-root-")
  outside <- withr::local_tempdir(pattern = "deputy-preloaded-outside-")
  tool <- ellmer::tool(
    fun = function(path, content) {
      writeLines(content, path)
      path
    },
    name = "write_file",
    description = "Write a test file.",
    arguments = list(
      path = ellmer::type_string("File path"),
      content = ellmer::type_string("Content")
    )
  )
  chat <- create_mock_chat()
  chat$register_tool(tool)
  agent <- Agent$new(
    chat = chat,
    working_dir = root,
    context_policy = ContextPolicy(max_tool_result_bytes = NULL)
  )
  withr::local_dir(outside)

  returned <- agent$get_tools()[["write_file"]]("note.txt", "inside")

  expected <- file.path(agent$working_dir, "note.txt")
  expect_identical(returned, expected)
  expect_identical(readLines(expected), "inside")
  expect_false(file.exists(file.path(outside, "note.txt")))
})

test_that("tools copied between Agents are rebound to the receiving Agent", {
  first_root <- withr::local_tempdir(pattern = "deputy-first-root-")
  second_root <- withr::local_tempdir(pattern = "deputy-second-root-")
  tool <- ellmer::tool(
    fun = function(path, content) {
      writeLines(content, path)
      path
    },
    name = "write_file",
    description = "Write a test file.",
    arguments = list(
      path = ellmer::type_string("File path"),
      content = ellmer::type_string("Content")
    )
  )
  first <- Agent$new(
    chat = create_mock_chat(),
    tools = list(tool),
    working_dir = first_root
  )
  second <- Agent$new(
    chat = create_mock_chat(),
    tools = first$get_tools(),
    working_dir = second_root
  )

  returned <- second$get_tools()[["write_file"]]("note.txt", "second")

  expected <- file.path(second$working_dir, "note.txt")
  expect_identical(returned, expected)
  expect_identical(readLines(expected), "second")
  expect_false(file.exists(file.path(first_root, "note.txt")))
})

test_that("repeated compaction preserves prompt additions after the summary", {
  chat <- create_mock_chat()
  chat$set_system_prompt("Base prompt")
  chat$set_turns(list(
    create_mock_user_turn("Q1"),
    create_mock_assistant_turn("A1"),
    create_mock_user_turn("Q2")
  ))
  agent <- Agent$new(chat = chat)
  agent$compact(keep_last = 1L, summary = "First summary")
  agent$.__enclos_env__$private$append_hook_context("Keep this context")
  chat$set_turns(list(
    create_mock_user_turn("Q2"),
    create_mock_assistant_turn("A2"),
    create_mock_user_turn("Q3")
  ))

  agent$compact(keep_last = 1L, summary = "Second summary")

  prompt <- agent$get_system_prompt()
  expect_match(prompt, "Base prompt")
  expect_match(prompt, "Keep this context")
  expect_match(prompt, "Second summary")
  expect_no_match(prompt, "First summary")
})

test_that("set_system_prompt recovers a retained compaction summary", {
  probe <- new.env(parent = emptyenv())
  chat <- create_compaction_mock_chat(
    responses = list("Replacement summary"),
    probe = probe
  )
  chat$set_system_prompt("Base prompt")
  chat$set_turns(list(
    create_mock_user_turn("Q1"),
    create_mock_assistant_turn("A1"),
    create_mock_user_turn("Q2")
  ))
  agent <- Agent$new(chat = chat)
  agent$compact(keep_last = 1L, summary = "Retained summary")

  agent$set_system_prompt(paste(
    agent$get_system_prompt(),
    "Keep this addition",
    sep = "\n\n"
  ))
  chat$set_turns(list(
    create_mock_user_turn("Q2"),
    create_mock_assistant_turn("A2"),
    create_mock_user_turn("Q3")
  ))
  agent$compact(keep_last = 1L)

  expect_match(
    probe$summary_call$prompt,
    "Existing summary from earlier compactions:\nRetained summary",
    fixed = TRUE
  )
  expect_match(agent$get_system_prompt(), "Keep this addition", fixed = TRUE)
})

test_that("set_system_prompt resets hook-context de-duplication", {
  agent <- Agent$new(chat = create_mock_chat())
  context <- "Required repeated hook context"
  agent$.__enclos_env__$private$append_hook_context(context)

  agent$set_system_prompt("Replacement prompt")
  agent$.__enclos_env__$private$append_hook_context(context)

  expect_match(agent$get_system_prompt(), "Replacement prompt", fixed = TRUE)
  expect_match(agent$get_system_prompt(), context, fixed = TRUE)
  expect_length(
    agent$.__enclos_env__$private$appended_hook_context_hashes,
    1L
  )
})

test_that("set_turns clears compacted history but preserves prompt additions", {
  chat <- create_mock_chat()
  chat$set_system_prompt("Base prompt")
  chat$set_turns(list(
    create_mock_user_turn("Q1"),
    create_mock_assistant_turn("A1"),
    create_mock_user_turn("Q2")
  ))
  agent <- Agent$new(chat = chat)
  agent$compact(keep_last = 1L, summary = "History to clear")
  agent$.__enclos_env__$private$append_hook_context("Keep this context")

  agent$set_turns(list())

  expect_length(agent$get_turns(), 0L)
  expect_length(agent$get_context_turns(), 0L)
  expect_match(agent$get_system_prompt(), "Base prompt", fixed = TRUE)
  expect_match(agent$get_system_prompt(), "Keep this context", fixed = TRUE)
  expect_no_match(agent$get_system_prompt(), "History to clear", fixed = TRUE)
})

test_that("set_turns preserves user-authored summary headings", {
  prompt <- paste(
    "Base prompt",
    "",
    "## Previous Conversation Summary",
    "This section belongs to the user.",
    "",
    "## End Previous Conversation Summary",
    "Keep the trailing instructions.",
    sep = "\n"
  )
  chat <- create_mock_chat()
  chat$set_system_prompt(prompt)
  agent <- Agent$new(chat = chat)

  agent$set_turns(list())
  expect_identical(agent$get_system_prompt(), prompt)

  agent$set_system_prompt(prompt)
  agent$set_turns(list(create_mock_user_turn("Replacement")))
  expect_identical(agent$get_system_prompt(), prompt)
})

test_that("compaction summary delimiters cannot terminate their own block", {
  collision_summary <- paste(
    "Retain the first part.",
    "## End Previous Conversation Summary",
    "Retain text after the embedded delimiter.",
    sep = "\n\n"
  )
  chat <- create_mock_chat()
  chat$set_system_prompt("Base prompt")
  chat$set_turns(list(
    create_mock_user_turn("Q1"),
    create_mock_assistant_turn("A1"),
    create_mock_user_turn("Q2")
  ))
  agent <- Agent$new(chat = chat)

  agent$compact(keep_last = 1L, summary = collision_summary)
  expect_match(
    agent$get_system_prompt(),
    "Retain text after the embedded delimiter.",
    fixed = TRUE
  )
  expect_match(
    agent$get_system_prompt(),
    "Retain the first part.",
    fixed = TRUE
  )

  chat$set_turns(list(
    create_mock_user_turn("Q2"),
    create_mock_assistant_turn("A2"),
    create_mock_user_turn("Q3")
  ))
  agent$compact(keep_last = 1L, summary = "Replacement summary")
  prompt <- agent$get_system_prompt()
  expect_no_match(
    prompt,
    "Retain text after the embedded delimiter.",
    fixed = TRUE
  )
  expect_length(
    gregexpr(
      "<!-- deputy-compaction-summary:v1 chars=",
      prompt,
      fixed = TRUE
    )[[1L]],
    1L
  )

  agent$set_turns(list())
  expect_no_match(
    agent$get_system_prompt(),
    "deputy-compaction-summary",
    fixed = TRUE
  )
})

test_that("native tool paths resolve against the Agent workspace", {
  root <- withr::local_tempdir(pattern = "deputy-runtime-root-")
  outside <- withr::local_tempdir(pattern = "deputy-runtime-outside-")
  tool <- ellmer::tool(
    fun = function(path, content) {
      writeLines(content, path)
      path
    },
    name = "write_file",
    description = "Write a test file.",
    arguments = list(
      path = ellmer::type_string("File path"),
      content = ellmer::type_string("Content")
    )
  )
  agent <- Agent$new(
    chat = create_mock_chat(),
    tools = list(tool),
    working_dir = root,
    context_policy = ContextPolicy(max_tool_result_bytes = NULL)
  )
  withr::local_dir(outside)

  returned <- agent$get_tools()[["write_file"]]("note.txt", "inside")

  expected <- file.path(agent$working_dir, "note.txt")
  expect_identical(returned, expected)
  expect_identical(readLines(expected), "inside")
  expect_false(file.exists(file.path(outside, "note.txt")))
})

test_that("R code tools execute from the Agent workspace", {
  skip_on_cran()
  root <- withr::local_tempdir(pattern = "deputy-r-workspace-")
  outside <- withr::local_tempdir(pattern = "deputy-r-outside-")
  agent <- Agent$new(
    chat = create_mock_chat(),
    tools = list(tool_run_r_code),
    working_dir = root,
    context_policy = ContextPolicy(max_tool_result_bytes = NULL)
  )
  withr::local_dir(outside)

  result <- agent$get_tools()[["run_r_code"]](paste(
    "writeLines(getwd(), 'r-working-dir.txt')",
    "getwd()",
    sep = "; "
  ))

  expected <- file.path(root, "r-working-dir.txt")
  expect_match(result, normalizePath(root, winslash = "/"), fixed = TRUE)
  expect_true(file.exists(expected))
  expect_false(file.exists(file.path(outside, "r-working-dir.txt")))
})

test_that("bash tools execute from the Agent workspace", {
  skip_on_cran()
  skip_on_os("windows")
  root <- withr::local_tempdir(pattern = "deputy-bash-workspace-")
  outside <- withr::local_tempdir(pattern = "deputy-bash-outside-")
  agent <- Agent$new(
    chat = create_mock_chat(),
    tools = list(tool_run_bash),
    working_dir = root,
    context_policy = ContextPolicy(max_tool_result_bytes = NULL)
  )
  withr::local_dir(outside)

  result <- agent$get_tools()[["run_bash"]](
    "pwd > bash-working-dir.txt; pwd"
  )

  expected <- file.path(root, "bash-working-dir.txt")
  expect_match(result, normalizePath(root, winslash = "/"), fixed = TRUE)
  expect_true(file.exists(expected))
  expect_false(file.exists(file.path(outside, "bash-working-dir.txt")))
})

test_that("S7 context policies freeze configuration and reject list lookalikes", {
  policy <- ContextPolicy(max_tokens = NULL, max_tool_result_bytes = NULL)
  expect_s7_class(policy, ContextPolicy)
  expect_identical(policy$compact_to, S7::prop(policy, "compact_to"))
  expect_snapshot_s7_error(error = TRUE, policy$max_tokens <- 100L)
  expect_snapshot_s7_error(
    error = TRUE,
    S7::prop(policy, "offload_dir") <- "changed"
  )
  expect_snapshot_s7_error(
    error = TRUE,
    S7::props(policy) <- list(fallback = "text")
  )
  fields <- S7::props(policy)
  fields$max_tokens <- 100L
  replacement <- do.call(ContextPolicy, fields)
  expect_identical(replacement$max_tokens, 100L)
  expect_null(policy$max_tokens)
  expect_snapshot(
    error = TRUE,
    normalize_context_policy(structure(
      fields,
      class = c("ContextPolicy", "list")
    ))
  )
})

test_that("S7 compactions preserve provider evidence while freezing records", {
  state <- new.env(parent = emptyenv())
  state$observed <- 1L
  condition <- structure(
    list(message = "provider failure", call = NULL, state = state),
    class = c("provider_test_error", "error", "condition")
  )
  usage <- AgentUsage(requests = 1, cost_usd = NA_real_)
  attempt <- list(
    fallback_index = 0L,
    provider = "test",
    model = "test-model",
    usage = usage,
    condition = condition
  )
  outcome <- DeputyCompaction(
    "text",
    TRUE,
    2,
    1,
    100,
    usage = usage,
    summary = "Retained evidence",
    attempts = list(attempt)
  )
  expect_s7_class(outcome, DeputyCompaction)
  expect_identical(outcome$usage, usage)
  expect_identical(outcome$attempts[[1L]]$condition, condition)
  expect_identical(outcome$turns_compacted, 2L)
  expect_identical(outcome$estimated_tokens, 100)
  expect_s3_class(outcome$compacted_at, "POSIXct")
  expect_snapshot_s7_error(error = TRUE, outcome$run_id <- "changed")
  expect_snapshot_s7_error(
    error = TRUE,
    outcome@attempts[[1L]]$provider <- "changed"
  )
  expect_snapshot_s7_error(error = TRUE, outcome@usage@requests <- 3L)
  expect_snapshot_s7_error(
    error = TRUE,
    S7::props(outcome) <- list(summary = "changed")
  )
  fields <- S7::props(outcome)
  fields$attempts[[1L]]$provider <- "copy"
  expect_identical(outcome$attempts[[1L]]$provider, "test")
  state$observed <- 2L
  expect_identical(outcome$attempts[[1L]]$condition$state$observed, 2L)
})

test_that("S7 compaction constructors validate counts and optional evidence", {
  expect_snapshot(error = TRUE, DeputyCompaction("invalid", FALSE, 0, 0))
  expect_snapshot(error = TRUE, DeputyCompaction("none", NA, 0, 0))
  expect_snapshot(error = TRUE, DeputyCompaction("none", FALSE, -1, 0))
  expect_snapshot(error = TRUE, DeputyCompaction("none", FALSE, 0, 1.5))
  expect_snapshot(error = TRUE, DeputyCompaction("none", FALSE, 0, 0, Inf))
  expect_snapshot(
    error = TRUE,
    DeputyCompaction("none", FALSE, 0, 0, summary = NA_character_)
  )
  expect_snapshot(
    error = TRUE,
    DeputyCompaction("none", FALSE, 0, 0, run_id = c("one", "two"))
  )
  expect_snapshot_s7_error(
    error = TRUE,
    DeputyCompaction("none", FALSE, 0, 0, attempts = "invalid")
  )
  expect_snapshot_s7_error(
    error = TRUE,
    DeputyCompaction(
      "none",
      FALSE,
      0,
      0,
      usage = structure(list(), class = c("AgentUsage", "list"))
    )
  )
})

test_that("invalid compaction evidence is rejected before hooks or context changes", {
  chat <- create_compaction_mock_chat(responses = list("Unused summary"))
  turns <- list(
    create_mock_user_turn("Keep this"),
    create_mock_assistant_turn("And this")
  )
  chat$set_turns(turns)
  agent <- Agent$new(chat = chat, system_prompt = "Host policy")
  hooks <- 0L
  agent$add_hook(HookMatcher(
    "PreCompact",
    function(...) {
      hooks <<- hooks + 1L
      NULL
    },
    timeout = 0
  ))
  expect_snapshot(
    error = TRUE,
    agent$compact(keep_last = 0, estimated_tokens = Inf)
  )
  expect_snapshot(error = TRUE, agent$compact(keep_last = 0, automatic = NA))
  expect_identical(hooks, 0L)
  expect_identical(chat$get_turns(), turns)
  expect_identical(chat$get_system_prompt(), "Host policy")
  expect_null(agent$last_compaction())
})

test_that("tool_result_reference() finds a result saved outside the context", {
  directory <- withr::local_tempdir(pattern = "deputy-reference-")
  value <- paste(rep("large result", 100), collapse = " ")
  tool <- ellmer::tool(
    fun = function() value,
    name = "large_result",
    description = "Return a large test value.",
    arguments = list(),
    annotations = ellmer::tool_annotations(
      read_only_hint = TRUE,
      open_world_hint = FALSE
    )
  )
  agent <- Agent$new(
    chat = create_mock_chat(),
    tools = list(tool),
    context_policy = ContextPolicy(
      max_tokens = NULL,
      max_tool_result_bytes = 32,
      offload_dir = directory
    )
  )
  placeholder <- agent$get_tools()[["large_result"]]()
  result <- ellmer::ContentToolResult(placeholder)

  reference <- tool_result_reference(result)
  expect_match(reference, "^deputy://tool-result/result_[a-f0-9]{64}\\?")
  expect_identical(tool_result_reference(placeholder), reference)
  expect_identical(agent$resolve_tool_result(reference), value)
  expect_null(tool_result_reference(ellmer::ContentToolResult("small")))
  expect_null(tool_result_reference(list(placeholder)))
  expect_null(tool_result_reference(NA_character_))
})

test_that("a saved result is found when its preview shows other references", {
  other <- tool_result_uri(
    paste0("result_", strrep("a", 64)),
    strrep("b", 64)
  )
  tool <- ellmer::tool(
    fun = function() paste(c(other, rep("row", 3000), other), collapse = "\n"),
    name = "large_result",
    description = "Return a large test value.",
    annotations = ellmer::tool_annotations(
      read_only_hint = TRUE,
      open_world_hint = FALSE
    )
  )
  agent <- Agent$new(
    chat = create_mock_chat(),
    tools = list(tool),
    context_policy = ContextPolicy(
      max_tokens = NULL,
      max_tool_result_bytes = 32,
      offload_dir = withr::local_tempdir()
    )
  )

  placeholder <- agent$get_tools()$large_result()
  reference <- tool_result_reference(placeholder)

  expect_no_match(reference, other, fixed = TRUE)
  expect_match(agent$resolve_tool_result(reference), "row\nrow", fixed = TRUE)
})

test_that("restore_tool_result() puts back an offloaded value, error or contents", {
  directory <- withr::local_tempdir(pattern = "deputy-restore-")
  big <- paste(rep("large result", 100), collapse = " ")
  test_tool <- function(name, fun) {
    ellmer::tool(
      fun = fun,
      name = name,
      description = "Return a large test result.",
      arguments = list(),
      annotations = ellmer::tool_annotations(
        read_only_hint = TRUE,
        open_world_hint = FALSE
      )
    )
  }
  contents <- list(ellmer::ContentText("Summary"), ellmer::ContentText(big))
  agent <- Agent$new(
    chat = create_mock_chat(),
    tools = list(
      test_tool("text_result", function() big),
      test_tool("error_result", function() {
        ellmer::ContentToolResult(error = big)
      }),
      test_tool("contents_result", function() {
        ellmer::ContentToolResult(value = contents)
      })
    ),
    context_policy = ContextPolicy(
      max_tokens = NULL,
      max_tool_result_bytes = 32,
      offload_dir = directory
    )
  )
  recorded <- function(name) {
    value <- agent$get_tools()[[name]]()
    if (inherits(value, "ellmer::ContentToolResult")) {
      value
    } else {
      ellmer::ContentToolResult(value)
    }
  }
  text <- recorded("text_result")
  error <- recorded("error_result")
  rich <- recorded("contents_result")
  for (result in list(text, error, rich)) {
    expect_match(tool_result_reference(result), "^deputy://tool-result/")
  }

  expect_identical(agent$restore_tool_result(text)@value, big)
  expect_identical(agent$restore_tool_result(error)@error, big)
  expect_identical(agent$restore_tool_result(rich)@value, contents)
  small <- ellmer::ContentToolResult("small")
  expect_identical(agent$restore_tool_result(small), small)

  agent$clear_tool_results()
  expect_identical(agent$restore_tool_result(error), error)
  expect_snapshot(agent$restore_tool_result("text"), error = TRUE)
})

test_that("set_system_prompt keeps the compaction summary unless told not to", {
  chat <- create_mock_chat()
  chat$set_system_prompt("Base prompt")
  chat$set_turns(list(
    create_mock_user_turn("Q1"),
    create_mock_assistant_turn("A1"),
    create_mock_user_turn("Q2")
  ))
  agent <- Agent$new(chat = chat)
  agent$compact(keep_last = 1L, summary = "Retained summary")

  agent$set_system_prompt("New prompt")
  prompt <- agent$get_system_prompt()
  expect_match(prompt, "^New prompt\n\n<!-- deputy-compaction-summary:v1 ")
  expect_match(prompt, "Retained summary", fixed = TRUE)
  expect_no_match(prompt, "Base prompt", fixed = TRUE)
  expect_identical(
    agent$.__enclos_env__$private$.conversation_state$summary(),
    "Retained summary"
  )

  # A prompt that already carries the summary is not given a second copy.
  agent$set_system_prompt(agent$get_system_prompt())
  expect_identical(agent$get_system_prompt(), prompt)

  agent$set_system_prompt(NULL)
  expect_match(
    agent$get_system_prompt(),
    "^\n\n<!-- deputy-compaction-summary:v1 "
  )

  agent$set_system_prompt("Fresh prompt", keep_summary = FALSE)
  expect_identical(agent$get_system_prompt(), "Fresh prompt")
  expect_null(agent$.__enclos_env__$private$.conversation_state$summary())
  expect_snapshot(agent$set_system_prompt("x", keep_summary = NA), error = TRUE)
})

test_that("set_system_prompt adds no summary before compaction", {
  agent <- Agent$new(chat = create_mock_chat())
  agent$set_system_prompt("New prompt")
  expect_identical(agent$get_system_prompt(), "New prompt")
})

test_that("clear_tool_results() deletes saved results, a retained agent's too", {
  directory <- withr::local_tempdir(pattern = "deputy-clear-")
  value <- paste(rep("large result", 100), collapse = " ")
  tool <- ellmer::tool(
    fun = function() value,
    name = "large_result",
    description = "Return a large test value.",
    arguments = list(),
    annotations = ellmer::tool_annotations(
      read_only_hint = TRUE,
      open_world_hint = FALSE
    )
  )
  policy <- ContextPolicy(
    max_tokens = NULL,
    max_tool_result_bytes = 32,
    offload_dir = directory
  )
  owner <- owned_test_owner(tools = list(tool), context_policy = policy)
  child <- owned_test_agent(tools = list(tool), context_policy = policy)
  reference <- owner$get_tools()[["large_result"]]()
  child$get_tools()[["large_result"]]()
  owner$retain_agent(child, UsageLimits(max_requests = 1))
  expect_length(list.files(directory), 2L)

  owner$clear_tool_results()
  expect_length(list.files(directory), 0L)
  expect_error(owner$resolve_tool_result(reference))

  owner$.__enclos_env__$private$run_active <- TRUE
  withr::defer(owner$.__enclos_env__$private$run_active <- FALSE)
  expect_snapshot(owner$clear_tool_results(), error = TRUE)
})

test_that("a policy that saves no tool results doesn't save long subagent answers", {
  directory <- withr::local_tempdir(pattern = "deputy-no-offload-")
  policy <- ContextPolicy(
    max_tokens = NULL,
    max_tool_result_bytes = NULL,
    max_tool_result_images = NULL,
    max_tool_result_image_bytes = NULL,
    offload_dir = directory
  )
  owner <- owned_test_owner(context_policy = policy)
  child <- owned_test_agent(text = strrep("long answer ", 1000))
  handle <- owner$retain_agent(child, UsageLimits(max_requests = 1))
  result <- owner$continue_agent(handle, "task", UsageLimits(max_requests = 1))

  expect_identical(result$stop_reason, "complete")
  expect_length(list.files(directory, recursive = TRUE), 0L)
  view <- owner$inspect_subagents("owner")[[1L]]
  expect_identical(view$outcome$runtime$answer_truncated, TRUE)
  expect_null(view$outcome$runtime$error)
  expect_length(view$outcome$references, 0L)
})

test_that("ContextPolicy derives the in-run ceiling from max_tokens", {
  policy <- ContextPolicy(max_tokens = 200000)
  expect_identical(policy$max_tokens_in_run, 250000L)
  # The property keeps what was asked for, so the default follows max_tokens
  # when a copy changes it.
  expect_null(S7::prop(policy, "max_tokens_in_run"))
  settings <- S7::props(policy)
  settings$max_tokens <- 24000L
  expect_identical(do.call(ContextPolicy, settings)$max_tokens_in_run, 30000L)

  explicit <- ContextPolicy(max_tokens = 200000, max_tokens_in_run = 260000)
  expect_identical(explicit$max_tokens_in_run, 260000L)
  expect_identical(
    ContextPolicy(max_tokens = 100, max_tokens_in_run = 100)$max_tokens_in_run,
    100L
  )

  # Without a compaction threshold there is no ceiling to apply.
  expect_null(ContextPolicy(max_tokens = NULL)$max_tokens_in_run)
  expect_null(
    ContextPolicy(max_tokens = NULL, max_tokens_in_run = 5000)$max_tokens_in_run
  )
  expect_identical(ContextPolicy(max_tokens = 3)$max_tokens_in_run, 4L)
})

test_that("ContextPolicy validates the in-run ceiling", {
  expect_error(
    ContextPolicy(max_tokens = 1000, max_tokens_in_run = 999),
    "at least"
  )
  expect_error(ContextPolicy(max_tokens_in_run = 0), "positive whole number")
  expect_error(ContextPolicy(max_tokens_in_run = 1.5), "positive whole number")
  expect_identical(
    normalize_context_policy(ContextPolicy(
      max_tokens_in_run = 50000
    ))$max_tokens_in_run,
    50000L
  )
  expect_match(
    paste(
      capture.output(print(ContextPolicy(max_tokens = 1000))),
      collapse = "\n"
    ),
    "in a run: 1250 tokens",
    fixed = TRUE
  )
})

test_that("the reader says so when a reference matches no saved result", {
  directory <- withr::local_tempdir(pattern = "deputy-empty-reader-")
  policy <- ContextPolicy(
    max_tokens = NULL,
    max_tool_result_bytes = 32,
    offload_dir = directory
  )
  made_up <- paste0(
    "deputy://tool-result/result_",
    strrep("a", 64),
    "?text_sha256=",
    strrep("b", 64)
  )
  error <- expect_error(
    read_tool_result_chunk(made_up, 0, 100, policy, "session-1"),
    "No saved tool result matches",
    class = "deputy_tool_result_not_found"
  )
  expect_match(conditionMessage(error), "exactly as a tool result gave it")
  # Nothing was written for a lookup that found nothing.
  expect_length(list.files(directory, recursive = TRUE), 0L)
})

test_that("the reader takes a reference without its query, checking the text", {
  policy <- ContextPolicy(
    max_tokens = NULL,
    max_tool_result_bytes = 32,
    offload_dir = withr::local_tempdir(pattern = "deputy-bare-reader-")
  )
  record <- offload_tool_result(
    strrep("bare evidence ", 100),
    "source",
    policy,
    "session-1",
    "agent"
  )
  bare <- paste0("deputy://tool-result/", record$id)
  chunk <- read_tool_result_chunk(bare, 0, 100, policy, "session-1")
  # The reader answers with the full reference, query and all.
  expect_match(chunk, paste0("reference: ", record$uri), fixed = TRUE)
  expect_match(chunk, "bare evidence", fixed = TRUE)
  # A query that names other text is still refused.
  wrong <- paste0(bare, "?text_sha256=", strrep("0", 64))
  expect_error(
    read_tool_result_chunk(wrong, 0, 100, policy, "session-1"),
    "does not match its chunkable text"
  )
  # Without the query, the stored text is still checked against the manifest.
  text_path <- tool_result_text_path(
    tool_result_offload_dir(policy, "session-1"),
    record$id
  )
  cat("tampered", file = text_path, append = TRUE)
  expect_error(
    read_tool_result_chunk(bare, 0, 100, policy, "session-1"),
    "failed integrity validation"
  )
  expect_error(
    read_tool_result_chunk(bare, 0, 100, policy, "session-2"),
    class = "deputy_tool_result_not_found"
  )
})
