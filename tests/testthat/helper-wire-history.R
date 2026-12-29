# What the model was sent, request by request, for tests that a conversation
# only grows. Current models tie their reasoning to the exact system prompt,
# tools and turns before it, so a change to any of them costs that reasoning,
# or fails the request.
#
# `local_wire_model()` scripts a model that signs a block of reasoning in each
# reply, over the Claude, the OpenAI Responses or the Gemini format, with ellmer
# building the requests. `wire_changes()` then says what each request changed in
# what came before it, and `expect_only_grows()` that nothing did.

wire_formats <- c("claude", "openai")

# One reply: `wire_call()` asks for tools, a string answers. `n` calls go to
# `tool`, or to each of several in turn.
wire_call <- function(tool, ..., n = 1L) {
  list(tool = tool, input = list(...), n = n)
}

# `replies` are given in order; the last one repeats. `$chat()` makes a Chat
# on this model, and `$bodies()` the request bodies it was sent, without the
# requests that only count tokens. With `summary`, a request for a compaction
# summary gets that text and takes none of the `replies`.
local_wire_model <- function(
  format,
  replies,
  stop_reasons = NULL,
  summary = NULL,
  .local_envir = parent.frame()
) {
  build <- switch(
    format,
    claude = wire_claude_reply,
    openai = wire_openai_reply,
    gemini = wire_gemini_reply
  )
  server <- local_runtime_server(
    wire_responder(
      lapply(seq_along(replies), function(i) {
        reply <- replies[[i]]
        # An HTTP failure is sent as it is.
        if (is.list(reply) && !is.null(reply$status)) {
          return(reply)
        }
        build(reply, i, stop_reasons[i])
      }),
      summary = if (!is.null(summary)) build(summary, 0L)
    ),
    .local_envir = .local_envir
  )
  list(
    chat = function(system_prompt = "Base prompt.", ...) {
      make <- switch(
        format,
        claude = function(...) {
          ellmer::chat_anthropic(model = "claude-opus-5-6", ...)
        },
        openai = function(...) ellmer::chat_openai(model = "gpt-6.2-sol", ...),
        gemini = function(...) {
          ellmer::chat_google_gemini(model = "gemini-4-neon", ...)
        }
      )
      make(
        base_url = server$url,
        credentials = function() "fixture",
        echo = "none",
        system_prompt = system_prompt,
        ...
      )
    },
    bodies = function() {
      asked <- Filter(
        function(request) !grepl("_tokens$|countTokens$", request$path),
        server$requests()
      )
      lapply(asked, `[[`, "body")
    }
  )
}

# Runs in the server's process, so it holds only the replies and its count.
wire_responder <- function(replies, summary = NULL) {
  asked <- 0L
  responder <- function(request, count, path) {
    if (grepl("_tokens$|countTokens$", path)) {
      # About as many as the text would take.
      size <- nchar(jsonlite::toJSON(request, auto_unbox = TRUE)) / 4
      return(list(
        status = 200L,
        headers = list("Content-Type" = "application/json"),
        body = sprintf(
          paste0(
            '{"object":"response.input_tokens","input_tokens":%1$d,',
            '"totalTokens":%1$d}'
          ),
          as.integer(size)
        )
      ))
    }
    last <- utils::tail(c(request$messages, request$input), 1L)
    if (
      !is.null(summary) &&
        grepl("a summary that you write now", jsonlite::toJSON(last))
    ) {
      reply <- summary
    } else {
      asked <<- asked + 1L
      reply <- replies[[min(asked, length(replies))]]
    }
    if (!is.null(reply$status)) {
      return(reply)
    }
    if (isTRUE(request$stream)) reply$stream else reply$value
  }
  environment(responder) <- list2env(
    list(replies = replies, asked = asked, summary = summary),
    parent = globalenv()
  )
  responder
}

wire_response <- function(type, body) {
  list(status = 200L, headers = list("Content-Type" = type), body = body)
}

# A reply as a stream of events and as one value.
wire_reply <- function(events, value) {
  list(
    stream = wire_response(
      "text/event-stream",
      paste0(
        vapply(
          events,
          function(event) {
            paste0(
              "event: ",
              event$type %||% event$event_type,
              "\ndata: ",
              wire_json(event),
              "\n\n"
            )
          },
          character(1)
        ),
        collapse = ""
      )
    ),
    value = wire_response("application/json", wire_json(value))
  )
}

wire_json <- function(x) {
  as.character(jsonlite::toJSON(
    x,
    auto_unbox = TRUE,
    null = "null",
    digits = NA
  ))
}

wire_arguments <- function(reply) {
  if (length(reply$input)) {
    reply$input
  } else {
    structure(list(), names = character())
  }
}

