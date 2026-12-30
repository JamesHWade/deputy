# These tests run the code in the "Model settings" article itself, against a
# local server that answers in each provider's own streaming format. ellmer
# builds the requests and reads the replies, so they show what a reader who
# copies the code gets.

article_chunk <- function(label) {
  path <- test_path("..", "..", "vignettes", "model-settings.Rmd")
  if (!file.exists(path)) {
    path <- system.file("doc", "model-settings.Rmd", package = "deputy")
  }
  skip_if_not(nzchar(path) && file.exists(path), "The article isn't available")
  lines <- readLines(path, encoding = "UTF-8")
  start <- which(lines == paste0("```{r ", label, "}"))
  stopifnot(length(start) == 1L)
  end <- which(lines == "```")
  parse(text = lines[seq(start + 1L, min(end[end > start]) - 1L)])
}

# Runs chunks in order in one environment. Only the address the chats talk to
# is changed, for the rest of the test: Deputy builds some subagents' chats
# during a run.
real_chat <- ellmer::chat

run_article <- function(
  server,
  ...,
  .env = new.env(parent = globalenv()),
  .local_envir = parent.frame()
) {
  local_mocked_bindings(
    chat = function(name, ..., base_url = NULL) {
      .env$base_url <- base_url
      real_chat(name, ..., base_url = server$url, echo = "none")
    },
    .package = "ellmer",
    .env = .local_envir
  )
  exports <- getNamespaceExports("deputy")
  list2env(mget(exports, envir = asNamespace("deputy")), envir = .env)
  for (label in c(...)) {
    for (expr in article_chunk(label)) {
      eval(expr, .env)
    }
  }
  invisible(.env)
}

# ellmer ends a streamed answer with a line break.
answer_text <- function(agent) {
  trimws(agent$last_run()$response)
}

event_stream <- function(events) {
  type <- function(event) event$type %||% event$event_type
  data <- vapply(events, json_text, "")
  list(
    status = 200L,
    headers = list("Content-Type" = "text/event-stream"),
    body = paste0(
      "event: ",
      vapply(events, type, ""),
      "\ndata: ",
      data,
      "\n\n",
      collapse = ""
    )
  )
}

json_text <- function(x) {
  as.character(jsonlite::toJSON(x, auto_unbox = TRUE, null = "null"))
}

json_reply <- function(x) {
  list(
    status = 200L,
    headers = list("Content-Type" = "application/json"),
    body = json_text(x)
  )
}

# One streamed reply: optional thinking (`""` is thinking without a summary),
# then a tool call or text.
claude_reply <- function(
  thinking = NULL,
  redacted_thinking = NULL,
  text = NULL,
  call = NULL,
  arguments = "{}",
  citations = list()
) {
  events <- list(list(
    type = "message_start",
    message = list(
      id = "msg_1",
      type = "message",
      role = "assistant",
      model = "claude-sonnet-5-5",
      content = list(),
      usage = list(input_tokens = 10, output_tokens = 1)
    )
  ))
  index <- 0L
  add <- function(block, deltas) {
    events <<- c(
      events,
      list(list(
        type = "content_block_start",
        index = index,
        content_block = block
      )),
      lapply(deltas, function(delta) {
        list(type = "content_block_delta", index = index, delta = delta)
      }),
      list(list(type = "content_block_stop", index = index))
    )
    index <<- index + 1L
  }
  if (!is.null(thinking)) {
    add(
      list(type = "thinking", thinking = "", signature = ""),
      c(
        if (nzchar(thinking)) {
          list(list(type = "thinking_delta", thinking = thinking))
        },
        list(list(type = "signature_delta", signature = "signed"))
      )
    )
  }
  if (!is.null(redacted_thinking)) {
    add(
      list(type = "redacted_thinking", data = redacted_thinking),
      list()
    )
  }
  if (!is.null(call)) {
    add(
      list(
        type = "tool_use",
        id = "call_1",
        name = call,
        input = structure(list(), names = character())
      ),
      list(list(type = "input_json_delta", partial_json = arguments))
    )
  }
  if (!is.null(text)) {
    add(
      list(type = "text", text = ""),
      c(
        list(list(type = "text_delta", text = text)),
        lapply(citations, function(citation) {
          list(type = "citations_delta", citation = citation)
        })
      )
    )
  }
  event_stream(c(
    events,
    list(
      list(
        type = "message_delta",
        delta = list(
          stop_reason = if (is.null(call)) "end_turn" else "tool_use"
        ),
        usage = list(output_tokens = 5)
      ),
      list(type = "message_stop")
    )
  ))
}

