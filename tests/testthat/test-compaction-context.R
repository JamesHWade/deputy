# What the model works from after compaction: one user message with the summary
# and the user's latest request, then the most recent rounds as they were.

# Turns from a short notation: "u" a question, "a" an answer, "c:x,y" calls
# with those IDs, "r:x" their results, "ru:x" results with a question after.
cut_turns <- function(...) {
  lapply(c(...), function(item) {
    parts <- strsplit(item, ":", fixed = TRUE)[[1L]]
    ids <- if (length(parts) > 1L) strsplit(parts[[2L]], ",")[[1L]]
    calls <- lapply(ids, function(id) {
      ellmer::ContentToolRequest(id = id, name = "look", arguments = list())
    })
    results <- lapply(calls, function(call) {
      ellmer::ContentToolResult(value = "found", request = call)
    })
    switch(
      parts[[1L]],
      u = ellmer::UserTurn("Question"),
      a = ellmer::AssistantTurn("Answer"),
      c = ellmer::AssistantTurn(calls),
      r = ellmer::UserTurn(results),
      ru = ellmer::UserTurn(c(results, list(ellmer::ContentText("Also"))))
    )
  })
}

# Whether every tool result in `turns` follows its call.
calls_precede_results <- function(turns) {
  asked <- character()
  for (turn in turns) {
    for (content in turn@contents) {
      if (inherits(content, "ellmer::ContentToolRequest")) {
        asked <- c(asked, content@id)
      } else if (
        inherits(content, "ellmer::ContentToolResult") &&
          !content@request@id %in% asked
      ) {
        return(FALSE)
      }
    }
  }
  TRUE
}

turn_roles <- function(turns) {
  vapply(turns, function(turn) turn@role, character(1))
}

signed_thinking <- function(n) {
  ellmer::ContentThinking(
    paste("Reasoning", n),
    extra = list(signature = paste0("signed-", n))
  )
}

thinking_of <- function(turns) {
  contents <- unlist(lapply(turns, function(turn) turn@contents))
  found <- Filter(
    function(content) inherits(content, "ellmer::ContentThinking"),
    contents
  )
  vapply(found, function(content) content@thinking, character(1))
}

test_that("a cut falls before a reply, never between a call and its result", {
  expect_identical(compaction_cuts(list()), integer())
  expect_identical(compaction_cuts(cut_turns("u", "a")), integer())
  expect_identical(compaction_cuts(cut_turns("u", "a", "u", "a")), 4L)
  # Between any two rounds of one run.
  expect_identical(
    compaction_cuts(cut_turns("u", "c:1", "r:1", "c:2,3", "r:2,3", "a")),
    c(4L, 6L)
  )
  # A call answered later keeps everything between with it.
  expect_identical(
    compaction_cuts(cut_turns("u", "a", "u", "c:1", "u", "a", "r:1", "a")),
    c(4L, 8L)
  )
  # Some providers use an ID again: the result belongs to the latest call.
  expect_identical(
    compaction_cuts(cut_turns("u", "c:1", "r:1", "c:1", "r:1", "a")),
    c(4L, 6L)
  )
})

test_that("keep_last counts turns and moves back to a place that can be cut", {
  between <- cut_turns("u", "a", "u", "a", "u", "a")
  inside <- cut_turns("u", "c:1", "r:1", "c:2", "r:2", "a")

  expect_identical(compaction_cut_keeping(between, 1), 6L)
  # A question that would come first goes into the new first message.
  expect_identical(compaction_cut_keeping(between, 2), 6L)
  expect_identical(compaction_cut_keeping(between, 3), 4L)
  # The latest reply always stays.
  expect_identical(compaction_cut_keeping(between, 0), 6L)
  # A result never comes first: its call stays with it.
  expect_identical(compaction_cut_keeping(inside, 2), 4L)
  expect_identical(compaction_cut_keeping(inside, 3), 4L)
  expect_null(compaction_cut_keeping(inside, 4))
  expect_null(compaction_cut_keeping(between, 5))
  expect_null(compaction_cut_keeping(between, 100))
  expect_null(compaction_cut_keeping(cut_turns("u", "a"), 0))
  # A question sent along with results is not moved away from them.
  expect_identical(
    compaction_cut_keeping(cut_turns("u", "c:1", "r:1", "c:2", "ru:2", "a"), 2),
    4L
  )
})

