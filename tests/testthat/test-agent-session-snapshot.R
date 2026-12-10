summary_section_count <- function(prompt) {
  lengths(regmatches(
    prompt,
    gregexpr("## Previous Conversation Summary\n", prompt, fixed = TRUE)
  ))
}

compacted_snapshot_agent <- function(summary = "First summary") {
  chat <- create_mock_chat()
  chat$set_turns(list(
    create_mock_user_turn("Original question"),
    create_mock_assistant_turn("Original answer"),
    create_mock_user_turn("Follow-up")
  ))
  agent <- Agent$new(chat = chat, system_prompt = "Host instructions")
  agent$compact(keep_last = 1L, summary = summary)
  agent
}

test_that("a session snapshot restores into a fresh agent", {
  source <- compacted_snapshot_agent()
  snapshot <- source$snapshot_session()

  probe <- new.env(parent = emptyenv())
  receiver_chat <- create_compaction_mock_chat(
    responses = list("Merged summary"),
    probe = probe
  )
  receiver <- Agent$new(chat = receiver_chat)
  expect_no_message(receiver$restore_session(snapshot))

  expect_identical(receiver$get_turns(), source$get_turns())
  expect_identical(receiver$get_context_turns(), source$get_context_turns())
  expect_length(receiver$get_turns(), 3L)
  expect_length(receiver$get_context_turns(), 1L)
  expect_identical(receiver$get_system_prompt(), source$get_system_prompt())
  expect_identical(receiver$compaction_summary(), "First summary")

  receiver_chat$set_turns(c(
    receiver_chat$get_turns(),
    list(
      create_mock_user_turn("New question"),
      create_mock_assistant_turn("New answer")
    )
  ))
  receiver$compact(keep_last = 1L)

  expect_match(
    probe$summary_call$prompt,
    "Existing summary from earlier compactions:\nFirst summary",
    fixed = TRUE
  )
  expect_identical(receiver$compaction_summary(), "Merged summary")
  expect_identical(summary_section_count(receiver$get_system_prompt()), 1L)
  expect_match(receiver$get_system_prompt(), "^Host instructions")
  expect_length(receiver$get_turns(), 5L)
})

test_that("one agent can swap conversations with session snapshots", {
  agent <- compacted_snapshot_agent("Summary one")
  first <- agent$snapshot_session()
  first_turns <- agent$get_turns()
  first_prompt <- agent$get_system_prompt()

  agent$set_turns(list(
    create_mock_user_turn("Second question"),
    create_mock_assistant_turn("Second answer")
  ))
  second <- agent$snapshot_session()
  second_turns <- agent$get_turns()

  agent$restore_session(first)
  expect_identical(agent$get_turns(), first_turns)
  expect_identical(agent$get_system_prompt(), first_prompt)
  expect_identical(agent$compaction_summary(), "Summary one")

  agent$restore_session(second)
  expect_identical(agent$get_turns(), second_turns)
  expect_null(agent$compaction_summary())
  expect_identical(agent$get_system_prompt(), "Host instructions")

  agent$restore_session(first)
  expect_identical(agent$get_turns(), first_turns)
  expect_identical(agent$compaction_summary(), "Summary one")
})

test_that("restore_session() rejects an active run", {
  agent <- Agent$new(chat = create_mock_chat("done"))
  snapshot <- agent$snapshot_session()
  generator <- agent$run("active")
  expect_identical(generator()$type, "start")

  expect_error(
    agent$restore_session(snapshot),
    class = "deputy_run_active"
  )

  generator <- NULL
  invisible(gc())
  expect_false(agent$.__enclos_env__$private$run_active)
})

test_that("restore_session() rejects an invalid snapshot and changes nothing", {
  agent <- compacted_snapshot_agent("Keep summary")
  before <- list(
    turns = agent$get_turns(),
    context = agent$get_context_turns(),
    prompt = agent$get_system_prompt()
  )
  snapshot <- agent$snapshot_session()

  bad_turns <- snapshot
  bad_turns$compacted_turns <- list("Invalid turn")
  failure <- tryCatch(
    agent$restore_session(bad_turns),
    deputy_session_load = identity
  )
  expect_s3_class(failure, "deputy_session_load")
  expect_match(conditionMessage(failure), "compacted_turns", fixed = TRUE)

  old_schema <- snapshot
  old_schema$schema_version <- 1L
  expect_error(
    agent$restore_session(old_schema),
    class = "deputy_session_load"
  )
  expect_error(
    agent$restore_session("not a snapshot"),
    class = "deputy_session_load"
  )

  expect_identical(agent$get_turns(), before$turns)
  expect_identical(agent$get_context_turns(), before$context)
  expect_identical(agent$get_system_prompt(), before$prompt)
  expect_identical(agent$compaction_summary(), "Keep summary")
})

test_that("save_session() writes the snapshot that restore_session() takes", {
  path <- withr::local_tempfile(fileext = ".rds")
  source <- compacted_snapshot_agent()
  snapshot <- source$snapshot_session()
  suppressMessages(source$save_session(path))
  saved <- readRDS(path)

  expect_identical(names(saved), names(snapshot))
  saved$metadata$saved_at <- NULL
  snapshot$metadata$saved_at <- NULL
  expect_equal(saved, snapshot)

  from_file <- Agent$new(chat = create_mock_chat())
  suppressMessages(from_file$load_session(path))
  from_memory <- Agent$new(chat = create_mock_chat())
  from_memory$restore_session(readRDS(path))

  expect_identical(from_memory$get_turns(), from_file$get_turns())
  expect_identical(
    from_memory$get_context_turns(),
    from_file$get_context_turns()
  )
  expect_identical(
    from_memory$get_system_prompt(),
    from_file$get_system_prompt()
  )
  expect_identical(
    from_memory$compaction_summary(),
    from_file$compaction_summary()
  )
})

test_that("compaction_summary() is NULL until the conversation is compacted", {
  agent <- Agent$new(chat = create_mock_chat())
  expect_null(agent$compaction_summary())

  agent <- compacted_snapshot_agent("Earlier answers")
  expect_identical(agent$compaction_summary(), "Earlier answers")

  agent$set_turns(list())
  expect_null(agent$compaction_summary())
})