openai_response <- function(status, output = list()) {
  list(
    id = "resp_1",
    object = "response",
    status = status,
    model = "gpt-6.2-sol",
    service_tier = "default",
    output = output,
    usage = list(
      input_tokens = 10,
      input_tokens_details = list(cached_tokens = 0),
      output_tokens = 5
    )
  )
}

openai_reply <- function(thinking = NULL, text = NULL, call = NULL) {
  events <- output <- list()
  if (!is.null(thinking)) {
    shown <- nzchar(thinking)
    output <- c(
      output,
      list(list(
        type = "reasoning",
        id = "rs_1",
        encrypted_content = "sealed",
        summary = if (shown) {
          list(list(type = "summary_text", text = thinking))
        } else {
          list()
        }
      ))
    )
    if (shown) {
      events <- c(
        events,
        list(list(
          type = "response.reasoning_summary_text.delta",
          item_id = "rs_1",
          delta = thinking
        ))
      )
    }
  }
  if (!is.null(call)) {
    output <- c(
      output,
      list(list(
        type = "function_call",
        id = "call_1",
        call_id = "call_1",
        name = call,
        arguments = "{}"
      ))
    )
  }
  if (!is.null(text)) {
    output <- c(
      output,
      list(list(
        type = "message",
        id = "msg_1",
        role = "assistant",
        status = "completed",
        content = list(list(type = "output_text", text = text))
      ))
    )
    events <- c(events, list(openai_text(text)))
  }
  event_stream(c(
    events,
    list(list(
      type = "response.completed",
      response = openai_response("completed", output)
    ))
  ))
}

openai_text <- function(text) {
  list(type = "response.output_text.delta", item_id = "msg_1", delta = text)
}

gemini_reply <- function(thinking = NULL, text = NULL, call = NULL) {
  events <- list(list(
    event_type = "interaction.created",
    interaction = list(id = "int_1", status = "in_progress")
  ))
  index <- 0L
  add <- function(step, deltas) {
    events <<- c(
      events,
      list(list(event_type = "step.start", index = index, step = step)),
      lapply(deltas, function(delta) {
        list(event_type = "step.delta", index = index, delta = delta)
      }),
      list(list(event_type = "step.stop", index = index))
    )
    index <<- index + 1L
  }
  if (!is.null(thinking)) {
    add(
      list(type = "thought"),
      c(
        if (nzchar(thinking)) {
          list(list(
            type = "thought_summary",
            content = list(type = "text", text = thinking)
          ))
        },
        list(list(type = "thought_signature", signature = "signed"))
      )
    )
  }
  if (!is.null(call)) {
    add(
      list(type = "function_call", id = "call_1", name = call),
      list(list(type = "arguments_delta", arguments = "{}"))
    )
  }
  if (!is.null(text)) {
    add(list(type = "model_output"), list(list(type = "text", text = text)))
  }
  event_stream(c(
    events,
    list(list(
      event_type = "interaction.completed",
      interaction = list(
        id = "int_1",
        status = if (is.null(call)) "completed" else "requires_action",
        usage = list(
          total_input_tokens = 10,
          total_output_tokens = 5,
          total_tokens = 15
        )
      )
    ))
  ))
}

provider_replies <- list(
  claude = claude_reply,
  openai = openai_reply,
  gemini = gemini_reply
)

