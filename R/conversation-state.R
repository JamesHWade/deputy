# Internal conversation state.  The Chat is deliberately not retained here:
# callers pass the current Chat to every operation, which keeps this object
# usable when a run moves between provider Chats.

# Deputy used to keep the summary in the system prompt, and sessions saved then
# still have it there. Returns the prompt around it and the summary, or NULL.
conversation_state_prompt_parts <- function(prompt) {
  if (
    !is.character(prompt) ||
      length(prompt) != 1L ||
      is.na(prompt)
  ) {
    return(NULL)
  }

  start_pattern <- paste0(
    "\\n\\n<!-- deputy-compaction-summary:v1 chars=([0-9]+) ",
    "sha256=([a-f0-9]{64}) -->\\n",
    "## Previous Conversation Summary\\n"
  )
  start <- regexec(start_pattern, prompt, perl = TRUE)[[1L]]
  captured <- regmatches(prompt, list(start))[[1L]]
  if (length(captured) != 3L) {
    return(NULL)
  }

  summary_chars <- suppressWarnings(as.numeric(captured[[2L]]))
  if (
    length(summary_chars) != 1L ||
      is.na(summary_chars) ||
      !is.finite(summary_chars) ||
      summary_chars < 0 ||
      summary_chars != floor(summary_chars)
  ) {
    return(NULL)
  }

  summary_start <- start[[1L]] + attr(start, "match.length")[[1L]]
  summary_end <- summary_start + summary_chars - 1
  summary <- if (summary_chars == 0) {
    ""
  } else {
    substr(prompt, summary_start, summary_end)
  }
  if (
    !identical(
      digest::digest(summary, algo = "sha256", serialize = FALSE),
      captured[[3L]]
    )
  ) {
    return(NULL)
  }

  end_marker <- paste0(
    "\n\n## End Previous Conversation Summary\n",
    "<!-- deputy-compaction-summary:v1:end -->"
  )
  end_start <- summary_start + summary_chars
  end_end <- end_start + nchar(end_marker, type = "chars") - 1
  if (!identical(substr(prompt, end_start, end_end), end_marker)) {
    return(NULL)
  }

  before <- substr(prompt, 1L, start[[1L]] - 1L)
  after_start <- end_end + 1L
  after <- if (after_start > nchar(prompt)) {
    ""
  } else {
    substr(prompt, after_start, nchar(prompt))
  }
  list(before = before, summary = summary, after = after)
}

# Internal helpers for the conversation state representation.  They do not
# retain a Chat or an Agent.
cleared_result_key <- function(turn, content) {
  paste0(turn, ":", content)
}

restore_cleared_tool_results <- function(
  turns,
  originals,
  positions = seq_along(turns)
) {
  if (length(originals) == 0L) {
    return(turns)
  }
  for (i in seq_along(turns)) {
    if (is.na(positions[[i]])) {
      next
    }
    contents <- turns[[i]]@contents
    changed <- FALSE
    for (j in seq_along(contents)) {
      entry <- originals[[cleared_result_key(positions[[i]], j)]]
      content <- contents[[j]]
      if (
        !is.null(entry) &&
          S7::S7_inherits(content, ellmer::ContentToolResult) &&
          identical(content@value, entry$marker) &&
          is.null(content@error)
      ) {
        contents[[j]] <- entry$content
        changed <- TRUE
      }
    }
    if (changed) {
      turns[[i]]@contents <- contents
    }
  }
  turns
}

# Saved as positions and markers plus one user turn holding the originals in
# the same order, so the originals share the turn serializers.
cleared_tool_results_turns <- function(originals) {
  if (length(originals) == 0L) {
    return(list())
  }
  list(
    keys = names(originals),
    markers = vapply(
      originals,
      function(x) x$marker,
      character(1),
      USE.NAMES = FALSE
    ),
    turns = portable_session_turns(list(ellmer::UserTurn(
      contents = unname(lapply(originals, function(x) x$content))
    )))
  )
}

