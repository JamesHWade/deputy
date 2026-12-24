# Model dispatch governance. ellmer owns provider IO and transport retries.

normalize_fallback_chats <- function(
  chats,
  primary,
  argument = "fallback_chats"
) {
  if (!is.list(chats)) {
    abort_deputy("{.arg {argument}} must be a list of Chats")
  }
  for (chat in chats) {
    validate_chat(chat)
    if (inherits(chat, "Agent") || identical(chat, primary)) {
      abort_deputy("Fallback templates must be independent ellmer Chats")
    }
    if (length(chat$get_turns()) || length(chat$get_tools())) {
      abort_deputy(
        "Fallback templates must have no conversation turns or tools"
      )
    }
  }
  # The caller can keep and change their templates without changing our policy.
  lapply(chats, clone_governed_chat)
}

# Keep only Deputy-owned registrations here. Public removal functions let us
# clone an active Chat without copying callbacks that close over its Agent.
# Existing caller callbacks remain registered and are cloned by ellmer.
install_request_callbacks <- function(agent) {
  private <- agent$.__enclos_env__$private
  chat <- private$.chat
  if (!is.function(chat$on_request_start)) {
    return(invisible(NULL))
  }
  callbacks <- list(
    on_request_start = function(turns) {
      request_start_async(agent, private, turns)
    },
    on_request_end = function(turn) end_model_request(agent, turn)
  )
  attr(chat, "deputy_request_callbacks") <- lapply(
    names(callbacks),
    function(name) {
      list(
        name = name,
        callback = callbacks[[name]],
        remove = chat[[name]](callbacks[[name]])
      )
    }
  )
  chat$conversation_id <- trace_conversation_id(private)
  invisible(NULL)
}

request_start_async <- function(agent, private, turns) {
  on_error <- function(error) {
    retain_pending_tool_results(agent, turns)
    rlang::cnd_signal(error)
  }
  run_after_hooks <- function() {
    state <- private$current_run_state
    pending <- utils::tail(turns, 1L)[[1L]]
    # A round's results go on with what hooks said about its calls.
    from_hooks <- private$.hook_context
    context <- if (!is.null(state) && has_tool_results(pending)) {
      waiting_hook_context(agent)
    }
    start_request <- function(ignored = NULL) {
      if (length(context)) {
        hand_over_hook_context(agent)
      }
      begin_model_request(agent)
    }
    after_compaction <- function(compacted) {
      # A hook may have repeated what the removed turns said.
      if (!is.null(compacted) && has_tool_results(pending)) {
        private$.hook_context <- from_hooks
        context <<- waiting_hook_context(agent)
      }
      start_request()
    }
    # All tool results have settled; ellmer has not stored or dispatched
    # the pending user turn yet. Count its contents without appending it.
    # Compaction rewrites the turns the model is working from, so inside a run
    # it waits for the next run unless the context has passed the policy's
    # in-run ceiling. A run waiting to wrap up stops at this request, so there
    # is nothing to compact for. A request that follows a round's results with
    # hook context was prepared with them.
    prepared <- isTRUE(state$hook_context_prepared)
    if (prepared) {
      state$hook_context_prepared <- FALSE
    }
    if (
      !prepared &&
        state$task_requests > 0L &&
        !isTRUE(state$wrap_up_active) &&
        is.null(state$wrap_up_pending)
    ) {
      compacted <- private$maybe_auto_compact(
        messages = c(pending@contents, context),
        mid_run = TRUE
      )
      if (promises::is.promising(compacted)) {
        return(promises::then(compacted, after_compaction))
      }
    }
    start_request()
  }
  tryCatch(
    {
      # PostToolUse promises are waited for here because ellmer does not wait
      # for the tool-result callback. A stop a hook promised takes effect in
      # begin_model_request().
      held <- private$take_held_hooks()
      if (length(held)) {
        promises::then(
          promises::promise_all(.list = held),
          function(ignored) run_after_hooks()
        ) |>
          promises::catch(on_error)
      } else {
        res <- run_after_hooks()
        if (promises::is.promising(res)) {
          promises::catch(res, on_error)
        } else {
          promises::promise_resolve(res)
        }
      }
    },
    error = function(error) {
      retain_pending_tool_results(agent, turns)
      promises::promise_reject(error)
    }
  )
}

