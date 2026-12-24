# How a run ends when the provider pauses, refuses or breaks off. The replies
# are the providers' own wire formats, read by ellmer's real clients.

ending_sse <- function(events) {
  list(
    status = 200L,
    headers = list("Content-Type" = "text/event-stream"),
    body = paste0(
      vapply(
        events,
        function(event) {
          json <- jsonlite::toJSON(event, auto_unbox = TRUE, null = "null")
          type <- event$type %||% event$event_type
          if (is.null(type)) {
            return(paste0("data: ", json, "\n\n"))
          }
          paste0("event: ", type, "\ndata: ", json, "\n\n")
        },
        character(1)
      ),
      collapse = ""
    )
  )
}

no_fields <- structure(list(), names = character())

# Claude's Messages API: some text, then a call of `tool` when there is one.
claude_reply <- function(stop_reason, text = "Part of it.", tool = NULL) {
  usage <- list(input_tokens = 10L, output_tokens = 5L)
  block <- function(index, start, delta) {
    list(
      list(type = "content_block_start", index = index, content_block = start),
      list(type = "content_block_delta", index = index, delta = delta),
      list(type = "content_block_stop", index = index)
    )
  }
  ending_sse(c(
    list(list(
      type = "message_start",
      message = list(
        id = "msg",
        type = "message",
        role = "assistant",
        model = "claude-opus-5-5",
        content = list(),
        usage = usage
      )
    )),
    if (nzchar(text)) {
      block(
        0L,
        list(type = "text", text = ""),
        list(type = "text_delta", text = text)
      )
    },
    if (!is.null(tool)) {
      block(
        as.integer(nzchar(text)),
        list(type = "tool_use", id = "call_1", name = tool, input = no_fields),
        list(type = "input_json_delta", partial_json = "{}")
      )
    },
    list(
      list(
        type = "message_delta",
        delta = list(stop_reason = stop_reason),
        usage = usage
      ),
      list(type = "message_stop")
    )
  ))
}

# OpenAI's Responses API.
openai_body <- function(content, status = "completed", reason = NULL) {
  list(
    id = "resp",
    object = "response",
    status = status,
    incomplete_details = if (!is.null(reason)) list(reason = reason),
    model = "gpt-6.2-sol",
    service_tier = "default",
    usage = list(
      input_tokens = 10L,
      input_tokens_details = list(cached_tokens = 0L),
      output_tokens = 5L
    ),
    output = list(list(
      type = "message",
      id = "msg",
      role = "assistant",
      status = "completed",
      content = list(content)
    ))
  )
}

openai_text <- function(text) list(type = "output_text", text = text)
openai_refusal <- list(type = "refusal", refusal = "I can't help with that.")

openai_reply <- function(...) {
  body <- openai_body(...)
  ending_sse(list(list(
    type = if (identical(body$status, "completed")) {
      "response.completed"
    } else {
      "response.incomplete"
    },
    response = body
  )))
}

openai_json_reply <- function(...) {
  list(
    status = 200L,
    headers = list("Content-Type" = "application/json"),
    body = as.character(jsonlite::toJSON(
      openai_body(...),
      auto_unbox = TRUE,
      null = "null"
    ))
  )
}

# Gemini's Interactions API.
gemini_reply <- function(status, text = "Part of it.") {
  interaction <- list(id = "int", status = status, model = "gemini-4-neon")
  ending_sse(list(
    list(event_type = "interaction.created", interaction = interaction),
    list(
      event_type = "step.start",
      index = 0L,
      step = list(
        type = "model_output",
        content = list(list(type = "text", text = text))
      )
    ),
    list(event_type = "step.stop", index = 0L),
    list(
      event_type = "interaction.completed",
      interaction = c(
        interaction,
        list(
          usage = list(
            total_input_tokens = 10L,
            total_output_tokens = 5L,
            total_thought_tokens = 0L,
            total_cached_tokens = 0L,
            total_tool_use_tokens = 0L,
            total_tokens = 15L
          )
        )
      )
    )
  ))
}

