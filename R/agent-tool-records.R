# Normalize an optional provider tool call ID to a length-1 non-empty string or NULL.
normalize_provider_tool_call_id <- function(id) {
  if (
    is.null(id) ||
      length(id) != 1L ||
      is.na(id) ||
      !nzchar(as.character(id))
  ) {
    NULL
  } else {
    as.character(id)
  }
}

# Whether a tool call record matches a call by provider ID, tool name, and
# optionally its full request key (id, name, arguments).
tool_record_matches_call <- function(
  record,
  provider_id,
  tool_name,
  request_key = NULL,
  exact_key = TRUE
) {
  if (
    !identical(record$provider_tool_call_id, provider_id) ||
      !identical(record$tool_name, tool_name)
  ) {
    return(FALSE)
  }
  if (
    isTRUE(exact_key) &&
      !is.null(request_key) &&
      !is.null(record$request_key)
  ) {
    return(identical(record$request_key, request_key))
  }
  TRUE
}

# 1-based position of `extracted` among the ContentToolRequests in the latest
# assistant reply, skipping positions already claimed in `round`.
tool_request_reply_position <- function(private, extracted, round) {
  if (!is.null(extracted$parent_tool_call_id)) {
    return(NA_integer_)
  }
  turns <- tryCatch(private$.chat$get_turns(), error = function(e) list())
  if (!length(turns)) {
    return(NA_integer_)
  }
  last <- turns[[length(turns)]]
  if (!inherits(last, "ellmer::AssistantTurn")) {
    return(NA_integer_)
  }
  tools <- tryCatch(private$.chat$get_tools(), error = function(e) list())
  requests <- Filter(
    function(content) inherits(content, "ellmer::ContentToolRequest"),
    last@contents
  )
  if (!length(requests)) {
    return(NA_integer_)
  }
  claimed <- unlist(lapply(private$tool_call_records, function(record) {
    if (
      identical(record$request_number, round) &&
        !is.na(record$reply_position %||% NA_integer_)
    ) {
      record$reply_position
    }
  }))
  provider_id <- normalize_provider_tool_call_id(
    extracted$provider_tool_call_id
  )
  tool_name <- as.character((extracted$tool_name %||% "unknown")[[1L]])
  request_key <- extracted$request_key
  viewed <- lapply(requests, on_request_view, tools = tools)

  find_pos <- function(exact_key) {
    for (pos in seq_along(viewed)) {
      if (pos %in% claimed) {
        next
      }
      req <- viewed[[pos]]
      req_id <- normalize_provider_tool_call_id(
        tryCatch(req@id, error = function(e) NULL)
      )
      req_name <- tryCatch(req@name, error = function(e) "unknown")
      if (!identical(req_id, provider_id) || !identical(req_name, tool_name)) {
        next
      }
      if (isTRUE(exact_key) && !is.null(request_key)) {
        if (!identical(tool_request_key(req), request_key)) {
          next
        }
      }
      return(as.integer(pos))
    }
    NA_integer_
  }

  pos <- find_pos(exact_key = TRUE)
  if (is.na(pos)) {
    pos <- find_pos(exact_key = FALSE)
  }
  pos
}

