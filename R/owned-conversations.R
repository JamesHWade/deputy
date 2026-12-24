# Host-owned retained conversations share the ordinary delegation lifecycle.
# `message` is plain text, not a cli template.
conversation_abort <- function(message) {
  abort_deputy(cli_escape(message), class = "conversation")
}

conversation_entry <- function(owner, handle) {
  handle <- delegation_text(handle, "handle")
  entry <- owner$.__enclos_env__$private$owned_conversations[[handle]]
  if (is.null(entry)) {
    conversation_abort("Conversation handle is unavailable for this owner.")
  }
  entry
}

conversation_configuration <- function(agent) {
  private <- agent$.__enclos_env__$private
  list(
    tools = agent$get_tools(),
    prompt = agent$get_system_prompt(),
    provider = agent$provider(),
    chat = private$.chat,
    fallback = private$.fallback_chats,
    hooks = agent$hooks$count()
  )
}

check_conversation_owner <- function(owner) {
  private <- owner$.__enclos_env__$private
  if (
    !is.null(private$.conversation_owner) ||
      !is.null(attr(private$.chat, "deputy_conversation_owner", exact = TRUE))
  ) {
    conversation_abort("Recursive conversation ownership is not yet supported.")
  }
  check_conversation_access(owner, NULL)
}

validate_conversation_candidate <- function(owner, agent) {
  if (
    !inherits(agent, "Agent") ||
      inherits(agent, "LeadAgent") ||
      identical(owner, agent)
  ) {
    conversation_abort(
      "Retain a distinct standalone Agent; recursive delegation is not yet supported."
    )
  }
  op <- owner$.__enclos_env__$private
  cp <- agent$.__enclos_env__$private
  if (identical(op$.chat, cp$.chat)) {
    conversation_abort(
      "The owner and retained specialist must use distinct Chats."
    )
  }
  check_conversation_owner(owner)
  if (length(cp$owned_conversations)) {
    conversation_abort("Recursive conversation ownership is not yet supported.")
  }
  if (
    !is.null(attr(cp$.chat, "deputy_conversation_owner")) ||
      !is.null(attr(cp$.chat, "deputy_active_runtime", exact = TRUE)) ||
      length(attr(cp$.chat, "deputy_active_conversations", exact = TRUE)) >
        0L ||
      isTRUE(cp$run_active) ||
      !is.null(cp$.conversation_owner) ||
      !is.null(cp$.delegation_binding)
  ) {
    conversation_abort("The conversation is active or already owned.")
  }
  if (!is.null(cp$.approval_dir) || !is.null(cp$.pending_approval_path)) {
    conversation_abort(
      "Retained delegation does not support durable approvals."
    )
  }
  if (
    any(vapply(
      agent$get_tools(),
      function(tool) {
        source <- runtime_source_tool(tool)
        isTRUE(attr(source, "deputy_delegation_tool", exact = TRUE)) ||
          identical(source@name, "delegate_to_agent")
      },
      logical(1)
    ))
  ) {
    conversation_abort("Retained specialists cannot contain delegation tools.")
  }
  if (
    any(vapply(agent$get_tools(), inherits, logical(1), "ellmer::ToolBuiltIn"))
  ) {
    conversation_abort(
      "Provider-native tools cannot bind delegation governance."
    )
  }
  if (length(cp$.fallback_chats)) {
    conversation_abort(
      "Retained delegation currently requires one configured provider."
    )
  }
  invisible(NULL)
}

