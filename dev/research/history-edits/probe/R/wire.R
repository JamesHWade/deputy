# Reading requests and replies of the three APIs in one shape.
#
# Claude: https://platform.claude.com/docs/en/api/messages/create
# OpenAI: https://developers.openai.com/api/reference/resources/responses/methods/create
# Gemini: https://aistudio.google.com/api-reference/interactions-api

to_json <- function(x) {
  as.character(jsonlite::toJSON(
    x,
    auto_unbox = TRUE,
    null = "null",
    digits = NA
  ))
}
from_json <- function(text) jsonlite::fromJSON(text, simplifyVector = FALSE)

# Text for comparing two pieces of JSON. Key order and cache markers don't
# count as a change on any provider.
canon <- function(x) {
  sorted <- function(x) {
    if (!is.list(x)) {
      return(x)
    }
    x$cache_control <- NULL
    if (!is.null(names(x))) {
      x <- x[order(names(x))]
    }
    lapply(x, sorted)
  }
  to_json(sorted(x))
}

# A request as the parts a prefix check looks at. `marks` are the reasoning
# blocks, each with the number of items before it and the name the provider's
# report would use for it.
history <- function(provider, body) {
  items <- character()
  marks <- list()
  add <- function(item) items <<- c(items, canon(item))
  mark <- function(signature, where) {
    marks[[length(marks) + 1]] <<- list(
      signature = signature,
      where = where,
      before = length(items)
    )
  }
  if (provider == "anthropic") {
    for (i in seq_along(body$messages)) {
      message <- body$messages[[i]]
      content <- message$content
      if (is.character(content)) {
        content <- list(list(type = "text", text = content))
      }
      for (j in seq_along(content)) {
        block <- content[[j]]
        if (block$type %in% c("thinking", "redacted_thinking")) {
          mark(
            block$signature %||% block$data,
            sprintf("messages.%d.content.%d", i - 1, j - 1)
          )
        } else {
          add(list(message$role, block))
        }
      }
    }
    system <- body$system
  } else if (provider == "openai") {
    for (item in body$input) {
      if (identical(item$type, "reasoning")) {
        mark(item$encrypted_content, item$id)
      } else {
        add(item)
      }
    }
    system <- body$instructions
  } else {
    for (i in seq_along(body$input)) {
      step <- body$input[[i]]
      if (identical(step$type, "thought")) {
        mark(step$signature, sprintf("input[%d]", i - 1))
      } else {
        add(step)
      }
    }
    system <- body$system_instruction
  }
  list(
    system = canon(system),
    tools = canon(body$tools %||% list()),
    format = canon(body$output_config$format %||% body$text$format),
    items = items,
    marks = marks
  )
}

same_history <- function(provider, one, two) {
  one <- history(provider, one)
  two <- history(provider, two)
  one$format <- two$format <- NULL
  identical(one, two)
}

tool_names <- function(body) {
  vapply(body$tools %||% list(), function(tool) tool$name %||% tool$type, "")
}

# The body of a streamed reply, put back together. Returns the same list a
# request without streaming would get.
read_stream <- function(provider, text) {
  lines <- strsplit(text, "\r?\n")[[1]]
  data <- sub("^data: ?", "", lines[startsWith(lines, "data:")])
  events <- lapply(data[data != "[DONE]" & nzchar(data)], from_json)
  out <- NULL
  for (event in events) {
    type <- event$type %||% event$event_type
    if (type == "error") {
      return(list(error = event$error %||% event))
    }
    if (provider == "openai") {
      if (type == "response.failed") {
        return(list(error = event$response$error))
      }
      if (type %in% c("response.completed", "response.incomplete")) {
        out <- event$response
      }
    } else if (provider == "anthropic") {
      at <- if (!is.null(event$index)) event$index + 1
      if (type == "message_start") {
        out <- event$message
      } else if (type == "content_block_start") {
        out$content[[at]] <- event$content_block
      } else if (type == "content_block_delta") {
        delta <- event$delta
        block <- out$content[[at]]
        field <- switch(
          delta$type,
          text_delta = "text",
          thinking_delta = "thinking",
          signature_delta = "signature"
        )
        if (!is.null(field)) {
          block[[field]] <- paste0(block[[field]], delta[[field]])
        } else if (delta$type == "citations_delta") {
          block$citations <- c(block$citations, list(delta$citation))
        } else if (delta$type == "input_json_delta") {
          block$partial <- paste0(block$partial, delta$partial_json)
        }
        out$content[[at]] <- block
      } else if (type == "message_delta") {
        out$stop_reason <- event$delta$stop_reason
        out$usage <- utils::modifyList(out$usage, event$usage %||% list())
        # Sent here only after a fallback, when it replaces the first one.
        if (!is.null(event$input_transformations)) {
          out$input_transformations <- event$input_transformations
        }
      }
    } else {
      at <- if (!is.null(event$index)) event$index + 1
      if (type == "interaction.created") {
        out <- event$interaction
        out$steps <- list()
      } else if (type == "step.start") {
        out$steps[[at]] <- event$step
      } else if (type == "step.delta") {
        delta <- event$delta
        if (identical(delta$type, "thought_signature")) {
          out$steps[[at]]$signature <- delta$signature
        } else if (identical(delta$type, "text")) {
          out$steps[[at]]$content <- c(out$steps[[at]]$content, list(delta))
        }
      } else if (type == "interaction.completed") {
        steps <- out$steps
        out <- utils::modifyList(out, event$interaction)
        out$steps <- steps
      }
    }
  }
  out %||%
    list(error = list(type = "cut_off", message = "The reply ended early."))
}