# Streamed requests get `replies` in order, and the last one again after that.
# ellmer also asks providers to count tokens; those requests don't stream.
local_provider_server <- function(
  replies,
  unstreamed = list(input_tokens = 10, totalTokens = 10),
  .local_envir = parent.frame()
) {
  # The agents read these keys with each request. No request can leave this
  # machine: the providers' addresses use HTTPS, and nothing listens there.
  withr::local_envvar(
    https_proxy = "http://127.0.0.1:9",
    ANTHROPIC_API_KEY = "test",
    OPENAI_API_KEY = "test",
    GEMINI_API_KEY = "test",
    GOOGLE_API_KEY = "test",
    .local_envir = .local_envir
  )
  respond <- function(request, count) {
    if (!isTRUE(request$stream)) {
      return(unstreamed)
    }
    asked <<- asked + 1L
    replies[[min(asked, length(replies))]]
  }
  # The server is another process, so the function takes only what it needs.
  environment(respond) <- list2env(
    list(replies = replies, unstreamed = json_reply(unstreamed), asked = 0L),
    parent = baseenv()
  )
  local_runtime_server(respond, .local_envir = .local_envir)
}

model_requests <- function(server) {
  bodies <- lapply(server$requests(), `[[`, "body")
  Filter(function(body) isTRUE(body$stream), bodies)
}

reasoning_sent <- function(body) {
  history <- json_text(body[intersect(names(body), c("messages", "input"))])
  lengths(regmatches(
    history,
    gregexpr('"type":"(thinking|reasoning|thought)"', history)
  ))
}

# The lead hands one task to a subagent, which answers, and then answers too.
delegated_replies <- function(agent_name) {
  list(
    claude_reply(
      call = "delegate_to_agent",
      arguments = json_text(list(agent_name = agent_name, task = "Do it."))
    ),
    claude_reply(text = "Done."),
    claude_reply(text = "All done.")
  )
}

event_types <- function(result) {
  vapply(result$events, function(event) event$type, "")
}

test_that("effort reaches the request, for the agent and for a subagent", {
  server <- local_provider_server(delegated_replies("searcher"))
  article <- run_article(server, "effort-subagent")
  article$lead$run_sync("Find it")

  requests <- model_requests(server)
  expect_equal(
    vapply(requests, function(body) body$model, ""),
    c("claude-opus-5-5", "claude-haiku-5-5", "claude-opus-5-5")
  )
  expect_equal(
    vapply(requests, function(body) body$output_config$effort, ""),
    c("high", "low", "high")
  )
})

test_that("a new chat with another effort keeps messages and loses reasoning", {
  for (provider in names(provider_replies)) {
    reply <- provider_replies[[provider]]
    server <- local_provider_server(list(
      reply(thinking = "Hmm.", call = "list_files"),
      reply(thinking = "Hmm.", text = "Done.")
    ))
    article <- run_article(server, paste0("summaries-", provider))
    article$agent <- Agent$new(article$chat, tools = tools_preset("minimal"))
    article$agent$run_sync("First question")
    article$agent$run_sync("Second question")

    run_article(server, "effort-change", .env = article)
    # The article changes a Claude agent. The other providers get the same
    # call with their own model.
    if (provider != "claude") {
      run_article(server, paste0("summaries-", provider), .env = article)
      article$agent$set_chat(article$chat)
    }
    article$agent$run_sync("Third question")

    requests <- model_requests(server)
    expect_gt(reasoning_sent(requests[[3]]), 0)
    expect_equal(reasoning_sent(requests[[4]]), 0)
    for (kept in c("First question", "Second question", "list_files")) {
      expect_match(json_text(requests[[4]]), kept, info = provider)
    }
  }
})

test_that("changing effort in the article sends the new effort", {
  server <- local_provider_server(list(claude_reply(text = "Done.")))
  article <- run_article(server, "effort")
  article$agent$run_sync("One")
  run_article(server, "effort-change", .env = article)
  article$agent$run_sync("Two")

  requests <- model_requests(server)
  expect_equal(requests[[1]]$output_config$effort, "medium")
  expect_equal(requests[[2]]$output_config$effort, "high")
  expect_equal(requests[[2]]$tools, requests[[1]]$tools)
})