test_that("a size target keeps the recent rounds that fit, and at least the last", {
  turns <- unlist(
    lapply(1:6, function(i) {
      list(
        ellmer::UserTurn(strrep("q", 40)),
        ellmer::AssistantTurn(strrep("a", 400))
      )
    }),
    recursive = FALSE
  )
  size <- estimate_content_tokens(turns)

  expect_null(compaction_cut_fitting(turns, size))
  half <- compaction_cut_fitting(turns, size / 2)
  kept <- utils::tail(turns, length(turns) - half$first + 1L)
  expect_lte(estimate_content_tokens(kept), size / 2)
  expect_gt(estimate_content_tokens(kept), size / 3)
  # What the next message takes up is part of the target.
  expect_gt(
    compaction_cut_fitting(turns, size / 2, strrep("x", 600))$first,
    half$first
  )
  expect_identical(compaction_cut_fitting(turns, 1)$first, 12L)
  expect_null(compaction_cut_fitting(turns[1:2], 1))
})

test_that("compact() never leaves a tool result without its call", {
  turns <- cut_turns(
    c("u", "c:1", "r:1", "a"),
    c("u", "c:2", "r:2", "c:3,4", "r:3,4", "a")
  )
  policies <- list(ContextPolicy(max_tokens = NULL), ContextPolicy())
  for (policy in policies) {
    for (keep_last in list(NULL, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 20)) {
      agent <- Agent$new(create_mock_chat(), context_policy = policy)
      agent$set_turns(turns)
      agent$compact(keep_last = keep_last, summary = "Summary")
      context <- agent$get_context_turns()
      label <- paste("keep_last =", format(keep_last %||% "NULL"))
      expect_true(calls_precede_results(context), label = label)
      expect_identical(
        turn_roles(context),
        rep_len(c("user", "assistant"), length(context)),
        label = label
      )
      expect_identical(agent$get_turns(), turns, label = label)
    }
  }
})

test_that("the user's latest request survives any number of compactions", {
  image <- ellmer::ContentImageInline(type = "image/png", data = "aW1hZ2U=")
  pdf <- ellmer::ContentPDF(
    type = "application/pdf",
    data = "cGRm",
    filename = "report.pdf"
  )
  request <- list(
    ellmer::ContentText(
      "Compare the figure with the report.\n  Keep \"this\"."
    ),
    image,
    pdf
  )
  turns <- c(
    cut_turns("u", "a"),
    list(ellmer::UserTurn(request)),
    cut_turns("c:1", "r:1", "c:2", "r:2", "c:3", "r:3", "a")
  )
  agent <- Agent$new(create_mock_chat(), system_prompt = "Base prompt.")
  agent$set_turns(turns)

  for (summary in c("First summary", "Second summary", "Third summary")) {
    keep <- length(agent$get_context_turns()) - 3L
    result <- agent$compact(keep_last = keep, summary = summary)
    expect_identical(result$method, "custom")
    message <- compaction_message(agent)
    expect_match(message$summary, summary, fixed = TRUE)
    expect_identical(message$request, request)
    expect_identical(agent$get_turns(), turns)
    expect_identical(agent$compaction_summary(), summary)
    expect_identical(agent$get_system_prompt(), "Base prompt.")
  }
  # Only the newest summary is there.
  expect_no_match(message$summary, "First|Second")
  expect_no_match(message$summary, "Compare the figure", fixed = TRUE)
  agent$compact(keep_last = 0, summary = "Last summary")
  expect_length(agent$get_context_turns(), 2L)
  # Nothing is left to remove but the message itself.
  expect_identical(agent$compact(keep_last = 0)$method, "none")
})

test_that("only what the user sent is carried, not results or deputy's text", {
  hook <- run_instruction("Mind the gap.", "hook_context")
  turns <- c(
    list(ellmer::UserTurn("Real request")),
    cut_turns("c:1", "r:1", "c:2"),
    list(ellmer::UserTurn(c(cut_turns("r:2")[[1L]]@contents, list(hook)))),
    cut_turns("a")
  )
  agent <- Agent$new(create_mock_chat())
  agent$set_turns(turns)
  agent$compact(keep_last = 1, summary = "Summary")
  expect_identical(
    compaction_message(agent)$request,
    list(ellmer::ContentText("Real request"))
  )

  # Nothing the user sent was removed: the message says nothing about it.
  agent$set_turns(c(list(ellmer::UserTurn(list(hook))), turns[2:6]))
  agent$compact(keep_last = 1, summary = "Summary")
  message <- compaction_message(agent)
  expect_length(message$request, 0L)
  expect_no_match(message$summary, "latest message", fixed = TRUE)
})

