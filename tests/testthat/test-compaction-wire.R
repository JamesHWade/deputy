# What providers are sent when a conversation compacts: the summary request,
# and the requests after it.

wire_all_formats <- c(wire_formats, "gemini")

# What starts each message, in order: "user", "assistant", or "result" for a
# tool's. Providers that send separate items have one entry per message.
wire_roles <- function(body) {
  roles <- if (is.null(body$input)) {
    vapply(body$messages, function(message) message$role, character(1))
  } else {
    vapply(
      Filter(
        function(item) !isTRUE(item$role %in% c("system", "developer")),
        body$input
      ),
      function(item) {
        type <- item$type %||% "message"
        if (type %in% c("function_call_output", "function_result")) {
          return("user")
        }
        if (type == "user_input") {
          return("user")
        }
        item$role %||% "assistant"
      },
      character(1)
    )
  }
  rle(roles)$values
}

# The IDs of the calls and the results in a request, in order.
wire_call_ids <- function(body) {
  items <- if (is.null(body$input)) {
    unlist(lapply(body$messages, `[[`, "content"), recursive = FALSE)
  } else {
    body$input
  }
  pick <- function(types, field) {
    unlist(lapply(items, function(item) {
      if (isTRUE(item$type %in% types)) item[[field(item)]]
    }))
  }
  list(
    calls = pick(
      c("tool_use", "function_call"),
      function(item) if (is.null(item$call_id)) "id" else "call_id"
    ),
    results = pick(
      c("tool_result", "function_call_output", "function_result"),
      function(item) if (is.null(item$call_id)) "tool_use_id" else "call_id"
    )
  )
}

expect_whole_request <- function(body) {
  roles <- wire_roles(body)
  testthat::expect_identical(
    roles,
    rep_len(c("user", "assistant"), length(roles))
  )
  ids <- wire_call_ids(body)
  testthat::expect_identical(ids$results, ids$calls)
}

# Whether `body` starts with everything the request `before` had.
expect_goes_on_from <- function(body, before) {
  testthat::expect_identical(wire_changes(list(before, body)), character())
}

# What the user's messages in a request hold, block by block, without tool
# results.
wire_request_blocks <- function(body) {
  is_user <- function(item) {
    identical(item$role, "user") || identical(item$type, "user_input")
  }
  messages <- Filter(is_user, body$messages %||% body$input)
  blocks <- unlist(lapply(messages, `[[`, "content"), recursive = FALSE)
  blocks <- Filter(
    function(block) !identical(block$type, "tool_result"),
    blocks
  )
  vapply(
    blocks,
    function(block) {
      block$cache_control <- NULL
      wire_json(block)
    },
    character(1)
  )
}

# An agent whose context counts as `tokens()` tokens.
sized_agent <- function(model, tokens, ..., policy = ContextPolicy()) {
  chat <- model$chat()
  rlang::env_binding_unlock(chat, "token_count")
  chat$token_count <- function(...) tokens()
  Agent$new(chat, tools = list(wire_tool()), context_policy = policy, ...)
}

