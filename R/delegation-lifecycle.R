lead_child_artifact_routing <- function(child) {
  policy <- child$context_policy
  list(
    offload_dir = policy$offload_dir,
    session_id = child$session_id()
  )
}

# Keep rejected input inspectable without retaining arbitrary objects or unbounded
# task text in lifecycle events. Validation follows admission, before dispatch.
delegation_task_label <- function(task, max_bytes) {
  tryCatch(
    {
      text <- if (S7::S7_inherits(task, DelegationInput)) task$task else task
      text <- delegation_text(text, "task")
      if (nchar(text, type = "bytes") > max_bytes) {
        return("<oversized delegation input>")
      }
      text
    },
    error = function(error) {
      if (
        inherits(error, "deputy_delegation_input_error") &&
          identical(error$reason, "oversized")
      ) {
        "<oversized delegation input>"
      } else {
        "<invalid delegation input>"
      }
    }
  )
}

# One admitted record per delegation, independent of child completion order.
lead_admit_delegation <- function(lead, definition, task, correlation) {
  private <- lead$.__enclos_env__$private
  id <- correlation$delegation_id
  private$subagent_runs[[id]] <- list(
    agent_name = definition$name,
    agent_id = NULL,
    parent_agent_id = correlation$parent_agent_id,
    parent_delegation_id = correlation$parent_delegation_id,
    depth = correlation$depth,
    root_agent_id = correlation$root_agent_id,
    task = delegation_task_label(task, private$delegation_max_bytes),
    session_id = NULL,
    run_id = NULL,
    parent_run_id = correlation$parent_run_id,
    delegation_id = id,
    tool_call_id = correlation$tool_call_id,
    # The host conversation the lifecycle owner was answering in, so a host
    # can save the delegation with that conversation.
    host_conversation_id = private$.conversation_id,
    run_context = correlation$run_context,
    admitted_at = Sys.time(),
    started_at = as.POSIXct(NA_real_, origin = "1970-01-01", tz = "UTC"),
    completed_at = as.POSIXct(NA_real_, origin = "1970-01-01", tz = "UTC"),
    status = "queued",
    stop_reason = NULL,
    finish_reason = NULL,
    cut_off = FALSE,
    refusal = NULL,
    error = NULL,
    hook_error = NULL,
    result = NULL,
    usage = NULL,
    agent_result = NULL,
    turns = list(),
    manifest = NULL,
    working_context = NULL,
    artifact_routing = NULL
  )
  lead_observe_status(lead, id, "admitted")
  id
}

lead_bind_delegation <- function(lead, id, child, manifest = NULL) {
  private <- lead$.__enclos_env__$private
  record <- private$subagent_runs[[id]]
  record$manifest <- manifest
  record$agent_id <- child$agent_id
  record$session_id <- child$session_id()
  # A retained specialist already has history; this delegation's own turns
  # start after it.
  record$turns_before <- length(tryCatch(child$turns(), error = function(e) {
    list()
  }))
  record$run_context <- child$run_context
  record$artifact_routing <- lead_child_artifact_routing(child)
  private$subagent_runs[[id]] <- record
  lead_observe_status(lead, id, "prepared")
  invisible(NULL)
}

# A child's conversation as its model has it. Subagent activity its own chat
# shows (from its own subagents, for its own viewer) and notes its host added
# aren't part of it, so the lead's views of the child never carry them.
lead_child_turns <- function(child) {
  child$get_turns(activity = FALSE, notes = FALSE)
}

lead_delegation_records <- function(lead, messages = FALSE, usage = FALSE) {
  private <- lead$.__enclos_env__$private
  unname(lapply(private$subagent_runs, function(record) {
    child <- private$active_subagents[[record$delegation_id]]
    if (!is.null(child) && is.na(record$completed_at)) {
      record$run_id <- child$.__enclos_env__$private$current_run_id
      record$artifact_routing <- lead_child_artifact_routing(child)
      record$artifacts <- child$.__enclos_env__$private$delegation_artifacts
      record$references <- lapply(record$artifacts, function(ref) {
        ref$scope <- private$delegation_scope
        ref
      })
      if (messages) {
        record$turns <- lead_child_turns(child)
      }
      if (usage) {
        record$usage <- child$.__enclos_env__$private$current_run_usage()
      }
    }
    record
  }))
}