claude_chat <- function(server) {
  ellmer::chat_anthropic(
    base_url = server$url,
    credentials = function() "fixture",
    model = "claude-opus-5-5",
    echo = "none"
  )
}

openai_chat <- function(server) {
  ellmer::chat_openai(
    base_url = server$url,
    credentials = function() "fixture",
    model = "gpt-6.2-sol",
    echo = "none"
  )
}

gemini_chat <- function(server) {
  ellmer::chat_google_gemini(
    base_url = paste0(server$url, "/"),
    credentials = function() "fixture",
    model = "gemini-4-neon",
    echo = "none"
  )
}

# An Agent whose provider plays `replies` in order. Compaction is off, since
# Claude would otherwise be asked to count tokens between the replies.
ending_agent <- function(
  chat,
  replies,
  ...,
  .local_envir = parent.frame()
) {
  server <- local_runtime_server(replies, .local_envir = .local_envir)
  agent <- Agent$new(
    chat(server),
    context_policy = ContextPolicy(max_tokens = NULL),
    ...
  )
  list(agent = agent, server = server)
}

# ellmer warns about each response that ended early.
run_ended_early <- function(agent, ...) {
  suppressWarnings(agent$run_sync("Answer this.", ...))
}

counting_tool <- function() {
  calls <- 0L
  list(
    tool = ellmer::tool(
      function() {
        calls <<- calls + 1L
        "Evidence."
      },
      name = "look_up",
      description = "Look something up"
    ),
    calls = function() calls
  )
}

expect_cut_off <- function(result, finish_reason, response, refusal = NULL) {
  info <- finish_reason
  expect_true(S7::S7_inherits(result$ending, RunEndingCutOff), info = info)
  expect_identical(result$ending$finish_reason, finish_reason, info = info)
  expect_identical(result$finish_reason, finish_reason, info = info)
  expect_identical(result$ending$refusal, refusal, info = info)
  expect_true(result$cut_off, info = info)
  expect_identical(result$stop_reason, "complete", info = info)
  expect_identical(trimws(result$response), response, info = info)
}

expect_answered <- function(result, response, info = NULL) {
  expect_true(S7::S7_inherits(result$ending, RunEndingAnswered), info = info)
  expect_false(result$cut_off, info = info)
  expect_identical(trimws(result$response), response, info = info)
}

# Each provider ------------------------------------------------------------------

test_that("a Claude response that wasn't finished is cut off, with its text", {
  # What Claude reports, and the finish reason a host reads.
  reasons <- c(
    pause_turn = "pause_turn",
    schema_enforcement_failed = "schema_enforcement_failed",
    refusal = "content_filter",
    max_tokens = "max_tokens",
    server_timeout = "server_timeout"
  )
  for (reason in names(reasons)) {
    made <- ending_agent(claude_chat, list(claude_reply(reason)))
    expect_cut_off(
      run_ended_early(made$agent),
      reasons[[reason]],
      "Part of it."
    )
  }

  made <- ending_agent(claude_chat, list(claude_reply("end_turn", "All.")))
  expect_answered(made$agent$run_sync("Answer this."), "All.")
})

test_that("an OpenAI refusal is a refusal, with its words", {
  made <- ending_agent(openai_chat, list(openai_reply(openai_refusal)))

  expect_cut_off(
    run_ended_early(made$agent),
    "content_filter",
    "",
    refusal = "I can't help with that."
  )
})

test_that("an OpenAI response that was left incomplete is cut off", {
  for (reason in c("steered", "reasoning_deadline_exceeded")) {
    made <- ending_agent(
      openai_chat,
      list(openai_reply(openai_text("Part of it."), "incomplete", reason))
    )
    expect_cut_off(run_ended_early(made$agent), reason, "Part of it.")
  }

  made <- ending_agent(openai_chat, list(openai_reply(openai_text("All."))))
  expect_answered(made$agent$run_sync("Answer this."), "All.")
})