# Send a task now, or once the tasks already sent have settled. Each waiting
# task is admitted afresh when its turn comes, as if it were sent then; a task
# a model's tool call sent is dropped if that run has ended meanwhile. A woken
# task that finds the conversation busy again waits at the front, so the
# tasks keep their order.
continue_conversation_queued <- function(
  owner,
  handle,
  task,
  usage_limits,
  correlation = NULL,
  caller = owner,
  front = FALSE,
  admission = NULL,
  admit = NULL
) {
  # Evaluated now, as an unqueued task's are: a task sent from a loop must not
  # read the loop's later values when its turn comes.
  force(task)
  force(usage_limits)
  force(correlation)
  force(caller)
  force(admission)
  force(admit)
  entry <- conversation_entry(owner, handle)
  cp <- entry$agent$.__enclos_env__$private
  if (!entry$busy && !isTRUE(cp$run_active)) {
    return(continue_conversation(
      owner,
      handle,
      task,
      usage_limits,
      correlation,
      caller,
      admission
    ))
  }
  waiting <- promises::promise(function(resolve, reject) {
    entry$waiters <- if (front) {
      c(list(resolve), entry$waiters)
    } else {
      c(entry$waiters, list(resolve))
    }
  })
  promises::then(waiting, function(ignored) {
    # A task refused here starts no run, so no run's cleanup wakes the next
    # one: wake it before failing. If the refusal came after a run's cleanup
    # had already woken it, the extra wake is harmless: a task woken while
    # the conversation is busy waits again at the front.
    tryCatch(
      {
        run_id <- correlation$parent_run_id
        caller_private <- caller$.__enclos_env__$private
        if (
          !is.null(run_id) &&
            !(isTRUE(caller_private$run_active) &&
              identical(caller_private$current_run_id, run_id))
        ) {
          conversation_abort("The run that sent this task has ended.")
        }
        # A background task cancelled while it waited never starts.
        if (is.function(admit) && !isTRUE(admit())) {
          conversation_abort("The task was cancelled before it started.")
        }
        continue_conversation_queued(
          owner,
          handle,
          task,
          usage_limits,
          correlation,
          caller,
          front = TRUE,
          admission = admission,
          admit = admit
        )
      },
      error = function(error) {
        conversation_wake(entry)
        stop(error)
      }
    )
  })
}

# Let the oldest waiting task try again, or every one when the conversation
# is released (each then fails on the released handle).
conversation_wake <- function(entry, all = FALSE) {
  waiters <- entry$waiters
  if (!length(waiters)) {
    return(invisible(NULL))
  }
  woken <- if (all) waiters else waiters[1L]
  entry$waiters <- if (all) list() else waiters[-1L]
  later::later(function() {
    for (resolve in woken) {
      resolve(TRUE)
    }
  })
  invisible(NULL)
}

retain_conversation <- function(
  owner,
  agent,
  usage_limits,
  max_runs,
  initial_turns = NULL,
  fork = NULL,
  authorize = NULL,
  authorization = NULL,
  manifest = NULL
) {
  validate_conversation_candidate(owner, agent)
  op <- owner$.__enclos_env__$private
  cp <- agent$.__enclos_env__$private
  if (!is.null(op$.delegation_tree)) {
    conversation_abort(
      "Release the configured graph before retaining more agents."
    )
  }
  max_runs <- validate_positive_int(max_runs, "max_runs")
  if (is.null(max_runs) || length(op$owned_conversations) >= 32L) {
    conversation_abort(
      "Retained conversations require finite max_runs and at most 32 live handles."
    )
  }
  limits <- intersect_usage_limits(
    normalize_usage_limits(usage_limits),
    agent$usage_limits
  )
  # A root with a trusted-results policy admits only agents that satisfy it.
  trusted <- trusted_admit_conversation(owner, agent)
  previous_turns <- cp$.chat$get_turns()
  committed <- FALSE
  on.exit(
    if (!committed && !is.null(initial_turns)) {
      try(cp$.chat$set_turns(previous_turns), silent = TRUE)
    },
    add = TRUE
  )
  if (!is.null(initial_turns)) {
    cp$.chat$set_turns(initial_turns)
  }
  # A Chat may already be wrapped by another Agent. Retention transfers
  # execution authority to this Agent, so remove the other wrapper's callback
  # stacks and re-adapt the shared tools before recording the retained setup.
  cp$rewire_chat_runtime()
  attr(cp$.chat, "deputy_retained_runtime") <- TRUE
  entry <- new.env(parent = emptyenv())
  entry$agent <- agent
  entry$token <- new.env(parent = emptyenv())
  entry$limits <- limits
  entry$usage <- AgentUsage()
  entry$max_runs <- max_runs
  entry$ids <- character()
  entry$busy <- FALSE
  # Tasks waiting for the conversation, oldest first (see
  # continue_conversation_queued()).
  entry$waiters <- list()
  entry$configuration <- conversation_configuration(agent)
  entry$fork <- fork
  entry$authorize <- authorize
  entry$authorization <- authorization
  entry$manifest <- manifest
  entry$trusted <- trusted
  trusted_install_conversation(owner, agent, trusted)
  handle <- new_deputy_id("conversation_")
  if (is.environment(cp$.chat)) {
    attr(cp$.chat, "deputy_conversation_owner") <- entry$token
  }
  cp$.conversation_owner <- entry$token
  hook_registry_set_locked(cp$.hooks, TRUE)
  op$owned_conversations[[handle]] <- entry
  # Its reports may cite results the owner's model has to be able to read.
  op$install_tools(op$.chat$get_tools())
  committed <- TRUE
  handle
}