wire_claude_reply <- function(reply, i, stop_reason = NULL) {
  is_call <- is.list(reply)
  empty <- structure(list(), names = character())
  content <- c(
    list(list(
      type = "thinking",
      thinking = paste("Reasoning", i),
      signature = paste0("signed-", i)
    )),
    if (is_call) {
      lapply(seq_len(reply$n), function(k) {
        list(
          type = "tool_use",
          id = paste0("call_", i, "_", k),
          name = rep_len(reply$tool, reply$n)[[k]],
          input = wire_arguments(reply)
        )
      })
    } else {
      list(list(type = "text", text = reply))
    }
  )
  message <- list(
    id = paste0("message_", i),
    type = "message",
    role = "assistant",
    model = "claude-opus-5-6",
    content = content,
    stop_reason = stop_reason %||% if (is_call) "tool_use" else "end_turn",
    usage = list(input_tokens = 10L, output_tokens = 5L)
  )
  # A block as it starts, and the deltas that fill it.
  streamed <- function(block) {
    switch(
      block$type,
      thinking = list(
        start = list(type = "thinking", thinking = "", signature = ""),
        deltas = list(
          list(type = "thinking_delta", thinking = block$thinking),
          list(type = "signature_delta", signature = block$signature)
        )
      ),
      tool_use = list(
        start = replace(block, "input", list(empty)),
        deltas = list(list(
          type = "input_json_delta",
          partial_json = wire_json(block$input)
        ))
      ),
      text = list(
        start = list(type = "text", text = ""),
        deltas = list(list(type = "text_delta", text = block$text))
      )
    )
  }
  started <- message
  started["content"] <- list(list())
  started["stop_reason"] <- list(NULL)
  events <- list(list(type = "message_start", message = started))
  for (index in seq_along(content)) {
    block <- streamed(content[[index]])
    event <- function(type, ...) list(type = type, index = index - 1L, ...)
    events <- c(
      events,
      list(event("content_block_start", content_block = block$start)),
      lapply(block$deltas, function(delta) {
        event("content_block_delta", delta = delta)
      }),
      list(event("content_block_stop"))
    )
  }
  events <- c(
    events,
    list(
      list(
        type = "message_delta",
        delta = list(stop_reason = message$stop_reason),
        usage = list(output_tokens = 5L)
      ),
      list(type = "message_stop")
    )
  )
  wire_reply(events, message)
}

wire_openai_reply <- function(reply, i, stop_reason = NULL) {
  is_call <- is.list(reply)
  output <- c(
    list(list(
      type = "reasoning",
      id = paste0("reasoning_", i),
      summary = list(list(
        type = "summary_text",
        text = paste("Reasoning", i)
      )),
      encrypted_content = paste0("signed-", i)
    )),
    if (is_call) {
      lapply(seq_len(reply$n), function(k) {
        list(
          type = "function_call",
          id = paste0("item_", i, "_", k),
          call_id = paste0("call_", i, "_", k),
          name = rep_len(reply$tool, reply$n)[[k]],
          arguments = wire_json(wire_arguments(reply)),
          status = "completed"
        )
      })
    } else {
      list(list(
        type = "message",
        id = paste0("message_", i),
        role = "assistant",
        status = "completed",
        content = list(list(
          type = "output_text",
          text = reply,
          annotations = list()
        ))
      ))
    }
  )
  response <- list(
    id = paste0("response_", i),
    object = "response",
    status = "completed",
    model = "gpt-6.2-sol",
    output = output,
    usage = list(
      input_tokens = 10L,
      input_tokens_details = list(cached_tokens = 0L),
      output_tokens = 5L,
      total_tokens = 15L
    )
  )
  events <- c(
    if (!is_call) {
      list(list(type = "response.output_text.delta", delta = reply))
    },
    list(list(type = "response.completed", response = response))
  )
  wire_reply(events, response)
}

wire_gemini_reply <- function(reply, i, stop_reason = NULL) {
  is_call <- is.list(reply)
  steps <- c(
    list(list(
      type = "thought",
      signature = paste0("signed-", i),
      summary = list(list(type = "text", text = paste("Reasoning", i)))
    )),
    if (is_call) {
      lapply(seq_len(reply$n), function(k) {
        list(
          type = "function_call",
          id = paste0("call_", i, "_", k),
          name = reply$tool,
          arguments = wire_arguments(reply)
        )
      })
    } else {
      list(list(
        type = "model_output",
        content = list(list(type = "text", text = reply))
      ))
    }
  )
  usage <- list(total_input_tokens = 10L, total_tokens = 15L)
  status <- stop_reason %||% if (is_call) "requires_action" else "completed"
  interaction <- list(id = paste0("interaction_", i), status = status)
  # Text comes as deltas; the other steps can start complete.
  events <- list(list(
    event_type = "interaction.created",
    interaction = interaction
  ))
  for (index in seq_along(steps)) {
    step <- steps[[index]]
    event <- function(type, ...) {
      list(event_type = type, index = index - 1L, ...)
    }
    is_text <- identical(step$type, "model_output")
    events <- c(
      events,
      list(event(
        "step.start",
        step = if (is_text) list(type = "model_output") else step
      )),
      if (is_text) list(event("step.delta", delta = step$content[[1L]]))
    )
  }
  done <- c(interaction, list(usage = usage))
  events <- c(
    events,
    list(list(event_type = "interaction.completed", interaction = done))
  )
  wire_reply(events, c(done, list(steps = steps)))
}