test_that("a Gemini response that wasn't finished is cut off", {
  for (status in c("requires_continuation", "failed", "cancelled")) {
    made <- ending_agent(gemini_chat, list(gemini_reply(status)))
    expect_cut_off(run_ended_early(made$agent), status, "Part of it.")
  }

  made <- ending_agent(gemini_chat, list(gemini_reply("completed", "All.")))
  expect_answered(made$agent$run_sync("Answer this."), "All.")
})

test_that("a prompt that Gemini blocked is a refusal", {
  # Vertex can't be pointed at a local server, so the turn is made by hand:
  # ellmer gives it no content and no finish reason.
  blocked <- function(feedback) {
    chat <- create_mock_chat()
    chat$stream_async <- function(prompt, ...) {
      coro::async_generator(function() {
        chat$set_turns(list(
          create_mock_user_turn("Answer this."),
          ellmer::AssistantTurn(list(), json = list(promptFeedback = feedback))
        ))
        coro::yield("")
      })()
    }
    Agent$new(chat)$run_sync("Answer this.")
  }

  expect_cut_off(
    blocked(list(
      blockReason = "PROHIBITED_CONTENT",
      blockReasonMessage = "The prompt was blocked."
    )),
    "content_filter",
    "",
    refusal = "The prompt was blocked."
  )
  expect_cut_off(
    blocked(list(blockReason = "SAFETY")),
    "content_filter",
    ""
  )
})

test_that("a chat-completions refusal is a refusal, with its words", {
  refused <- ending_sse(list(
    list(
      id = "r",
      model = "m",
      choices = list(list(
        index = 0L,
        delta = list(role = "assistant", refusal = "I can't help with that.")
      ))
    ),
    list(
      id = "r",
      model = "m",
      choices = list(list(
        index = 0L,
        delta = no_fields,
        finish_reason = "stop"
      ))
    )
  ))
  made <- ending_agent(runtime_chat, list(refused))

  expect_cut_off(
    run_ended_early(made$agent),
    "content_filter",
    "",
    refusal = "I can't help with that."
  )
})

test_that("a missing finish reason, or another server's word for done, is an answer", {
  finishes <- list(NULL, "", "stop", "eos_token", "end_turn", "COMPLETE")
  for (finish in finishes) {
    made <- ending_agent(
      runtime_chat,
      list(runtime_reply("All.", finish = finish))
    )
    expect_answered(
      run_ended_early(made$agent),
      "All.",
      info = format(finish %||% "none")
    )
  }
})

test_that("a finish reason deputy has never seen is cut off", {
  made <- ending_agent(
    runtime_chat,
    list(runtime_reply("Part of it.", finish = "brand_new_reason"))
  )

  result <- run_ended_early(made$agent)

  expect_cut_off(result, "brand_new_reason", "Part of it.")
  # A plain string, which a host can write as JSON.
  expect_identical(class(result$finish_reason), "character")
  expect_output(print(result), "cut off: brand_new_reason", fixed = TRUE)
})

# Tool calls in a response the provider took back --------------------------------

test_that("tool calls in a refused or invalid response don't run", {
  for (reason in c("refusal", "schema_enforcement_failed")) {
    probe <- counting_tool()
    made <- ending_agent(
      claude_chat,
      list(
        claude_reply(reason, tool = "look_up"),
        claude_reply("end_turn", "All.")
      ),
      tools = list(probe$tool),
      permissions = permissions_full()
    )

    result <- run_ended_early(made$agent)

    expect_identical(probe$calls(), 0L, info = reason)
    expect_length(made$server$requests(), 1L)
    expect_cut_off(
      result,
      if (reason == "refusal") "content_filter" else reason,
      "Part of it."
    )

    # The conversation can go on: the provider is told the call wasn't run.
    expect_answered(made$agent$run_sync("Try again."), "All.")
    sent <- made$server$requests()[[2L]]$body$messages
    results <- Filter(
      function(part) identical(part$type, "tool_result"),
      sent[[3L]]$content
    )
    expect_identical(results[[1L]]$tool_use_id, "call_1")
    expect_true(results[[1L]]$is_error)
    expect_identical(probe$calls(), 0L)
  }
})

