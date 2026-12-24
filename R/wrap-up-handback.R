# What a run that stopped before it answered hands back.
#
# A subagent its lead stops (when the lead's wait at a wrap-up runs out, say)
# has no answer, but it has gathered: the notes it wrote between its tool
# calls and the results of the calls that finished. Its result's `gathered`
# is that material as one text for the lead's model: what it wrote first, then
# the results, the latest first, each labelled with its tool and arguments,
# and results kept outside the context (see wrap-up-results.R) given as their
# text, since the lead may be past running a tool to read them. It is bounded
# like the results a wrap-up answer request is given in full
# (wrap_up_results_budget()). A lead's delegation outcome gives it in place
# of the answer (lead_prepare_outcome()).

#' @include wrap-up-results.R
NULL

# A round's results, as ellmer hands them to the run.
remember_settled_result <- function(state, result) {
  if (
    !is.environment(state) ||
      !inherits(result, "ellmer::ContentToolResult") ||
      !inherits(result@request, "ellmer::ContentToolRequest") ||
      !is_nonempty_string(result@request@id)
  ) {
    return(invisible(NULL))
  }
  state$settled_results <- c(state$settled_results, list(result))
  invisible(NULL)
}

# The result of each of a round's calls, or NULL for one that has none. Vertex
# AI gives all calls of a tool the same ID, so among those a result belongs to
# the call with its arguments.
match_settled_results <- function(requests, settled) {
  ids <- vapply(requests, function(request) request@id %||% "", character(1))
  results <- vector("list", length(requests))
  for (index in seq_along(requests)) {
    request <- requests[[index]]
    shared <- sum(ids == ids[[index]]) > 1L
    found <- Position(
      function(result) {
        nzchar(ids[[index]]) &&
          identical(result@request@id, ids[[index]]) &&
          (!shared ||
            (identical(result@request@name, request@name) &&
              identical(result@request@arguments, request@arguments)))
      },
      settled
    )
    if (!is.na(found)) {
      results[[index]] <- settled[[found]]
      settled <- settled[-found]
    }
  }
  results
}

# A run stopped while its tool calls ran ends on the model's calls: ellmer
# stores a round's results only when it goes on to the next request, so
# results that had come were lost, and ellmer answered every call of the
# round as never run when the conversation went on. The round's results go
# back in their own turn, in the calls' order, with each call that had not
# returned answered as not finished, so every call has one result. A round
# with no result yet, or a run waiting for an approval, is left as it was.
# Returns the results it kept, the same objects as in the turn, so a content
# stream can give the ones it had not (stream_owed_tool_results()); an empty
# list when it kept none.
retain_settled_tool_results <- function(agent, state) {
  private <- agent$.__enclos_env__$private
  settled <- state$settled_results
  if (
    !length(settled) ||
      !is.null(private$.approval_dir) ||
      !is.null(private$.pending_approval_path)
  ) {
    return(invisible(list()))
  }
  chat <- private$.chat
  turns <- chat$get_turns()
  if (length(turns) <= (state$turns_before %||% 0L)) {
    return(invisible(list()))
  }
  last <- turns[[length(turns)]]
  if (
    !inherits(last, "ellmer::AssistantTurn") ||
      inherits(last, "ellmer::AssistantPartialTurn")
  ) {
    return(invisible(list()))
  }
  requests <- Filter(
    function(content) inherits(content, "ellmer::ContentToolRequest"),
    last@contents
  )
  returned <- match_settled_results(requests, settled)
  if (all(vapply(returned, is.null, logical(1)))) {
    return(invisible(list()))
  }
  results <- lapply(seq_along(requests), function(index) {
    found <- returned[[index]] %||%
      ellmer::ContentToolResult(
        error = paste(
          "Not finished: the run was stopped before this call returned.",
          "It may still have taken effect."
        ),
        request = requests[[index]],
        extra = list(deputy_interrupted = TRUE)
      )
    # Every result, found or not finished, is marked as the stream marks the
    # results it yields, so the turn and the stream hand on the same object.
    mark_not_run_result(state, found)
  })
  chat$set_turns(c(turns, list(ellmer::UserTurn(results))))
  state$settled_results <- NULL
  invisible(results)
}

# The ID of the call a tool request or result belongs to, or NULL when it
# has none to pair it by (a result without its request, say).
tool_content_call_id <- function(content) {
  id <- if (inherits(content, "ellmer::ContentToolRequest")) {
    content@id
  } else if (
    inherits(content, "ellmer::ContentToolResult") &&
      inherits(content@request, "ellmer::ContentToolRequest")
  ) {
    content@request@id
  }
  if (is_nonempty_string(id)) id
}

