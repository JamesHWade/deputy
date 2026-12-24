# Graph routes reuse owned continuations; only the root owns lifecycle records.
check_graph_caller <- function(tree, caller) {
  private <- caller$.__enclos_env__$private
  if (
    is.null(tree) ||
      !identical(private$.delegation_tree, tree) ||
      !isTRUE(private$run_active) ||
      is.null(private$.delegation_id)
  ) {
    conversation_abort(
      "A graph route requires its caller's active governed run."
    )
  }
  root <- delegation_tree_root(tree)
  record <- root$.__enclos_env__$private$subagent_runs[[private$.delegation_id]]
  if (is.null(record) || !is.na(record$completed_at)) {
    conversation_abort("The graph caller is no longer active.")
  }
  invisible(NULL)
}

graph_ancestors <- function(root, caller) {
  if (identical(root, caller)) {
    return(list(root))
  }
  check_graph_caller(root$.__enclos_env__$private$.delegation_tree, caller)
  private <- root$.__enclos_env__$private
  id <- caller$.__enclos_env__$private$.delegation_id
  ancestors <- list()
  while (!is.null(id)) {
    record <- private$subagent_runs[[id]]
    agent <- private$active_subagents[[id]]
    if (is.null(record) || is.null(agent)) {
      conversation_abort("The graph invocation ancestry is unavailable.")
    }
    ancestors <- c(list(agent), ancestors)
    id <- record$parent_delegation_id
  }
  c(list(root), ancestors)
}

check_graph_ancestors <- function(root, caller) {
  private <- root$.__enclos_env__$private
  for (ancestor in graph_ancestors(root, caller)) {
    ap <- ancestor$.__enclos_env__$private
    record <- if (!is.null(ap$.delegation_id)) {
      private$subagent_runs[[ap$.delegation_id]]
    }
    if (
      (isTRUE(ap$run_active) && isTRUE(ap$should_stop)) ||
        !is.null(record$cancel_reason)
    ) {
      conversation_abort("The graph invocation or an ancestor has stopped.")
    }
  }
  invisible(NULL)
}

graph_descendants <- function(root, id = NULL) {
  records <- root$.__enclos_env__$private$subagent_runs
  ids <- names(records)
  if (is.null(id)) {
    return(ids[vapply(records, function(x) is.na(x$completed_at), logical(1))])
  }
  selected <- id
  repeat {
    children <- ids[vapply(
      records,
      function(record) {
        !is.null(record$parent_delegation_id) &&
          record$parent_delegation_id %in% selected
      },
      logical(1)
    )]
    added <- setdiff(children, selected)
    if (!length(added)) {
      break
    }
    selected <- c(selected, added)
  }
  selected
}

# Stops the runs below `agent`. `by` is who is recorded as having stopped
# them: their caller, or the parent when it is the parent's run that ended.
graph_cancel_descendants <- function(agent, reason, by = "caller") {
  private <- agent$.__enclos_env__$private
  tree <- private$.delegation_tree
  if (is.null(tree)) {
    return(invisible(FALSE))
  }
  root <- delegation_tree_root(tree)
  id <- if (identical(agent, root)) NULL else private$.delegation_id
  if (!identical(agent, root) && is.null(id)) {
    return(invisible(FALSE))
  }
  ids <- setdiff(graph_descendants(root, id), id)
  interrupted <- FALSE
  for (child_id in rev(ids)) {
    interrupted <- isTRUE(interrupt_delegation(root, child_id, reason, by)) ||
      interrupted
  }
  invisible(interrupted)
}

interrupt_delegation <- function(owner, id, reason, by = "caller") {
  private <- owner$.__enclos_env__$private
  record <- private$subagent_runs[[id]]
  if (
    is.null(record) ||
      !is.na(record$completed_at) ||
      !is.null(record$cancel_reason)
  ) {
    return(invisible(FALSE))
  }
  private$subagent_runs[[id]]$cancel_reason <- reason
  child <- private$active_subagents[[id]]
  if (!is.null(child)) {
    token <- if (!is.null(record$conversation_handle)) {
      conversation_entry(owner, record$conversation_handle)$token
    }
    child$.__enclos_env__$private$interrupt_run(reason, token, by = by)
  }
  invisible(TRUE)
}