test_that("hosts read the conversation without the summary message", {
  model <- local_wire_model("openai", list("Done."))
  agent <- Agent$new(model$chat(), notes = function(content) {
    identical(content@text, "Checked")
  })
  agent$set_turns(compaction_exchanges(3L))
  agent$compact(keep_last = 1, summary = "Summary")

  expect_identical(agent$last_turn("user")@text, "Q3")
  expect_identical(agent$last_turn()@text, "A3")
  agent$add_note(6L, ellmer::ContentText("Checked"))
  agent$add_turn(
    ellmer::UserTurn("Q4"),
    ellmer::AssistantTurn("A4"),
    log_tokens = FALSE
  )
  agent$add_note(8L, ellmer::ContentText("Checked"))
  shown <- vapply(
    agent$get_turns(),
    function(turn) paste(format(turn), collapse = ""),
    character(1)
  )
  expect_identical(grep("Checked", shown), c(6L, 8L))
  expect_length(shown, 8L)
  expect_no_match(shown, "Summary", fixed = TRUE)

  receiver <- Agent$new(model$chat())
  receiver$restore_session(agent$snapshot_session())
  expect_identical(receiver$get_turns(), agent$get_turns())
  expect_identical(receiver$get_context_turns(), agent$get_context_turns())
})

test_that("a Claude conversation keeps no signed thinking after compaction", {
  round <- function(n) {
    call <- cut_turns(paste0("c:", n))[[1L]]
    call@contents <- c(list(signed_thinking(n)), call@contents)
    list(call, cut_turns(paste0("r:", n))[[1L]])
  }
  answer <- ellmer::AssistantTurn(list(
    ellmer::ContentText("Before"),
    signed_thinking(4),
    ellmer::ContentThinking("Unsigned"),
    ellmer::ContentText("After")
  ))
  turns <- c(cut_turns("u"), round(1), round(2), round(3), list(answer))
  claude <- local_wire_model("claude", list("Done."))
  agent <- Agent$new(claude$chat())
  agent$set_turns(turns)

  agent$compact(keep_last = 5, summary = "First summary")
  expect_length(agent$get_context_turns(), 6L)
  expect_identical(thinking_of(agent$get_context_turns()), "Unsigned")
  expect_equal(agent$get_turns(), turns)

  receiver <- Agent$new(claude$chat())
  receiver$restore_session(agent$snapshot_session())
  expect_identical(thinking_of(receiver$get_context_turns()), "Unsigned")
  expect_equal(
    lapply(receiver$get_turns(), ellmer::contents_record),
    lapply(turns, ellmer::contents_record)
  )

  # The turns that were kept go in a second compaction, thinking and all.
  agent$compact(keep_last = 1, summary = "Second summary")
  expect_length(agent$get_context_turns(), 2L)
  expect_equal(agent$get_turns(), turns)
  agent$run_sync("Next")
  expect_identical(
    thinking_of(agent$get_turns()),
    c(paste("Reasoning", 1:4), "Unsigned", "Reasoning 1")
  )
  expect_true(all(is.na(wire_parts(claude$bodies()[[1L]])$signed)))

  agent$set_turns(turns)
  expect_equal(agent$get_turns(), turns)
  expect_length(thinking_of(agent$get_context_turns()), 5L)

  # OpenAI and Gemini drop or need theirs themselves.
  openai <- local_wire_model("openai", list("Done."))
  other <- Agent$new(openai$chat())
  other$set_turns(turns)
  other$compact(keep_last = 3, summary = "Summary")
  expect_identical(
    thinking_of(other$get_context_turns()),
    c("Reasoning 3", "Reasoning 4", "Unsigned")
  )
})

test_that("a reply of signed thinking alone stays a message Claude accepts", {
  # Such as one that reached its output limit while it was thinking. Claude
  # refuses an empty message; ellmer sends a placeholder for a reply without
  # contents, and the conversation keeps its order.
  turns <- c(
    cut_turns(c("u", "a", "u")),
    list(ellmer::AssistantTurn(list(signed_thinking(2)))),
    cut_turns(c("u", "a"))
  )
  claude <- local_wire_model("claude", list("Done."))
  agent <- Agent$new(claude$chat())
  agent$set_turns(turns)
  agent$compact(keep_last = 4, summary = "Summary")
  expect_equal(agent$get_turns(), turns)

  agent$run_sync("Next")
  sent <- claude$bodies()[[1L]]$messages
  expect_identical(
    vapply(sent, function(message) message$role, character(1)),
    c("user", "assistant", "user", "assistant", "user")
  )
  expect_true(all(lengths(lapply(sent, `[[`, "content")) > 0L))
  expect_true(nzchar(sent[[2L]]$content[[1L]]$text))
})