conversation_remaining <- function(limits, usage) {
  values <- usage_limits_remaining(limits, usage)
  if (anyNA(unlist(values))) {
    conversation_abort(
      "Cumulative usage is unavailable for the requested budget."
    )
  }
  # Time is per run: each continuation gets the whole time limit again.
  do.call(
    UsageLimits,
    c(
      values,
      list(
        max_seconds = limits$max_seconds,
        on_unknown_cost = limits$on_unknown_cost,
        on_exceed = limits$on_exceed
      )
    )
  )
}

conversation_snapshot_child_state <- function(cp) {
  list(
    inherited_conversation_id = cp$.inherited_conversation_id,
    parent_agent_id = cp$.parent_agent_id,
    parent_run_id = cp$.parent_run_id,
    delegation_id = cp$.delegation_id,
    guard = cp$.delegation_guard,
    observe = cp$.delegation_observe,
    binding = cp$.delegation_binding,
    hooks = cp$.hooks,
    ancestors = cp$.delegation_ancestors,
    trusted_results = cp$.trusted_results,
    trusted_sources = cp$.trusted_sources
  )
}

conversation_restore_child_state <- function(cp, snapshot) {
  cp$.inherited_conversation_id <- snapshot$inherited_conversation_id
  cp$.parent_agent_id <- snapshot$parent_agent_id
  cp$.parent_run_id <- snapshot$parent_run_id
  cp$.delegation_id <- snapshot$delegation_id
  cp$.delegation_guard <- snapshot$guard
  cp$.delegation_observe <- snapshot$observe
  cp$.delegation_binding <- snapshot$binding
  cp$.hooks <- snapshot$hooks
  cp$.delegation_ancestors <- snapshot$ancestors
  cp$.trusted_results <- snapshot$trusted_results
  cp$.trusted_sources <- snapshot$trusted_sources
  invisible(NULL)
}

conversation_validate_continuation <- function(
  owner,
  entry,
  child,
  cp,
  op,
  caller,
  caller_private,
  tree,
  task,
  usage_limits,
  admission,
  tool_call_id
) {
  if (!identical(caller, owner)) {
    check_graph_caller(tree, caller)
  }
  # Recheck host source authority before any retained-run state is admitted.
  # This must precede busy/run-slot checks and lifecycle admission so a denied
  # or stale source cannot consume a run slot or leave a sticky reservation.
  context_fork_reauthorize(entry)
  if (entry$busy || isTRUE(cp$run_active)) {
    conversation_abort(
      "Not sent: this agent is busy with another task. Try again later, or do without it."
    )
  }
  # After the busy check: a route's call runs under its own policy while busy.
  trusted_recheck_conversation(entry)
  if (length(entry$ids) >= entry$max_runs) {
    conversation_abort(paste(
      "Not sent: this agent has done as many tasks as it may be given",
      "(max_runs)."
    ))
  }
  if (!identical(entry$configuration, conversation_configuration(child))) {
    conversation_abort(
      "The retained configuration changed; release and explicitly adopt it again."
    )
  }
  if (!identical(cp$.conversation_owner, entry$token)) {
    conversation_abort("Conversation ownership has expired.")
  }
  task <- delegation_text(task, "task")
  if (nchar(task, type = "bytes") > op$delegation_max_bytes) {
    conversation_abort(
      paste0(
        "The task is over the limit of ",
        op$delegation_max_bytes,
        " bytes (delegation_max_bytes). Send a shorter one."
      )
    )
  }
  limits <- intersect_usage_limits(
    normalize_usage_limits(usage_limits),
    intersect_usage_limits(
      conversation_remaining(entry$limits, entry$usage),
      caller_private$derive_subagent_usage_limits(
        list(max_requests = NULL),
        # A background task has limits of its own, and is refused when they
        # leave its caller no room.
        tool_call_id = if (is.null(admission)) tool_call_id
      )
    )
  )
  limits <- intersect_usage_limits(limits, child$usage_limits)
  # A background start checks that its reservation leaves its caller room.
  if (is.function(admission)) {
    admission(limits)
  }
  list(task = task, limits = limits)
}