test_that("summaries are shown during a run and in a content stream", {
  asks_for_summaries <- list(
    claude = function(body) body$thinking$display == "summarized",
    openai = function(body) body$reasoning$summary == "auto",
    gemini = function(body) {
      body$generation_config$thinking_summaries == "auto"
    }
  )
  for (provider in names(provider_replies)) {
    reply <- provider_replies[[provider]]
    replies <- list(
      reply(thinking = "Listing the files.", call = "list_files"),
      reply(thinking = "Reading the list.", text = "Two files.")
    )
    server <- local_provider_server(c(replies, replies))
    article <- new.env(parent = globalenv())
    chat_chunk <- paste0("summaries-", provider)

    run <- capture.output(
      run_article(server, chat_chunk, "summaries-run", .env = article)
    )
    expect_equal(
      run[nzchar(run)],
      c(
        "[thinking] Listing the files.",
        "[tool] list_files",
        "[thinking] Reading the list.",
        "Two files."
      ),
      info = provider
    )
    expect_equal(answer_text(article$agent), "Two files.")
    expect_true(asks_for_summaries[[provider]](model_requests(server)[[1]]))

    stream <- capture.output(
      run_article(server, "summaries-stream", .env = article)
    )
    expect_equal(
      stream[nzchar(stream)],
      c(
        "[thinking] Listing the files.",
        "[thinking] Reading the list.",
        "Two files."
      ),
      info = provider
    )
    expect_equal(answer_text(article$agent), "Two files.")
  }
})

test_that("a text stream mixes summaries with the answer", {
  server <- local_provider_server(list(
    claude_reply(thinking = "Reading the list.", text = "Two files.")
  ))
  article <- run_article(server, "summaries-claude")
  agent <- Agent$new(article$chat)

  text <- paste(coro::collect(agent$stream("Which files?")), collapse = "")
  expect_match(text, "Reading the list.*Two files")
  expect_equal(answer_text(agent), "Two files.")

  agent$chat("Which files?")
  expect_equal(answer_text(agent), "Two files.")
})

test_that("without summaries a run reports only requests and tool calls", {
  for (provider in names(provider_replies)) {
    reply <- provider_replies[[provider]]
    server <- local_provider_server(list(
      reply(thinking = "", call = "list_files"),
      reply(thinking = "", text = "Two files.")
    ))
    article <- run_article(server, paste0("summaries-", provider))
    agent <- Agent$new(article$chat, tools = tools_preset("minimal"))
    types <- event_types(agent$run_sync("Which files?"))

    expect_false("content" %in% types, info = provider)
    expect_equal(sum(types == "request_start"), 2L, info = provider)
    expect_true(all(c("tool_start", "tool_end") %in% types), info = provider)
  }
})

test_that("Claude's thinking goes back with the next request, if it was shown", {
  for (thinking in c("Listing the files.", "")) {
    server <- local_provider_server(list(
      claude_reply(thinking = thinking, call = "list_files"),
      claude_reply(text = "Two files.")
    ))
    article <- run_article(server, "summaries-claude")
    agent <- Agent$new(article$chat, tools = tools_preset("minimal"))
    agent$run_sync("Which files?")

    expect_equal(
      reasoning_sent(model_requests(server)[[2]]),
      if (nzchar(thinking)) 1L else 0L
    )
  }
})