delegation_status <- function(result, error = NULL) {
  if (!is.null(error)) {
    return("failed")
  }
  if (is.null(result)) {
    return("not_started")
  }
  switch(
    result$stop_reason,
    complete = "completed",
    error = "failed",
    provider_error = "failed",
    approval_pending = "suspended",
    "stopped"
  )
}

lead_settle_delegation <- function(
  lead,
  id,
  child = NULL,
  result = NULL,
  error = NULL,
  stop_reason = NULL,
  observe = TRUE
) {
  private <- lead$.__enclos_env__$private
  record <- private$subagent_runs[[id]]
  if (!is.na(record$completed_at)) {
    return(invisible(record))
  }
  child_private <- if (!is.null(child)) child$.__enclos_env__$private
  last_result <- if (!is.null(child)) child$last_run()
  record$run_id <- result$run_id %||% child_private$current_run_id
  record$status <- delegation_status(result, error)
  record$stop_reason <- result$stop_reason %||%
    last_result$stop_reason %||%
    record$cancel_reason %||%
    stop_reason %||%
    if (!is.null(error)) "error" else "not_started"
  # The finish reason of the child's final response, so a lead can tell an
  # answer the provider cut short from a finished one.
  response_result <- result %||%
    if (identical(last_result$delegation_id, id)) {
      last_result
    }
  record$finish_reason <- response_result$finish_reason
  record$cut_off <- isTRUE(response_result$cut_off)
  record$refusal <- response_result$ending$refusal
  record$error <- if (!is.null(error)) conditionMessage(error)
  record$input_error <- if (inherits(error, "deputy_delegation_input_error")) {
    error$reason
  }
  record$result <- result$response %||% last_result$response
  # What a child stopped before it answered gathered: its outcome's answer.
  record$gathered <- response_result$gathered
  record$usage <- result$usage %||% child_private$last_run_usage
  record$agent_result <- result
  record$artifacts <- child_private$delegation_artifacts %||% list()
  if (!is.null(child)) {
    record$artifact_routing <- lead_child_artifact_routing(child)
  }
  record$turns <- if (!is.null(child)) {
    tryCatch(lead_child_turns(child), error = function(e) list())
  } else {
    list()
  }
  record$working_context <- if (!is.null(child)) {
    list(
      system_prompt = child$get_system_prompt(),
      turns = child$get_context_turns()
    )
  }
  record$completed_at <- Sys.time()
  private$subagent_runs[[id]] <- record
  lead_prepare_outcome(lead, id)
  if (observe) {
    lead_observe_status(lead, id, "settled")
  }
  invisible(private$subagent_runs[[id]])
}

lead_delegation_hook <- function(lead, id, event, definition = NULL) {
  private <- lead$.__enclos_env__$private
  record <- private$subagent_runs[[id]]
  args <- list(
    event = event,
    agent_name = record$agent_name,
    task = record$task,
    context = private$hook_context(
      agent_definition = definition,
      status = record$status,
      stop_reason = record$stop_reason,
      error = record$error,
      tool_call_id = record$tool_call_id,
      parent_agent_id = record$parent_agent_id,
      parent_run_id = record$parent_run_id,
      child_agent_id = record$agent_id,
      child_agent_name = record$agent_name,
      child_run_id = record$run_id,
      child_run_context = record$run_context,
      delegation_id = id
    )
  )
  if (identical(event, "SubagentStop")) {
    args["result"] <- list(record$result)
  }
  fire_with_errors(
    lead$hooks,
    function() do.call(private$fire_hook, args),
    function(errors) record_delegation_hook_errors(lead, id, errors)
  )
}