conversation_install_child_state <- function(
  owner,
  op,
  child,
  cp,
  caller,
  caller_private,
  tree,
  id,
  correlation,
  routed,
  old
) {
  if (!is.null(routed)) {
    cp$.trusted_results <- routed
    cp$.trusted_sources <- trusted_policy_sources(routed)
    cp$check_trusted_tools(child$get_tools())
  }
  cp$current_run_id <- NULL
  cp$last_run_usage <- AgentUsage()
  cp$.last_run_result <- NULL
  cp$delegation_artifacts <- list()
  cp$.parent_agent_id <- correlation$parent_agent_id
  cp$.parent_run_id <- correlation$parent_run_id
  # The task belongs to the conversation of whoever sent it, unless the host
  # named one for the retained agent itself.
  cp$.inherited_conversation_id <- trace_conversation_id(caller_private)
  cp$.delegation_id <- id
  cp$.delegation_binding <- list(mode = "retained", approval = "unsupported")
  ancestors <- if (is.null(tree)) {
    list(owner)
  } else {
    graph_ancestors(owner, caller)
  }
  cp$.delegation_guard <- function(tool_name, tool_input, context) {
    if (!is.null(old$guard)) {
      old$guard(tool_name, tool_input, context)
    }
    for (ancestor in ancestors) {
      decision <- permissions_check(
        ancestor$permissions,
        tool_name,
        tool_input,
        context
      )
      if (!S7::S7_inherits(decision, PermissionResultAllow)) {
        ellmer::tool_reject(
          decision$reason %||% "This call is not allowed."
        )
      }
    }
  }
  if (is.null(tree)) {
    runtime_hooks <- cp$.hooks$clone(deep = TRUE)
    hook_registry_set_locked(runtime_hooks, FALSE)
    for (event in c("PreToolUse", "PostToolUse", "PostToolUseFailure")) {
      local({
        selected <- event
        runtime_hooks$add(HookMatcher(
          selected,
          timeout = 0,
          callback = function(...) {
            forward_delegation_hook(owner, id, selected, ...)
          }
        ))
      })
    }
    hook_registry_set_locked(runtime_hooks, TRUE)
    cp$.hooks <- runtime_hooks
  } else {
    cp$.delegation_ancestors <- ancestors
  }
  if (!isTRUE(op$run_active) && !length(op$active_subagents)) {
    op$should_stop <- FALSE
  }
  cp$.delegation_observe <- function(event) {
    tryCatch(
      lead_observe_event(owner, id, event),
      error = function(error) lead_observation_error(owner, id, error)
    )
    invisible(NULL)
  }
  invisible(NULL)
}