test_that("Claude redacted thinking survives tool rounds, sessions, approvals and compaction", {
  server <- local_provider_server(list(
    claude_reply(redacted_thinking = "encrypted-1", call = "look"),
    claude_reply(redacted_thinking = "encrypted-2", text = "First answer."),
    claude_reply(redacted_thinking = "encrypted-3", call = "look"),
    claude_reply(text = "Approved."),
    claude_reply(text = "After compact.")
  ))
  dir <- withr::local_tempdir(pattern = "deputy-redacted-thinking-")
  Sys.chmod(dir, "0700")
  session_path <- file.path(dir, "session.rds")

  redacted_data_of <- function(turns) {
    contents <- unlist(lapply(turns, function(turn) turn@contents))
    found <- Filter(
      function(content) {
        inherits(content, "ellmer::ContentThinking") &&
          !is.null(content@extra$redacted_data)
      },
      contents
    )
    vapply(found, function(content) content@extra$redacted_data, character(1))
  }

  require_approval <- FALSE
  make_agent <- function() {
    Agent$new(
      ellmer::chat_anthropic(
        base_url = server$url,
        model = "claude-opus-5-6",
        credentials = function() "fixture",
        echo = "none"
      ),
      tools = list(wire_tool(convert = FALSE)),
      permissions = Permissions(can_use_tool = function(...) {
        if (require_approval) {
          PermissionResultPending("Review call")
        } else {
          PermissionResultAllow()
        }
      }),
      approval_dir = dir,
      working_dir = dir,
      agent_id = "redacted-agent",
      session_id = "redacted-session"
    )
  }

  # Tool round replays redacted_thinking even though thinking text is empty.
  agent <- make_agent()
  first <- agent$run_sync("First question")
  expect_identical(trimws(first$response), "First answer.")
  requests <- model_requests(server)
  expect_match(
    json_text(requests[[2L]]$messages),
    '"type":"redacted_thinking","data":"encrypted-1"',
    fixed = TRUE
  )

  # Saved session loaded on the same provider and credentials keeps it.
  suppressMessages(agent$save_session(session_path))
  reloaded <- make_agent()
  suppressMessages(reloaded$load_session(session_path))
  require_approval <- TRUE
  paused <- reloaded$run_sync("Second question")
  expect_identical(paused$stop_reason, "approval_pending")
  pending_path <- reloaded$pending_approval()$source$path

  requests <- model_requests(server)
  req3 <- json_text(requests[[3L]]$messages)
  expect_match(req3, '"data":"encrypted-1"', fixed = TRUE)
  expect_match(req3, '"data":"encrypted-2"', fixed = TRUE)

  # Durable approval resume preserves redacted_thinking from earlier rounds and
  # the paused tool-request turn.
  require_approval <- FALSE
  resumed <- make_agent()
  approved <- resumed$resume_approval(pending_path, "approve")
  expect_identical(trimws(approved$response), "Approved.")

  requests <- model_requests(server)
  req4 <- json_text(requests[[4L]]$messages)
  expect_match(req4, '"data":"encrypted-1"', fixed = TRUE)
  expect_match(req4, '"data":"encrypted-2"', fixed = TRUE)
  expect_match(req4, '"data":"encrypted-3"', fixed = TRUE)

  # Compaction removes redacted_thinking from context turns sent to Claude,
  # keeps it in $get_turns(), and round-trips through snapshot/restore.
  resumed$compact(keep_last = 4L, summary = "Summary")
  expect_identical(redacted_data_of(resumed$get_context_turns()), character())
  expect_identical(
    redacted_data_of(resumed$get_turns()),
    c("encrypted-1", "encrypted-2", "encrypted-3")
  )

  restored_compact <- make_agent()
  restored_compact$restore_session(resumed$snapshot_session())
  expect_identical(
    redacted_data_of(restored_compact$get_context_turns()),
    character()
  )
  expect_identical(
    redacted_data_of(restored_compact$get_turns()),
    c("encrypted-1", "encrypted-2", "encrypted-3")
  )

  after_compact <- restored_compact$run_sync("Third question")
  expect_identical(trimws(after_compact$response), "After compact.")
  requests <- model_requests(server)
  expect_no_match(
    json_text(requests[[5L]]$messages),
    "redacted_thinking",
    fixed = TRUE
  )

  # Loading the saved session on another provider strips redacted_thinking.
  other_provider <- Agent$new(
    ellmer::chat_openai(
      base_url = server$url,
      model = "gpt-6.2-sol",
      credentials = function() "fixture",
      echo = "none"
    )
  )
  suppressMessages(other_provider$load_session(session_path))
  expect_identical(redacted_data_of(other_provider$get_turns()), character())
})

test_that("account, user and safety settings are in every model request", {
  sent <- list(
    claude = list(inference_geo = "us", metadata = list(user_id = "u-4821")),
    openai = list(safety_identifier = "u-4821"),
    gemini = list(
      safety_settings = list(
        list(type = "harassment", threshold = "block_medium_and_above")
      )
    )
  )
  for (provider in names(provider_replies)) {
    reply <- provider_replies[[provider]]
    server <- local_provider_server(list(
      reply(call = "list_files"),
      reply(text = "Done.")
    ))
    article <- run_article(server, paste0("settings-", provider))
    agent <- Agent$new(article$chat, tools = tools_preset("minimal"))
    agent$run_sync("Which files?")

    requests <- model_requests(server)
    expect_length(requests, 2)
    for (body in requests) {
      fields <- names(sent[[provider]])
      expect_equal(json_text(body[fields]), json_text(sent[[provider]]))
    }
  }
  article <- run_article(server, "settings-openai")
  expect_equal(article$base_url, "https://eu.api.openai.com/v1")
})