has_tool_results <- function(turn) {
  inherits(turn, "ellmer::UserTurn") &&
    any(vapply(
      turn@contents,
      inherits,
      logical(1),
      what = "ellmer::ContentToolResult"
    ))
}

has_tool_requests <- function(turn) {
  inherits(turn, "ellmer::AssistantTurn") &&
    any(vapply(
      turn@contents,
      inherits,
      logical(1),
      what = "ellmer::ContentToolRequest"
    ))
}

retain_pending_tool_results <- function(agent, request_turns) {
  pending <- utils::tail(request_turns, 1L)[[1L]]
  if (!has_tool_results(pending)) {
    return(invisible(NULL))
  }
  private <- agent$.__enclos_env__$private
  chat <- private$.chat
  current <- chat$get_turns()
  previous <- utils::head(request_turns, -1L)
  # The calls the run refused are kept marked as not run.
  pending@contents <- lapply(
    pending@contents,
    mark_not_run_result,
    state = private$current_run_state
  )
  # Compaction keeps the reply these results answer, though it may take
  # Claude's thinking out of it. If a host deliberately replaced that
  # conversation while we awaited, do not append orphaned tool results.
  last_reply <- function(turns) {
    remove_signed_thinking(utils::tail(turns, 1L))$turns
  }
  if (
    length(current) &&
      length(previous) &&
      identical(last_reply(current), last_reply(previous))
  ) {
    chat$set_turns(c(current, list(pending)))
  }
  invisible(NULL)
}

remove_request_callbacks <- function(chat) {
  callbacks <- attr(chat, "deputy_request_callbacks", exact = TRUE)
  for (callback in callbacks) {
    callback$remove()
  }
  attr(chat, "deputy_request_callbacks") <- NULL
  invisible(callbacks)
}

clone_governed_chat <- function(chat) {
  callbacks <- remove_request_callbacks(chat)
  on.exit(
    {
      if (length(callbacks)) {
        attr(chat, "deputy_request_callbacks") <- lapply(
          callbacks,
          function(callback) {
            callback$remove <- chat[[callback$name]](callback$callback)
            callback
          }
        )
      }
    },
    add = TRUE
  )
  args <- names(formals(chat$clone))
  cloned <- if (any(c("deep", "...") %in% args)) {
    chat$clone(deep = TRUE)
  } else {
    chat$clone()
  }
  if (identical(cloned, chat)) {
    abort_deputy("Chat cloning must return an independent instance")
  }
  cloned
}

# Stops a run that may not make its next model request.
check_model_request <- function(agent) {
  private <- agent$.__enclos_env__$private
  state <- private$current_run_state
  if (isTRUE(state$wrap_up_active)) {
    # A request the limit leaves for an answer; it is not checked against the
    # limit that allowed it. Checked now that any pending hooks have settled.
    if (!limit_wrap_up_may_ask(agent, state)) {
      cli_abort(
        "The governed run has stopped",
        class = c("deputy_run_stopped", "deputy_error")
      )
    }
  } else {
    status <- limit_status_before_request(
      agent,
      state,
      private$limit_status(
        require_followup = TRUE,
        limits = state$limits,
        time = TRUE
      )
    )
    if (!is.null(status)) {
      private$mark_usage_limit(status)
    }
  }
  if (isTRUE(private$should_stop)) {
    cli_abort(
      "The governed run has stopped",
      class = c("deputy_run_stopped", "deputy_error")
    )
  }
  invisible(NULL)
}