record_delegation_hook_errors <- function(lead, id, errors) {
  private <- agent_private(lead)
  record <- private$subagent_runs[[id]]
  if (is.null(record) || !length(errors)) {
    return(invisible(NULL))
  }
  messages <- vapply(
    errors,
    function(error) paste0(error$event, ": ", error$error),
    character(1)
  )
  record$hook_error <- paste(
    c(record$hook_error, messages),
    collapse = "\n"
  )
  private$subagent_runs[[id]] <- record
  invisible(NULL)
}

# Both callers reserve usage before starting this promise. Always release it,
# including when a start observer cancels before the child's first request.
lead_run_delegation_async <- function(
  lead,
  private,
  usage_owner,
  usage_private,
  id,
  child,
  definition,
  task,
  limits,
  run
) {
  cleanup <- function() {
    usage_private$release_delegation_usage(id)
    private$active_subagents[[id]] <- NULL
    release_delegation_binding(lead, id)
  }
  result <- NULL
  error <- NULL
  started <- FALSE

  finish <- function() {
    record <- lead_settle_delegation(
      lead,
      id,
      child,
      result,
      error,
      stop_reason = private$subagent_runs[[id]]$cancel_reason %||%
        private$stop_reason,
      observe = FALSE
    )
    usage_private$release_delegation_usage(id)
    tree_child_usage(usage_owner, record$usage %||% AgentUsage())
    usage_private$current_external_usage <- agent_usage_add(
      usage_private$current_external_usage %||% AgentUsage(),
      record$usage %||% AgentUsage()
    )
    emit_done <- function() {
      lead_observe_status(lead, id, "settled")
      list(
        result = result,
        error = error,
        status = private$subagent_runs[[id]]$status
      )
    }
    record_stop_error <- function(condition) {
      error <<- condition
      record <- private$subagent_runs[[id]]
      record$hook_error <- paste(
        c(record$hook_error, conditionMessage(condition)),
        collapse = "\n"
      )
      record$status <- "failed"
      record$error <- conditionMessage(condition)
      private$subagent_runs[[id]] <- record
      emit_done()
    }
    if (!started) {
      return(promises::promise_resolve(emit_done()))
    }
    fired <- tryCatch(
      lead_delegation_hook(lead, id, "SubagentStop"),
      error = function(condition) condition
    )
    if (inherits(fired, "condition")) {
      return(promises::promise_resolve(record_stop_error(fired)))
    }
    if (promises::is.promising(fired)) {
      promises::then(
        fired,
        onFulfilled = function(ignored) emit_done(),
        onRejected = record_stop_error
      )
    } else {
      promises::promise_resolve(emit_done())
    }
  }

  run_child <- function() {
    pending <- delegation_wrap_up_pending(usage_private, private)
    if (
      !is.null(pending) && is.null(private$subagent_runs[[id]]$cancel_reason)
    ) {
      private$subagent_runs[[id]]$cancel_reason <- pending$reason
    }
    if (
      isTRUE(private$should_stop) ||
        !is.null(private$subagent_runs[[id]]$cancel_reason)
    ) {
      return(finish())
    }
    child_promise <- tryCatch(
      if (is.null(run)) {
        child$run_async(task, usage_limits = limits)
      } else {
        run()
      },
      error = function(condition) condition
    )
    if (inherits(child_promise, "condition")) {
      error <<- child_promise
      return(finish())
    }
    if (promises::is.promising(child_promise)) {
      promises::then(
        child_promise,
        onFulfilled = function(val) {
          result <<- val
          finish()
        },
        onRejected = function(condition) {
          error <<- condition
          finish()
        }
      )
    } else {
      result <<- child_promise
      finish()
    }
  }

  step <- tryCatch(
    {
      pending <- delegation_wrap_up_pending(usage_private, private)
      if (
        !is.null(pending) && is.null(private$subagent_runs[[id]]$cancel_reason)
      ) {
        private$subagent_runs[[id]]$cancel_reason <- pending$reason
      }
      if (
        !isTRUE(private$should_stop) &&
          is.null(private$subagent_runs[[id]]$cancel_reason)
      ) {
        record <- private$subagent_runs[[id]]
        record$status <- "running"
        record$started_at <- Sys.time()
        private$subagent_runs[[id]] <- record
        private$active_subagents[[id]] <- child
        lead_observe_status(lead, id, "running")
        started <- TRUE
        fired <- lead_delegation_hook(lead, id, "SubagentStart", definition)
        if (promises::is.promising(fired)) {
          promises::then(
            fired,
            onFulfilled = function(ignored) run_child(),
            onRejected = function(condition) {
              error <<- condition
              finish()
            }
          )
        } else {
          run_child()
        }
      } else {
        finish()
      }
    },
    error = function(condition) {
      error <<- condition
      finish()
    }
  )
  done <- promises::finally(step, cleanup)
  track_subagent_promise(private, id, done)
  done
}