# Older schema 3 snapshots have no field, which means nothing was cleared.
cleared_tool_results_from_turns <- function(saved) {
  if (is.null(saved) || length(saved) == 0L) {
    return(list())
  }
  keys <- saved$keys
  markers <- saved$markers
  turns <- saved$turns
  if (
    !is.character(keys) ||
      !is.character(markers) ||
      length(keys) != length(markers) ||
      anyDuplicated(keys) ||
      !is.list(turns) ||
      length(turns) != 1L ||
      !S7::S7_inherits(turns[[1L]], ellmer::UserTurn)
  ) {
    cli_abort("Expected positions, markers and one user turn.")
  }
  contents <- turns[[1L]]@contents
  if (
    length(contents) != length(keys) ||
      !all(vapply(
        contents,
        function(x) S7::S7_inherits(x, ellmer::ContentToolResult),
        logical(1)
      ))
  ) {
    cli_abort("Expected one tool result per saved position.")
  }
  stats::setNames(
    Map(
      function(marker, content) {
        list(marker = marker, content = content)
      },
      markers,
      contents
    ),
    keys
  )
}

# Microcompact originals and signed thinking are keyed by the position in the
# complete conversation. `kept` lists the context turns that remain after some
# were dropped, and `offset` is the position before the first of them.
remap_positions <- function(positions, kept, offset) {
  context <- positions > offset
  positions[context] <- offset + match(positions[context] - offset, kept)
  positions
}

remap_cleared_tool_results <- function(originals, kept, offset) {
  if (length(originals) == 0L) {
    return(originals)
  }
  parts <- strsplit(names(originals), ":", fixed = TRUE)
  turn <- as.integer(vapply(parts, `[[`, character(1), 1L))
  content <- vapply(parts, `[[`, character(1), 2L)
  turn <- remap_positions(turn, kept, offset)
  keep <- !is.na(turn)
  originals <- originals[keep]
  names(originals) <- cleared_result_key(turn[keep], content[keep])
  originals
}

remap_signed_thinking <- function(thinking, kept, offset) {
  position <- remap_positions(as.integer(names(thinking)), kept, offset)
  names(thinking) <- position
  thinking[!is.na(position)]
}

# Saved as one assistant turn per position, so the thinking shares the turn
# serializers.
signed_thinking_turns <- function(thinking) {
  if (!length(thinking)) {
    return(NULL)
  }
  list(
    positions = as.integer(names(thinking)),
    at = unname(lapply(thinking, function(entry) entry$at)),
    turns = unname(lapply(thinking, function(entry) {
      ellmer::AssistantTurn(contents = entry$contents)
    }))
  )
}

# Sessions saved before compaction took thinking out have no field.
signed_thinking_from_turns <- function(saved) {
  if (is.null(saved)) {
    return(list())
  }
  turns <- saved$turns
  valid <- is.numeric(saved$positions) &&
    !anyNA(saved$positions) &&
    is.list(saved$at) &&
    conversation_state_valid_turns(turns) &&
    length(turns) == length(saved$positions) &&
    length(turns) == length(saved$at) &&
    all(mapply(
      function(at, turn) {
        is.numeric(at) && length(at) > 0L && length(at) == length(turn@contents)
      },
      saved$at,
      turns
    ))
  if (!valid) {
    cli_abort("Expected the thinking of one turn per saved position.")
  }
  stats::setNames(
    Map(
      function(at, turn) list(at = as.integer(at), contents = turn@contents),
      saved$at,
      turns
    ),
    saved$positions
  )
}

# The complete conversation of a saved session: the message that holds the
# summary is not part of it.
snapshot_transcript <- function(snapshot) {
  turns <- snapshot$turns
  if (
    !is.null(snapshot$compaction_summary) &&
      length(turns) &&
      is_compaction_head(turns[[1L]])
  ) {
    turns <- turns[-1L]
  }
  c(snapshot$compacted_turns, turns)
}