for (format in wire_all_formats) {
  test_that(paste(format, "compacts between runs"), {
    model <- local_wire_model(
      format,
      list(
        wire_call("look"),
        "First answer.",
        wire_call("look", n = 2L),
        "Second answer.",
        "THE SUMMARY",
        "Third answer."
      )
    )
    size <- 10
    agent <- sized_agent(
      model,
      function() size,
      policy = ContextPolicy(max_tokens = 100L, compact_to = 0.05)
    )
    agent$run_sync("First question")
    agent$run_sync("Second question")
    size <- 101
    result <- agent$run_sync("Third question")

    expect_identical(trimws(result$response), "Third answer.")
    expect_identical(result$usage$requests, 2L)
    bodies <- model$bodies()
    expect_length(bodies, 6L)
    summary <- bodies[[5]]
    after <- bodies[[6]]

    # The summary request is the request that led to the latest reply, then
    # the instruction.
    expect_goes_on_from(summary, bodies[[4]])
    expect_identical(
      wire_parts(summary)$items[seq_along(wire_parts(bodies[[4]])$items)],
      wire_parts(bodies[[4]])$items
    )
    expect_length(
      wire_parts(summary)$items,
      length(wire_parts(bodies[[4]])$items) + 1L
    )
    expect_true(asks_for_summary(summary))

    # The next request has the same system prompt and tools, and new turns.
    expect_identical(wire_parts(after)$system, wire_parts(bodies[[1]])$system)
    expect_identical(wire_parts(after)$tools, wire_parts(bodies[[1]])$tools)
    expect_whole_request(after)
    text <- wire_user_text(after)
    expect_length(text, 3L)
    expect_match(text[[1]], "THE SUMMARY", fixed = TRUE)
    expect_identical(text[2:3], c("Second question", "Third question"))
    # Claude refuses reasoning after another conversation than its own.
    signed <- Filter(Negate(is.na), wire_parts(after)$signed)
    expect_identical(
      unname(signed),
      if (format == "claude") character() else "signed-4"
    )
    expect_length(agent$get_turns(), 10L)
  })

  test_that(paste(format, "compacts inside a run, twice"), {
    model <- local_wire_model(
      format,
      list(
        "Earlier answer.",
        wire_call("look", q = "a"),
        wire_call("look", q = "b"),
        wire_call("look", q = "c"),
        "FIRST SUMMARY",
        wire_call("look", q = "d"),
        wire_call("look", q = "e"),
        "SECOND SUMMARY",
        "The answer."
      )
    )
    asked <- function() length(model$bodies())
    agent <- sized_agent(
      model,
      function() if (asked() %in% c(4L, 7L)) 200 else 10,
      policy = ContextPolicy(max_tokens = 100L, compact_to = 0.05)
    )
    agent$run_sync("Earlier question")
    image <- ellmer::ContentImageInline(type = "image/png", data = "aW1hZ2U=")
    pdf <- ellmer::ContentPDF(
      type = "application/pdf",
      data = "cGRm",
      filename = "report.pdf"
    )
    request <- list(
      ellmer::ContentText(
        "Compare  the figure\nwith the report. {x} \"y\" \u00e9"
      ),
      image,
      pdf
    )
    answer <- do.call(agent$chat, request)
    result <- agent$last_run()

    expect_identical(trimws(answer), "The answer.")
    expect_identical(result$usage$requests, 8L)
    expect_identical(result$usage$tool_calls, 5L)
    bodies <- model$bodies()
    expect_length(bodies, 9L)
    expect_identical(
      which(vapply(bodies, asks_for_summary, logical(1))),
      c(5L, 8L)
    )

    # Each summary request goes on from a request already made, and leaves out
    # the latest reply, which is kept.
    expect_goes_on_from(bodies[[5]], bodies[[4]])
    expect_goes_on_from(bodies[[8]], bodies[[7]])
    # After a compaction the conversation only grows until the next one.
    expect_identical(wire_changes(bodies[1:5]), character())
    expect_identical(wire_changes(bodies[6:8]), character())
    for (k in seq_along(bodies)[-1L]) {
      expect_identical(
        wire_parts(bodies[[k]])[c("system", "tools")],
        wire_parts(bodies[[1]])[c("system", "tools")]
      )
    }

    # What the user sent, as the provider got it in the first request with it.
    sent <- utils::tail(wire_request_blocks(bodies[[2]]), 3L)
    for (k in c(6L, 9L)) {
      expect_whole_request(bodies[[k]])
      expect_identical(wire_request_blocks(bodies[[k]])[2:4], sent)
      expect_length(wire_user_text(bodies[[k]]), 2L)
    }
    expect_match(wire_user_text(bodies[[6]])[[1]], "FIRST SUMMARY")
    expect_match(wire_user_text(bodies[[9]])[[1]], "SECOND SUMMARY")
    expect_no_match(wire_user_text(bodies[[9]])[[1]], "FIRST SUMMARY")
    # Reasoning the model wrote since the last compaction still holds.
    if (format == "claude") {
      broken <- lapply(seq_along(bodies), function(k) {
        wire_broken_reasoning(bodies, k)
      })
      expect_identical(unlist(broken), character())
    }
    expect_length(agent$get_turns(), 14L)
    expect_identical(agent$get_turns()[[3]]@contents, request)
  })
}
