# Offloaded tool results in the answer request a wrap-up leaves.
#
# A result larger than the context policy's `max_tool_result_bytes` reaches
# the model as a reference and a short preview of its beginning and end; the
# model reads the rest with `deputy_read_tool_result`. The answer request has
# no tools, so for that one request the run's offloaded results the model has
# not read in full are put back in place, as far as a bound allows, and the
# conversation gets its references back once the answer has come
# (limit_wrap_up_end()). Results are put back where they were, so each call
# still has exactly one result, and the turns keep their shape.

# Characters of offloaded results the answer request may carry: four results
# at the size the policy keeps out of the context, and at least four of the
# largest chunks `deputy_read_tool_result` returns, so a small policy does not
# leave less than reading would have given.
wrap_up_results_budget <- function(policy) {
  4 * max(policy$max_tool_result_bytes %||% 65536, 16384)
}

# The characters an offloaded result's reference already shows of it.
wrap_up_result_preview_chars <- function(reference_text) {
  start <- regexpr("\npreview:\n", reference_text, fixed = TRUE)
  end <- regexpr(
    "\nCall deputy_read_tool_result(",
    reference_text,
    fixed = TRUE
  )
  if (start < 0L || end < start) {
    return(0L)
  }
  preview <- substr(reference_text, start + 10L, end - 1L)
  marker <- "\n[preview truncated]"
  if (endsWith(preview, marker)) {
    preview <- substr(preview, 1L, nchar(preview) - nchar(marker))
  }
  nchar(preview, type = "chars")
}

# The IDs of offloaded results the conversation's `deputy_read_tool_result`
# calls read from the first character to the last.
wrap_up_results_read <- function(turns) {
  spans <- list()
  for (turn in turns) {
    for (content in turn@contents) {
      if (
        !inherits(content, "ellmer::ContentToolResult") ||
          !is.null(content@error) ||
          is.null(content@request) ||
          !identical(content@request@name, "deputy_read_tool_result")
      ) {
        next
      }
      value <- content@value
      if (!is.character(value) || length(value) != 1L || is.na(value)) {
        next
      }
      lines <- strsplit(substr(value, 1L, 1024L), "\n", fixed = TRUE)[[1L]]
      field <- function(name) {
        line <- lines[startsWith(lines, paste0(name, ": "))]
        if (length(line)) substring(line[[1L]], nchar(name) + 3L) else NA
      }
      id <- tryCatch(
        parse_tool_result_reference(field("reference")),
        error = function(error) NULL
      )
      span <- suppressWarnings(as.numeric(c(
        field("offset"),
        field("next_offset"),
        field("total_chars")
      )))
      if (is.null(id) || anyNA(span)) {
        next
      }
      spans[[id]] <- rbind(spans[[id]], span)
    }
  }
  read <- character()
  for (id in names(spans)) {
    span <- spans[[id]]
    span <- span[order(span[, 1L]), , drop = FALSE]
    covered <- 0
    for (row in seq_len(nrow(span))) {
      if (span[row, 1L] > covered) {
        break
      }
      covered <- max(covered, span[row, 2L])
    }
    if (covered >= max(span[, 3L])) {
      read <- c(read, id)
    }
  }
  read
}

wrap_up_result_text <- function(path, chars) {
  connection <- file(path, open = "rb")
  on.exit(close(connection), add = TRUE)
  text <- readChar(connection, nchars = chars, useBytes = FALSE)
  if (length(text)) text else ""
}

wrap_up_result_name <- function(content) {
  request <- on_request_view(content@request)
  name <- if (!is.null(request)) request@name else "a tool"
  id <- if (!is.null(request)) request@id else NULL
  paste0(
    "`",
    inspection_text(name, 128L),
    "`",
    if (is_nonempty_string(id)) {
      paste0(" (call ", inspection_text(id, 128L), ")")
    }
  )
}