# One reply in the harness's own shape. `content` and `text` hold model text.
# They stay in memory and are never saved.
read_reply <- function(provider, status, text) {
  streamed <- grepl("^(event|data|:)", text)
  json <- tryCatch(
    if (streamed) read_stream(provider, text) else from_json(text),
    error = function(e) {
      list(error = list(type = "unreadable", message = "The reply isn't JSON."))
    }
  )
  # Gemini's gateway wraps some errors in an array.
  if (is.null(names(json)) && length(json)) {
    json <- json[[1]]
  }
  reply <- list(status = status, ok = status == 200 && is.null(json$error))
  if (!reply$ok) {
    error <- json$error
    if (!is.list(error)) {
      error <- list(message = as.character(error %||% "No message."))
    }
    reply$error <- list(
      type = as.character(error$type %||% error$code %||% "unknown"),
      code = as.character(error$code %||% ""),
      message = as.character(error$message %||% "No message.")
    )
    return(reply)
  }

  usage <- json$usage
  if (provider == "anthropic") {
    blocks <- json$content
    reasoning <- Filter(
      function(b) b$type %in% c("thinking", "redacted_thinking"),
      blocks
    )
    reply$signatures <- vapply(
      reasoning,
      function(b) b$signature %||% b$data %||% "",
      ""
    )
    reply$visible <- vapply(
      reasoning,
      function(b) nzchar(b$thinking %||% ""),
      NA
    )
    texts <- Filter(function(b) b$type == "text", blocks)
    reply$text <- paste(
      vapply(texts, function(b) b$text %||% "", ""),
      collapse = ""
    )
    reply$citations <- sum(vapply(texts, function(b) length(b$citations), 1L))
    reply$stop <- json$stop_reason
    reply$content <- blocks
    reply$report <- lapply(json$input_transformations, function(entry) {
      list(where = entry$path, type = entry$type, reason = entry$reason)
    })
    reply$has_report <- "input_transformations" %in% names(json)
    reply$usage <- list(
      input = usage$input_tokens %||% 0,
      write = usage$cache_creation_input_tokens %||% 0,
      cached = usage$cache_read_input_tokens %||% 0,
      output = usage$output_tokens %||% 0
    )
  } else if (provider == "openai") {
    blocks <- json$output
    reasoning <- Filter(function(b) b$type == "reasoning", blocks)
    reply$signatures <- vapply(
      reasoning,
      function(b) b$encrypted_content %||% "",
      ""
    )
    reply$visible <- vapply(reasoning, function(b) length(b$summary) > 0, NA)
    messages <- Filter(function(b) b$type == "message", blocks)
    parts <- unlist(lapply(messages, `[[`, "content"), recursive = FALSE)
    reply$text <- paste(
      vapply(parts, function(p) p$text %||% "", ""),
      collapse = ""
    )
    reply$stop <- json$incomplete_details$reason %||% json$status
    reply$reasoning_context <- json$reasoning$context
    reply$report <- lapply(json$input_transformations, function(entry) {
      list(
        where = entry$id,
        type = entry$action %||% "removed",
        reason = entry$reason
      )
    })
    reply$has_report <- "input_transformations" %in% names(json)
    details <- usage$input_tokens_details
    cached <- details$cached_tokens %||% 0
    write <- details$cache_write_tokens %||% 0
    reply$usage <- list(
      input = (usage$input_tokens %||% 0) - cached - write,
      write = write,
      cached = cached,
      output = usage$output_tokens %||% 0
    )
  } else {
    blocks <- json$steps
    reasoning <- Filter(function(b) b$type == "thought", blocks)
    reply$signatures <- vapply(reasoning, function(b) b$signature %||% "", "")
    reply$visible <- vapply(reasoning, function(b) length(b$summary) > 0, NA)
    outputs <- Filter(function(b) b$type == "model_output", blocks)
    parts <- unlist(lapply(outputs, `[[`, "content"), recursive = FALSE)
    reply$text <- paste(
      vapply(parts, function(p) p$text %||% "", ""),
      collapse = ""
    )
    reply$stop <- json$status
    reply$report <- list()
    reply$has_report <- FALSE
    # Thinking and tool instructions are in the total and in no other count.
    total <- usage$total_tokens %||% 0
    input <- usage$total_input_tokens %||% 0
    cached <- usage$total_cached_tokens %||% 0
    reply$usage <- list(
      input = input - cached,
      write = 0,
      cached = cached,
      output = total - input
    )
  }
  reply$kinds <- vapply(blocks, `[[`, "", "type")
  is_reasoning <- reply$kinds %in%
    c("thinking", "redacted_thinking", "reasoning", "thought")
  signed <- nzchar(reply$signatures)
  # How much else came before each block in its own reply.
  reply$ahead <- cumsum(!is_reasoning)[is_reasoning][signed]
  reply$visible <- reply$visible[signed]
  reply$signatures <- reply$signatures[signed]
  reply
}