# A session saved when the summary was in the system prompt, as compaction
# leaves a conversation now. The complete conversation is the same.
move_summary_from_prompt <- function(prepared) {
  parts <- conversation_state_prompt_parts(prepared$system_prompt)
  if (!is.null(parts) && identical(parts$summary, prepared$summary)) {
    prompt <- paste0(parts$before, parts$after)
    prepared["system_prompt"] <- list(if (nzchar(prompt)) prompt)
  }
  turns <- c(prepared$retained_turns, prepared$turns)
  replies <- which(vapply(
    turns,
    inherits,
    logical(1),
    what = "ellmer::AssistantTurn"
  ))
  first <- compaction_cut_keeping(turns, length(prepared$turns)) %||%
    c(replies, length(turns) + 1L)[[1L]]
  removed <- utils::head(turns, first - 1L)
  prepared$retained_turns <- portable_session_turns(removed)
  prepared$turns <- utils::tail(turns, length(turns) - length(removed))
  prepared$head <- compaction_head(
    prepared$summary,
    latest_request(removed),
    removed = removed,
    kept = prepared$turns
  )
  prepared
}

conversation_state_valid_turns <- function(value) {
  is.list(value) &&
    all(vapply(
      value,
      function(turn) {
        S7::S7_inherits(turn, ellmer::UserTurn) ||
          S7::S7_inherits(turn, ellmer::AssistantTurn)
      },
      logical(1)
    ))
}

# Map the conversation part of a session-shaped value while retaining all
# control-plane and session fields. `context` maps the current turns;
# `retained` maps compacted turns, and the turns that hold cleared results and
# signed thinking. The mappers are functions so approval replay can attach the
# current tool set.
map_conversation_snapshot <- function(
  snapshot,
  context,
  retained = context
) {
  if (!is.list(snapshot)) {
    cli::cli_abort("snapshot must be a named list.")
  }
  if (!is.function(context) || !is.function(retained)) {
    cli::cli_abort("context and retained must be mapping functions.")
  }
  mapped <- snapshot
  mapped$turns <- context(mapped$turns)
  mapped$compacted_turns <- retained(mapped$compacted_turns)
  for (field in c("cleared_tool_results", "signed_thinking")) {
    if (is.list(mapped[[field]]) && "turns" %in% names(mapped[[field]])) {
      mapped[[field]]$turns <- retained(mapped[[field]]$turns)
    }
  }
  mapped
}