# What of a tool result is kept outside the context: the whole result, which
# its reference stands in for, or a specialist's answer that a delegation's
# outcome gives in part beside a reference to the rest. Returns NULL, or the
# reference, the characters the model already has of it, and a function that
# puts text back in its place.
wrap_up_result_candidate <- function(content, agent = NULL) {
  found <- tool_result_reference_slot(content)
  if (!is.null(found$reference) && found$slot %in% c("value", "error")) {
    error <- identical(found$slot, "error")
    return(list(
      reference = found$reference,
      shown = wrap_up_result_preview_chars(
        if (error) content@error else content@value
      ),
      put = function(text, complete) {
        if (error) {
          content@error <- text
        } else {
          content@value <- text
        }
        content
      }
    ))
  }
  if (!is.null(found$reference) && identical(found$slot, "contents")) {
    items <- content@value
    last_index <- length(items)
    return(list(
      reference = found$reference,
      shown = wrap_up_result_preview_chars(items[[last_index]]@text),
      put = function(text, complete) {
        items[[last_index]] <- ellmer::ContentText(text)
        content@value <- items
        content
      }
    ))
  }
  wrap_up_delegation_answer(content, agent)
}

# Resolves a delegation record owned by `agent` (or its graph root when
# `agent` is a member of a delegation graph). Never trusts storage routes from
# tool-returned JSON.
wrap_up_delegation_record <- function(agent, delegation_id) {
  if (is.null(agent) || !is_nonempty_string(delegation_id)) {
    return(NULL)
  }
  private <- agent$.__enclos_env__$private
  record <- private$subagent_runs[[delegation_id]]
  if (!is.null(record)) {
    return(list(owner = agent, record = record))
  }
  tree <- private$.delegation_tree
  if (!is.null(tree)) {
    root <- delegation_tree_root(tree)
    if (!is.null(root)) {
      root_record <- root$.__enclos_env__$private$subagent_runs[[delegation_id]]
      if (
        !is.null(root_record) &&
          identical(root_record$parent_agent_id, agent$agent_id)
      ) {
        return(list(owner = root, record = root_record))
      }
    }
  }
  NULL
}

# A delegation outcome (delegation_tool_result_payload()) whose answer was cut
# to its first 8 KiB, with the reference to the whole answer authorized from
# the runtime's own delegation record.
wrap_up_delegation_answer <- function(content, agent = NULL) {
  value <- content@value
  if (
    is.null(agent) ||
      !is.null(content@error) ||
      !is.character(value) ||
      length(value) != 1L ||
      is.na(value) ||
      !startsWith(value, "{") ||
      nchar(value, type = "bytes") > 1048576L ||
      !grepl("\"answer_truncated\":true", value, fixed = TRUE)
  ) {
    return(NULL)
  }
  outcome <- tryCatch(
    jsonlite::fromJSON(value, simplifyVector = FALSE),
    error = function(error) NULL
  )
  if (
    !is.list(outcome) ||
      !isTRUE(outcome$runtime$answer_truncated) ||
      !is.character(outcome$answer) ||
      length(outcome$answer) != 1L ||
      !is_nonempty_string(outcome$runtime$delegation_id)
  ) {
    return(NULL)
  }
  matched <- wrap_up_delegation_record(agent, outcome$runtime$delegation_id)
  if (is.null(matched)) {
    return(NULL)
  }
  record <- matched$record
  request_id <- if (!is.null(content@request)) content@request@id else NULL
  if (
    is_nonempty_string(record$tool_call_id) &&
      is_nonempty_string(request_id) &&
      !identical(record$tool_call_id, request_id)
  ) {
    return(NULL)
  }
  stored <- Filter(
    function(ref) {
      is.list(ref) &&
        identical(ref$source, "delegation_answer") &&
        is_nonempty_string(ref$reference)
    },
    record$references %||% list()
  )
  if (!length(stored)) {
    return(NULL)
  }
  ref <- stored[[1L]]
  reported <- Filter(
    function(item) {
      is.list(item) &&
        identical(item$source, "delegation_answer") &&
        identical(item$reference, ref$reference)
    },
    outcome$references %||% list()
  )
  if (!length(reported)) {
    return(NULL)
  }
  storage <- lead_artifact_storage(matched$owner, record, ref)
  list(
    reference = ref$reference,
    policy = storage$policy,
    session_id = storage$session_id,
    shown = nchar(outcome$answer, type = "chars"),
    put = function(text, complete) {
      outcome$answer <- text
      outcome$runtime$answer_truncated <- !complete
      content@value <- delegation_json(outcome)
      content
    }
  )
}