continue_conversation <- function(
  owner,
  handle,
  task,
  usage_limits,
  correlation = NULL,
  caller = owner,
  admission = NULL
) {
  check_conversation_owner(owner)
  entry <- conversation_entry(owner, handle)
  op <- agent_private(owner)
  child <- entry$agent
  cp <- agent_private(child)
  caller_private <- agent_private(caller)
  tree <- op$.delegation_tree
  validated <- conversation_validate_continuation(
    owner = owner,
    entry = entry,
    child = child,
    cp = cp,
    op = op,
    caller = caller,
    caller_private = caller_private,
    tree = tree,
    task = task,
    usage_limits = usage_limits,
    admission = admission,
    tool_call_id = correlation$tool_call_id
  )
  task <- validated$task
  limits <- validated$limits
  correlation <- correlation %||%
    list(
      delegation_id = new_deputy_id("delegation_"),
      tool_call_id = NULL,
      parent_agent_id = caller$agent_id,
      parent_run_id = if (isTRUE(caller_private$run_active)) {
        caller_private$current_run_id
      } else {
        NULL
      },
      run_context = caller_private$effective_run_context()
    )
  # A graph member's route runs its target under the policy that admitted the
  # route, the member's combined with the target's, so the member's own
  # result types are published wherever its routes lead.
  routed <- NULL
  if (
    !identical(caller, owner) &&
      !is.null(entry$trusted) &&
      !is.null(caller_private$.trusted_results)
  ) {
    routed <- trusted_routed_policy(
      owner,
      caller_private$.trusted_results,
      entry$trusted$policy
    )
  }
  if (!is.null(tree)) {
    if (!handle %in% tree$handles) {
      conversation_abort("This handle is not part of the configured graph.")
    }
    check_graph_ancestors(owner, caller)
    tree_admission <- tree_admit(
      tree,
      correlation$delegation_id,
      caller_private$.delegation_id
    )
    correlation <- c(correlation, tree_admission)
  }
  id <- correlation$delegation_id
  old <- NULL
  owner_chat <- op$.chat
  handed_off <- FALSE
  cleanup <- function() {
    if (!is.null(tree)) {
      tree_settle(tree, id)
    }
    active <- setdiff(
      attr(owner_chat, "deputy_active_conversations", exact = TRUE),
      id
    )
    attr(owner_chat, "deputy_active_conversations") <- if (length(active)) {
      active
    } else {
      NULL
    }
    caller_private$release_delegation_usage(id)
    if (!is.null(old)) {
      conversation_restore_child_state(cp, old)
    }
    entry$busy <- FALSE
    entry$configuration <- conversation_configuration(child)
    conversation_wake(entry)
  }
  on.exit(
    {
      if (!handed_off) {
        cleanup()
        if (!is.null(op$subagent_runs[[id]])) {
          lead_settle_delegation(owner, id, stop_reason = "setup_failed")
        }
      }
    },
    add = TRUE
  )
  definition <- list(name = child$agent_name %||% "specialist")
  entry$busy <- TRUE
  id <- lead_admit_delegation(owner, definition, task, correlation)
  previous <- utils::tail(entry$ids, 1L)
  op$subagent_runs[[id]]$conversation_handle <- handle
  op$subagent_runs[[id]]$previous_delegation_id <- if (length(previous)) {
    previous
  } else {
    NULL
  }
  entry$ids <- c(entry$ids, id)
  caller_private$reserve_delegation_usage(id, limits)
  # Acquire before returning the promise, including before the first dispatch.
  old <- conversation_snapshot_child_state(cp)
  conversation_install_child_state(
    owner = owner,
    op = op,
    child = child,
    cp = cp,
    caller = caller,
    caller_private = caller_private,
    tree = tree,
    id = id,
    correlation = correlation,
    routed = routed,
    old = old
  )
  lead_bind_delegation(owner, id, child, entry$manifest)
  # Track work on the shared Chat too: another Agent wrapper must not adopt
  # this owner while its admitted child continuations are still outstanding.
  owner_chat <- op$.chat
  attr(owner_chat, "deputy_active_conversations") <- c(
    attr(owner_chat, "deputy_active_conversations", exact = TRUE),
    id
  )
  promise <- continue_conversation_async(
    owner = owner,
    op = op,
    id = id,
    child = child,
    cp = cp,
    caller = caller,
    definition = definition,
    task = task,
    limits = limits,
    entry = entry,
    tree = tree,
    cleanup = cleanup
  )
  handed_off <- TRUE
  promise
}

continue_conversation_async <- function(
  owner,
  op,
  id,
  child,
  cp,
  caller,
  definition,
  task,
  limits,
  entry,
  tree,
  cleanup
) {
  delegated <- tryCatch(
    lead_run_delegation(
      owner,
      id,
      child,
      definition,
      task,
      limits = limits,
      usage_owner = caller,
      run = function() {
        check_conversation_owner(owner)
        if (!is.null(tree)) {
          check_graph_ancestors(owner, caller)
        }
        stream <- cp$start_governed_stream(
          list(task),
          limits,
          child$run_context,
          conversation_token = entry$token
        )
        cp$collect_governed_stream(stream)
      }
    ),
    error = function(error) promises::promise_reject(error)
  )
  settled <- promises::then(delegated, function(outcome) {
    record <- op$subagent_runs[[id]]
    entry$usage <- agent_usage_add(entry$usage, record$usage %||% AgentUsage())
    op$subagent_runs[[id]]$cumulative_usage <- entry$usage
    if (!is.null(outcome$error)) {
      rlang::cnd_signal(outcome$error)
    }
    outcome$result %||%
      AgentResult(
        stop_reason = record$stop_reason,
        session_id = record$session_id,
        agent_id = record$agent_id,
        agent_name = record$agent_name,
        parent_agent_id = record$parent_agent_id,
        parent_run_id = record$parent_run_id,
        delegation_id = id,
        run_context = record$run_context
      )
  })
  final <- promises::finally(settled, cleanup)
  track_subagent_promise(op, id, final)
  final
}

