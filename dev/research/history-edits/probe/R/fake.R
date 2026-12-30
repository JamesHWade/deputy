# A local server that plays the three providers for --dry-run.
#
# `documented` follows the providers' pages. `opposite` does the reverse, only
# for the request a probe is about: blocks that should pass fail, blocks that
# should fail pass, and refusals become answers. The other variants play
# conditions that must not look like a result either way.
#
# Each signature holds a digest of everything that came before the block, which
# is how the providers describe their own check.

sign <- function(provider, body, n) {
  h <- history(provider, body)
  last <- if (length(h$marks)) {
    digest::digest(h$marks[[length(h$marks)]]$signature)
  } else {
    "none"
  }
  parts <- c(
    digest::digest(h[c("system", "tools")]),
    digest::digest(h$format),
    digest::digest(h$items),
    last,
    length(h$items),
    n
  )
  jsonlite::base64_enc(charToRaw(paste(parts, collapse = "|")))
}

# Which blocks fail the check, by the documented rule.
failing <- function(provider, body) {
  h <- history(provider, body)
  before <- NULL
  fails <- vapply(
    h$marks,
    function(mark) {
      was <- strsplit(
        rawToChar(jsonlite::base64_dec(mark$signature)),
        "|",
        fixed = TRUE
      )[[1]]
      size <- as.integer(was[[5]])
      bad <- digest::digest(h[c("system", "tools")]) != was[[1]] ||
        (provider == "openai" && digest::digest(h$format) != was[[2]]) ||
        digest::digest(utils::head(h$items, min(size, mark$before))) !=
          was[[3]] ||
        (provider == "anthropic" &&
          !is.null(before) &&
          digest::digest(before) != was[[4]])
      before <<- mark$signature
      bad
    },
    NA
  )
  list(where = vapply(h$marks, `[[`, "", "where"), fails = as.logical(fails))
}

fake_events <- function(events) {
  paste0(
    vapply(
      events,
      function(event) {
        paste0(
          "event: ",
          event$type %||% event$event_type,
          "\ndata: ",
          to_json(event),
          "\n\n"
        )
      },
      ""
    ),
    collapse = ""
  )
}

# A tool result whose call isn't in the message before it (Claude) or anywhere
# before it (the others). All three providers refuse one.
orphaned <- function(provider, body) {
  if (provider == "anthropic") {
    calls <- character()
    for (message in body$messages) {
      blocks <- if (is.list(message$content)) message$content
      ids <- unlist(lapply(blocks, `[[`, "tool_use_id"))
      if (!all(ids %in% calls)) {
        return(TRUE)
      }
      if (message$role == "assistant") {
        calls <- unlist(lapply(blocks, `[[`, "id"))
      }
    }
    return(FALSE)
  }
  calls <- character()
  for (item in body$input) {
    if (item$type %in% "function_call") {
      calls <- c(calls, item$call_id %||% item$id)
    }
    if (
      item$type %in%
        c("function_call_output", "function_result") &&
        !item$call_id %in% calls
    ) {
      return(TRUE)
    }
  }
  FALSE
}