# `turns` with this run's offloaded results the model has not read put back
# in place, the latest first, within `budget` characters. A result that does
# not fit is shortened to the room left when that shows more than its
# preview, and otherwise keeps its preview. Returns NULL when nothing is put
# back, or a list of the turns, what was swapped (to swap it back), the
# characters added, and a note saying which results are not whole.
wrap_up_full_results <- function(agent, state, turns, budget) {
  private <- agent$.__enclos_env__$private
  policy <- private$.context_policy
  first <- (state$turns_before %||% 0L) + 1L
  if (
    is.null(policy) ||
      !is.numeric(budget) ||
      is.na(budget) ||
      budget <= 0 ||
      length(turns) < first
  ) {
    return(NULL)
  }
  read <- wrap_up_results_read(turns)
  remaining <- floor(budget)
  swaps <- list()
  added <- character()
  short <- character()
  for (t in rev(seq(first, length(turns)))) {
    turn <- turns[[t]]
    if (!inherits(turn, "ellmer::UserTurn")) {
      next
    }
    for (k in rev(seq_along(turn@contents))) {
      content <- turn@contents[[k]]
      if (!inherits(content, "ellmer::ContentToolResult")) {
        next
      }
      # A result kept outside the context can itself be a delegation's
      # outcome whose answer was cut, so a second step reads that answer.
      current <- content
      for (step in 1:2) {
        candidate <- wrap_up_result_candidate(current, agent)
        if (is.null(candidate)) {
          break
        }
        id <- tryCatch(
          parse_tool_result_reference(candidate$reference),
          error = function(error) NULL
        )
        if (is.null(id) || id %in% read) {
          break
        }
        artifact <- tryCatch(
          read_tool_result_manifest(
            candidate$reference,
            candidate$policy %||% policy,
            candidate$session_id %||% private$.session_id
          ),
          error = function(error) NULL
        )
        total <- artifact$manifest$text_chars
        if (
          is.null(artifact) || !is.numeric(total) || total <= candidate$shown
        ) {
          break
        }
        take <- if (total <= remaining) {
          total
        } else if (remaining > candidate$shown) {
          remaining
        } else {
          0
        }
        text <- if (take > 0) {
          tryCatch(
            wrap_up_result_text(artifact$text_path, take),
            error = function(error) NULL
          )
        }
        if (is.null(text) || !nzchar(text)) {
          short <- c(
            short,
            paste0(wrap_up_result_name(content), ": only part of it")
          )
          break
        }
        take <- nchar(text, type = "chars")
        complete <- take >= total
        if (!complete) {
          short <- c(
            short,
            paste0(
              wrap_up_result_name(content),
              ": the first ",
              take,
              " of ",
              total,
              " characters"
            )
          )
          text <- paste0(
            text,
            "\n[Shortened for this answer: the first ",
            take,
            " of ",
            total,
            " characters of this result.]"
          )
        }
        current <- candidate$put(text, complete)
        remaining <- max(0, remaining - take)
        if (!complete) {
          break
        }
      }
      if (identical(current, content)) {
        next
      }
      turns[[t]]@contents[[k]] <- current
      swaps[[length(swaps) + 1L]] <- list(
        turn = t,
        index = k,
        original = content,
        expanded = current
      )
      added_text <- if (is.character(current@error)) {
        current@error
      } else if (is.character(current@value)) {
        current@value
      } else if (
        is.list(current@value) &&
          length(current@value) &&
          inherits(
            current@value[[length(current@value)]],
            "ellmer::ContentText"
          )
      ) {
        current@value[[length(current@value)]]@text
      }
      added <- c(added, added_text)
    }
  }
  if (!length(swaps)) {
    return(NULL)
  }
  note <- if (length(short)) {
    run_instruction(
      paste0(
        "Some tool results were too long to give you in full here: ",
        paste(short, collapse = "; "),
        "."
      ),
      "shortened_results"
    )
  }
  list(turns = turns, swaps = swaps, added = added, note = note)
}

# Puts the references back in the turns the answer request left, where the
# contents are still the ones put in place for it.
wrap_up_results_restore <- function(chat, swaps) {
  if (!length(swaps)) {
    return(invisible(FALSE))
  }
  turns <- chat$get_turns()
  changed <- FALSE
  for (swap in swaps) {
    if (
      swap$turn <= length(turns) &&
        swap$index <= length(turns[[swap$turn]]@contents) &&
        identical(turns[[swap$turn]]@contents[[swap$index]], swap$expanded)
    ) {
      turns[[swap$turn]]@contents[[swap$index]] <- swap$original
      changed <- TRUE
    }
  }
  if (changed) {
    chat$set_turns(turns)
  }
  invisible(changed)
}