test_that("a hook that answers with a promise doesn't let a refused call run", {
  probe <- counting_tool()
  made <- ending_agent(
    claude_chat,
    list(claude_reply("refusal", tool = "look_up")),
    tools = list(probe$tool),
    permissions = permissions_full()
  )
  settled <- FALSE
  made$agent$add_hook(HookMatcher(
    "PostModelRequest",
    function(...) {
      promises::promise(function(resolve, reject) {
        later::later(
          function() {
            settled <<- TRUE
            resolve(NULL)
          },
          0.05
        )
      })
    }
  ))

  result <- run_ended_early(made$agent)

  expect_true(settled)
  expect_identical(probe$calls(), 0L)
  expect_cut_off(result, "content_filter", "Part of it.")
})

test_that("a tool call with an unknown finish reason still runs", {
  # Some gateways use their own word for "the model called a tool".
  probe <- counting_tool()
  made <- ending_agent(
    claude_chat,
    list(
      claude_reply("called_a_tool", tool = "look_up"),
      claude_reply("end_turn", "All.")
    ),
    tools = list(probe$tool),
    permissions = permissions_full()
  )

  expect_answered(run_ended_early(made$agent), "All.")
  expect_identical(probe$calls(), 1L)
})

test_that("a session saved after a withheld tool call can go on", {
  probe <- counting_tool()
  made <- ending_agent(
    claude_chat,
    list(claude_reply("refusal", tool = "look_up")),
    tools = list(probe$tool),
    permissions = permissions_full()
  )
  run_ended_early(made$agent)
  path <- withr::local_tempfile(fileext = ".rds")
  suppressMessages(made$agent$save_session(path))

  restored <- ending_agent(
    claude_chat,
    list(claude_reply("end_turn", "All.")),
    tools = list(probe$tool),
    permissions = permissions_full()
  )
  suppressMessages(restored$agent$load_session(path))

  expect_answered(restored$agent$run_sync("Try again."), "All.")
  sent <- restored$server$requests()[[1L]]$body$messages
  expect_identical(sent[[2L]]$content[[1L]]$text, "Part of it.")
  expect_identical(sent[[3L]]$content[[1L]]$type, "tool_result")
  expect_identical(probe$calls(), 0L)
})

# The ways to run an agent -------------------------------------------------------

test_that("the text and the ending reach a host that streams", {
  made <- ending_agent(claude_chat, list(claude_reply("pause_turn")))
  suppressWarnings({
    stream <- made$agent$stream_async("Answer this.")
    chunks <- collect_async_stream(stream)
    result <- await_promise(stream_result(stream))
  })
  expect_match(paste(unlist(chunks), collapse = ""), "Part of it.")
  expect_cut_off(result, "pause_turn", "Part of it.")

  made <- ending_agent(openai_chat, list(openai_reply(openai_refusal)))
  suppressWarnings({
    stream <- made$agent$stream_async("Answer this.")
    collect_async_stream(stream)
    result <- await_promise(stream_result(stream))
  })
  expect_identical(result$ending$refusal, "I can't help with that.")
})

test_that("$chat() returns the text, and $run()'s stop event has the ending", {
  made <- ending_agent(claude_chat, list(claude_reply("pause_turn")))
  answer <- suppressWarnings(made$agent$chat("Answer this."))
  expect_match(as.character(answer), "Part of it.", fixed = TRUE)
  expect_cut_off(made$agent$last_run(), "pause_turn", "Part of it.")

  made <- ending_agent(claude_chat, list(claude_reply("pause_turn")))
  events <- suppressWarnings(
    collect_agent_events(made$agent$run("Answer this."))
  )
  stop <- Filter(function(event) identical(event$type, "stop"), events)[[1L]]
  expect_s7_class(stop$ending, RunEndingCutOff)
  expect_identical(stop$ending$finish_reason, "pause_turn")
})