# Raises the count limits of the conversation's running task by `increment`,
# within what its owner's run has left after its usage and the other tasks'
# reservations, and within the handle's remaining budget and the retained
# agent's own limits. Returns the increase granted, or NULL.
extend_conversation <- function(owner, handle, increment) {
  if (!S7::S7_inherits(increment, UsageLimits)) {
    cli_abort("{.arg usage_limits} must be created with UsageLimits()")
  }
  entry <- conversation_entry(owner, handle)
  op <- agent_private(owner)
  if (!is.null(op$.delegation_tree)) {
    conversation_abort(
      "Extending the task of a delegation graph member is not supported."
    )
  }
  child <- entry$agent
  cp <- agent_private(child)
  id <- utils::tail(entry$ids, 1L)
  record <- if (length(id)) op$subagent_runs[[id]]
  reservation <- if (length(id)) op$delegation_usage_reservations[[id]]
  current <- cp$current_usage_limits
  child_state <- cp$current_run_state
  if (
    !isTRUE(entry$busy) ||
      !isTRUE(cp$run_active) ||
      isTRUE(cp$should_stop) ||
      isTRUE(child_state$wrap_up_done) ||
      isTRUE(child_state$wrap_up_active) ||
      !is.null(child_state$wrap_up_pending) ||
      !identical(cp$.conversation_owner, entry$token) ||
      !identical(cp$.delegation_id, id) ||
      is.null(record) ||
      !is.na(record$completed_at) ||
      is.null(reservation) ||
      is.null(current)
  ) {
    return(NULL)
  }
  fields <- usage_limit_fields()
  room <- usage_limits_remaining(
    op$current_usage_limits %||% owner$usage_limits,
    if (isTRUE(op$run_active)) op$current_run_usage() else AgentUsage(),
    op$reserved_delegation_usage() - reservation[fields]
  )
  caps <- list(
    conversation_remaining(entry$limits, entry$usage),
    child$usage_limits
  )
  is_background <- isTRUE(op$run_active) && id %in% op$background_reservations
  # What is set aside for a task that wraps up includes its answer request
  # whenever its request limit is positive.
  wrap_up_requests <- identical(current$on_exceed, "wrap_up")
  values <- S7::props(current)
  granted <- list()
  for (field in fields) {
    more <- S7::prop(increment, field)
    have <- values[[field]]
    if (is.null(more) || is.null(have)) {
      next
    }
    desired <- as.numeric(have) + as.numeric(more)
    ceiling <- room[[field]]
    if (!is.null(ceiling)) {
      if (
        identical(field, "max_requests") &&
          wrap_up_requests &&
          desired > 0
      ) {
        ceiling <- ceiling - 1
      }
      if (is_background && field %in% c("max_requests", "max_tool_calls")) {
        ceiling <- ceiling - 1
      }
    }
    ceiling <- c(ceiling, lapply(caps, function(cap) S7::prop(cap, field)))
    if (!identical(field, "max_cost_usd")) {
      ceiling <- c(ceiling, .Machine$integer.max)
    }
    ceiling <- unlist(ceiling)
    if (anyNA(ceiling)) {
      next
    }
    target <- max(as.numeric(have), min(c(desired, ceiling)))
    granted[[field]] <- target - as.numeric(have)
    values[[field]] <- target
  }
  if (!length(granted) || !any(unlist(granted) > 0)) {
    return(NULL)
  }
  extended <- do.call(UsageLimits, values)
  cp$current_usage_limits <- extended
  if (!is.null(cp$current_run_state)) {
    cp$current_run_state$limits <- extended
  }
  op$reserve_delegation_usage(id, extended)
  do.call(UsageLimits, granted)
}