# Internal R6 methods for agent tool records.
# R6 binds these methods to the same self/private environments as the facade.
deputy_agent_tool_records_methods <- function(self = NULL, private = NULL) {
  list(
    tool_call_record = function(extracted, phase, from_stream = FALSE) {
      phase <- match.arg(phase, c("start", "request", "result", "end"))
      tool_name <- extracted$tool_name %||% "unknown"
      tool_name <- as.character(tool_name[[1L]])
      provider_tool_call_id <- normalize_provider_tool_call_id(
        extracted$provider_tool_call_id
      )
      request_key <- extracted$request_key
      round <- private$current_run_state$request_number %||% 0L

      records <- private$tool_call_records
      find_match <- function(predicate, exact_key = TRUE) {
        if (!length(records)) {
          return(NULL)
        }
        matches <- which(vapply(
          records,
          function(record) {
            predicate(record) &&
              tool_record_matches_call(
                record,
                provider_tool_call_id,
                tool_name,
                request_key = request_key,
                exact_key = exact_key
              )
          },
          logical(1)
        ))
        if (length(matches) > 0L) matches[[1L]] else NULL
      }

      index <- if (identical(phase, "start") && isTRUE(from_stream)) {
        # A stream chunk can arrive after handle_tool_request() already ran
        # and even after a synchronous denial closed the record (#357).
        # Match by current round and !stream_start_seen rather than !end_seen.
        pred <- function(record) {
          identical(record$request_number, round) &&
            !isTRUE(record$stream_start_seen)
        }
        find_match(pred, exact_key = TRUE) %||%
          find_match(pred, exact_key = FALSE)
      } else if (identical(phase, "start")) {
        pred <- function(record) {
          !isTRUE(record$start_seen) && !isTRUE(record$end_seen)
        }
        find_match(pred, exact_key = TRUE) %||%
          find_match(pred, exact_key = FALSE)
      } else if (identical(phase, "request")) {
        # Match only a record opened earlier in this round by a stream start
        # chunk (sequential order). Parallel calls sharing a provider ID each
        # open their own record (#382).
        pred <- function(record) {
          identical(record$request_number, round) &&
            !isTRUE(record$request_seen) &&
            !isTRUE(record$end_seen)
        }
        find_match(pred, exact_key = TRUE) %||%
          if (is.null(request_key)) {
            find_match(pred, exact_key = FALSE)
          } else {
            find_match(
              function(record) pred(record) && is.null(record$request_key),
              exact_key = FALSE
            )
          }
      } else if (identical(phase, "result")) {
        pred_round_req <- function(record) {
          identical(record$request_number, round) &&
            isTRUE(record$request_seen) &&
            !isTRUE(record$result_seen) &&
            !isTRUE(record$end_seen)
        }
        pred_open <- function(record) {
          !isTRUE(record$result_seen) && !isTRUE(record$end_seen)
        }
        find_match(pred_round_req, exact_key = TRUE) %||%
          find_match(pred_open, exact_key = TRUE) %||%
          find_match(pred_open, exact_key = FALSE)
      } else {
        pred_end <- function(record) !isTRUE(record$end_seen)
        find_match(pred_end, exact_key = TRUE) %||%
          find_match(pred_end, exact_key = FALSE)
      }

      if (is.null(index)) {
        if (is.null(provider_tool_call_id)) {
          ambiguous <- any(vapply(
            records,
            function(record) {
              is.null(record$provider_tool_call_id) &&
                identical(record$tool_name, tool_name) &&
                !isTRUE(record$end_seen)
            },
            logical(1)
          ))
          if (isTRUE(ambiguous)) {
            cli_abort(
              c(
                "Cannot correlate concurrent tool calls without provider IDs.",
                "i" = paste0(
                  "The provider must supply a non-empty tool request ID for ",
                  "concurrent calls to the same tool."
                )
              ),
              class = c(
                "deputy_tool_correlation_error",
                "deputy_error"
              )
            )
          }
        }
        # In approval continuations, cross-turn provider ID reuse must reach
        # approval_request_check(); within the same reply batch, repeated
        # provider IDs (as with chat_google_vertex()) still get distinct IDs.
        scope_records <- if (is.null(private$.approval_dir)) {
          records
        } else {
          Filter(
            function(r) identical(r$request_number, round),
            records
          )
        }
        used_ids <- vapply(
          scope_records,
          function(r) r$tool_call_id,
          character(1)
        )
        resuming_id <- private$.approval_resuming_tool_call_id
        tool_call_id <- if (
          is_nonempty_string(resuming_id) && !resuming_id %in% used_ids
        ) {
          resuming_id
        } else if (
          !is.null(provider_tool_call_id) &&
            !provider_tool_call_id %in% used_ids
        ) {
          provider_tool_call_id
        } else {
          new_deputy_id("tool_")
        }
        index <- length(records) + 1L
        records[[index]] <- list(
          tool_call_id = tool_call_id,
          provider_tool_call_id = provider_tool_call_id,
          tool_name = tool_name,
          request_key = request_key,
          # The model request whose reply asked for it, and its position there.
          request_number = round,
          reply_position = tool_request_reply_position(
            private,
            extracted,
            round
          ),
          parent_tool_call_id = extracted$parent_tool_call_id %||% NULL,
          r_session_execution_id = extracted$r_session_execution_id %||% NULL,
          r_session_generation = extracted$r_session_generation %||% NULL,
          delegation_id = if (
            identical(tool_name, "delegate_to_agent") ||
              composition_tool_delegates(private$.chat$get_tools()[[
                tool_name
              ]])
          ) {
            new_deputy_id("delegation_")
          } else {
            NULL
          },
          delegation_queued = FALSE,
          execution_started = FALSE,
          start_seen = FALSE,
          stream_start_seen = FALSE,
          request_seen = FALSE,
          result_seen = FALSE,
          end_seen = FALSE
        )
      }

      record <- records[[index]]
      if (is.null(record$request_key) && !is.null(request_key)) {
        record$request_key <- request_key
      }
      for (field in c(
        "called_through",
        "parent_tool_call_id",
        "r_session_execution_id",
        "r_session_generation"
      )) {
        if (!is.null(extracted[[field]])) {
          record[[field]] <- extracted[[field]]
        }
      }
      phase_seen_before <- isTRUE(record[[paste0(phase, "_seen")]])
      record[[paste0(phase, "_seen")]] <- TRUE
      if (identical(phase, "start") && isTRUE(from_stream)) {
        record$stream_start_seen <- TRUE
      }
      records[[index]] <- record
      private$tool_call_records <- records
      record$record_index <- index
      record$phase_seen_before <- phase_seen_before
      record
    },

    # Find the unique Deputy tool_call_id of the next unstarted record matching
    # the active ellmer tool request, so parallel calls sharing a provider ID
    # do not collide on execution state.
    record_id_for_execution = function(
      tool_name,
      request = NULL,
      fallback_id = NULL
    ) {
      records <- private$tool_call_records
      if (!length(records)) {
        return(fallback_id)
      }
      provider_id <- if (inherits(request, "ellmer::ContentToolRequest")) {
        normalize_provider_tool_call_id(
          tryCatch(request@id, error = function(e) NULL)
        )
      } else {
        normalize_provider_tool_call_id(fallback_id)
      }
      request_key <- if (inherits(request, "ellmer::ContentToolRequest")) {
        tool_request_key(request)
      }
      find_waiting <- function(exact_key) {
        for (record in records) {
          if (
            isTRUE(record$request_seen) &&
              !isTRUE(record$result_seen) &&
              !isTRUE(record$execution_started) &&
              tool_record_matches_call(
                record,
                provider_id,
                tool_name,
                request_key = request_key,
                exact_key = exact_key
              )
          ) {
            return(record$tool_call_id)
          }
        }
        NULL
      }
      find_waiting(exact_key = TRUE) %||%
        find_waiting(exact_key = FALSE) %||%
        fallback_id
    },

    # Unique Deputy tool_call_id of the currently executing call matching an
    # active request (for delegate_to_agent claiming its own queued delegation).
    running_tool_call_id = function(tool_name, request = NULL) {
      records <- private$tool_call_records
      if (
        !length(records) || !inherits(request, "ellmer::ContentToolRequest")
      ) {
        return(NULL)
      }
      provider_id <- normalize_provider_tool_call_id(
        tryCatch(request@id, error = function(e) NULL)
      )
      request_key <- tool_request_key(request)
      find_running <- function(exact_key) {
        for (record in rev(records)) {
          if (
            isTRUE(record$execution_started) &&
              !isTRUE(record$result_seen) &&
              tool_record_matches_call(
                record,
                provider_id,
                tool_name,
                request_key = request_key,
                exact_key = exact_key
              )
          ) {
            return(record$tool_call_id)
          }
        }
        NULL
      }
      find_running(exact_key = TRUE) %||% find_running(exact_key = FALSE)
    },

    begin_tool_execution = function(tool_name, tool_call_id = NULL) {
      records <- private$tool_call_records
      matches <- which(vapply(
        records,
        function(record) {
          identical(record$tool_name, tool_name) &&
            (is.null(tool_call_id) ||
              identical(record$tool_call_id, tool_call_id)) &&
            isTRUE(record$request_seen) &&
            !isTRUE(record$result_seen) &&
            !isTRUE(record$execution_started)
        },
        logical(1)
      ))
      if (length(matches) == 0L) {
        return(NULL)
      }

      index <- matches[[1L]]
      if (is.function(private$.job_checkpoint)) {
        private$.job_checkpoint(
          self,
          c(
            list(
              type = "effect_start",
              tool_name = tool_name,
              tool_call_id = records[[index]]$tool_call_id
            ),
            r_session_tool_record_context(records[[index]])
          )
        )
      }
      private$approval_execution_start(tool_name, records[[index]]$tool_call_id)
      records[[index]]$execution_started <- TRUE
      private$tool_call_records <- records
      records[[index]]$tool_call_id
    },

    # The directory the policy checked this call's write against, if any.
    execution_write_root = function(tool_call_id) {
      if (!is_nonempty_string(tool_call_id)) {
        return(NULL)
      }
      for (record in rev(private$tool_call_records)) {
        if (identical(record$tool_call_id, tool_call_id)) {
          return(record$write_root)
        }
      }
      NULL
    },

    # How many times in a row the model has now had this result for this call.
    # Each call is counted once, by whichever sees its result first. Calls
    # made by code in an R session or Console cell are the code's own.
    count_tool_result = function(index, value, error) {
      record <- private$tool_call_records[[index]]
      if (!is.null(record$repeated)) {
        return(record$repeated)
      }
      if (!is.null(record$parent_tool_call_id)) {
        return(0L)
      }
      signature <- if (
        !is.null(record$request_signature) && !isTRUE(record$polling)
      ) {
        tool_cycle_signature(record$request_signature, value, error)
      }
      request <- private$current_run_state$request_number
      private$tool_loop <- advance_tool_loop(
        private$tool_loop,
        signature,
        if (isTRUE(request > 0L)) request
      )
      private$tool_call_records[[index]]$repeated <- private$tool_loop$calls
      private$tool_loop$calls
    },

    # The note that goes with this result when it is one of several the same.
    repeated_result_note = function(tool_call_id, value = NULL, error = NULL) {
      matches <- which(vapply(
        private$tool_call_records,
        function(record) identical(record$tool_call_id, tool_call_id),
        logical(1)
      ))
      if (!length(matches)) {
        return(NULL)
      }
      calls <- private$count_tool_result(
        matches[[length(matches)]],
        value,
        error
      )
      if (calls >= tool_loop_note_after) tool_loop_note(calls)
    },

    claim_original_tool_result = function(tool_call_id, fallback) {
      if (
        !is_nonempty_string(tool_call_id) ||
          !tool_call_id %in% names(private$original_tool_results)
      ) {
        return(fallback)
      }
      value <- private$original_tool_results[[tool_call_id]]
      private$original_tool_results[[tool_call_id]] <- NULL
      value
    },

    queue_delegation = function(record) {
      if (
        is.null(record$delegation_id) ||
          isTRUE(record$delegation_queued)
      ) {
        return(invisible(record))
      }
      private$pending_delegations <- c(
        private$pending_delegations,
        list(list(
          tool_call_id = record$tool_call_id,
          tool_name = record$tool_name,
          delegation_id = record$delegation_id,
          parent_agent_id = private$.agent_id,
          parent_run_id = private$active_run_id(),
          run_context = private$effective_run_context()
        ))
      )
      index <- record$record_index
      private$tool_call_records[[index]]$delegation_queued <- TRUE
      record$delegation_queued <- TRUE
      invisible(record)
    },

    claim_delegation = function(
      tool_name = NULL,
      required = FALSE,
      tool_call_id = NULL
    ) {
      matches <- which(vapply(
        private$pending_delegations,
        function(record) {
          (is.null(tool_name) || identical(record$tool_name, tool_name)) &&
            (is.null(tool_call_id) ||
              identical(record$tool_call_id, tool_call_id))
        },
        logical(1)
      ))
      if (length(matches)) {
        index <- matches[[1L]]
        correlation <- private$pending_delegations[[index]]
        private$pending_delegations <- private$pending_delegations[-index]
        return(correlation)
      }
      if (required) {
        conversation_abort(
          "No governed tool call is waiting for this delegation."
        )
      }
      list(
        tool_call_id = NULL,
        delegation_id = new_deputy_id("delegation_"),
        parent_agent_id = private$.agent_id,
        parent_run_id = private$active_run_id(),
        run_context = private$effective_run_context()
      )
    },

    tool_start_event = function(
      extracted,
      record = NULL,
      from_stream = FALSE
    ) {
      if (is.null(record)) {
        record <- private$tool_call_record(
          extracted,
          "start",
          from_stream = from_stream
        )
        if (isTRUE(record$phase_seen_before)) {
          return(NULL)
        }
      } else {
        if (
          isTRUE(private$tool_call_records[[record$record_index]]$start_seen)
        ) {
          return(NULL)
        }
        private$tool_call_records[[record$record_index]]$start_seen <- TRUE
      }
      private$tool_started_at[[record$tool_call_id]] <- Sys.time()
      r_session_tool_agent_event(
        private,
        "tool_start",
        record,
        delegation_id = record$delegation_id,
        tool_call_id = record$tool_call_id,
        tool_name = extracted$tool_name,
        tool_input = extracted$tool_input
      )
    },

    tool_end_event = function(extracted, record = NULL) {
      if (is.null(record)) {
        record <- private$tool_call_record(extracted, "end")
      } else {
        private$tool_call_records[[record$record_index]]$end_seen <- TRUE
      }
      key <- record$tool_call_id
      started_at <- private$tool_started_at[[key]]
      duration <- if (is.null(started_at)) {
        NA_real_
      } else {
        as.numeric(difftime(Sys.time(), started_at, units = "secs"))
      }
      private$tool_started_at[[key]] <- NULL

      override <- private$tool_event_overrides[[key]]
      private$tool_event_overrides[[key]] <- NULL
      suppressed <- isTRUE(override$suppress_output)
      event_result <- if (suppressed) {
        NULL
      } else {
        override$updated_tool_output %||% extracted$tool_result
      }

      r_session_tool_agent_event(
        private,
        "tool_end",
        record,
        delegation_id = record$delegation_id,
        tool_call_id = record$tool_call_id,
        tool_name = extracted$tool_name,
        tool_result = event_result,
        tool_error = extracted$tool_error,
        suppressed = suppressed,
        duration = duration
      )
    }
  )
}
