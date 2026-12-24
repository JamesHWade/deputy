microcompact_turns <- function() {
  exchange <- function(id, name, value) {
    request <- ellmer::ContentToolRequest(
      id = id,
      name = name,
      arguments = list()
    )
    list(
      ellmer::AssistantTurn(contents = list(request)),
      ellmer::UserTurn(
        contents = list(
          ellmer::ContentToolResult(value = value, request = request)
        )
      )
    )
  }
  c(
    list(create_mock_user_turn("Q1")),
    exchange("a", "search", "a long search result"),
    exchange("b", "ask_user", "the user's answer"),
    list(create_mock_assistant_turn("A1"), create_mock_user_turn("Q2")),
    exchange("c", "search", "the latest search result"),
    list(create_mock_assistant_turn("A2"))
  )
}

result_values <- function(turns) {
  unlist(lapply(turns, function(turn) {
    lapply(
      Filter(
        function(content) {
          S7::S7_inherits(content, ellmer::ContentToolResult)
        },
        turn@contents
      ),
      function(content) content@value
    )
  }))
}

test_that("microcompact clears old tool results and keeps the named tools and recent turns", {
  chat <- create_compaction_mock_chat()
  chat$set_turns(microcompact_turns())
  agent <- Agent$new(chat = chat)

  out <- agent$microcompact(
    keep_last = 4L,
    keep_tools = "ask_user",
    marker = "[cleared]"
  )

  expect_identical(out$cleared, 1L)
  expect_identical(
    result_values(agent$get_context_turns()),
    c("[cleared]", "the user's answer", "the latest search result")
  )
  # The conversation view keeps the original, as it does after compaction.
  expect_identical(
    result_values(agent$get_turns()),
    c("a long search result", "the user's answer", "the latest search result")
  )
  expect_length(agent$get_turns(), length(microcompact_turns()))

  # Running it again finds nothing new to clear.
  expect_identical(
    agent$microcompact(
      keep_last = 4L,
      keep_tools = "ask_user",
      marker = "[cleared]"
    )$cleared,
    0L
  )
})

test_that("microcompact keeps an earlier compaction summary, unlike set_turns()", {
  chat <- create_compaction_mock_chat()
  chat$set_turns(c(
    list(create_mock_user_turn("Q0"), create_mock_assistant_turn("A0")),
    microcompact_turns()
  ))
  agent <- Agent$new(chat = chat)
  agent$compact(
    keep_last = length(microcompact_turns()),
    summary = "Earlier compacted context"
  )
  message <- compaction_message(agent)
  expect_match(message$summary, "Earlier compacted context", fixed = TRUE)

  agent$microcompact(keep_last = 0L)

  expect_identical(compaction_message(agent), message)
  expect_true(all(
    result_values(agent$get_context_turns()) ==
      "[Old tool result cleared to save context.]"
  ))
  expect_identical(
    result_values(agent$get_turns()),
    result_values(microcompact_turns())
  )
})

test_that("microcompact refuses a keep_last that is not a whole number", {
  agent <- Agent$new(chat = create_compaction_mock_chat())
  expect_error(agent$microcompact(keep_last = -1), "whole number")
  expect_error(agent$microcompact(keep_last = 1.5), "whole number")
  expect_error(agent$microcompact(keep_tools = NA_character_), "character")
  expect_error(agent$microcompact(marker = ""), "non-empty")
})

test_that("keep_last = Inf keeps every turn", {
  chat <- create_compaction_mock_chat()
  chat$set_turns(microcompact_turns())
  agent <- Agent$new(chat = chat)
  expect_identical(agent$microcompact(keep_last = Inf)$cleared, 0L)
  expect_identical(agent$microcompact(keep_last = 1e12)$cleared, 0L)
})

test_that("a reused tool call id restores only the cleared occurrence", {
  exchange <- function(value) {
    request <- ellmer::ContentToolRequest(
      id = "same",
      name = "search",
      arguments = list()
    )
    list(
      ellmer::AssistantTurn(contents = list(request)),
      ellmer::UserTurn(
        contents = list(
          ellmer::ContentToolResult(value = value, request = request)
        )
      )
    )
  }
  turns <- c(
    list(create_mock_user_turn("Q1")),
    exchange("older result"),
    list(create_mock_assistant_turn("A1"), create_mock_user_turn("Q2")),
    exchange("newer result"),
    list(create_mock_assistant_turn("A2"))
  )
  chat <- create_compaction_mock_chat()
  chat$set_turns(turns)
  agent <- Agent$new(chat = chat)
  expect_identical(
    agent$microcompact(keep_last = 3L, marker = "[cleared]")$cleared,
    1L
  )
  expect_identical(
    result_values(agent$get_context_turns()),
    c("[cleared]", "newer result")
  )
  expect_identical(
    result_values(agent$get_turns()),
    c("older result", "newer result")
  )
})

test_that("saved sessions keep cleared originals and set_turns() drops them", {
  chat <- create_compaction_mock_chat()
  chat$set_turns(microcompact_turns())
  agent <- Agent$new(chat = chat)
  agent$microcompact(keep_last = 0L, marker = "[cleared]")
  path <- withr::local_tempfile(fileext = ".rds")
  agent$save_session(path)

  restored <- Agent$new(chat = create_compaction_mock_chat())
  restored$load_session(path)
  expect_identical(
    result_values(restored$get_context_turns()),
    rep("[cleared]", 3L)
  )
  expect_identical(
    result_values(restored$get_turns()),
    result_values(microcompact_turns())
  )

  restored$set_turns(microcompact_turns()[1:3])
  restored$microcompact(keep_last = 0L, marker = "[cleared]")
  restored$set_turns(restored$get_context_turns())
  expect_identical(result_values(restored$get_turns()), "[cleared]")
})