begin_model_request <- function(agent) {
  private <- agent$.__enclos_env__$private
  state <- private$current_run_state
  if (is.null(state)) {
    return(invisible(NULL))
  }
  # The round before this request has its results stored; only the next
  # round's can be left behind (retain_settled_tool_results()).
  state$settled_results <- NULL
  check_model_request(agent)
  if (isTRUE(state$wrap_up_active)) {
    limit_wrap_up_ask(agent, state)
  }
  private$current_outer_requests <- private$current_outer_requests + 1L
  state$request_number <- state$request_number + 1L
  state$task_requests <- state$task_requests + 1L
  state$request_turns_before <- length(private$.chat$get_turns())
  state$model_failure <- NULL
  private$record_run_event(private$agent_event(
    "request_start",
    request_number = state$request_number,
    fallback_index = state$fallback_index,
    provider = agent$provider()$name,
    model = agent$get_model()
  ))
  invisible(NULL)
}

end_model_request <- function(agent, turn) {
  private <- agent$.__enclos_env__$private
  state <- private$current_run_state
  if (is.null(state)) {
    return(invisible(NULL))
  }
  state$response_seen <- TRUE
  settle_hook_context(agent)
  # ellmer ends a request that was stopped part way with the partial turn:
  # an answer cut off is not the answer, and the run hands back instead. Nor
  # is a turn that asks for more tools.
  if (
    isTRUE(state$wrap_up_active) &&
      !inherits(turn, "ellmer::AssistantPartialTurn") &&
      !has_tool_requests(turn)
  ) {
    state$wrap_up_answered <- TRUE
  }
  private$record_run_event(private$agent_event(
    "request_end",
    request_number = state$request_number,
    provider = agent$provider()$name,
    model = agent$get_model(),
    outcome = "response"
  ))
  # ellmer awaits this callback's promise, so the next request waits for it.
  fire_post_model_request(agent, state)
}

# PostModelRequest, with the run's usage so far. Every model request of a run
# ends here: the task's, a structured request's and a compaction summary's.
# Returns a promise when a callback returned one, for the run to wait on.
fire_post_model_request <- function(agent, state) {
  private <- agent$.__enclos_env__$private
  fired <- private$fire_hook(
    "PostModelRequest",
    context = private$hook_context(
      usage = private$current_run_usage(),
      usage_limits = private$current_usage_limits,
      request_number = state$request_number,
      run_id = state$active_run_id
    )
  )
  if (promises::is.promising(fired)) {
    return(promises::then(fired, function(value) invisible(NULL)))
  }
  invisible(NULL)
}

record_model_failure <- function(agent, condition, structured = FALSE) {
  # Callback code can make HTTP requests too. In ordinary streams ellmer
  # records an AssistantPartialTurn after start callbacks and before IO, then
  # finalizes it before end callbacks. Require that public dispatch evidence.
  private <- agent$.__enclos_env__$private
  state <- private$current_run_state
  state$model_failure <- NULL
  if (!inherits(condition, c("httr2_failure", "httr2_http"))) {
    return(invisible(FALSE))
  }
  if (isTRUE(private$current_stream_controller$cancelled)) {
    return(invisible(FALSE))
  }
  turns <- private$.chat$get_turns()
  turn <- if (length(turns) > state$request_turns_before) {
    utils::tail(turns, 1L)[[1]]
  }
  partial <- inherits(turn, "ellmer::AssistantPartialTurn")
  # Structured value requests bypass request callbacks in ellmer 0.5.0 and
  # append their turn only after a response. A completed turn rules out IO
  # failure here too; preserve any subsequent application error as run_error.
  if ((!structured && !partial) || (structured && !is.null(turn) && !partial)) {
    return(invisible(FALSE))
  }
  state$model_failure <- condition
  private$record_run_event(private$agent_event(
    "request_error",
    request_number = private$current_run_state$request_number,
    provider = agent$provider()$name,
    model = agent$get_model(),
    condition = condition
  ))
  invisible(TRUE)
}

# Only transport failures known to be transient qualify. Authentication,
# validation, callbacks, and arbitrary application errors are terminal.
fallback_transport_error <- function(condition) {
  inherits(condition, "httr2_failure") ||
    any(vapply(
      c(408L, 429L, 500L, 502L, 503L, 504L),
      function(status) {
        inherits(condition, paste0("httr2_http_", status))
      },
      logical(1)
    ))
}