fake_reply <- function(provider, body, probe, lane, variant) {
  opposite <- variant == "opposite" && nzchar(probe)
  recording <- startsWith(lane, "record")
  refuse <- function(message) {
    type <- if (provider == "gemini") {
      "invalid_request"
    } else {
      "invalid_request_error"
    }
    list(
      status = 400,
      json = list(error = list(type = type, code = type, message = message))
    )
  }

  # What the request says, whatever the API.
  if (provider == "anthropic") {
    last <- body$messages[[length(body$messages)]]$content
    if (is.character(last)) {
      last <- list(list(type = "text", text = last))
    }
    asked <- paste(
      unlist(lapply(last, function(b) if (b$type == "text") b$text)),
      collapse = " "
    )
    results <- unlist(
      lapply(body$messages, function(m) {
        if (is.list(m$content)) {
          Filter(function(b) b$type == "tool_result", m$content)
        }
      }),
      recursive = FALSE
    )
    results <- lapply(results, `[[`, "content")
    called <- character()
    open <- any(vapply(last, function(b) b$type == "tool_result", NA))
  } else {
    items <- body$input
    last <- items[[length(items)]]
    asked <- if (is.list(last$content)) {
      paste(unlist(lapply(last$content, `[[`, "text")), collapse = " ")
    } else {
      ""
    }
    results <- Filter(
      function(i) i$type %in% c("function_call_output", "function_result"),
      items
    )
    results <- lapply(results, function(i) i$output %||% i$result)
    called <- vapply(
      Filter(function(i) i$type == "function_call", items),
      `[[`,
      "",
      "name"
    )
    open <- last$type %in% c("function_call_output", "function_result")
  }
  if (orphaned(provider, body)) {
    return(refuse("A tool result has no tool call before it."))
  }
  parts <- unlist(Filter(is.list, results), recursive = FALSE)
  kinds <- vapply(parts, function(p) p$type %||% "", "")
  picture <- any(kinds %in% c("image", "input_image"))
  choice <- body$tool_choice %||% body$generation_config$tool_choice
  if (is.list(choice)) {
    choice <- choice$type
  }

  # Refusals.
  if (picture && opposite) {
    return(refuse("Images are not supported in a tool result."))
  }
  if (length(choice) && !length(body$tools) && opposite) {
    return(refuse("tool_choice may only be specified while providing tools."))
  }
  if (provider == "gemini") {
    missing <- setdiff(called, tool_names(body))
    if (length(missing) && !(opposite && probe == "G5")) {
      return(refuse(paste0(
        "Function '",
        missing[[1]],
        "' in the history isn't declared in tools."
      )))
    }
    if (opposite && probe %in% c("G1", "G2")) {
      return(refuse("The history doesn't match its thought signatures."))
    }
  }

  report <- list()
  if (provider != "gemini") {
    check <- failing(provider, body)
    if (opposite && !recording) {
      check$fails <- !check$fails
    }
    if (variant == "dirty" && recording) {
      check$fails[] <- TRUE
    }
    bad <- check$where[check$fails]
    if (provider == "openai") {
      report <- lapply(bad, function(id) {
        list(
          id = id,
          action = "removed",
          reason = "prefix_mismatch",
          type = "reasoning"
        )
      })
    } else {
      beta <- isTRUE(body$beta)
      behavior <- body$thinking$block_binding$prefix_mismatch_behavior
      if (!is.null(behavior) && !beta) {
        return(refuse(
          "thinking.adaptive.block_binding: Extra inputs are not permitted"
        ))
      }
      lenient <- grepl("haiku", body$model) || (variant == "dirty" && recording)
      if (length(bad) && is.null(behavior) && !lenient) {
        return(refuse(paste0(
          bad[[1]],
          ": Invalid `signature` in `thinking` block. The block is bound to a different ",
          "conversation. Remove the block, or set `thinking.block_binding.prefix_mismatch_behavior` to \"drop_block\"."
        )))
      }
      kind <- if (is.null(behavior)) {
        "thinking_mismatch_allowed"
      } else {
        "thinking_dropped"
      }
      report <- lapply(bad, function(path) {
        list(type = kind, path = path, reason = "prefix_binding_mismatch")
      })
      if (open && probe == "C3" && opposite) {
        return(refuse(
          "messages.1.content.0: Expected `thinking`, but found `tool_use`."
        ))
      }
    }
  }

  # An answer. The model calls a tool the last message names in backticks.
  named <- regmatches(
    asked,
    gregexpr("(?<=`)[a-z_]+(?=`)", asked, perl = TRUE)
  )[[1]]
  tool <- if (!identical(choice, "none")) intersect(named, tool_names(body))
  structured <- body$output_config$format %||%
    body$text$format %||%
    body$response_format
  text <- if (!is.null(structured)) {
    '{"answer":"7"}'
  } else if (picture) {
    "The picture is red."
  } else {
    "The answer is 7."
  }
  id <- paste0(sample(c(letters, 0:9), 12, TRUE), collapse = "")
  thinks <- variant != "no_thinking"
  signature <- sign(provider, body, id)
  tokens <- as.integer(nchar(to_json(body)) / 4)

  if (provider == "anthropic") {
    shown <- identical(body$thinking$display, "summarized")
    usage <- list(
      input_tokens = tokens,
      cache_creation_input_tokens = 0L,
      cache_read_input_tokens = 0L,
      output_tokens = 1L
    )
    message <- list(
      id = id,
      type = "message",
      role = "assistant",
      model = body$model,
      content = list(),
      stop_reason = NULL,
      usage = usage
    )
    if (isTRUE(body$beta)) {
      message$input_transformations <- report
    }
    events <- list(list(type = "message_start", message = message))
    at <- 0L
    block <- function(start, ...) {
      deltas <- lapply(list(...), function(d) {
        list(type = "content_block_delta", index = at, delta = d)
      })
      events <<- c(
        events,
        list(list(
          type = "content_block_start",
          index = at,
          content_block = start
        )),
        deltas,
        list(list(type = "content_block_stop", index = at))
      )
      at <<- at + 1L
    }
    if (thinks) {
      block(
        list(type = "thinking", thinking = "", signature = ""),
        list(
          type = "thinking_delta",
          thinking = if (shown) "Thinking it through." else ""
        ),
        list(type = "signature_delta", signature = signature)
      )
    }
    if (length(tool)) {
      block(
        list(
          type = "tool_use",
          id = paste0("toolu_", id),
          name = tool[[1]],
          input = from_json("{}")
        ),
        list(type = "input_json_delta", partial_json = "{}")
      )
    } else if ("search_result" %in% kinds && open) {
      block(
        list(type = "text", text = ""),
        list(type = "text_delta", text = "Part 28 is on shelf 9."),
        list(
          type = "citations_delta",
          citation = list(
            type = "search_result_location",
            cited_text = "Part 28 is on shelf 9.",
            source = "notes://1",
            title = "Shelf notes",
            search_result_index = 0L,
            start_block_index = 0L,
            end_block_index = 1L
          )
        )
      )
    } else {
      block(
        list(type = "text", text = ""),
        list(type = "text_delta", text = text)
      )
    }
    events <- c(
      events,
      list(
        list(
          type = "message_delta",
          delta = list(
            stop_reason = if (length(tool)) "tool_use" else "end_turn",
            stop_sequence = NULL
          ),
          usage = list(output_tokens = 200L)
        ),
        list(type = "message_stop")
      )
    )
  } else if (provider == "openai") {
    shown <- !is.null(body$reasoning$summary)
    output <- c(
      if (thinks) {
        list(list(
          type = "reasoning",
          id = paste0("rs_", id),
          encrypted_content = signature,
          summary = if (shown) {
            list(list(type = "summary_text", text = "Thinking it through."))
          } else {
            list()
          }
        ))
      },
      if (length(tool)) {
        list(list(
          type = "function_call",
          id = paste0("fc_", id),
          call_id = paste0("call_", id),
          name = tool[[1]],
          arguments = "{}",
          status = "completed"
        ))
      } else {
        list(list(
          type = "message",
          id = paste0("msg_", id),
          role = "assistant",
          status = "completed",
          content = list(list(
            type = "output_text",
            text = text,
            annotations = list()
          ))
        ))
      }
    )
    response <- list(
      id = paste0("resp_", id),
      object = "response",
      status = "completed",
      model = body$model,
      output = output,
      reasoning = list(context = "all_turns"),
      input_transformations = report,
      usage = list(
        input_tokens = tokens,
        input_tokens_details = list(
          cached_tokens = 0L,
          cache_write_tokens = 0L
        ),
        output_tokens = 200L,
        total_tokens = tokens + 200L
      )
    )
    events <- list(list(type = "response.completed", response = response))
  } else {
    steps <- c(
      if (thinks) {
        list(list(
          type = "thought",
          signature = signature,
          summary = list(list(type = "text", text = "Thinking it through."))
        ))
      },
      if (length(tool)) {
        list(list(
          type = "function_call",
          id = id,
          name = tool[[1]],
          arguments = from_json("{}")
        ))
      } else {
        list(list(
          type = "model_output",
          content = list(list(type = "text", text = text))
        ))
      }
    )
    status <- if (length(tool)) "requires_action" else "completed"
    middle <- lapply(seq_along(steps), function(i) {
      list(
        list(event_type = "step.start", index = i - 1L, step = steps[[i]]),
        list(event_type = "step.stop", index = i - 1L)
      )
    })
    events <- c(
      list(list(
        event_type = "interaction.created",
        interaction = list(id = id, status = "in_progress", model = body$model)
      )),
      unlist(middle, recursive = FALSE),
      list(list(
        event_type = "interaction.completed",
        interaction = list(
          id = id,
          status = status,
          model = body$model,
          usage = list(
            total_input_tokens = tokens,
            total_cached_tokens = 0L,
            total_output_tokens = 200L,
            total_tokens = tokens + 200L
          )
        )
      ))
    )
  }
  list(status = 200, events = events)
}