test_that("ellmer counts tokens without the settings, unless compaction is off", {
  counted <- function(...) {
    server <- local_provider_server(list(claude_reply(text = "Done.")))
    article <- run_article(server, "settings-claude")
    agent <- Agent$new(article$chat, ...)
    agent$run_sync("One")
    agent$run_sync("Two")
    bodies <- lapply(server$requests(), `[[`, "body")
    Filter(function(body) is.null(body$stream), bodies)
  }

  counts <- counted()
  expect_gt(length(counts), 0)
  expect_null(counts[[1]]$inference_geo)
  expect_length(
    counted(context_policy = ContextPolicy(max_tokens = NULL)),
    0
  )
})

test_that("a delegation policy's chats carry the settings to subagents", {
  server <- local_provider_server(delegated_replies("reader"))
  article <- run_article(server, "settings-subagents")
  article$lead$run_sync("Read it")

  requests <- model_requests(server)
  expect_equal(
    vapply(requests, function(body) body$model, ""),
    c("claude-opus-5-5", "claude-haiku-5-5", "claude-opus-5-5")
  )
  for (body in requests) {
    expect_equal(body$inference_geo, "us")
    expect_equal(body$metadata$user_id, "u-4821")
  }
})

test_that("a tool's search results are cited", {
  server <- local_provider_server(list(
    claude_reply(call = "search_notes", arguments = '{"query":"melt"}'),
    claude_reply(
      text = "It melted at 42 degrees.",
      citations = list(list(
        type = "search_result_location",
        source = "https://example.com/notes/7",
        title = "Lab notes, March",
        cited_text = "The sample melted at 42 degrees.",
        search_result_index = 0L,
        start_block_index = 0L,
        end_block_index = 1L
      ))
    )
  ))
  article <- new.env(parent = globalenv())
  article$find_notes <- function(query) {
    data.frame(
      url = "https://example.com/notes/7",
      title = "Lab notes, March",
      text = "The sample melted at 42 degrees."
    )
  }

  shown <- capture.output(run_article(server, "citations-tool", .env = article))
  expect_equal(shown, "Lab notes, March: The sample melted at 42 degrees.")

  result <- model_requests(server)[[2]]$messages[[3]]$content[[1]]
  expect_equal(result$type, "tool_result")
  expect_equal(result$content[[1]]$type, "search_result")
  expect_true(result$content[[1]]$citations$enabled)

  answer <- article$agent$last_turn()@contents
  cited <- Filter(
    function(x) S7::S7_inherits(x, ellmer::ContentCitation),
    answer
  )
  expect_length(cited, 1)
  expect_null(cited[[1]]@source)
  expect_equal(cited[[1]]@extra$source, "https://example.com/notes/7")

  article$find_notes <- function(query) data.frame()
  expect_equal(article$search_notes("frost"), "No notes match.")

  article$agent$run_sync("And then?")
  expect_no_match(
    json_text(model_requests(server)[[3]]$messages),
    "search_result_location"
  )
})

test_that("a background response works only while its stream lasts", {
  queued <- list(
    type = "response.queued",
    response = openai_response("queued")
  )
  finished <- openai_reply(text = "For and against.")
  finished$body <- paste0(event_stream(list(queued))$body, finished$body)
  server <- local_provider_server(
    list(finished),
    unstreamed = openai_response("queued")
  )
  article <- run_article(server, "background")

  expect_true(model_requests(server)[[1]]$background)
  expect_equal(answer_text(article$agent), "For and against.")
  expect_equal(trimws(article$agent$chat("Again")), "For and against.")
  structured <- tryCatch(
    article$agent$run_sync(
      "Again",
      type = ellmer::type_object(answer = ellmer::type_string())
    )$structured_output,
    error = function(cnd) NULL
  )
  expect_null(structured)

  dropped <- local_provider_server(list(
    event_stream(list(queued, openai_text("For and")))
  ))
  article <- new.env(parent = globalenv())
  expect_error(run_article(dropped, "background", .env = article))
  expect_equal(article$agent$last_run()$stop_reason, "error")
  expect_equal(answer_text(article$agent), "For and")
  expect_length(model_requests(dropped), 1)
})