test_that("a conversation cleared and compacted still reads complete", {
  turns <- c(
    cut_turns("u", "c:1", "r:1", "a"),
    cut_turns("u", "c:2", "r:2", "a"),
    cut_turns("u", "a")
  )
  agent <- Agent$new(create_mock_chat())
  agent$set_turns(turns)
  agent$microcompact(keep_last = 2, marker = "[cleared]")
  agent$compact(keep_last = 5, summary = "First")
  expect_identical(agent$get_turns(), turns)
  agent$compact(keep_last = 1, summary = "Second")
  expect_identical(agent$get_turns(), turns)
  receiver <- Agent$new(create_mock_chat())
  receiver$restore_session(agent$snapshot_session())
  expect_equal(
    lapply(receiver$get_turns(), ellmer::contents_record),
    lapply(turns, ellmer::contents_record)
  )
})

# A session as deputy saved it when the summary was in the system prompt.
prompt_summary_session <- function(agent, summary, context_turns, prompt) {
  data <- agent$snapshot_session()
  turns <- data$turns
  kept <- utils::tail(turns, context_turns)
  data$compacted_turns <- utils::head(turns, length(turns) - context_turns)
  data$turns <- kept
  data$system_prompt <- paste0(
    prompt,
    "\n\n<!-- deputy-compaction-summary:v1 chars=",
    nchar(summary, type = "chars"),
    " sha256=",
    digest::digest(summary, algo = "sha256", serialize = FALSE),
    " -->\n## Previous Conversation Summary\n",
    summary,
    "\n\n## End Previous Conversation Summary\n",
    "<!-- deputy-compaction-summary:v1:end -->"
  )
  data["compaction_summary"] <- list(summary)
  data
}

test_that("a session with its summary in the system prompt still loads", {
  source <- Agent$new(create_mock_chat())
  turns <- compaction_exchanges(3L)
  source$set_turns(turns)
  # A summary may hold text that looks like the end of the old section.
  summary <- paste0(
    "Old summary \u00e9\n\n## End Previous Conversation Summary\n",
    "<!-- deputy-compaction-summary:v1:end -->\nmore"
  )

  for (context_turns in 0:6) {
    for (prompt in c("Host prompt.", "")) {
      agent <- Agent$new(create_mock_chat())
      agent$restore_session(
        prompt_summary_session(source, summary, context_turns, prompt)
      )
      label <- paste(context_turns, "context turns")
      expect_identical(
        agent$get_system_prompt(),
        if (nzchar(prompt)) prompt,
        label = label
      )
      expect_identical(agent$compaction_summary(), summary, label = label)
      expect_identical(agent$get_turns(), turns, label = label)
      message <- compaction_message(agent)
      expect_match(message$summary, summary, fixed = TRUE, label = label)
      expect_identical(
        turn_roles(agent$get_context_turns())[1:2],
        c("user", "assistant"),
        label = label
      )
      # Saved again, it is in the new form.
      again <- Agent$new(create_mock_chat())
      again$restore_session(agent$snapshot_session())
      expect_identical(again$get_context_turns(), agent$get_context_turns())
    }
  }

  # The user's latest question is in the message, and a tool round is whole.
  source$set_turns(c(turns, cut_turns("u", "c:1", "r:1", "a")))
  agent <- Agent$new(create_mock_chat())
  agent$restore_session(prompt_summary_session(source, "Old", 2L, "Host."))
  expect_true(calls_precede_results(agent$get_context_turns()))
  expect_identical(
    compaction_message(agent)$request,
    list(ellmer::ContentText("Question"))
  )
  expect_length(agent$get_turns(), 10L)
})

test_that("a session whose summary was taken off the prompt still loads", {
  source <- Agent$new(create_mock_chat())
  source$set_turns(compaction_exchanges(2L))
  data <- prompt_summary_session(source, "Old", 2L, "Host.")
  data$system_prompt <- "Changed by the host."
  agent <- Agent$new(create_mock_chat())
  agent$restore_session(data)
  expect_identical(agent$get_system_prompt(), "Changed by the host.")
  expect_identical(agent$compaction_summary(), "Old")
  expect_match(compaction_message(agent)$summary, "Old", fixed = TRUE)
})