# /<variant>/<provider>. `leaky` answers with the key it was sent, whole and
# partly masked, which some gateways do.
fake_process <- function(code, port) {
  for (file in list.files(code, "[.]R$", full.names = TRUE)) {
    source(file)
  }
  forget_keys()
  busy <- new.env()
  reply <- function(status, body, type = "application/json", ...) {
    list(
      status = as.integer(status),
      headers = list("Content-Type" = type, ...),
      body = body
    )
  }
  call <- function(req) {
    path <- strsplit(sub("^/+", "", req$PATH_INFO), "/+")[[1]]
    variant <- path[[1]]
    provider <- path[[2]]
    key <- req$HTTP_X_API_KEY %||%
      req$HTTP_X_GOOG_API_KEY %||%
      sub("^Bearer ", "", req$HTTP_AUTHORIZATION %||% "")
    body <- from_json(rawToChar(req$rook.input$read()))
    if (!nzchar(key)) {
      return(reply(
        401,
        '{"error":{"type":"authentication_error","code":"authentication","message":"No key."}}'
      ))
    }
    if (variant == "leaky") {
      masked <- paste0(
        substr(key, 1, 9),
        "*****",
        substr(key, nchar(key) - 3, nchar(key))
      )
      message <- paste0(
        "Incorrect API key provided: ",
        key,
        " (",
        masked,
        ") for org-",
        strrep("a1", 6),
        ", jo@example.org."
      )
      return(reply(
        401,
        to_json(list(
          error = list(
            type = "authentication_error",
            code = "invalid_api_key",
            message = message
          )
        ))
      ))
    }
    if (variant == "busy") {
      return(reply(
        529,
        '{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}',
        "retry-after" = "0"
      ))
    }
    lane <- req$HTTP_X_LANE %||% ""
    if (variant == "once_busy" && is.null(busy[[lane]])) {
      busy[[lane]] <- TRUE
      return(reply(
        429,
        '{"error":{"type":"rate_limit_error","message":"Slow down"}}',
        "retry-after" = "0"
      ))
    }
    if (variant == "broken") {
      return(reply(
        200,
        "event: message_start\ndata: {\"type\":\"ping\"}\n\n",
        "text/event-stream"
      ))
    }
    sse <- grepl("alt=sse", req$QUERY_STRING %||% "", fixed = TRUE)
    if (provider == "gemini" && sse != isTRUE(body$stream)) {
      return(reply(
        400,
        '{"error":{"code":"invalid_request","message":"`stream` and `alt` disagree."}}'
      ))
    }
    body$beta <- grepl(
      "thinking-binding-controls-2026-08-01",
      req$HTTP_ANTHROPIC_BETA %||% ""
    )
    out <- fake_reply(provider, body, req$HTTP_X_PROBE %||% "", lane, variant)
    if (out$status != 200) {
      return(reply(out$status, to_json(out$json)))
    }
    events <- fake_events(out$events)
    # deputy asks for a structured result without streaming.
    if (!isTRUE(body$stream)) {
      return(reply(200, to_json(read_stream(provider, events))))
    }
    reply(200, events, "text/event-stream")
  }
  server <- httpuv::startServer(
    "127.0.0.1",
    port,
    list(call = function(req) {
      tryCatch(call(req), error = function(e) {
        reply(
          500,
          to_json(list(
            error = list(type = "fake_server", message = conditionMessage(e))
          ))
        )
      })
    })
  )
  on.exit(server$stop())
  repeat {
    later::run_now(1)
  }
}