release_conversation <- function(owner, handle) {
  entry <- conversation_entry(owner, handle)
  if (!is.null(owner$.__enclos_env__$private$.delegation_tree)) {
    conversation_abort(
      "Release graph members together with release_agent_graph()."
    )
  }
  if (entry$busy) {
    conversation_abort(
      "Cancel and wait for settlement before releasing a busy conversation."
    )
  }
  op <- owner$.__enclos_env__$private
  cp <- entry$agent$.__enclos_env__$private
  if (is.environment(cp$.chat)) {
    attr(cp$.chat, "deputy_conversation_owner") <- NULL
  }
  cp$.conversation_owner <- NULL
  hook_registry_set_locked(cp$.hooks, FALSE)
  trusted_release_conversation(entry)
  op$owned_conversations[[handle]] <- NULL
  conversation_wake(entry, all = TRUE)
  conversation_remove_routes(owner, handle)
  # Release snapshots too; hosts can explicitly export them beforehand.
  op$subagent_runs[entry$ids] <- NULL
  invisible(NULL)
}

# Routes to a released agent can only fail, so they leave the owner's tools:
# the model no longer sees them, and later registry checks don't trip on them.
conversation_remove_routes <- function(owner, handle) {
  op <- owner$.__enclos_env__$private
  tools <- op$.chat$get_tools()
  dead <- vapply(
    tools,
    function(tool) {
      identical(
        attr(
          runtime_source_tool(tool),
          "deputy_composition_handle",
          exact = TRUE
        ),
        handle
      )
    },
    logical(1)
  )
  op$install_tools(tools[!dead])
  invisible(NULL)
}

check_incoming_conversation <- function(chat) {
  if (
    !is.null(attr(chat, "deputy_conversation_owner", exact = TRUE)) ||
      !is.null(attr(chat, "deputy_active_runtime", exact = TRUE)) ||
      length(attr(chat, "deputy_active_conversations", exact = TRUE))
  ) {
    conversation_abort("This Chat is already owned by a retained conversation.")
  }
}

check_conversation_initialization <- function(agent) {
  if (isTRUE(agent$.__enclos_env__$private$run_active)) {
    conversation_abort(
      "Wait for the active run before reinitializing an Agent."
    )
  }
  if (length(agent$.__enclos_env__$private$owned_conversations)) {
    conversation_abort(
      "Release retained conversations before reinitializing an Agent."
    )
  }
  check_conversation_lease(agent, NULL)
}

check_conversation_lease <- function(agent, token) {
  check_owner_children(agent)
  check_conversation_access(agent, token)
}

check_conversation_access <- function(agent, token) {
  private <- agent$.__enclos_env__$private
  active <- attr(private$.chat, "deputy_active_runtime", exact = TRUE)
  if (
    !is.null(active) &&
      !(isTRUE(private$run_active) && identical(active, private$current_run_id))
  ) {
    conversation_abort(
      "Wait for the active run before accessing this shared Chat."
    )
  }
  shared <- attr(private$.chat, "deputy_conversation_owner", exact = TRUE)
  if (
    !identical(private$.conversation_owner, token) ||
      (!is.null(shared) && !identical(shared, token))
  ) {
    conversation_abort(
      "This conversation must be run through its current owner."
    )
  }
  invisible(NULL)
}

# Registered without an owner-capturing closure, so collection can release leases.
finalize_owned_conversations <- function(owner) {
  finalize_delegation_graph(owner)
  private <- owner$.__enclos_env__$private
  for (entry in private$owned_conversations) {
    if (isTRUE(entry$busy)) {
      next
    }
    child <- entry$agent$.__enclos_env__$private
    if (identical(child$.conversation_owner, entry$token)) {
      child$.conversation_owner <- NULL
      hook_registry_set_locked(child$.hooks, FALSE)
      trusted_release_conversation(entry)
    }
    if (
      identical(attr(child$.chat, "deputy_conversation_owner"), entry$token)
    ) {
      attr(child$.chat, "deputy_conversation_owner") <- NULL
    }
  }
  invisible(NULL)
}

check_owner_children <- function(agent) {
  private <- agent$.__enclos_env__$private
  if (
    !isTRUE(private$run_active) &&
      (length(private$active_subagents) ||
        length(attr(
          private$.chat,
          "deputy_active_conversations",
          exact = TRUE
        )))
  ) {
    conversation_abort(
      "Wait for active child conversations before starting an owner run."
    )
  }
  invisible(NULL)
}