# A request as the model reads it: the system prompt, the tools and the
# conversation's items in order, each as JSON text. `signed` names the
# reasoning blocks among the items. `cache_control` marks the last block of
# whichever request it is in and is not part of the conversation.
wire_parts <- function(body) {
  uncached <- function(x) {
    if (!is.list(x)) {
      return(x)
    }
    x$cache_control <- NULL
    lapply(x, uncached)
  }
  body <- uncached(body)
  if (is.null(body$input)) {
    system <- body$system
    items <- unlist(
      lapply(body$messages, function(message) {
        lapply(message$content, function(block) {
          list(role = message$role, block = block)
        })
      }),
      recursive = FALSE
    )
    signature <- function(item) item$block$signature
  } else {
    is_system <- vapply(
      body$input,
      function(item) isTRUE(item$role %in% c("system", "developer")),
      logical(1)
    )
    # Gemini's system prompt has a field of its own.
    system <- body$system_instruction %||% body$input[is_system]
    items <- body$input[!is_system]
    signature <- function(item) item$encrypted_content %||% item$signature
  }
  list(
    system = wire_json(system),
    tools = wire_json(body$tools),
    items = vapply(items, wire_json, character(1)),
    signed = vapply(
      items,
      function(item) signature(item) %||% NA_character_,
      character(1)
    )
  )
}

wire_tool_names <- function(body) {
  vapply(body$tools, function(tool) tool$name, character(1))
}

# What each request changed in the one before it, such as "request 3: tools".
# A conversation that only grows gives none. `reasoning = FALSE` leaves the
# reasoning blocks out of the comparison.
wire_changes <- function(bodies, reasoning = TRUE) {
  parts <- lapply(bodies, function(body) {
    parts <- wire_parts(body)
    if (!reasoning) {
      parts$items <- parts$items[is.na(parts$signed)]
    }
    parts
  })
  changes <- character()
  for (k in seq_along(parts)[-1L]) {
    before <- parts[[k - 1L]]
    now <- parts[[k]]
    kept <- now$items[seq_len(min(length(before$items), length(now$items)))]
    changed <- c(
      if (!identical(now$system, before$system)) "system",
      if (!identical(now$tools, before$tools)) "tools",
      if (!identical(kept, before$items)) "turns"
    )
    if (length(changed)) {
      changes <- c(changes, paste0("request ", k, ": ", changed))
    }
  }
  changes
}

# The reasoning blocks request `k` sends back whose surroundings are no longer
# the ones the model wrote them in. The block `signed-n` answered request n.
wire_broken_reasoning <- function(bodies, k = length(bodies)) {
  parts <- lapply(bodies, wire_parts)
  now <- parts[[k]]
  broken <- character()
  for (i in which(!is.na(now$signed))) {
    source <- parts[[as.integer(sub("signed-", "", now$signed[[i]]))]]
    unchanged <- identical(now$system, source$system) &&
      identical(now$tools, source$tools) &&
      identical(now$items[seq_len(i - 1L)], source$items)
    if (!unchanged) {
      broken <- c(broken, now$signed[[i]])
    }
  }
  broken
}

# That no request sent reasoning whose surroundings had changed.
expect_reasoning_holds <- function(bodies) {
  broken <- lapply(seq_along(bodies), function(k) {
    wire_broken_reasoning(bodies, k)
  })
  testthat::expect_identical(unlist(broken), character())
}

# The names of the reasoning blocks in a request, in order.
wire_signed <- function(body) {
  signed <- wire_parts(body)$signed
  unname(signed[!is.na(signed)])
}

expect_only_grows <- function(bodies, requests) {
  testthat::expect_length(bodies, requests)
  testthat::expect_identical(wire_changes(bodies), character())
  testthat::expect_identical(wire_broken_reasoning(bodies), character())
}

# The user text of a request, in order, without the tool results.
wire_user_text <- function(body) {
  items <- if (is.null(body$input)) body$messages else body$input
  unlist(lapply(items, function(item) {
    if (!identical(item$role, "user") && !identical(item$type, "user_input")) {
      return(NULL)
    }
    lapply(item$content, function(block) block$text)
  }))
}

wire_tool <- function(name = "look", value = "small result", ...) {
  ellmer::tool(
    function(q = "a") value,
    name = name,
    description = paste("Tool", name),
    arguments = list(q = ellmer::type_string("q", required = FALSE)),
    annotations = ellmer::tool_annotations(
      read_only_hint = TRUE,
      destructive_hint = FALSE,
      open_world_hint = FALSE
    ),
    ...
  )
}