track_subagent_promise <- function(private, id, promise) {
  tracked <- NULL
  tracked <- promises::finally(
    promises::catch(promise, function(ignored) NULL),
    function() {
      if (identical(private$active_subagent_promises[[id]], tracked)) {
        private$active_subagent_promises[[id]] <- NULL
      }
    }
  )
  private$active_subagent_promises[[id]] <- tracked
  invisible(tracked)
}

# Foreground subagents started by `owner`'s current run (or all foreground
# subagents when no run ID is active), excluding background tasks which
# background_join() manages separately.
run_foreground_subagents <- function(owner) {
  private <- owner$.__enclos_env__$private
  ids <- unique(c(
    names(private$active_subagents),
    names(private$active_subagent_promises)
  ))
  background <- private$.background$tasks
  if (length(background)) {
    ids <- setdiff(
      ids,
      unlist(lapply(background, function(task) task$delegation_id))
    )
  }
  run_id <- private$current_run_id
  if (!is.null(run_id)) {
    ids <- ids[vapply(
      ids,
      function(id) {
        record <- private$subagent_runs[[id]]
        is.null(record) ||
          is.null(record$parent_run_id) ||
          identical(record$parent_run_id, run_id)
      },
      logical(1)
    )]
  }
  ids
}

# Interrupt graph descendants and foreground subagents of `owner` (#380).
cancel_foreground_subagents <- function(owner, reason, by = "caller") {
  interrupted <- isTRUE(graph_cancel_descendants(owner, reason, by = by))
  for (id in run_foreground_subagents(owner)) {
    interrupted <- isTRUE(interrupt_delegation(owner, id, reason, by = by)) ||
      interrupted
  }
  invisible(interrupted)
}

# Stop foreground subagents started by `owner`'s run and return a promise that
# resolves once every one of them has settled (or NULL when none are open).
subagents_join <- function(owner, reason = "parent_completed") {
  private <- owner$.__enclos_env__$private
  collect_pending <- function() {
    ids <- run_foreground_subagents(owner)
    if (!length(ids)) {
      return(list())
    }
    graph_cancel_descendants(owner, reason, by = "parent")
    for (id in ids) {
      interrupt_delegation(owner, id, reason, by = "parent")
      child <- private$active_subagents[[id]]
      if (!is.null(child)) {
        try(abandon_admitted_calls(child), silent = TRUE)
      }
    }
    Filter(
      promises::is.promising,
      unname(private$active_subagent_promises[ids])
    )
  }
  pending <- collect_pending()
  if (!length(pending)) {
    return(NULL)
  }
  wait_all <- function(promises_list) {
    promises::then(
      promises::promise_all(.list = promises_list),
      function(ignored) {
        more <- collect_pending()
        if (length(more)) {
          wait_all(more)
        } else {
          TRUE
        }
      }
    )
  }
  wait_all(pending)
}

lead_run_delegation <- function(
  lead,
  id,
  child,
  definition,
  task,
  limits = NULL,
  run = NULL,
  usage_owner = lead
) {
  private <- lead$.__enclos_env__$private
  usage_private <- usage_owner$.__enclos_env__$private
  lead_run_delegation_async(
    lead = lead,
    private = private,
    usage_owner = usage_owner,
    usage_private = usage_private,
    id = id,
    child = child,
    definition = definition,
    task = task,
    limits = limits,
    run = run
  )
}