# A stream yielded `content`: keep the calls it has shown a request for and
# no result yet. A later round that reuses a call's ID shows a new request.
stream_note_tool_content <- function(state, content) {
  id <- tool_content_call_id(content)
  if (is.null(id) || !is.environment(state)) {
    return(invisible(NULL))
  }
  # Calls that share an ID are each in here once.
  open <- state$unanswered_calls
  state$unanswered_calls <- if (
    inherits(content, "ellmer::ContentToolRequest")
  ) {
    c(open, id)
  } else {
    open[-match(id, open, nomatch = length(open) + 1L)]
  }
  invisible(NULL)
}

# Of the results a stopped run kept (retain_settled_tool_results()), those a
# content stream still owes: each for a request it showed and gave no result
# for, once. The rest it either gave already or never showed the request of.
stream_owed_tool_results <- function(state, kept) {
  open <- if (is.environment(state)) state$unanswered_calls
  owed <- list()
  # From the last call back: of calls that share an ID, the later ones have not
  # had their result.
  for (result in rev(kept)) {
    id <- tool_content_call_id(result)
    if (
      inherits(result, "ellmer::ContentToolResult") &&
        !is.null(id) &&
        id %in% open
    ) {
      open <- open[-match(id, open)]
      stream_note_tool_content(state, result)
      owed <- c(list(result), owed)
    }
  }
  owed
}

# Whether the run ended with an answer: it completed, its wrap-up answer
# came, or its last turn is a whole reply that asks for nothing. A response
# the provider cut off counts only when it has text and asks for nothing.
run_answered <- function(agent, state) {
  private <- agent$.__enclos_env__$private
  if (
    (identical(state$reason, "complete") || isTRUE(state$wrap_up_answered)) &&
      !is_cut_off_finish_reason(private$run_finish_reason(state))
  ) {
    return(TRUE)
  }
  turns <- private$.chat$get_turns()
  if (length(turns) <= (state$turns_before %||% 0L)) {
    return(FALSE)
  }
  last <- turns[[length(turns)]]
  inherits(last, "ellmer::AssistantTurn") &&
    !inherits(last, "ellmer::AssistantPartialTurn") &&
    !any(vapply(
      last@contents,
      inherits,
      logical(1),
      what = "ellmer::ContentToolRequest"
    )) &&
    any(vapply(
      last@contents,
      function(content) {
        inherits(content, "ellmer::ContentText") &&
          !inherits(content, "ellmer::ContentThinking") &&
          nzchar(trimws(content@text))
      },
      logical(1)
    ))
}

# `text` cut to `chars` characters: its start, or its end with `tail`.
handback_clip <- function(text, chars, tail = FALSE) {
  n <- nchar(text, type = "chars")
  if (n <= chars) {
    return(text)
  }
  if (tail) {
    paste0("[...]\n", substr(text, n - chars + 1L, n))
  } else {
    paste0(substr(text, 1L, chars), "\n[...]")
  }
}

# `name(arg = value, ...)`, the call as the model made it, so a fact can be
# traced to the search or page it came from.
handback_call_label <- function(request) {
  if (!inherits(request, "ellmer::ContentToolRequest")) {
    return("a tool")
  }
  request <- on_request_view(request)
  arguments <- request@arguments
  shown <- if (is.list(arguments) && length(arguments)) {
    values <- vapply(
      arguments,
      function(value) {
        text <- tryCatch(
          as.character(jsonlite::toJSON(
            value,
            auto_unbox = TRUE,
            null = "null",
            digits = NA
          )),
          error = function(error) "..."
        )
        handback_clip(paste(text, collapse = " "), 300L)
      },
      character(1)
    )
    keys <- names(arguments) %||% rep("", length(arguments))
    paste0(ifelse(nzchar(keys), paste0(keys, " = "), ""), values)
  }
  inspection_text(
    paste0(request@name, "(", paste(shown, collapse = ", "), ")"),
    1024L
  )
}

# The preview already stored inside an offloaded tool-result reference text,
# or NULL when no preview section is present.
handback_reference_preview <- function(reference_text) {
  if (
    !is.character(reference_text) ||
      length(reference_text) != 1L ||
      is.na(reference_text)
  ) {
    return(NULL)
  }
  start <- regexpr("\npreview:\n", reference_text, fixed = TRUE)
  end <- regexpr(
    "\nCall deputy_read_tool_result(",
    reference_text,
    fixed = TRUE
  )
  if (start < 0L || end < start) {
    return(NULL)
  }
  preview <- substr(reference_text, start + 10L, end - 1L)
  marker <- "\n[preview truncated]"
  if (endsWith(preview, marker)) {
    preview <- substr(preview, 1L, nchar(preview) - nchar(marker))
  }
  if (nzchar(preview)) preview else NULL
}

