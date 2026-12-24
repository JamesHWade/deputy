# A call from R code or a Console cell has no place to stop and wait.
nested_approval_refusal <- paste(
  "Not run: a call made from code cannot wait for approval.",
  "Call this tool directly instead."
)

# Internal R6 methods for agent tool callbacks.
# R6 binds these methods to the same self/private environments as the facade.
deputy_agent_tool_callbacks_methods <- function(self = NULL, private = NULL) {
  list(
    # Callback for tool requests (permission checking + hooks)
    handle_tool_request = function(request) {
      request <- on_request_view(request, private$.chat$get_tools())
      # Validate and extract request data safely
      extracted <- private$extract_tool_request_data(request)
      if (!is.null(extracted$tool_identity_error)) {
        ellmer::tool_reject(extracted$tool_identity_error)
      }
      nested_context <- r_session_tool_context()
      if (!is.null(nested_context)) {
        extracted$parent_tool_call_id <- nested_context$parent_tool_call_id
        extracted$r_session_execution_id <- nested_context$execution_id
        extracted$r_session_generation <- nested_context$generation
        if (!is.null(private$.approval_dir)) {
          ellmer::tool_reject(nested_approval_refusal)
        }
      }
      tool_name <- extracted$tool_name
      tool_input <- extracted$tool_input
      tool_annotations <- extracted$tool_annotations
      provider_tool_call_id <- extracted$provider_tool_call_id

      restored_approval <- identical(
        tool_request_signature(tool_name, tool_input),
        private$.approval_grant
      )
      if (!restored_approval) {
        private$current_tool_calls <- private$current_tool_calls + 1L
      }
      record <- private$tool_call_record(extracted, "request")
      extracted$tool_call_id <- record$tool_call_id
      private$tool_call_records[[record$record_index]]$request_signature <-
        tool_request_signature(tool_name, tool_input)
      private$tool_call_records[[record$record_index]]$polling <-
        isTRUE(tool_annotations$polling_hint)
      if (!isTRUE(record$start_seen)) {
        private$record_run_event(private$tool_start_event(
          extracted,
          record = record
        ))
      }

      # A denied call gets the same note as a failed one when the model keeps
      # making it. ellmer reports a denial by its message.
      deny <- function(rejection) {
        tryCatch(rejection, ellmer_tool_reject = function(error) {
          noted <- private$process_tool_error(
            conditionMessage(error),
            record$tool_call_id
          )
          stop(if (is.null(noted)) error else plain_condition(error, noted))
        })
      }
      deny(private$approval_request_check(request, record$tool_call_id))

      # A run that is wrapping up lets the calls that are running finish and
      # starts no more, including calls whose hooks answer after it began.
      run_state <- private$current_run_state
      # A call refused here was never run, which its result is marked to say
      # (refuse_not_run_call()).
      refuse_not_run <- function(reason) {
        refuse_not_run_call(run_state, request, reason)
      }
      reject_while_wrapping_up <- function() {
        # Checked before the limits, which the answer request is past already.
        if (isTRUE(run_state$wrap_up_active)) {
          refuse_not_run(
            if (isTRUE(private$should_stop)) {
              "Not run: the run was stopped."
            } else {
              limit_wrap_up_refusal
            }
          )
        }
        pending <- run_state$wrap_up_pending
        if (!is.null(pending) && !isTRUE(private$should_stop)) {
          refuse_not_run(limit_refusal(pending))
        }
      }
      reject_if_time_limit <- function() {
        current_limits <- private$current_usage_limits %||% self$usage_limits
        time_status <- time_limit_status(private, current_limits)
        if (is.null(time_status)) {
          return(invisible(NULL))
        }
        if (
          identical(current_limits$on_exceed, "wrap_up") &&
            !is.null(run_state) &&
            is.null(private$.approval_dir)
        ) {
          time_status$on_exceed <- "wrap_up"
          if (set_wrap_up_pending(run_state, time_status)) {
            wrap_up_descendants(self, usage_limit_message(time_status))
          }
          refuse_not_run(limit_refusal(time_status))
        }
        if (!is.null(private$.approval_dir) && !restored_approval) {
          private$pause_for_approval(
            request,
            usage_limit_message(time_status),
            kind = "budget",
            record = record
          )
        }
        private$mark_usage_limit(time_status)
        refuse_not_run(limit_refusal(time_status))
      }
      reject_while_wrapping_up()

      usage <- private$current_run_usage()
      limits <- private$current_usage_limits %||% self$usage_limits
      limit_status <- private$limit_status(
        require_followup = TRUE,
        usage = usage,
        limits = limits,
        time = TRUE
      )
      if (
        !is.null(limit_status) &&
          limit_status$reason %in% c("time_limit", "tool_call_limit") &&
          identical(limits$on_exceed, "wrap_up") &&
          !is.null(run_state) &&
          is.null(private$.approval_dir) &&
          is.null(tree_usage_status(self))
      ) {
        limit_status$on_exceed <- "wrap_up"
        if (set_wrap_up_pending(run_state, limit_status)) {
          wrap_up_descendants(self, usage_limit_message(limit_status))
        }
        refuse_not_run(limit_refusal(limit_status))
      }
      if (!is.null(limit_status)) {
        if (!is.null(private$.approval_dir) && !restored_approval) {
          private$pause_for_approval(
            request,
            usage_limit_message(limit_status),
            kind = "budget",
            record = record
          )
        }
        private$mark_usage_limit(limit_status)
        refuse_not_run(limit_refusal(limit_status))
      }

      # A run that has been stopped starts no more tools: a call that comes
      # after the stop is not put to the permission policy or to any hook.
      if (isTRUE(private$should_stop)) {
        refuse_not_run("Not run: the run was stopped.")
      }

      # A call the model has to correct is not put to them either.
      if (!is.null(extracted$call_problem)) {
        deny(ellmer::tool_reject(extracted$call_problem))
      }

      context <- private$hook_context(
        tool_annotations = tool_annotations,
        tool_arguments = extracted$tool_arguments,
        tool_metadata = extracted$tool_metadata,
        tool_call_id = record$tool_call_id,
        permission_mode = self$permissions$mode,
        usage = usage,
        usage_limits = limits,
        delegation_id = record$delegation_id
      )
      context <- utils::modifyList(
        context,
        r_session_tool_record_context(record),
        keep.null = FALSE
      )
      # Native tool names keep their native permission treatment only for
      # Deputy's own tools. Hooks share this context, including
      # hook_limit_file_writes().
      context$.deputy_native_tool <- isTRUE(extracted$native_tool)

      # Deputy's session-local result reader is not part of the configured tool
      # surface. Its private marker exempts only the allowlist gate; ordinary
      # denylist, callback, mode, and capability checks still apply.
      permission_context <- context
      permission_context$.deputy_internal_tool <- extracted$internal_tool
      # Hooks that hold the call, such as one asking a person, learn when the
      # run wraps up and the call is refused.
      wrap_up_signal <- run_state$wrap_up_signal
      if (!is.null(wrap_up_signal)) {
        context$on_wrap_up <- wrap_up_observer(wrap_up_signal)
      }
      if (is.function(private$.job_checkpoint)) {
        private$.job_checkpoint(
          self,
          list(
            type = "permission_check",
            tool_name = tool_name,
            tool_input = tool_input,
            context = permission_context
          )
        )
      }
      if (is.function(private$.delegation_guard)) {
        deny(private$.delegation_guard(
          tool_name,
          tool_input,
          permission_context
        ))
      }
      deny(private$approval_permission_check(
        tool_name,
        tool_input,
        permission_context
      ))
      perm_result <- permissions_check(
        self$permissions,
        tool_name,
        tool_input,
        permission_context
      )
      # Keep the directory the policy checked this write against, so
      # `execute_tool()` can check the path again just before writing. A call
      # that only a PermissionRequest hook allows keeps none.
      if (
        S7::S7_inherits(perm_result, PermissionResultAllow) ||
          S7::S7_inherits(perm_result, PermissionResultPending)
      ) {
        private$tool_call_records[[record$record_index]]$write_root <-
          permission_enforced_write_root(
            self$permissions,
            tool_name,
            permission_context
          )
      }

      if (S7::S7_inherits(perm_result, PermissionResultPending)) {
        if (!is.null(nested_context)) {
          ellmer::tool_reject(nested_approval_refusal)
        }
        signature <- tool_request_signature(tool_name, tool_input)
        if (
          identical(signature, private$.approval_grant) &&
            identical(
              perm_result$reason,
              private$.approval_resume$record$pending$reason
            )
        ) {
          perm_result <- PermissionResultAllow()
        } else {
          private$pause_for_approval(
            request,
            perm_result$reason,
            record = record
          )
        }
      }

      # A hook's promise can settle after its run is over: the run failed, or
      # its stream was dropped, while the hook was pending. Nothing of that
      # run is left for the answer to change, and a later run must not be
      # changed by it.
      run_over <- run_over_checker(private)

      # What follows a PreToolUse answer: the hook's own decision, the file
      # checkpoint, the "allow" event and the delegation queue.
      after_pre_tool <- function(hook_result) {
        # Check hook result
        if (S7::S7_inherits(hook_result, HookResultPreToolUse)) {
          add_hook_context(self, hook_result$additional_context)
          # Check continue field - signal to stop after this tool
          if (!is.null(hook_result$continue) && !hook_result$continue) {
            private$request_stream_stop(
              hook_result$stop_reason %||% "hook_requested_stop",
              by = "hook"
            )
          }
          if (hook_result$permission == "deny") {
            private$record_run_event(r_session_tool_agent_event(
              private,
              "permission",
              record,
              tool_call_id = record$tool_call_id,
              decision = "deny"
            ))
            deny(ellmer::tool_reject(
              hook_result$reason %||% "Denied by hook"
            ))
          }
        }

        if (
          !is.null(private$.file_checkpoints) &&
            !is_mcp_tool_context(context)
        ) {
          captured <- tryCatch(
            private$.file_checkpoints$before_tool(
              tool_name,
              tool_input,
              record$tool_call_id
            ),
            deputy_file_checkpoint_error = function(e) {
              private$notify(
                conditionMessage(e),
                level = "warning",
                code = "file_checkpoint_capture_failed",
                tool_name = tool_name,
                tool_call_id = record$tool_call_id
              )
              deny(ellmer::tool_reject(conditionMessage(e)))
            }
          )
          private$tool_call_records[[
            record$record_index
          ]]$file_checkpoint_captured <-
            isTRUE(captured)
        }

        # Emit authorization only after Deputy's policy and hook gates have
        # accepted the request. An intermediate allow can still be denied.
        private$record_run_event(r_session_tool_agent_event(
          private,
          "permission",
          record,
          tool_call_id = record$tool_call_id,
          decision = "allow"
        ))

        # Queue delegated-run correlation only after every gate has allowed the
        # request. A denied request never invokes the tool closure and therefore
        # must not leave correlation for a later delegation to claim.
        private$queue_delegation(record)

        # Nested calls start from their own dispatcher, not from the tool.
        if (is.null(nested_context)) {
          private$allowed_requests <- c(
            private$allowed_requests,
            list(tool_request_key(request))
          )
        }

        # Allow the tool to proceed
        invisible(NULL)
      }

      # What follows the permission decision: a denial, or the PreToolUse hooks.
      after_permission <- function(perm_result) {
        if (S7::S7_inherits(perm_result, PermissionResultDeny)) {
          private$record_run_event(r_session_tool_agent_event(
            private,
            "permission",
            record,
            tool_call_id = record$tool_call_id,
            decision = "deny"
          ))
          if (isTRUE(perm_result$interrupt)) {
            private$request_stream_stop("permission_denied", by = "permission")
          }
          r_session_tool_notify(
            private,
            perm_result$reason,
            record,
            level = "warning",
            code = "permission_denied",
            tool_name = tool_name,
            tool_input = tool_input
          )
          deny(ellmer::tool_reject(perm_result$reason))
        }

        fired <- private$fire_hook(
          "PreToolUse",
          tool_name = tool_name,
          tool_input = tool_input,
          context = context
        )
        fired <- race_wrap_up(fired, wrap_up_signal)
        hook_then(fired, function(hook_result) {
          if (run_over()) {
            refuse_not_run("Not run: the run has ended.")
          }
          # A stop that came while the call was being admitted: an interrupt
          # while a hook's promise was pending, or one a callback made
          # itself. A hook's own "stop after this tool" is asked for below.
          if (isTRUE(private$should_stop)) {
            refuse_not_run("Not run: the run was stopped.")
          }
          reject_while_wrapping_up()
          reject_if_time_limit()
          after_pre_tool(hook_result)
        })
      }

      if (S7::S7_inherits(perm_result, PermissionResultDeny)) {
        fired <- private$fire_hook(
          "PermissionRequest",
          tool_name = tool_name,
          tool_input = tool_input,
          permission_result = perm_result,
          context = context
        )
        fired <- race_wrap_up(fired, wrap_up_signal)
        return(hook_then(fired, function(request_result) {
          if (run_over()) {
            refuse_not_run("Not run: the run has ended.")
          }
          # A stop that came while the hook was being asked wins over its
          # answer: an allow must not run a call that has been cancelled.
          if (isTRUE(private$should_stop)) {
            refuse_not_run("Not run: the run was stopped.")
          }
          reject_while_wrapping_up()
          reject_if_time_limit()
          if (S7::S7_inherits(request_result, PermissionResultAllow)) {
            perm_result <- request_result
          } else if (S7::S7_inherits(request_result, PermissionResultDeny)) {
            perm_result <- request_result
          } else if (
            S7::S7_inherits(request_result, HookResultPreToolUse) &&
              identical(request_result$permission, "allow")
          ) {
            perm_result <- PermissionResultAllow()
          }
          after_permission(perm_result)
        }))
      }

      after_permission(perm_result)
    },

    # Callback for tool results (hooks)
    handle_tool_result = function(result) {
      # Kept for a run stopped before ellmer stores the round's results
      # (retain_settled_tool_results()).
      remember_settled_result(private$current_run_state, result)
      result <- on_request_view_content(result, private$.chat$get_tools())
      # Validate and extract tool result data safely
      # ContentToolResult (S7) has: value, error, extra, request
      # request is ContentToolRequest with: id, name, arguments, tool, extra
      extracted <- private$extract_tool_result_data(result)
      private$current_tool_results <- private$current_tool_results + 1L
      record <- private$tool_call_record(extracted, "result")
      extracted$tool_call_id <- record$tool_call_id
      # A failed trusted tool never reaches delivery; drop its captured input.
      private$trusted_arguments[[record$tool_call_id]] <- NULL
      original <- private$claim_original_tool_result(
        record$tool_call_id,
        list(value = extracted$tool_result, error = extracted$tool_error)
      )
      hook_tool_result <- original$value
      hook_tool_error <- original$error

      private$approval_execution_result(result, record)
      if (is.function(private$.job_checkpoint)) {
        private$.job_checkpoint(
          self,
          c(
            list(
              type = "effect_result",
              tool_name = extracted$tool_name,
              tool_call_id = record$tool_call_id,
              result = result
            ),
            r_session_tool_record_context(record)
          )
        )
      }

      # Finalize only captures started by this request. Remote tools never
      # enter the local journal, even when their names resemble file tools.
      if (
        !is.null(private$.file_checkpoints) &&
          isTRUE(record$file_checkpoint_captured)
      ) {
        tryCatch(
          private$.file_checkpoints$after_tool(
            record$tool_call_id,
            is.null(extracted$tool_error)
          ),
          deputy_file_checkpoint_error = function(e) {
            private$should_stop <- TRUE
            private$stop_reason <- "file_checkpoint_error"
            private$notify(
              conditionMessage(e),
              level = "warning",
              code = "file_checkpoint_commit_failed",
              tool_name = extracted$tool_name,
              tool_call_id = record$tool_call_id
            )
            stop(e)
          }
        )
        private$tool_call_records[[
          record$record_index
        ]]$file_checkpoint_captured <-
          FALSE
      }

      context <- private$hook_context(
        tool_call_id = record$tool_call_id,
        permission_mode = self$permissions$mode,
        usage = private$current_run_usage(),
        usage_limits = private$current_usage_limits,
        delegation_id = record$delegation_id
      )
      context <- utils::modifyList(
        context,
        r_session_tool_record_context(record),
        keep.null = FALSE
      )

      # A hook's promise can settle after its run is over: the run failed, or
      # its stream was dropped, while the hook was pending. Nothing of that
      # run is left for the answer to change, and a later run must not be
      # changed by it.
      run_over <- run_over_checker(private)
      abandoned <- FALSE

      # What follows a PostToolUse answer. The tool_end event reads the
      # overrides this sets, so it waits for the hook too.
      after_post_tool <- function(hook_result) {
        if (run_over() || isTRUE(abandoned)) {
          return(invisible(NULL))
        }
        # Check continue field in PostToolUse result
        if (S7::S7_inherits(hook_result, HookResultPostToolUse)) {
          private$tool_event_overrides[[record$tool_call_id]] <- list(
            suppress_output = hook_result$suppress_output,
            updated_tool_output = hook_result$updated_tool_output
          )
          add_hook_context(self, hook_result$additional_context)
          if (!is.null(hook_result$continue) && !hook_result$continue) {
            private$should_stop <- TRUE
            private$stop_reason <- hook_result$stop_reason %||%
              "hook_requested_stop"
            private$stop_requested_by <- "hook"
          }
        }
        failed <- if (!is.null(hook_tool_error)) {
          private$fire_hook(
            "PostToolUseFailure",
            tool_name = extracted$tool_name,
            tool_result = hook_tool_result,
            tool_error = hook_tool_error,
            context = context
          )
        }
        hook_then(failed, function(ignored) {
          if (run_over() || isTRUE(abandoned)) {
            return(invisible(NULL))
          }
          private$record_run_event(private$tool_end_event(
            extracted,
            record = record
          ))

          calls <- private$count_tool_result(
            record$record_index,
            hook_tool_result,
            hook_tool_error
          )
          run_state <- private$current_run_state
          if (
            calls >= tool_loop_stop_after &&
              !isTRUE(private$should_stop) &&
              is.null(run_state$wrap_up_pending)
          ) {
            message <- paste0(
              "Tool request `",
              extracted$tool_name,
              "` completed with the same result ",
              calls,
              " times without progress."
            )
            # A run that wraps up on its limits answers before it stops; the
            # calls that are running finish first.
            if (
              !is.null(run_state) &&
                identical(private$current_usage_limits$on_exceed, "wrap_up")
            ) {
              if (
                set_wrap_up_pending(
                  run_state,
                  tool_loop_wrap_up_status(message)
                )
              ) {
                wrap_up_descendants(self, message)
              }
            } else {
              private$request_stream_stop("tool_loop")
            }
            private$notify(
              message,
              level = "warning",
              code = "tool_loop",
              tool_name = extracted$tool_name,
              repeated = calls
            )
          }
          invisible(NULL)
        })
      }

      pending <- hook_then(
        private$fire_hook(
          "PostToolUse",
          tool_name = extracted$tool_name,
          tool_result = hook_tool_result,
          tool_error = hook_tool_error,
          context = context
        ),
        after_post_tool
      )
      if (promises::is.promising(pending)) {
        pending <- wrap_up_bound_hook(
          self,
          pending,
          on_abandon = function() {
            abandoned <<- TRUE
          }
        )
        private$held_hooks <- c(private$held_hooks, list(pending))
      }
      invisible(hook_tool_result)
    },

    # Safely extract data from an ellmer tool request.
    extract_tool_request_data = function(request) {
      # Default values if extraction fails
      tool_name <- "unknown"
      tool_input <- list()
      tool_annotations <- NULL
      internal_tool <- NULL
      provider_tool_call_id <- NULL
      tool_identity_error <- NULL

      # Check if we have a valid request object
      if (is.null(request)) {
        cli_warn("Tool request callback received NULL request")
        return(list(
          tool_name = tool_name,
          tool_input = tool_input,
          tool_annotations = tool_annotations,
          internal_tool = internal_tool,
          provider_tool_call_id = provider_tool_call_id,
          tool_identity_error = tool_request_identity_error(request)
        ))
      }

      # Check if it's a ContentToolRequest (S7 class)
      if (!inherits(request, "ellmer::ContentToolRequest")) {
        cli_warn(c(
          "Tool request is not a ContentToolRequest",
          "i" = "Got class: {.cls {class(request)}}"
        ))

        return(list(
          tool_name = tool_name,
          tool_input = tool_input,
          tool_annotations = tool_annotations,
          internal_tool = internal_tool,
          provider_tool_call_id = provider_tool_call_id,
          tool_identity_error = tool_request_identity_error(request)
        ))
      }

      registered <- private$.chat$get_tools()
      request <- on_request_view(request, registered)

      # Extract from S7 object with error handling
      # Tool name
      request_name <- read_tool_request_name(request)
      tool_name <- request_name$value
      tool_identity_error <- request_name$error

      # Tool arguments
      tool_input <- tryCatch(
        request@arguments %||% list(),
        error = function(e) {
          cli_warn("Failed to extract tool arguments from request: {e$message}")
          list()
        }
      )

      provider_tool_call_id <- read_provider_tool_call_id(
        function() request@id,
        source = "request",
        object = request
      )

      # Resolve annotations from the registered executable. Providers may omit
      # the tool object or attach a stale copy to the request.
      registered_tool <- callable_tools(registered)[[tool_name]]
      metadata <- if (is.null(registered_tool)) {
        NULL
      } else {
        tool_metadata(registered_tool)
      }
      tool_annotations <- tryCatch(
        {
          if (!is.null(registered_tool)) {
            registered_tool@annotations
          } else {
            NULL
          }
        },
        error = function(e) {
          # Annotations are optional, don't warn
          NULL
        }
      )
      internal_tool <- tryCatch(
        {
          if (is.null(registered_tool)) {
            NULL
          } else {
            attr(registered_tool, "deputy_internal_tool", exact = TRUE)
          }
        },
        error = function(e) NULL
      )

      tool_arguments <- tryCatch(
        if (inherits(registered_tool, "ellmer::ToolDef")) {
          registered_tool@arguments
        },
        error = function(e) NULL
      )

      list(
        tool_name = tool_name,
        tool_input = tool_input,
        tool_annotations = tool_annotations,
        tool_arguments = tool_arguments,
        tool_metadata = metadata,
        internal_tool = internal_tool,
        native_tool = !is.null(registered_tool) &&
          is_native_tool(registered_tool),
        provider_tool_call_id = provider_tool_call_id,
        request_key = tool_request_key(request),
        tool_identity_error = tool_identity_error,
        called_through = called_on_request(request),
        call_problem = on_request_problem(request, registered)
      )
    },

    # Safely extract data from an ellmer tool result.
    extract_tool_result_data = function(result) {
      # Default values if extraction fails
      tool_name <- "unknown"
      tool_result <- NULL
      tool_error <- NULL
      provider_tool_call_id <- NULL

      # Check if we have a valid result object
      if (is.null(result)) {
        cli_warn("Tool result callback received NULL result")
        return(list(
          tool_name = tool_name,
          tool_result = tool_result,
          tool_error = "NULL result received",
          provider_tool_call_id = provider_tool_call_id
        ))
      }

      # Check if it's a ContentToolResult (S7 class)
      if (!inherits(result, "ellmer::ContentToolResult")) {
        cli_warn(c(
          "Tool result is not a ContentToolResult",
          "i" = "Got class: {.cls {class(result)}}"
        ))

        return(list(
          tool_name = tool_name,
          tool_result = tool_result,
          tool_error = tool_error,
          provider_tool_call_id = provider_tool_call_id
        ))
      }

      # Extract from S7 object with error handling
      # Tool name from request
      tool_name <- tryCatch(
        {
          if (!is.null(result@request)) {
            result@request@name %||% "unknown"
          } else {
            "unknown"
          }
        },
        error = function(e) {
          cli_warn("Failed to extract tool name from result: {e$message}")
          "unknown"
        }
      )

      # Tool result value
      tool_result <- tryCatch(
        result@value,
        error = function(e) {
          cli_warn("Failed to extract tool result value: {e$message}")
          NULL
        }
      )

      # Tool error
      tool_error <- tryCatch(
        result@error,
        error = function(e) {
          cli_warn("Failed to extract tool error: {e$message}")
          NULL
        }
      )

      provider_tool_call_id <- read_provider_tool_call_id(
        function() {
          if (!is.null(result@request)) {
            result@request@id
          } else {
            NULL
          }
        },
        source = "result",
        object = result
      )

      request_key <- tryCatch(
        if (
          !is.null(result@request) &&
            inherits(result@request, "ellmer::ContentToolRequest")
        ) {
          tool_request_key(result@request)
        },
        error = function(e) NULL
      )

      list(
        tool_name = tool_name,
        tool_result = tool_result,
        tool_error = tool_error,
        provider_tool_call_id = provider_tool_call_id,
        request_key = request_key
      )
    }
  )
}
