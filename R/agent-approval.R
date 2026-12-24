# Durable approval lifecycle composed into the existing Agent run kernel.
deputy_agent_approval_methods <- function(self = NULL, private = NULL) {
  list(
    pause_for_approval = function(
      request,
      reason,
      kind = "tool",
      record = NULL
    ) {
      if (!is.null(private$.delegation_binding)) {
        delegation_binding_abort(
          "Delegated approvals are unsupported; no tool effect was approved."
        )
      }
      if (is.null(private$.approval_dir)) {
        approval_abort(
          "Configure an approval_dir before requesting durable approval."
        )
      }
      if (is.null(request@tool) || isTRUE(request@tool@convert)) {
        approval_abort(c(
          "Durable approval requires a tool registered with convert = FALSE.",
          "i" = "The tool function must accept raw JSON arguments; existing tools are not converted implicitly."
        ))
      }
      approval_validate_inputs(request@arguments)
      turns <- private$.chat$get_turns()
      if (
        !length(turns) ||
          !inherits(tail(turns, 1L)[[1L]], "ellmer::AssistantTurn")
      ) {
        approval_abort(
          "A durable approval requires a complete assistant tool-request turn."
        )
      }
      batch <- Filter(
        function(content) inherits(content, "ellmer::ContentToolRequest"),
        tail(turns, 1L)[[1L]]@contents
      )
      ids <- vapply(batch, function(content) content@id, character(1))
      if (anyNA(ids) || !all(nzchar(ids)) || !request@id %in% ids) {
        approval_abort(
          "Approval tool requests require non-empty IDs within the batch."
        )
      }
      batch_index <- if (
        !is.null(record) &&
          is.integer(record$reply_position) &&
          !is.na(record$reply_position) &&
          record$reply_position >= 1L &&
          record$reply_position <= length(batch)
      ) {
        record$reply_position
      } else {
        match(request@id, ids)
      }
      call_id <- (if (!is.null(record)) record$tool_call_id) %||% request@id
      current_round <- (if (!is.null(record)) record$request_number) %||%
        (private$current_run_state$request_number %||% 0L)
      batch_tool_call_ids <- vapply(
        seq_along(batch),
        function(idx) {
          if (identical(as.integer(idx), as.integer(batch_index))) {
            return(call_id)
          }
          matched <- Find(
            function(entry) {
              identical(entry$request_number, current_round) &&
                identical(
                  as.integer(entry$reply_position %||% NA_integer_),
                  as.integer(idx)
                )
            },
            rev(private$tool_call_records)
          )
          if (
            !is.null(matched) &&
              !is.null(private$.approval_journal[[matched$tool_call_id]])
          ) {
            matched$tool_call_id
          } else {
            ""
          }
        },
        character(1)
      )
      session <- private$build_session_payload()
      session <- map_conversation_snapshot(
        session,
        context = approval_record_turns,
        retained = approval_record_turns
      )
      session$activity <- approval_record_activity(session$activity)
      session$metadata$saved_at <- as.numeric(session$metadata$saved_at)
      policy <- approval_policy_record(self$permissions)
      record <- list(
        schema_version = 1L,
        id = gsub("-", "", new_deputy_id("approval_"), fixed = TRUE),
        status = "pending",
        pending = list(
          request = approval_record_content(request),
          tool_call_id = call_id,
          batch_index = as.integer(batch_index),
          batch_tool_call_ids = batch_tool_call_ids,
          reason = reason,
          kind = kind,
          fingerprint = approval_tool_fingerprint(request@tool)
        ),
        effects = private$.approval_journal,
        denied_signatures = union(
          private$.approval_resume$record$denied_signatures %||% character(),
          approval_denied_signatures(private$.approval_journal)
        ),
        source = list(
          session_id = self$session_id(),
          agent_id = self$agent_id,
          run_id = private$current_run_id,
          parent_agent_id = private$.parent_agent_id,
          parent_run_id = private$.parent_run_id,
          delegation_id = private$.delegation_id
        ),
        context = private$snapshot_run_context(),
        permissions = policy,
        ceilings = c(private$.approval_ceilings, list(policy)),
        usage = S7::props(private$current_run_usage()),
        usage_limits = S7::props(private$current_usage_limits),
        budget_ceiling = if (is.null(private$.approval_resume)) {
          S7::props(self$usage_limits)
        } else {
          private$.approval_resume$record$budget_ceiling
        },
        session = session,
        tools = private$.approval_tools %||%
          lapply(
            callable_tools(private$.chat$get_tools()),
            approval_tool_fingerprint
          ),
        working_dir = private$.working_dir,
        decision = NULL
      )
      validate_approval_record(record)
      path <- approval_store_create(private$.approval_dir, record)
      private$.pending_approval_path <- path
      private$record_run_event(private$agent_event(
        "approval",
        approval_id = record$id,
        path = path,
        status = "pending",
        tool_call_id = call_id,
        tool_name = request@name,
        tool_input = request@arguments,
        reason = reason
      ))
      private$request_stream_stop("approval_pending", by = "approval")
      approval_abort(
        "Run suspended for approval.",
        class = "approval_pending",
        path = path
      )
    },

    approval_request_check = function(request, tool_call_id) {
      if (is.null(private$.approval_dir)) {
        return(invisible(NULL))
      }
      if (!is.null(private$.approval_journal[[tool_call_id]])) {
        approval_abort("A tool-call ID was reused within this continuation.")
      }
      private$.approval_requests[[tool_call_id]] <- request
      if (is.null(private$.approval_resume)) {
        return(invisible(NULL))
      }
      signature <- tool_request_signature(request@name, request@arguments)
      executed <- vapply(
        private$.approval_journal,
        function(entry) {
          isTRUE(entry$executed) && identical(entry$signature, signature)
        },
        logical(1)
      )
      denied <- union(
        private$.approval_resume$record$denied_signatures %||% character(),
        approval_denied_signatures(private$.approval_journal)
      )
      if (any(executed) || signature %in% denied) {
        ellmer::tool_reject(
          if (any(executed)) {
            "Not run: this same call has already run."
          } else {
            "Not run: this same call was denied."
          }
        )
      }
      expected <- private$.approval_tools[[request@name]]
      # The reader follows from this Agent's tools and policy, so the saved
      # registry may not have it. Only Deputy's private producer marker admits
      # it; ordinary newly registered tools stay out.
      registered <- private$.chat$get_tools()[[request@name]]
      if (
        is.null(expected) &&
          identical(request@name, "deputy_read_tool_result") &&
          identical(
            attr(registered, "deputy_internal_tool", exact = TRUE),
            deputy_tool_result_reader_marker
          )
      ) {
        expected <- approval_tool_fingerprint(registered)
        private$.approval_tools[[request@name]] <- expected
        private$.approval_resume$record$tools[[request@name]] <- expected
      }
      if (
        is.null(expected) ||
          is.null(request@tool) ||
          !identical(expected, approval_tool_fingerprint(request@tool))
      ) {
        ellmer::tool_reject(
          paste(
            "Not run: this tool was added or changed after the run paused for",
            "approval, so this run cannot use it."
          )
        )
      }
      invisible(NULL)
    },

    approval_permission_check = function(tool_name, tool_input, context) {
      if (is.null(private$.approval_resume)) {
        return(invisible(NULL))
      }
      # Every saved ceiling is checked independently: mode, paths, allow/deny
      # lists, and capabilities cannot disappear through a later callback.
      policies <- c(
        private$.approval_ceilings,
        list(approval_policy_record(self$permissions))
      )
      enforce_static_policy_ceilings(
        policies,
        tool_name,
        tool_input,
        context,
        fallback_reason = "This call is not allowed."
      )
      invisible(NULL)
    },

    approval_execution_start = function(tool_name, tool_call_id) {
      if (is.null(private$.approval_dir)) {
        return(invisible(NULL))
      }
      request <- private$.approval_requests[[tool_call_id]]
      if (is.null(request)) {
        approval_abort(
          "Cannot journal an uncorrelated approval-enabled tool execution."
        )
      }
      call_record <- Find(
        function(entry) identical(entry$tool_call_id, tool_call_id),
        rev(private$tool_call_records)
      )
      private$.approval_journal[[tool_call_id]] <- list(
        request = approval_record_content(request),
        result = NULL,
        signature = tool_request_signature(request@name, request@arguments),
        batch_index = if (
          !is.null(call_record) &&
            !is.na(call_record$reply_position %||% NA_integer_)
        ) {
          as.integer(call_record$reply_position)
        },
        executed = TRUE,
        status = "executing"
      )
      if (!is.null(private$.approval_resume)) {
        private$commit_approval_state("executing")
      }
      invisible(NULL)
    },

    approval_execution_result = function(result, record) {
      if (is.null(private$.approval_dir)) {
        return(invisible(NULL))
      }
      request <- result@request
      if (is.null(request)) {
        return(invisible(NULL))
      }
      entry <- private$.approval_journal[[record$tool_call_id]] %||%
        list(
          request = approval_record_content(request),
          signature = tool_request_signature(request@name, request@arguments),
          batch_index = if (!is.na(record$reply_position %||% NA_integer_)) {
            as.integer(record$reply_position)
          },
          executed = FALSE
        )
      entry$result <- approval_record_content(result)
      entry$status <- if (is.null(result@error)) "completed" else "failed"
      private$.approval_journal[[record$tool_call_id]] <- entry
      if (!is.null(private$.approval_resume)) {
        private$commit_approval_state("continuing")
      }
      invisible(NULL)
    },

    commit_approval_state = function(status, reason = NULL) {
      resume <- private$.approval_resume
      if (is.null(resume)) {
        return(invisible(NULL))
      }
      record <- resume$record
      if (
        status %in%
          c("completed", "stopped") &&
          any(vapply(
            private$.approval_journal,
            function(entry) identical(entry$status, "executing"),
            logical(1)
          ))
      ) {
        status <- "indeterminate"
      }
      record$status <- status
      record$effects <- private$.approval_journal
      record$denied_signatures <- union(
        record$denied_signatures %||% character(),
        approval_denied_signatures(private$.approval_journal)
      )
      record$usage <- S7::props(private$current_run_usage())
      record$outcome <- list(
        reason = reason,
        run_id = private$current_run_id,
        next_approval = private$.pending_approval_path
      )
      approval_store_write(resume$path, record, resume$lock)
      private$.approval_resume$record <- record
      invisible(NULL)
    },

    execute_approval_resume = function() {
      resume <- private$.approval_resume
      if (is.null(resume) || isTRUE(resume$executed)) {
        return(invisible(NULL))
      }
      record <- resume$record
      private$.approval_resume$executed <- TRUE
      pending <- record$pending$request
      pending$props$arguments <- record$decision$tool_input
      # Replay a complete turn so ellmer resolves the request's tool by name.
      turn_record <- list(
        version = 1,
        class = "ellmer::AssistantTurn",
        props = list(contents = list(pending))
      )
      registered <- private$.chat$get_tools()
      request <- ellmer::contents_replay(
        turn_record,
        tools = c(
          registered,
          lapply(on_request_tools(registered), private$adapt_tool)
        )
      )@contents[[1L]]
      private$.approval_grant <- tool_request_signature(
        request@name,
        request@arguments
      )
      private$.approval_resuming_tool_call_id <- record$pending$tool_call_id %||%
        request@id
      on.exit(
        {
          private$.approval_grant <- NULL
          private$.approval_resuming_tool_call_id <- NULL
        },
        add = TRUE
      )
      if (identical(record$decision$decision, "deny")) {
        value <- approval_result_content(
          request,
          error = "The host denied this pending operation."
        )
        signature <- tool_request_signature(request@name, request@arguments)
        private$.approval_resume$record$denied_signatures <- unique(c(
          record$denied_signatures %||% character(),
          signature
        ))
        extracted <- private$extract_tool_request_data(request)
        call_record <- private$tool_call_record(extracted, "request")
        private$.approval_requests[[call_record$tool_call_id]] <- request
        private$record_run_event(private$agent_event(
          "permission",
          tool_call_id = call_record$tool_call_id,
          decision = "deny"
        ))
      } else {
        error <- NULL
        # Normal admission, current hooks, argument resolution, and execution
        # wrappers remain in force for the restored operation.
        output <- tryCatch(
          {
            # A current hook may answer with a promise, which is waited for
            # as the tool's own promise is below: a denial or a stop rejects
            # it, as a plain denial throws.
            private$resolve_promise(private$handle_tool_request(request))
            # Returning from admission authorizes this operation. A current
            # hook may request stopping after it; denials already throw above.
            ellmer::with_tool_context(
              list(request = request, turns = private$.chat$get_turns()),
              private$resolve_promise(do.call(request@tool, request@arguments))
            )
          },
          error = function(condition) {
            error <<- condition
            NULL
          }
        )
        value <- approval_result_content(request, output, error)
      }
      private$handle_tool_result(value)

      # A single result turn accounts for the whole requested batch. Completed
      # siblings retain their results; later siblings are explicitly unexecuted.
      turns <- private$.chat$get_turns()
      last <- tail(turns, 1L)[[1L]]
      siblings <- Filter(
        function(content) inherits(content, "ellmer::ContentToolRequest"),
        last@contents
      )
      sibling_ids <- vapply(
        siblings,
        function(content) content@id,
        character(1)
      )
      pending_index <- record$pending$batch_index %||%
        match(request@id, sibling_ids)
      batch_tool_call_ids <- record$pending$batch_tool_call_ids
      results <- lapply(
        seq_along(siblings),
        function(idx) {
          sibling <- siblings[[idx]]
          if (identical(as.integer(idx), as.integer(pending_index))) {
            return(value)
          }
          entry <- if (
            !is.null(batch_tool_call_ids) &&
              idx <= length(batch_tool_call_ids)
          ) {
            sibling_call_id <- batch_tool_call_ids[[idx]]
            if (nzchar(sibling_call_id)) {
              private$.approval_journal[[sibling_call_id]]
            } else {
              NULL
            }
          } else {
            sibling_record <- approval_record_content(sibling)
            candidate <- private$.approval_journal[[sibling@id]]
            if (
              !is.null(candidate) &&
                on_request_same_record(sibling_record, candidate$request) &&
                (is.null(candidate$batch_index) ||
                  identical(as.integer(candidate$batch_index), as.integer(idx)))
            ) {
              candidate
            } else {
              NULL
            }
          }
          if (!is.null(entry$result)) {
            return(ellmer::contents_replay(entry$result))
          }
          approval_result_content(
            sibling,
            error = "Not executed: another operation in this batch required approval."
          )
        }
      )
      result_turn <- ellmer::contents_replay(list(
        version = 1,
        class = "ellmer::UserTurn",
        props = list(contents = lapply(results, approval_record_content))
      ))
      # Record edited arguments in the assistant request so the result and its
      # originating request remain consistent after host edits.
      req_idx <- 0L
      updated_contents <- last@contents
      for (content_idx in seq_along(updated_contents)) {
        if (
          inherits(
            updated_contents[[content_idx]],
            "ellmer::ContentToolRequest"
          )
        ) {
          req_idx <- req_idx + 1L
          if (identical(as.integer(req_idx), as.integer(pending_index))) {
            updated_contents[[content_idx]] <- request
            break
          }
        }
      }
      last@contents <- updated_contents
      turns[[length(turns)]] <- last
      private$.chat$set_turns(on_request_restore_turns(
        c(turns, list(result_turn)),
        registered
      ))
      private$commit_approval_state("continuing")
      invisible(NULL)
    }
  )
}