test_that("last_turn preserves Chat selection with trailing tool results", {
  # Agent$last_turn() keeps the Chat backend's selection. Capture it before
  # microcompaction because a backend may select an earlier user turn when the
  # final user turn contains only a tool result.
  chat <- ellmer::chat_openai(credentials = function() "unused", echo = "none")
  chat$set_turns(microcompact_turns())
  expected <- chat$last_turn("user")
  agent <- Agent$new(chat = chat)
  agent$microcompact(keep_last = 0L, marker = "[cleared]")
  # The selection holds a tool result, so the restoration is checked too.
  expect_identical(result_values(list(expected)), "the latest search result")
  expect_identical(
    ellmer::contents_record(agent$last_turn("user")),
    ellmer::contents_record(expected)
  )
  expect_identical(
    result_values(list(agent$last_turn("user"))),
    "the latest search result"
  )
  expect_true("[cleared]" %in% result_values(agent$get_context_turns()))

  # Results are tracked by position, so a result without a call id is
  # cleared from context and still restored in the conversation view.
  request <- ellmer::ContentToolRequest(
    id = "",
    name = "search",
    arguments = list()
  )
  turns <- list(
    create_mock_user_turn("Q"),
    ellmer::AssistantTurn(contents = list(request)),
    ellmer::UserTurn(
      contents = list(
        ellmer::ContentToolResult(value = "no id", request = request)
      )
    ),
    create_mock_assistant_turn("A")
  )
  chat <- ellmer::chat_openai(credentials = function() "unused", echo = "none")
  chat$set_turns(turns)
  agent <- Agent$new(chat = chat)
  expect_identical(agent$microcompact(keep_last = 0L)$cleared, 1L)
  expect_identical(
    result_values(agent$get_context_turns()),
    "[Old tool result cleared to save context.]"
  )
  expect_identical(result_values(agent$get_turns()), "no id")
})

test_that("durable approvals carry cleared originals through resume", {
  directory <- withr::local_tempdir()
  server <- local_runtime_server(list(
    runtime_reply(tool = "effect", arguments = list(value = "x")),
    runtime_reply("done")
  ))
  effect <- ellmer::tool(
    function(value) "ok",
    name = "effect",
    description = "Effect.",
    arguments = list(value = ellmer::type_string()),
    convert = FALSE,
    annotations = ellmer::tool_annotations(
      read_only_hint = TRUE,
      open_world_hint = FALSE
    )
  )
  chat <- runtime_chat(server)
  chat$set_turns(microcompact_turns())
  agent <- Agent$new(
    chat = chat,
    tools = list(effect),
    working_dir = directory,
    approval_dir = directory,
    permissions = Permissions(
      can_use_tool = function(tool_name, tool_input, context) {
        PermissionResultPending("Review.")
      }
    )
  )
  agent$microcompact(keep_last = 0L, marker = "[cleared]")
  agent$run_sync("Do it")
  pending <- agent$pending_approval()
  agent$resume_approval(pending$source$path, "approve")
  values <- result_values(agent$get_turns())
  expect_true(all(
    c(
      "a long search result",
      "the user's answer",
      "the latest search result"
    ) %in%
      values
  ))
  expect_false("[cleared]" %in% values)
  expect_true("[cleared]" %in% result_values(agent$get_context_turns()))
})

test_that("originals survive a later compaction into the retained prefix", {
  chat <- create_compaction_mock_chat()
  chat$set_turns(microcompact_turns())
  agent <- Agent$new(chat = chat)
  agent$microcompact(keep_last = 0L, marker = "[cleared]")
  agent$compact(keep_last = 2L, summary = "Summary of earlier work")
  expect_identical(
    result_values(agent$get_turns()),
    result_values(microcompact_turns())
  )
})

test_that("last_turn restores an original trailing tool-result turn", {
  chat <- create_compaction_mock_chat()
  # This fixture deliberately returns the trailing user turn so the test can
  # exercise result restoration independently of backend turn selection.
  chat$set_turns(microcompact_turns()[1:3])
  expected <- chat$get_turns()[[3L]]
  original_last_turn <- chat$last_turn
  chat$last_turn <- function(role = "assistant") {
    if (identical(role, "user")) {
      return(chat$get_turns()[[3L]])
    }
    original_last_turn(role)
  }
  expect_identical(
    ellmer::contents_record(chat$last_turn("user")),
    ellmer::contents_record(expected)
  )
  agent <- Agent$new(chat = chat)
  agent$microcompact(keep_last = 0L, marker = "[cleared]")
  returned <- agent$last_turn("user")
  expect_identical(
    ellmer::contents_record(returned),
    ellmer::contents_record(expected)
  )
  expect_identical(result_values(list(returned)), "a long search result")
  expect_identical(result_values(agent$get_context_turns()), "[cleared]")
  expect_false("[cleared]" %in% result_values(list(returned)))
})