# A finished call's result as text, at most `chars` characters, and its whole
# length. A result kept outside the context is read from its artifact; a
# subagent's outcome whose answer was cut gets that answer back (including when
# the outcome itself was offloaded). If an artifact is unreadable, falls back
# to the saved preview marked incomplete.
handback_result_text <- function(agent, content, chars) {
  private <- agent$.__enclos_env__$private
  found <- tool_result_reference_slot(content)
  if (!is.null(found$reference) && found$slot %in% c("value", "contents")) {
    artifact <- tryCatch(
      read_tool_result_manifest(
        found$reference,
        private$.context_policy,
        private$.session_id
      ),
      error = function(error) NULL
    )
    total <- artifact$manifest$text_chars
    restored_delegation <- FALSE
    if (is.numeric(total) && length(total) == 1L && !is.na(total)) {
      text <- tryCatch(
        wrap_up_result_text(artifact$text_path, min(total, chars)),
        error = function(error) NULL
      )
      if (!is.null(text)) {
        if (
          identical(found$slot, "value") &&
            nchar(text, type = "chars") >= total
        ) {
          restored <- content
          restored@value <- text
          if (!is.null(wrap_up_delegation_answer(restored, agent))) {
            content <- restored
            restored_delegation <- TRUE
          } else {
            return(list(text = text, total = total))
          }
        } else {
          return(list(text = text, total = total))
        }
      }
    }
    if (!restored_delegation) {
      # Unreadable artifact: fall back to the bounded preview kept in the turn.
      reference_text <- if (identical(found$slot, "contents")) {
        content@value[[length(content@value)]]@text
      } else {
        content@value
      }
      preview <- handback_reference_preview(reference_text)
      if (!is.null(preview)) {
        preview <- enc2utf8(preview)
        return(list(
          text = substr(preview, 1L, chars),
          total = nchar(preview, type = "chars"),
          incomplete = TRUE
        ))
      }
      return(list(text = NULL, total = 0))
    }
  }
  candidate <- wrap_up_delegation_answer(content, agent)
  unexpanded_tail <- 0
  if (!is.null(candidate)) {
    artifact <- tryCatch(
      read_tool_result_manifest(
        candidate$reference,
        candidate$policy %||% private$.context_policy,
        candidate$session_id %||% private$.session_id
      ),
      error = function(error) NULL
    )
    total <- artifact$manifest$text_chars
    if (is.numeric(total) && length(total) == 1L && !is.na(total)) {
      text <- tryCatch(
        wrap_up_result_text(artifact$text_path, min(total, chars)),
        error = function(error) NULL
      )
      if (!is.null(text)) {
        read_chars <- nchar(text, type = "chars")
        unexpanded_tail <- max(0, total - read_chars)
        content <- candidate$put(text, read_chars >= total)
      }
    }
  }
  value <- content@value
  text <- tryCatch(
    if (is.character(value) && is.null(names(value))) {
      paste(value, collapse = "\n")
    } else {
      public_tool_value_text(
        project_tool_content(value),
        native = is_native_content_list(value)
      )
    },
    error = function(error) tool_result_preview(value, chars)
  )
  text <- enc2utf8(paste(text, collapse = "\n"))
  list(
    text = substr(text, 1L, chars),
    total = nchar(text, type = "chars") + unexpanded_tail
  )
}