# Which reasoning blocks in `body` no longer match what came before them when
# they were produced. `origins` are the exchanges that produced them. This is
# the documented rule, applied to what was really sent: system, tools and
# earlier items must be the same, and on Claude the blocks sent must be an
# unbroken run. OpenAI names `text.format` as part of the prefix; Claude
# doesn't.
stale_blocks <- function(provider, body, origins) {
  sent <- history(provider, body)
  before <- NA_character_
  out <- lapply(sent$marks, function(mark) {
    from <- Find(function(x) mark$signature %in% x$reply$signatures, origins)
    if (is.null(from)) {
      return(list(where = mark$where, stale = NA, why = "unknown origin"))
    }
    then <- history(provider, from$body)
    own <- from$reply$signatures
    place <- match(mark$signature, own)
    previous <- if (place > 1) {
      own[[place - 1]]
    } else if (length(then$marks)) {
      then$marks[[length(then$marks)]]$signature
    } else {
      NA_character_
    }
    kept <- sent$items[seq_len(min(mark$before, length(then$items)))]
    expected <- length(then$items) + from$reply$ahead[[place]]
    why <- c(
      if (!identical(sent$system, then$system)) "system",
      if (!identical(sent$tools, then$tools)) "tools",
      if (provider == "openai" && !identical(sent$format, then$format)) {
        "format"
      },
      if (!identical(kept, then$items) || mark$before != expected) "history",
      if (
        provider == "anthropic" &&
          !is.na(before) &&
          !identical(before, previous)
      ) {
        "gap"
      }
    )
    before <<- mark$signature
    list(
      where = mark$where,
      stale = length(why) > 0,
      why = paste(why, collapse = "+")
    )
  })
  data.frame(
    where = vapply(out, `[[`, "", "where"),
    stale = vapply(out, `[[`, NA, "stale"),
    why = vapply(out, `[[`, "", "why")
  )
}

# What a saved result says about a request: its shape, with no text from it.
outline <- function(provider, body) {
  size <- function(x) sprintf("%s(%d)", x$type %||% "text", nchar(to_json(x)))
  items <- if (provider == "anthropic") {
    vapply(
      body$messages,
      function(message) {
        content <- message$content
        if (is.character(content)) {
          content <- list(list(type = "text", text = content))
        }
        paste0(
          message$role,
          ": ",
          paste(vapply(content, size, ""), collapse = ", ")
        )
      },
      ""
    )
  } else {
    vapply(
      body$input,
      function(item) {
        paste0(item$role %||% "", if (!is.null(item$role)) ": ", size(item))
      },
      ""
    )
  }
  list(
    model = body$model,
    # OpenAI gets the system prompt as an item.
    system_characters = if (provider != "openai") {
      nchar(canon(body$system %||% body$system_instruction))
    },
    items = as.list(items),
    tools = as.list(tool_names(body)),
    tool_choice = body$tool_choice %||% body$generation_config$tool_choice,
    output_format = !is.null(body$output_config$format %||% body$text$format),
    thinking = body$thinking %||%
      body$reasoning %||%
      body$generation_config["thinking_level"],
    output_cap = output_cap(body)
  )
}