ConversationState <- R6::R6Class(
  "ConversationState",

  public = list(
    # The complete conversation: what compaction removed, then the context
    # without the message that holds the summary, each result and thinking
    # block as it was.
    transcript = function(chat) {
      turns <- chat$get_turns()
      turns <- c(
        private$.retained_turns,
        utils::tail(turns, length(turns) - private$heads(turns))
      )
      restore_cleared_tool_results(
        restore_signed_thinking(turns, private$.thinking),
        private$.originals
      )
    },

    # What to add to the index of a context turn for its position in the
    # complete conversation.
    position_offset = function(chat) {
      length(private$.retained_turns) - private$heads(chat$get_turns())
    },

    last_turn = function(chat, role = c("assistant", "user", "system")) {
      role <- match.arg(role)
      if (identical(role, "system")) {
        turn <- chat$last_turn(role = "system")
        return(if (!is.null(turn)) list(turn = turn, position = NA_integer_))
      }
      turns <- self$transcript(chat)
      position <- which(vapply(
        turns,
        function(turn) identical(turn@role, role),
        logical(1)
      ))
      if (!length(position)) {
        return(NULL)
      }
      position <- max(position)
      list(turn = turns[[position]], position = position)
    },

    retained_turns = function() {
      private$.retained_turns
    },

    summary = function() {
      private$.summary
    },

    snapshot = function(chat) {
      snapshot <- list(
        turns = portable_session_turns(chat$get_turns()),
        compacted_turns = portable_session_turns(private$.retained_turns),
        cleared_tool_results = cleared_tool_results_turns(private$.originals),
        system_prompt = chat$get_system_prompt(),
        compaction_summary = private$.summary
      )
      # Only a conversation that compaction took thinking out of has this.
      snapshot$signed_thinking <- signed_thinking_turns(private$.thinking)
      snapshot
    },

    # Puts notes in place of uploads the Chat can no longer open, in the turns
    # compaction set aside. Hosts take turns from there too, for a fork or to
    # go back to an earlier message.
    replace_retained_uploads = function() {
      private$.retained_turns <- replace_uploads(private$.retained_turns)
      invisible(NULL)
    },

    replace = function(chat, turns) {
      private$transaction(
        chat,
        turns = turns,
        commit = function() {
          private$.retained_turns <- list()
          private$.originals <- list()
          private$.thinking <- list()
          private$.summary <- NULL
        }
      )
      invisible(NULL)
    },

    set_prompt = function(chat, value) {
      private$transaction(chat, prompt = value)
      invisible(NULL)
    },

    microcompact = function(
      chat,
      keep_last = 2L,
      keep_tools = character(),
      marker = "[Old tool result cleared to save context.]"
    ) {
      if (
        !is.numeric(keep_last) ||
          length(keep_last) != 1L ||
          is.na(keep_last) ||
          keep_last < 0 ||
          (is.finite(keep_last) && keep_last != floor(keep_last))
      ) {
        cli::cli_abort(
          "{.arg keep_last} must be a whole number of turns, 0 or more."
        )
      }
      if (!is.character(keep_tools) || anyNA(keep_tools)) {
        cli::cli_abort("{.arg keep_tools} must be a character vector.")
      }
      if (!is_nonempty_string(marker)) {
        cli::cli_abort("{.arg marker} must be one non-empty string.")
      }

      turns <- chat$get_turns()
      upto <- if (keep_last >= length(turns)) {
        0L
      } else {
        length(turns) - as.integer(keep_last)
      }
      offset <- self$position_offset(chat)
      originals <- private$.originals
      cleared <- 0L
      if (upto > 0L) {
        for (i in seq_len(upto)) {
          contents <- turns[[i]]@contents
          changed <- FALSE
          for (j in seq_along(contents)) {
            content <- contents[[j]]
            if (!S7::S7_inherits(content, ellmer::ContentToolResult)) {
              next
            }
            name <- tryCatch(
              on_request_view_past(content@request, chat$get_tools())@name,
              error = function(e) NULL
            )
            if (!is.null(name) && name %in% keep_tools) {
              next
            }
            key <- cleared_result_key(offset + i, j)
            # Already cleared: retain the first original and marker.
            if (!is.null(originals[[key]])) {
              next
            }
            originals[[key]] <- list(marker = marker, content = content)
            content@value <- marker
            content@error <- NULL
            contents[[j]] <- content
            changed <- TRUE
            cleared <- cleared + 1L
          }
          if (changed) {
            turns[[i]]@contents <- contents
          }
        }
      }

      if (cleared > 0L) {
        private$transaction(
          chat,
          turns = turns,
          commit = function() {
            private$.originals <- originals
          }
        )
      }
      list(cleared = as.integer(cleared))
    },

    # `first` is the first context turn to keep, or NULL to remove none.
    prepare_compaction = function(chat, first) {
      turns <- chat$get_turns()
      removed <- if (is.null(first)) 0L else first - 1L
      list(
        # A weak reference, so a plan held across an async summary doesn't
        # keep a replaced Chat alive. Only environments (R6 Chats) can be
        # weakly referenced.
        chat_ref = if (is.environment(chat)) rlang::new_weakref(chat) else chat,
        system_prompt = chat$get_system_prompt(),
        previous_summary = private$.summary,
        heads = if (removed) private$heads(turns) else 0L,
        turns = turns,
        turns_to_compact = utils::head(turns, removed),
        turns_to_keep = utils::tail(turns, length(turns) - removed)
      )
    },

    # An automatic plan is installed only if the conversation it was
    # prepared from is unchanged.
    check_plan = function(chat, plan) {
      if (!isTRUE(plan$automatic)) {
        return(invisible(NULL))
      }
      planned <- plan$chat_ref
      if (rlang::is_weakref(planned)) {
        planned <- rlang::wref_key(planned)
      }
      if (
        is.null(planned) ||
          !identical(chat, planned) ||
          !identical(chat$get_turns(), plan$turns) ||
          !identical(chat$get_system_prompt(), plan$system_prompt) ||
          !identical(private$.summary, plan$previous_summary)
      ) {
        abort_deputy(
          "Conversation changed while compaction was preparing its replacement.",
          class = c("compaction_conflict", "compaction_error")
        )
      }
      invisible(NULL)
    },

    compact = function(chat, plan, summary, install = NULL) {
      if (!is.null(install) && !is.function(install)) {
        cli::cli_abort("{.arg install} must be a function or NULL.")
      }
      self$check_plan(chat, plan)

      summary <- paste(as.character(summary), collapse = "\n")
      removed <- plan$turns_to_compact
      retained <- c(
        private$.retained_turns,
        # The message that held the last summary is not part of the
        # conversation. The request it carried is in the retained turns.
        portable_session_turns(utils::tail(
          removed,
          length(removed) - plan$heads
        ))
      )
      context <- private$compacted_context(
        chat,
        head = compaction_head(
          summary,
          latest_request(removed),
          removed = retained,
          kept = plan$turns_to_keep
        ),
        kept = plan$turns_to_keep,
        offset = length(retained)
      )
      private$transaction(
        chat,
        turns = context$turns,
        callback = install,
        commit = function() {
          private$.retained_turns <- retained
          private$.thinking[names(context$thinking)] <- context$thinking
          private$.summary <- summary
        }
      )
      invisible(NULL)
    },

    prepare_restore = function(snapshot, source = NULL) {
      fail <- function(message, parent = NULL) {
        abort_session_load(message, path = source, parent = parent)
      }
      if (!is.list(snapshot)) {
        fail("Invalid session file - expected a named list")
      }
      required <- c(
        "turns",
        "compacted_turns",
        "system_prompt",
        "compaction_summary"
      )
      missing <- setdiff(required, names(snapshot))
      if (length(missing)) {
        fail(c(
          "Invalid session file - missing required fields",
          "x" = "Missing: {.val {missing}}"
        ))
      }
      if (!is.list(snapshot$turns)) {
        fail(
          "Invalid session file - turns must be a list"
        )
      }
      if (!conversation_state_valid_turns(snapshot$compacted_turns)) {
        fail(
          "Invalid session file - compacted_turns must be a list of conversation turns"
        )
      }
      if (
        !is.null(snapshot$system_prompt) &&
          (!is.character(snapshot$system_prompt) ||
            length(snapshot$system_prompt) != 1L ||
            is.na(snapshot$system_prompt))
      ) {
        fail("Invalid session file - system_prompt must be one string or NULL")
      }
      if (
        !is.null(snapshot$compaction_summary) &&
          (!is.character(snapshot$compaction_summary) ||
            length(snapshot$compaction_summary) != 1L ||
            is.na(snapshot$compaction_summary))
      ) {
        fail(
          "Invalid session file - compaction_summary must be one string or NULL"
        )
      }

      read_saved <- function(field, read, what) {
        tryCatch(
          read(snapshot[[field]]),
          error = function(error) {
            fail(
              c(
                cli_escape(
                  paste0("Invalid session file - ", what, " is malformed")
                ),
                "x" = cli_escape(conditionMessage(error))
              ),
              parent = error
            )
          }
        )
      }
      prepared <- list(
        turns = snapshot$turns,
        system_prompt = snapshot$system_prompt,
        retained_turns = portable_session_turns(snapshot$compacted_turns),
        originals = read_saved(
          "cleared_tool_results",
          cleared_tool_results_from_turns,
          "the record of cleared tool results"
        ),
        thinking = read_saved(
          "signed_thinking",
          signed_thinking_from_turns,
          "the record of the model's thinking"
        ),
        summary = snapshot$compaction_summary
      )
      if (
        !is.null(prepared$summary) &&
          conversation_state_valid_turns(prepared$turns) &&
          !(length(prepared$turns) && is_compaction_head(prepared$turns[[1L]]))
      ) {
        prepared <- move_summary_from_prompt(prepared)
      }
      prepared
    },

    restore = function(chat, prepared, install = NULL) {
      if (!is.null(install) && !is.function(install)) {
        cli::cli_abort("{.arg install} must be a function or NULL.")
      }
      context <- if (is.null(prepared$head)) {
        list(turns = prepared$turns, thinking = prepared$thinking)
      } else {
        private$compacted_context(
          chat,
          head = prepared$head,
          kept = prepared$turns,
          offset = length(prepared$retained_turns)
        )
      }
      private$transaction(
        chat,
        turns = context$turns,
        prompt = prepared$system_prompt,
        callback = install,
        commit = function() {
          private$.retained_turns <- prepared$retained_turns %||% list()
          private$.originals <- prepared$originals %||% list()
          private$.thinking <- context$thinking %||% list()
          private$.summary <- prepared$summary
        }
      )
      invisible(NULL)
    },

    # Takes signed thinking out of the context for one request, until
    # return_thinking(). The complete conversation still has it.
    set_thinking_aside = function(chat) {
      turns <- chat$get_turns()
      signed <- remove_signed_thinking(turns)
      thinking <- signed$removed
      names(thinking) <- as.integer(names(thinking)) +
        self$position_offset(chat)
      private$transaction(
        chat,
        turns = signed$turns,
        commit = function() {
          private$.thinking[names(thinking)] <- thinking
          private$.aside <- list(
            positions = names(thinking),
            turns = length(turns)
          )
        }
      )
      invisible(NULL)
    },

    # Puts it back. Thinking in the turns added since was signed without it, so
    # it goes.
    return_thinking = function(chat) {
      aside <- private$.aside
      if (is.null(aside)) {
        return(invisible(NULL))
      }
      thinking <- private$.thinking[aside$positions]
      names(thinking) <- as.integer(aside$positions) -
        self$position_offset(chat)
      turns <- chat$get_turns()
      added <- seq_along(turns) > aside$turns
      turns[added] <- remove_signed_thinking(turns[added])$turns
      private$transaction(
        chat,
        turns = restore_signed_thinking(turns, thinking),
        commit = function() {
          private$.thinking[aside$positions] <- NULL
        }
      )
      invisible(NULL)
    },

    # `kept` lists the turns of the previous context that `chat` still has.
    remap_context = function(chat, kept) {
      offset <- self$position_offset(chat)
      private$.originals <- remap_cleared_tool_results(
        private$.originals,
        kept,
        offset
      )
      private$.thinking <- remap_signed_thinking(
        private$.thinking,
        kept,
        offset
      )
      invisible(NULL)
    }
  ),

  private = list(
    .retained_turns = list(),
    .originals = list(),
    .thinking = list(),
    # What set_thinking_aside() took, until it is back or the context changes.
    .aside = NULL,
    .summary = NULL,

    # How many messages at the start of `turns` hold the summary: one after a
    # compaction, otherwise none.
    heads = function(turns) {
      as.integer(
        !is.null(private$.summary) &&
          length(turns) > 0L &&
          is_compaction_head(turns[[1L]])
      )
    },

    # The context a compaction leaves, and the signed thinking that can't stay
    # in it, keyed by position in the complete conversation. `offset` is the
    # number of turns before `kept` there.
    compacted_context = function(chat, head, kept, offset) {
      provider <- tryCatch(chat$get_provider(), error = function(error) NULL)
      thinking <- list()
      if (signs_thinking(provider)) {
        signed <- remove_signed_thinking(kept)
        kept <- signed$turns
        thinking <- signed$removed
        names(thinking) <- as.integer(names(thinking)) + offset
      }
      list(turns = c(list(head), kept), thinking = thinking)
    },

    transaction = function(
      chat,
      turns = NULL,
      prompt = NULL,
      callback = NULL,
      commit = function() invisible(NULL)
    ) {
      has_turns <- !missing(turns)
      has_prompt <- !missing(prompt)
      previous_turns <- chat$get_turns()
      previous_prompt <- chat$get_system_prompt()

      failure <- tryCatch(
        {
          if (has_turns) {
            chat$set_turns(turns)
          }
          if (has_prompt) {
            chat$set_system_prompt(prompt)
          }
          if (!is.null(callback)) {
            callback()
          }
          private$.aside <- NULL
          commit()
          NULL
        },
        error = function(error) error
      )
      if (!is.null(failure)) {
        # The setters can fail after partially changing a Chat. Restore both
        # fields best-effort, then surface the original condition.
        try(chat$set_turns(previous_turns), silent = TRUE)
        try(chat$set_system_prompt(previous_prompt), silent = TRUE)
        rlang::cnd_signal(failure)
      }
      invisible(NULL)
    }
  )
)