# Moves the run to its next fallback Chat. Returns the messages to send there,
# or NULL when there is none to move to.
try_chat_fallback <- function(agent, condition, messages) {
  private <- agent$.__enclos_env__$private
  state <- private$current_run_state
  if (
    isTRUE(private$should_stop) ||
      isTRUE(state$response_seen) ||
      private$current_tool_calls > 0L ||
      isTRUE(private$.approval_resume$executed) ||
      !identical(state$model_failure, condition) ||
      !fallback_transport_error(condition) ||
      state$fallback_index >= length(private$.fallback_chats)
  ) {
    return(NULL)
  }

  # Even content recorded upstream but not yet yielded locks out fallback.
  turns <- private$.chat$get_turns()
  added <- utils::tail(
    turns,
    max(0L, length(turns) - length(state$dispatch_turns))
  )
  if (
    any(vapply(
      added,
      function(turn) {
        inherits(turn, "ellmer::AssistantTurn") &&
          (!inherits(turn, "ellmer::AssistantPartialTurn") ||
            length(turn@contents) > 0L)
      },
      logical(1)
    ))
  ) {
    return(NULL)
  }

  usage <- private$current_run_usage()
  status <- usage_limit_status(usage, state$limits, require_followup = TRUE)
  if (!is.null(status)) {
    private$mark_usage_limit(status)
    return(NULL)
  }
  selected <- state$fallback_index + 1L
  replacement <- clone_governed_chat(private$.fallback_chats[[selected]])
  private$.conversation_state$set_prompt(
    replacement,
    private$.chat$get_system_prompt()
  )
  sent <- portable_turns(state$dispatch_turns)
  kept <- attr(sent, "kept")
  attr(sent, "kept") <- NULL
  left_out <- lost_uploads(c(sent, messages), private$.chat, replacement)
  if (!is.null(left_out)) {
    sent <- replace_uploads(sent)
    messages <- replace_uploads(messages)
  }
  # Nothing of this run is in these turns yet, so the turns dropped are all
  # from before it.
  dropped <- length(state$dispatch_turns) - length(sent)
  for (count in c(
    "turns_before",
    "request_turns_before",
    "transcript_turns_before"
  )) {
    state[[count]] <- state[[count]] - dropped
  }
  state$dispatch_turns <- sent
  replacement$set_turns(sent)
  # Adapt the current registry again to retain the same authority and working
  # directory. The replacement never imports executable tools from a template.
  replacement$set_tools(lapply(private$.chat$get_tools(), private$adapt_tool))
  remove_request_callbacks(private$.chat)
  unmark_chat_owner(private$.chat, agent)
  mark_chat_owner(replacement, agent)
  private$.chat <- replacement
  move_turn_positions(private, kept)
  replacement$on_tool_request(private$handle_tool_request)
  replacement$on_tool_result(private$handle_tool_result)
  rebind_tool_observers(agent)
  private$current_external_usage <- usage
  private$current_outer_requests <- 0L
  private$current_usage_baseline <- agent_usage_snapshot(replacement)
  state$fallback_index <- selected
  private$.fallback_position <- selected
  private$mark_usage_stale()
  install_request_callbacks(agent)
  private$record_run_event(private$agent_event(
    "fallback",
    fallback_index = selected,
    provider = agent$provider()$name,
    model = agent$get_model(),
    condition = condition,
    usage = usage,
    files_left_out = left_out
  ))
  messages
}

# An Agent marks the Chat it wraps, so set_chat() can't take over a Chat that
# still backs another Agent: rewiring it would bind that Agent's calls to the
# wrong permissions, hooks and tools. The weak reference frees the Chat once
# its Agent is gone.
# Every live Agent built on a Chat, held by weak reference: Agents may share a
# Chat, and set_chat() must not move one away from under another.
chat_owners <- function(chat) {
  refs <- attr(chat, "deputy_agent_owners", exact = TRUE)
  owners <- lapply(refs, function(ref) {
    if (rlang::is_weakref(ref)) rlang::wref_key(ref)
  })
  Filter(Negate(is.null), owners)
}