# Asks the runs below `agent` to wrap up, as interrupts reach them.
wrap_up_descendants <- function(agent, reason) {
  private <- agent$.__enclos_env__$private
  tree <- private$.delegation_tree
  owner <- agent
  ids <- names(private$active_subagents)
  if (!is.null(tree)) {
    root <- delegation_tree_root(tree)
    id <- if (identical(agent, root)) NULL else private$.delegation_id
    if (!identical(agent, root) && is.null(id)) {
      return(invisible(FALSE))
    }
    owner <- root
    ids <- setdiff(graph_descendants(root, id), id)
  }
  # The agent's own limit or tool loop, with its counts, is not true of its
  # subagents, so they are told only that the run they work for is ending.
  pending <- private$current_run_state$wrap_up_pending
  if (!is.null(pending) && !identical(pending$reason, "wrap_up_requested")) {
    reason <- "The run you are working for is wrapping up."
  }
  asked <- FALSE
  for (child_id in ids) {
    asked <- isTRUE(wrap_up_delegation(owner, child_id, reason)) || asked
  }
  invisible(asked)
}

wrap_up_delegation <- function(owner, id, reason) {
  private <- owner$.__enclos_env__$private
  record <- private$subagent_runs[[id]]
  child <- private$active_subagents[[id]]
  if (
    is.null(record) ||
      is.null(child) ||
      !is.na(record$completed_at) ||
      !is.null(record$cancel_reason)
  ) {
    return(invisible(FALSE))
  }
  # Hosts call this from timers and observers, where an error would end the
  # Shiny session. A child that cannot be asked works on to its own end.
  tryCatch(
    {
      token <- if (!is.null(record$conversation_handle)) {
        conversation_entry(owner, record$conversation_handle)$token
      }
      child$.__enclos_env__$private$request_wrap_up_run(
        reason,
        token,
        by = "parent"
      )
    },
    error = function(error) invisible(FALSE)
  )
}

# The wrap-up a run is waiting on, so its delegations that have not started
# are not started.
delegation_wrap_up_pending <- function(...) {
  for (private in list(...)) {
    pending <- private$current_run_state$wrap_up_pending
    if (isTRUE(private$run_active) && !is.null(pending)) {
      return(pending)
    }
  }
  NULL
}

# Each ancestor registry runs once. Its explicit allow cannot hide a denial or
# stop from another ancestor, and forwarding never recurses through wrappers.
graph_fire_hooks <- function(agent, event, tool_name = NULL, ...) {
  private <- agent$.__enclos_env__$private
  ancestors <- private$.delegation_ancestors
  if (
    is.null(ancestors) ||
      !event %in% c("PreToolUse", "PostToolUse", "PostToolUseFailure")
  ) {
    return(agent$hooks$fire(event, tool_name = tool_name, ...))
  }
  root <- delegation_tree_root(private$.delegation_tree)
  args <- list(...)
  results <- lapply(c(ancestors, list(agent)), function(source) {
    registry <- source$hooks
    fire_with_errors(
      registry,
      function() {
        do.call(registry$fire, c(list(event, tool_name = tool_name), args))
      },
      function(errors) {
        record_delegation_hook_errors(root, private$.delegation_id, errors)
      }
    )
  })
  if (any(vapply(results, promises::is.promising, logical(1)))) {
    return(promises::then(
      promises::promise_all(
        .list = lapply(results, function(r) {
          if (promises::is.promising(r)) r else promises::promise_resolve(r)
        })
      ),
      function(results) merge_tool_hook_results(event, results)
    ))
  }
  merge_tool_hook_results(event, results)
}

# Merges the results of the hooks that ran for one tool event across a
# delegation tree: a denial wins, any stop stops, and contexts are joined.
merge_tool_hook_results <- function(event, results) {
  class <- if (event == "PreToolUse") {
    HookResultPreToolUse
  } else {
    HookResultPostToolUse
  }
  results <- Filter(function(x) S7::S7_inherits(x, class), results)
  if (!length(results)) {
    return(NULL)
  }
  stopped <- Filter(function(x) !x$continue, results)
  context <- Filter(
    Negate(is.null),
    lapply(results, function(x) x$additional_context)
  )
  context <- if (length(context)) {
    paste(unlist(context), collapse = "\n")
  } else {
    NULL
  }
  stop_reason <- if (length(stopped)) stopped[[1L]]$stop_reason else NULL
  if (event == "PreToolUse") {
    denied <- Filter(function(x) x$permission == "deny", results)
    return(HookResultPreToolUse(
      permission = if (length(denied)) "deny" else "allow",
      reason = if (length(denied)) denied[[1L]]$reason else NULL,
      continue = !length(stopped),
      additional_context = context,
      stop_reason = stop_reason
    ))
  }
  outputs <- Filter(
    Negate(is.null),
    lapply(results, function(x) x$updated_tool_output)
  )
  HookResultPostToolUse(
    continue = !length(stopped),
    suppress_output = any(vapply(
      results,
      function(x) x$suppress_output,
      logical(1)
    )),
    updated_tool_output = if (length(outputs)) outputs[[1L]] else NULL,
    additional_context = context,
    stop_reason = stop_reason
  )
}