test_that("a Stop hook is told of the ending and can't send the run on", {
  made <- ending_agent(
    claude_chat,
    list(claude_reply("pause_turn"), claude_reply("end_turn", "All."))
  )
  seen <- NULL
  made$agent$add_hook(HookMatcher(
    "Stop",
    function(reason, context) {
      seen <<- context$ending
      HookResultStop("Go on.")
    },
    timeout = 0
  ))

  result <- run_ended_early(made$agent)

  expect_identical(seen$finish_reason, "pause_turn")
  expect_length(made$server$requests(), 1L)
  expect_cut_off(result, "pause_turn", "Part of it.")
})

test_that("a wrap-up answer that was cut off keeps the limit and says so", {
  probe <- counting_tool()
  wrap_up <- function(last) {
    made <- ending_agent(
      claude_chat,
      list(
        claude_reply("tool_use", "Looking.", tool = "look_up"),
        claude_reply("tool_use", "Looking on.", tool = "look_up"),
        last
      ),
      tools = list(probe$tool),
      permissions = permissions_full()
    )
    run_ended_early(
      made$agent,
      usage_limits = UsageLimits(max_requests = 2, on_exceed = "wrap_up")
    )
  }

  paused <- wrap_up(claude_reply("pause_turn"))
  expect_s7_class(paused$ending, RunEndingLimit)
  expect_true(paused$cut_off)
  expect_identical(paused$finish_reason, "pause_turn")
  expect_identical(trimws(paused$response), "Part of it.")

  # A refusal without text is no answer, so the run hands back its work.
  refused <- wrap_up(claude_reply("refusal", text = ""))
  expect_true(refused$cut_off)
  expect_match(refused$gathered, "Evidence.", fixed = TRUE)
})

test_that("a run refused after its tools have run hands back what they found", {
  probe <- counting_tool()
  made <- ending_agent(
    claude_chat,
    list(
      claude_reply("tool_use", "Looking.", tool = "look_up"),
      claude_reply("refusal", text = "")
    ),
    tools = list(probe$tool),
    permissions = permissions_full()
  )

  result <- run_ended_early(made$agent)

  expect_s7_class(result$ending, RunEndingCutOff)
  expect_match(result$gathered, "Evidence.", fixed = TRUE)
  expect_match(result$gathered, "content_filter", fixed = TRUE)
})

# Structured output --------------------------------------------------------------

test_that("no data is extracted from an answer that was cut off", {
  made <- ending_agent(
    runtime_chat,
    list(
      runtime_reply("Part of it.", finish = "brand_new_reason"),
      runtime_reply('{"count":1}', stream = FALSE)
    )
  )

  result <- run_ended_early(
    made$agent,
    type = ellmer::type_object(count = ellmer::type_integer())
  )

  expect_length(made$server$requests(), 1L)
  expect_null(result$structured_output)
  expect_cut_off(result, "brand_new_reason", "Part of it.")
})

test_that("a refused structured request fails with the refusal's words", {
  made <- ending_agent(openai_chat, list(openai_json_reply(openai_refusal)))

  error <- expect_error(
    suppressWarnings(made$agent$chat_structured(
      "Answer this.",
      type = ellmer::type_object(count = ellmer::type_integer())
    )),
    class = "deputy_error"
  )

  expect_match(conditionMessage(error), "The model refused", fixed = TRUE)
  expect_match(conditionMessage(error), "I can't help with that.", fixed = TRUE)
  expect_s7_class(made$agent$last_run()$ending, RunEndingFailed)
  expect_identical(made$agent$last_run()$finish_reason, "content_filter")
})

# Subagents, retained agents and jobs --------------------------------------------