mark_chat_owner <- function(chat, agent) {
  owners <- chat_owners(chat)
  if (!any(vapply(owners, identical, logical(1), agent))) {
    owners <- c(owners, list(agent))
  }
  attr(chat, "deputy_agent_owners") <- lapply(owners, rlang::new_weakref)
  invisible(chat)
}

unmark_chat_owner <- function(chat, agent) {
  owners <- Filter(function(owner) !identical(owner, agent), chat_owners(chat))
  attr(chat, "deputy_agent_owners") <- if (length(owners)) {
    lapply(owners, rlang::new_weakref)
  }
  invisible(chat)
}

other_chat_owners <- function(chat, agent) {
  Filter(function(owner) !identical(owner, agent), chat_owners(chat))
}

# Agent$set_chat(): a host-selected replacement, moved between runs the way
# try_chat_fallback() moves a failed request. The new Chat receives the prompt,
# the history and this Agent's own adapted tools; the old Chat keeps no Deputy
# callbacks, observers or tools that could run outside the Agent.
replace_agent_chat <- function(agent, chat) {
  private <- agent$.__enclos_env__$private
  if (isTRUE(private$run_active)) {
    conversation_abort("Wait for the active run before replacing the Chat.")
  }
  if (!is.null(private$.pending_approval_path)) {
    approval_abort(
      "This Agent has a pending approval; resume or deny it before replacing the Chat."
    )
  }
  check_conversation_lease(agent, NULL)
  validate_chat(chat)
  if (inherits(chat, "Agent")) {
    abort_deputy("{.arg chat} must be an ellmer Chat, not an Agent")
  }
  check_incoming_conversation(chat)
  old <- private$.chat
  if (identical(chat, old)) {
    return(invisible(agent))
  }
  # Another Agent built on the same Chat would lose its tools and callbacks
  # when this one moves away.
  if (length(other_chat_owners(old, agent))) {
    abort_deputy(c(
      "This Agent's Chat is shared with another Agent",
      "i" = "Give each Agent its own Chat before replacing one."
    ))
  }
  if (length(other_chat_owners(chat, agent))) {
    abort_deputy("This Chat already belongs to another Agent")
  }
  if (length(chat$get_turns()) || length(chat$get_tools())) {
    abort_deputy("The new Chat must have no conversation turns or tools")
  }
  tools <- old$get_tools()
  native <- names(tools)[vapply(
    tools,
    inherits,
    logical(1),
    what = "ellmer::ToolBuiltIn"
  )]
  if (length(native)) {
    abort_deputy(c(
      "Provider-native tools can't move to another Chat: {.val {native}}",
      "i" = "Remove them with {.code $set_tools()} before replacing the Chat."
    ))
  }

  # If moving fails, the destination is returned empty, with its own prompt,
  # so the caller can retry with it.
  destination_prompt <- chat$get_system_prompt()
  moved_turns <- portable_turns(old$get_turns())
  kept <- attr(moved_turns, "kept")
  attr(moved_turns, "kept") <- NULL
  if (!is.null(lost_uploads(moved_turns, old, chat))) {
    moved_turns <- replace_uploads(moved_turns)
  }
  # The old Chat is untouched until the move succeeds; only the observer
  # removers and the result reader are rebound, so keep them to restore.
  removers <- private$.tool_observer_removers
  reader <- private$.tool_result_reader
  moved <- tryCatch(
    {
      private$.conversation_state$set_prompt(chat, old$get_system_prompt())
      chat$set_turns(moved_turns)
      chat$set_tools(tools)
      private$.chat <- chat
      private$rewire_chat_runtime()
      NULL
    },
    error = function(error) error
  )
  if (!is.null(moved)) {
    private$.chat <- old
    private$.tool_observer_removers <- removers
    private$.tool_result_reader <- reader
    # Tool callbacks on the destination are cleared on success too (see
    # set_chat()); here they may be Deputy's own, half installed.
    try(clear_chat_tool_callbacks(chat), silent = TRUE)
    try(chat$set_tools(list()), silent = TRUE)
    try(chat$set_turns(list()), silent = TRUE)
    try(
      private$.conversation_state$set_prompt(chat, destination_prompt),
      silent = TRUE
    )
    rlang::cnd_signal(moved)
  }
  # Only after the destination Chat has been rewired.
  move_turn_positions(private, kept)
  unmark_chat_owner(old, agent)
  mark_chat_owner(chat, agent)
  # Fallbacks start again from the new primary Chat.
  private$.fallback_position <- 0L
  private$mark_usage_stale()
  # The Agent now runs on the new Chat, so failing to clear the old one is
  # reported rather than presented as a failed swap.
  cleared <- tryCatch(
    {
      clear_chat_tool_callbacks(old)
      old$set_tools(list())
      NULL
    },
    error = function(error) error
  )
  if (!is.null(cleared)) {
    cli::cli_warn(
      c(
        "The Agent now uses the new Chat, but the old Chat couldn't be cleared.",
        "i" = "Don't reuse the old Chat; its tools may still be bound to this Agent."
      ),
      parent = cleared
    )
  }
  invisible(agent)
}

