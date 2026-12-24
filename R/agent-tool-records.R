# Internal R6 methods for agent tool records.
# R6 binds these methods to the same self/private environments as the facade.
deputy_agent_tool_records_methods <- function(self = NULL, private = NULL) {
  list(
    tool_call_record = function(extracted, phase) {
      phase <- match.arg(phase, c("start", "request", "result", "end"))
      tool_name <- extracted$tool_name %||% "unknown"
      tool_name <- as.character(tool_name[[1L]])
      provider_tool_call_id <- extracted$provider_tool_call_id
      if (
        is.null(provider_tool_call_id) ||
          length(provider_tool_call_id) != 1L ||
          is.na(provider_tool_call_id) ||
          !nzchar(as.character(provider_tool_call_id))
      ) {
        provider_tool_call_id <- NULL
      } else {
        provider_tool_call_id <- as.character(provider_tool_call_id)
      }

      records <- private$tool_call_records
      index <- NULL
      if (!is.null(provider_tool_call_id)) {
        # Some providers number calls per response, so a later turn can reuse
        # an ID. A finished call never takes a new call's phases.
        matches <- which(vapply(
          records,
          function(record) {
            identical(record$provider_tool_call_id, provider_tool_call_id) &&
              !isTRUE(record$end_seen)
          },
          logical(1)
        ))
        if (length(matches) > 0L) {
          index <- matches[[1L]]
        }
      } else if (length(records) > 0L) {
        phase_field <- paste0(phase, "_seen")
        matches <- which(vapply(
          records,
          function(record) {
            is.null(record$provider_tool_call_id) &&
              identical(record$tool_name, tool_name) &&
              !isTRUE(record[[phase_field]])
          },
          logical(1)
        ))
        if (length(matches) > 0L) {
          index <- matches[[1L]]
        }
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
        index <- length(records) + 1L
        records[[index]] <- list(
          tool_call_id = provider_tool_call_id %||%
            new_deputy_id("tool_"),
          provider_tool_call_id = provider_tool_call_id,
          tool_name = tool_name,
          # The model request whose reply asked for it.
          request_number = private$current_run_state$request_number,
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
          request_seen = FALSE,
          result_seen = FALSE,
          end_seen = FALSE
        )
      }

      record <- records[[index]]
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
      records[[index]] <- record
      private$tool_call_records <- records
      record$record_index <- index
      record$phase_seen_before <- phase_seen_before
      record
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

    tool_start_event = function(extracted) {
      record <- private$tool_call_record(extracted, "start")
      if (isTRUE(record$phase_seen_before)) {
        return(NULL)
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

    tool_end_event = function(extracted) {
      record <- private$tool_call_record(extracted, "end")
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