test_that("a lead's model is told that its subagent was refused or cut off", {
  delegate <- function(reply) {
    child_server <- local_runtime_server(list(reply))
    lead_server <- local_runtime_server(list(
      runtime_reply(
        tool = "delegate_to_agent",
        arguments = list(agent_name = "reviewer", task = "Review it")
      ),
      runtime_reply("The lead's answer.")
    ))
    lead <- LeadAgent$new(
      runtime_chat(lead_server),
      sub_agents = list(agent_definition("reviewer", "Reviews", "Review.")),
      delegation_policy = DelegationPolicy(chat = function(...) {
        openai_chat(child_server)
      }),
      permissions = permissions_full()
    )
    result <- suppressWarnings(suppressMessages(lead$run_sync("Review it")))
    expect_answered(result, "The lead's answer.")
    messages <- lead_server$requests()[[2L]]$body$messages
    told <- Filter(function(message) identical(message$role, "tool"), messages)
    jsonlite::fromJSON(told[[1L]]$content, simplifyVector = FALSE)
  }

  refused <- delegate(openai_reply(openai_refusal))
  expect_identical(refused$answer, "I can't help with that.")
  expect_true(refused$runtime$cut_off)
  expect_identical(refused$runtime$finish_reason, "content_filter")
  expect_match(refused$runtime$note, "Do not treat the answer as complete")

  steered <- delegate(
    openai_reply(openai_text("Part of it."), "incomplete", "steered")
  )
  expect_identical(trimws(steered$answer), "Part of it.")
  expect_identical(steered$runtime$finish_reason, "steered")
  expect_match(steered$runtime$note, "Do not treat the answer as complete")

  whole <- delegate(openai_reply(openai_text("All.")))
  expect_false(whole$runtime$cut_off)
  expect_null(whole$runtime$note)
})

test_that("a retained agent and a parallel batch report the same ending", {
  specialist <- ending_agent(openai_chat, list(openai_reply(openai_refusal)))
  owner <- Agent$new(create_mock_chat())
  handle <- owner$retain_agent(
    specialist$agent,
    UsageLimits(max_requests = 2)
  )

  result <- suppressWarnings(
    owner$continue_agent(handle, "Review it", UsageLimits(max_requests = 1))
  )

  expect_cut_off(
    result,
    "content_filter",
    "",
    refusal = "I can't help with that."
  )

  server <- local_runtime_server(list(openai_reply(openai_refusal)))
  lead <- LeadAgent$new(
    openai_chat(server),
    sub_agents = list(agent_definition("reviewer", "Reviews", "Review."))
  )
  batch <- suppressWarnings(suppressMessages(
    lead$parallel_delegate(c(reviewer = "Review it"))
  ))
  expect_true(batch$outcomes[[1L]]$runtime$cut_off)
  expect_identical(batch$outcomes[[1L]]$answer, "I can't help with that.")
})

test_that("a job's saved result says the answer was cut off", {
  made <- ending_agent(openai_chat, list(openai_reply(openai_refusal)))
  path <- job_create(
    withr::local_tempdir(pattern = "deputy-job-cut-off-"),
    made$agent,
    "Answer this.",
    "owner-1",
    "definition-1",
    "context-1",
    UsageLimits(max_requests = 2L)
  )

  suppressWarnings(job_run(
    path,
    bind = function(job) made$agent,
    authorize = function(job) {
      list(
        job_id = job$id,
        owner_id = job$owner_id,
        definition_revision = job$definition_revision,
        context_revision = job$context_revision
      )
    }
  ))

  saved <- job_read(path)
  expect_identical(saved$status, "completed")
  expect_true(saved$result$cut_off)
  expect_identical(saved$result$finish_reason, "content_filter")
  expect_identical(saved$result$refusal, "I can't help with that.")
})

test_that("the command line shows a refusal instead of calling it completed", {
  withr::local_options(cli.num_colors = 1)
  made <- ending_agent(openai_chat, list(openai_reply(openai_refusal)))
  events <- suppressWarnings(
    collect_agent_events(made$agent$run("Answer this."))
  )
  stop <- Filter(function(event) identical(event$type, "stop"), events)[[1L]]

  messages <- paste(
    capture.output(
      printed <- capture.output(cli_render_event(stop), type = "output"),
      type = "message"
    ),
    collapse = "\n"
  )

  expect_match(messages, "I can't help with that.", fixed = TRUE)
  expect_match(messages, "content_filter", fixed = TRUE)
  expect_no_match(messages, "Completed in", fixed = TRUE)
})