# The hand-back of a run that ended without an answer, or NULL: when it
# answered, is waiting for an approval, or gathered nothing. `response` is
# what the run wrote.
run_handback <- function(agent, state, response) {
  if (
    identical(state$reason, "approval_pending") || run_answered(agent, state)
  ) {
    return(NULL)
  }
  private <- agent$.__enclos_env__$private
  budget <- floor(wrap_up_results_budget(private$.context_policy))
  turns <- if (!is.null(private$.conversation_state)) {
    private$.conversation_state$transcript(private$.chat)
  } else {
    private$.chat$get_turns()
  }
  first <- (state$transcript_turns_before %||% state$turns_before %||% 0L) + 1L
  run_turns <- if (length(turns) >= first) {
    turns[first:length(turns)]
  } else {
    list()
  }

  finished <- list()
  unfinished <- character()
  for (turn in rev(run_turns)) {
    if (!inherits(turn, "ellmer::UserTurn")) {
      next
    }
    for (content in turn@contents) {
      if (!inherits(content, "ellmer::ContentToolResult")) {
        next
      }
      request <- content@request
      # A reader's chunks repeat a result given here whole.
      if (
        inherits(request, "ellmer::ContentToolRequest") &&
          identical(request@name, "deputy_read_tool_result")
      ) {
        next
      }
      if (!is.null(content@error) || isTRUE(content@extra$deputy_interrupted)) {
        unfinished <- c(unfinished, handback_call_label(request))
      } else {
        finished[[length(finished) + 1L]] <- content
      }
    }
  }
  # What it wrote, from its turns: the response holds only the text since
  # its last tool result.
  notes <- unlist(lapply(run_turns, function(turn) {
    if (!inherits(turn, "ellmer::AssistantTurn")) {
      return(NULL)
    }
    texts <- Filter(
      function(content) {
        inherits(content, "ellmer::ContentText") &&
          !inherits(content, "ellmer::ContentThinking")
      },
      turn@contents
    )
    trimws(vapply(texts, function(content) content@text, character(1)))
  }))
  notes <- notes[nzchar(notes)]
  written <- trimws(paste(response %||% "", collapse = ""))
  if (length(notes)) {
    # A response streamed after the last turn was stored is kept too.
    tail_text <- if (nzchar(written) && !written %in% notes) written
    written <- paste(c(notes, tail_text), collapse = "\n\n")
  }
  partial <- trimws(paste(state$wrap_up_partial %||% "", collapse = ""))
  if (!length(finished) && !nzchar(written) && !nzchar(partial)) {
    return(NULL)
  }

  name <- agent$agent_name
  ending <- state$ending
  header <- paste0(
    if (is_nonempty_string(name)) name else "The subagent",
    if (S7::S7_inherits(ending, RunEndingCutOff)) {
      paste0(
        " did not write its answer: the provider ended its response (",
        inspection_text(ending$finish_reason, 256L),
        ").",
        if (!is.null(ending$refusal)) {
          paste0(" It said: ", inspection_text(ending$refusal, 1024L))
        }
      )
    } else {
      " was stopped before it wrote its answer."
    },
    " What it had gathered, unsummarised:"
  )
  closing <- if (length(unfinished)) {
    paste0(
      "\n\nCalls that returned nothing (failed, refused or not finished): ",
      handback_clip(paste(unfinished, collapse = "; "), 2000L),
      "."
    )
  } else {
    ""
  }
  room <- budget - nchar(header) - nchar(closing)
  # What it wrote is short beside its results, and its own reading of them:
  # it comes first, with at most half the room.
  parts <- header
  wrote <- list(
    list("What it wrote as it worked:", written, TRUE),
    list("Its answer, cut off when it was stopped:", partial, FALSE)
  )
  for (section in wrote) {
    if (!nzchar(section[[2L]]) || room <= 0) {
      next
    }
    text <- handback_clip(
      section[[2L]],
      max(0L, floor(budget / 2) - (budget - room)),
      tail = section[[3L]]
    )
    block <- paste0("\n\n", section[[1L]], "\n", text)
    parts <- c(parts, block)
    room <- room - nchar(block)
  }

  if (length(finished)) {
    intro <- "\n\nResults of its tool calls, the latest first:"
    parts <- c(parts, intro)
    # Kept for the line naming the results left out.
    room <- room - nchar(intro) - 1100L
  }
  left_out <- character()
  for (index in seq_along(finished)) {
    content <- finished[[index]]
    label <- paste0(
      "\n\n[",
      index,
      "] ",
      handback_call_label(content@request),
      "\n"
    )
    marker_room <- 120L
    if (room - nchar(label) - marker_room < 200L) {
      left_out <- c(left_out, handback_call_label(content@request))
      next
    }
    read <- handback_result_text(
      agent,
      content,
      room - nchar(label) - marker_room
    )
    if (is.null(read$text)) {
      unfinished_text <- "[Its text could not be read back.]"
      parts <- c(parts, label, unfinished_text)
      room <- room - nchar(label) - nchar(unfinished_text)
      next
    }
    text <- read$text
    if (isTRUE(read$incomplete)) {
      text <- paste0(
        text,
        "\n[Incomplete: only the saved preview was available; ",
        "the full result could not be read back.]"
      )
    } else if (read$total > nchar(text)) {
      text <- paste0(
        text,
        "\n[Shortened here: the first ",
        nchar(text),
        " of ",
        format(read$total, scientific = FALSE),
        " characters.]"
      )
    }
    parts <- c(parts, label, text)
    room <- room - nchar(label) - nchar(text)
  }
  if (length(left_out)) {
    parts <- c(
      parts,
      paste0(
        "\n\nNot included, for lack of room: ",
        length(left_out),
        " earlier result",
        if (length(left_out) > 1L) "s",
        ": ",
        handback_clip(paste(left_out, collapse = "; "), 1000L),
        "."
      )
    )
  }
  substr(paste(c(parts, closing), collapse = ""), 1L, budget)
}