approval_resume <- function(
  agent,
  path,
  decision,
  tool_input = NULL,
  usage_limits = NULL
) {
  private <- agent$.__enclos_env__$private
  if (isTRUE(private$run_active)) {
    approval_abort("Cannot resume approval during an active run.")
  }
  path <- approval_store_path(path)
  if (
    is.null(private$.approval_dir) ||
      !identical(dirname(path), private$.approval_dir)
  ) {
    approval_abort(
      "Approval path must belong to this Agent's configured approval_dir."
    )
  }
  lock <- approval_store_lock(path)
  on.exit(approval_store_unlock(lock), add = TRUE)
  record <- approval_store_read(path)
  validate_approval_record(record)
  if (!identical(record$status, "pending")) {
    approval_abort(
      c(
        "This approval is no longer pending and cannot be replayed.",
        "i" = "Inspect its execution journal and reconcile any indeterminate effects externally."
      ),
      class = "approval_consumed",
      status = record$status
    )
  }
  if (
    !identical(record$source$session_id, agent$session_id()) ||
      !identical(record$source$agent_id, agent$agent_id) ||
      !identical(record$working_dir, private$.working_dir)
  ) {
    approval_abort(
      "Approval session, Agent, and working directory must match the receiving Agent."
    )
  }
  for (field in c("parent_agent_id", "parent_run_id", "delegation_id")) {
    if (!identical(record$source[[field]], private[[paste0(".", field)]])) {
      approval_abort(
        "Approval delegation correlation must match the receiving Agent."
      )
    }
  }
  merge_run_context(private$.run_context, record$context)
  if (
    isTRUE(record$permissions$callback_required) &&
      is.null(agent$permissions$can_use_tool)
  ) {
    approval_abort(
      "Reattach a permission callback before resuming this approval."
    )
  }
  tool <- callable_tools(private$.chat$get_tools())[[
    record$pending$request$props$name
  ]]
  if (
    is.null(tool) ||
      isTRUE(tool@convert) ||
      !identical(approval_tool_fingerprint(tool), record$pending$fingerprint)
  ) {
    approval_abort(
      "Reattach the same raw-argument tool definition before resuming approval."
    )
  }
  decision <- match.arg(decision, c("approve", "deny"))
  tool_input <- tool_input %||% record$pending$request$props$arguments
  approval_validate_inputs(tool_input)
  if (
    identical(decision, "deny") &&
      !identical(tool_input, record$pending$request$props$arguments)
  ) {
    approval_abort("A denied request cannot also edit tool inputs.")
  }
  record$decision <- list(decision = decision, tool_input = tool_input)
  if (!is.null(usage_limits) && !S7::S7_inherits(usage_limits, UsageLimits)) {
    approval_abort("usage_limits must be a UsageLimits value or NULL.")
  }
  limits <- intersect_usage_limits(
    usage_limits %||% do.call(UsageLimits, record$usage_limits),
    intersect_usage_limits(
      do.call(UsageLimits, record$budget_ceiling),
      agent$usage_limits
    )
  )
  if (identical(decision, "approve")) {
    limit_status <- usage_limit_status(
      approval_usage(record$usage),
      limits,
      require_followup = TRUE
    )
    if (!is.null(limit_status)) {
      approval_abort(
        c(
          "The continuation has no remaining allowance for this operation.",
          "i" = "Supply explicit usage_limits within the saved and current Agent ceiling, or deny the operation."
        ),
        class = "approval_budget_exhausted"
      )
    }
  }
  record$usage_limits <- S7::props(limits)
  session <- record$session
  session <- map_conversation_snapshot(
    session,
    context = function(turns) {
      approval_replay_turns(turns, private$.chat$get_tools())
    },
    retained = function(turns) {
      approval_replay_turns(turns, tools = list())
    }
  )
  session$activity <- approval_replay_activity(session$activity)
  private$restore_session_payload(session, source = path)
  record$status <- "resuming"
  approval_store_write(path, record, lock)
  private$.pending_approval_path <- NULL
  private$.approval_resume <- list(
    path = path,
    record = record,
    lock = lock,
    executed = FALSE
  )
  private$.approval_ceilings <- record$ceilings %||% list(record$permissions)
  private$.approval_tools <- record$tools
  on.exit(
    {
      private$.approval_resume <- NULL
      private$.approval_ceilings <- list()
      private$.approval_tools <- NULL
      private$.approval_grant <- NULL
    },
    add = TRUE
  )
  agent$run_sync(
    run_instruction(
      paste(
        "Continue from the recorded tool result.",
        "Do not repeat completed or denied operations."
      ),
      "approval_continuation"
    ),
    usage_limits = limits,
    run_context = record$context
  )
}