# Reasoning content carries a signature or encrypted state that only the
# provider which produced it accepts, so history moving to another Chat keeps
# every other content type. An assistant turn that held only reasoning (a
# response stopped while thinking) is dropped: providers reject empty
# assistant messages, and they accept consecutive user messages.
# The result records the original positions of the turns it keeps as the
# "kept" attribute.
portable_turns <- function(turns) {
  turns <- lapply(turns, function(turn) {
    if (!inherits(turn, "ellmer::AssistantTurn")) {
      return(turn)
    }
    keep <- Filter(
      function(content) !inherits(content, "ellmer::ContentThinking"),
      turn@contents
    )
    if (length(keep) == length(turn@contents)) {
      return(turn)
    }
    if (length(keep) == 0L) {
      return(NULL)
    }
    turn@contents <- keep
    turn
  })
  kept <- which(!vapply(turns, is.null, logical(1)))
  structure(turns[kept], kept = kept)
}

# What an Agent keeps by a turn's position, such as cleared tool results and
# notes, moves with the turns of its new Chat. `kept` is from portable_turns().
move_turn_positions <- function(private, kept) {
  private$.conversation_state$remap_context(private$.chat, kept)
  offset <- private$.conversation_state$position_offset(private$.chat)
  private$.activity_overlay <- overlay_remap(
    private$.activity_overlay,
    kept,
    offset
  )
  private$.note_overlay <- overlay_remap(private$.note_overlay, kept, offset)
  invisible(NULL)
}

# ellmer resets a cancelled controller when a stream starts. A governed stream
# starts lazily, so reset once the run is accepted, before a host such as
# shinychat reads the controller for the new run.
reset_stream_controller <- function(controller) {
  if (
    inherits(controller, "ellmer_stream_controller") &&
      isTRUE(controller$cancelled)
  ) {
    controller$reset()
  }
  invisible(controller)
}

register_tool_observer <- function(agent, phase, callback) {
  check_conversation_lease(agent, NULL)
  private <- agent$.__enclos_env__$private
  method <- paste0("on_tool_", phase)
  field <- paste0(".tool_", phase, "_observers")
  remove <- private$.chat[[method]](callback)
  private$.tool_observer_id <- private$.tool_observer_id + 1L
  id <- as.character(private$.tool_observer_id)
  private[[field]][[id]] <- callback
  private$.tool_observer_removers[[id]] <- remove
  function() {
    check_conversation_lease(agent, NULL)
    remove <- private$.tool_observer_removers[[id]]
    if (is.function(remove)) {
      remove()
    }
    private$.tool_observer_removers[[id]] <- NULL
    private[[field]][[id]] <- NULL
    invisible(NULL)
  }
}

rebind_tool_observers <- function(agent) {
  private <- agent$.__enclos_env__$private
  private$.tool_observer_removers <- list()
  for (phase in c("request", "result")) {
    field <- paste0(".tool_", phase, "_observers")
    method <- paste0("on_tool_", phase)
    for (id in names(private[[field]])) {
      private$.tool_observer_removers[[id]] <- private$.chat[[method]](private[[
        field
      ]][[id]])
    }
  }
  invisible(NULL)
}