approval_validate_inputs <- function(inputs) {
  approval_portable(inputs)
  approval_json_inputs(inputs)
  approval_no_replay_tags(inputs)
  if (!is.list(inputs) || (length(inputs) && !has_unique_names(inputs))) {
    approval_abort(
      "Tool inputs must be a uniquely named list of portable JSON values."
    )
  }
  invisible(inputs)
}

approval_denied_signatures <- function(effects) {
  denied <- Filter(
    function(entry) {
      !isTRUE(entry$executed) && identical(entry$status, "failed")
    },
    effects
  )
  unique(vapply(denied, function(entry) entry$signature, character(1)))
}

# Raw ellmer tools retain responsibility for their domain and schema validation.
# The durable boundary accepts only JSON-representable values, never NA/NaN/Inf.
approval_json_inputs <- function(value) {
  if (is.null(value)) {
    return(invisible(NULL))
  }
  if (is.list(value)) {
    if (!is.null(names(value)) && !has_unique_names(value)) {
      approval_abort("JSON object names must be unique non-empty strings.")
    }
    for (item in value) {
      approval_json_inputs(item)
    }
  } else if (
    !is.atomic(value) ||
      is.raw(value) ||
      is.complex(value) ||
      anyNA(value) ||
      (is.numeric(value) && !all(is.finite(value)))
  ) {
    approval_abort("Tool inputs must contain only finite JSON values.")
  }
  invisible(value)
}
