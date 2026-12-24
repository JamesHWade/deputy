# The answer request a run limit leaves, unless the caller asks for a hard
# stop with `UsageLimits(on_exceed = "stop")`, and the one a host asks for with
# `$request_wrap_up()`. When a request, tool-call or time limit, a tool loop
# or the host's request ends a run in the middle of its work, the model gets
# one more request to answer with what it has. Token and cost ceilings are the
# exception: a run that has reached one, or that has too little left of one for
# the request to fit, stops at once, because the extra request is exactly what
# those limits are there to prevent.
#
# The request carries the same tools as those before it, since a model's
# reasoning and the prompt cache hold only for the tools they were made with.
# No call is run: one the model still makes is refused with the instruction to
# answer now, which takes a second request. A model that asks once more gets a
# third and last request with the tools taken away.

limit_wrap_up_reasons <- c(
  "request_limit",
  "tool_call_limit",
  "time_limit",
  "tool_loop",
  "wrap_up_requested"
)

# Limits that give way to a wrap-up the host asked for: the host wants an
# answer, and these allow one more request.
wrap_up_yielding_reasons <- c("request_limit", "tool_call_limit", "time_limit")

limit_wrap_up_answer_now <- paste(
  "Answer now with what you have gathered so far,",
  "and say what you could not check or finish."
)

limit_wrap_up_instruction <- paste(
  "A run limit was reached, so tool calls are no longer run.",
  limit_wrap_up_answer_now
)

# What a call made in the answer request is told.
limit_wrap_up_refusal <- paste(
  "Not run: tool calls are no longer run.",
  limit_wrap_up_answer_now
)

# The requests an answer may take: one, one more after its calls were refused,
# and a last one without tools.
limit_wrap_up_max_requests <- 3L

# What the model is told in the answer request, by why it is made.
limit_wrap_up_message <- function(status) {
  switch(
    status$reason,
    time_limit = paste(
      "The time limit for this run was reached,",
      "so tool calls are no longer run.",
      limit_wrap_up_answer_now
    ),
    tool_loop = paste(
      "A tool kept returning the same result,",
      "so tool calls are no longer run.",
      limit_wrap_up_answer_now
    ),
    wrap_up_requested = if (isTRUE(status$before_work)) {
      paste(
        c(
          status$host_reason,
          "You were asked to answer before gathering anything,",
          "so tool calls are not run.",
          "Answer now from what you already know,",
          "and say what you could not check or finish."
        ),
        collapse = " "
      )
    } else {
      paste(
        status$host_reason %||% "You were asked to stop working.",
        "Tool calls are no longer run.",
        limit_wrap_up_answer_now
      )
    },
    limit_wrap_up_instruction
  )
}

# What a call refused at a limit is told: that it did not run, and why. The
# counts, and what a host could change, are in usage_limit_message(), which
# goes to the host. The run ends or asks for an answer next, so there is
# nothing the model could do instead.
limit_refusal <- function(status) {
  switch(
    status$reason,
    # Says that the call was not run and gives the host's own reason.
    wrap_up_requested = status$message,
    time_limit = "Not run: the time limit was reached.",
    tool_loop = paste(
      "Not run: a tool kept returning the same result,",
      "so tool calls are no longer run."
    ),
    cost_unavailable = paste(
      "Not run: the cost of this run could not be worked out, so it stopped."
    ),
    paste0("Not run: the limit on ", status$label, " was reached.")
  )
}

# Callbacks waiting for a run's wrap-up, such as a hook's question to a
# person. They run once, when the run's wrap-up is set.
new_wrap_up_signal <- function() {
  signal <- new.env(parent = emptyenv())
  signal$callbacks <- list()
  signal$next_id <- 0L
  signal$fired <- FALSE
  signal
}

# Adds `callback`, or calls it at once when the wrap-up is already set.
# Returns a function that removes it.
wrap_up_signal_listen <- function(signal, callback) {
  if (signal$fired) {
    wrap_up_signal_call(callback)
    return(function() invisible(FALSE))
  }
  signal$next_id <- signal$next_id + 1L
  id <- as.character(signal$next_id)
  signal$callbacks[[id]] <- callback
  function() {
    removed <- !is.null(signal$callbacks[[id]])
    signal$callbacks[[id]] <- NULL
    invisible(removed)
  }
}

# The run's wrap-up is called from hosts' timers and Shiny observers, where an
# error would end the session: a failing callback is reported, not raised.
wrap_up_signal_call <- function(callback) {
  tryCatch(
    callback(),
    error = function(error) {
      cli::cli_warn(c(
        "A wrap-up callback failed.",
        "x" = "{conditionMessage(error)}"
      ))
    }
  )
  invisible(NULL)
}

wrap_up_signal_fire <- function(signal) {
  if (is.null(signal) || signal$fired) {
    return(invisible(FALSE))
  }
  signal$fired <- TRUE
  signal$fired_at <- run_clock()
  callbacks <- signal$callbacks
  signal$callbacks <- list()
  for (callback in callbacks) {
    wrap_up_signal_call(callback)
  }
  invisible(TRUE)
}

# `context$on_wrap_up` for the hooks of a call. Its environment holds only
# the signal.
wrap_up_observer <- function(signal) {
  force(signal)
  observer <- function(callback) {
    if (!is.function(callback)) {
      cli::cli_abort("{.arg callback} must be a function")
    }
    wrap_up_signal_listen(signal, callback)
  }
  attr(observer, "deputy_wrap_up_observer") <- TRUE
  observer
}

wrap_up_observer_fired <- function(observer) {
  is.function(observer) &&
    isTRUE(attr(observer, "deputy_wrap_up_observer", exact = TRUE)) &&
    isTRUE(environment(observer)$signal$fired)
}

# The run's wrap-up, set once; the first status is kept.
set_wrap_up_pending <- function(state, status) {
  if (!is.null(state$wrap_up_pending)) {
    return(invisible(FALSE))
  }
  state$wrap_up_pending <- status
  wrap_up_signal_fire(state$wrap_up_signal)
  invisible(TRUE)
}

# A hook's answer, or NULL as soon as the run's wrap-up is set if that comes
# first. The hook's later answer is then ignored, so a call held by a hook
# that waits on a person is refused at once.
race_wrap_up <- function(fired, signal) {
  if (!promises::is.promising(fired) || is.null(signal)) {
    return(fired)
  }
  if (signal$fired) {
    promises::catch(fired, function(error) NULL)
    return(promises::promise_resolve(NULL))
  }
  promises::promise(function(resolve, reject) {
    remove <- wrap_up_signal_listen(signal, function() resolve(NULL))
    promises::then(
      fired,
      onFulfilled = function(value) {
        remove()
        resolve(value)
      },
      onRejected = function(error) {
        remove()
        reject(error)
      }
    )
  })
}

# A wrap-up the host asked for, as a limit status the run can stop on. `by`
# is "parent" when the run's lead asked it, as its own wrap-up reached it.
wrap_up_request_status <- function(reason = NULL, by = "caller") {
  list(
    reason = "wrap_up_requested",
    label = "wrap-up request",
    on_exceed = "wrap_up",
    level = "info",
    by = by,
    host_reason = reason,
    message = paste(
      c("Not run: the run is wrapping up.", reason),
      collapse = " "
    )
  )
}

# A tool loop in a run that wraps up on its limits.
tool_loop_wrap_up_status <- function(message) {
  list(
    reason = "tool_loop",
    label = "repeated tool results",
    on_exceed = "wrap_up",
    message = message,
    notified = TRUE
  )
}

# Hard token and cost ceilings checked independently of request, tool-call
# and time limits, so a pending wrap-up cannot mask a reached ceiling.
hard_usage_limit_status <- function(agent, state) {
  private <- agent$.__enclos_env__$private
  limits <- state$limits %||%
    private$current_usage_limits %||%
    agent$usage_limits
  if (is.null(limits)) {
    return(NULL)
  }
  settings <- S7::props(limits)
  settings$max_requests <- NULL
  settings$max_tool_calls <- NULL
  settings$max_seconds <- NULL
  ceilings <- do.call(UsageLimits, settings)
  background_limit_status(
    private,
    private$current_run_usage(),
    ceilings,
    require_followup = TRUE
  )
}

# The limit a run stops on: the one reached, or the wrap-up the run is waiting
# on when that limit yields to it. A run that was stopped otherwise, or that
# reached a limit allowing no further request, keeps `status`.
wrap_up_precedence <- function(agent, state, status) {
  pending <- state$wrap_up_pending
  private <- agent$.__enclos_env__$private
  stopped_otherwise <- isTRUE(private$should_stop) &&
    !identical(private$stop_reason, pending$reason)
  if (
    is.null(pending) ||
      stopped_otherwise ||
      (!is.null(status) && !status$reason %in% wrap_up_yielding_reasons) ||
      !is.null(tree_usage_status(agent))
  ) {
    return(status)
  }
  hard <- hard_usage_limit_status(agent, state)
  if (!is.null(hard)) {
    return(hard)
  }
  pending
}

# Before each model request a NULL `status` still stops the run on its
# wrap-up.
limit_status_before_request <- function(agent, state, status) {
  status <- wrap_up_precedence(agent, state, status)
  if (!is.null(status) && identical(status, state$wrap_up_pending)) {
    agent$.__enclos_env__$private$last_limit_status <- status
  }
  status
}

# Whether the run that just ended on a limit is one that gets an answer
# request, before what that request would carry is looked at.
limit_wrap_up_due <- function(agent, state, structured, extraction) {
  private <- agent$.__enclos_env__$private
  status <- private$last_limit_status
  chat <- private$.chat
  !(isTRUE(state$wrap_up_done) ||
    !is.null(structured) ||
    !is.null(extraction) ||
    is.null(status) ||
    !isTRUE(private$should_stop) ||
    # The limit is why the run stopped, not an interrupt or a hook's stop
    # that arrived after it.
    !is.null(private$stop_requested_by) ||
    !identical(private$stop_reason, status$reason) ||
    !status$reason %in% limit_wrap_up_reasons ||
    !identical(status$on_exceed %||% state$limits$on_exceed, "wrap_up") ||
    !is.null(private$.approval_dir) ||
    !is.null(private$.pending_approval_path) ||
    # Protocol test doubles have no request callbacks to carry the request.
    !is.function(chat$on_request_start) ||
    !is.function(chat$set_tools) ||
    !is.function(chat$set_turns) ||
    # A budget shared with other agents has no room for a request nobody
    # admitted.
    !is.null(tree_usage_status(agent)))
}

# Whether the run that just ended on a limit should get its answer request,
# and the turns it would carry. Returns NULL when it should not.
limit_wrap_up_plan <- function(agent, state, structured, extraction) {
  if (!limit_wrap_up_due(agent, state, structured, extraction)) {
    return(NULL)
  }
  private <- agent$.__enclos_env__$private
  status <- private$last_limit_status
  turns <- private$.chat$get_turns()
  background <- background_results(agent)
  if (length(turns) <= state$turns_before) {
    # Asked before the model had answered anything: it answers the task from
    # what it knows.
    if (
      !identical(status$reason, "wrap_up_requested") ||
        !length(state$run_messages)
    ) {
      return(NULL)
    }
    status$before_work <- TRUE
    results <- c(state$run_messages, background$messages)
    if (!limit_wrap_up_fits(agent, state, status, results)) {
      return(NULL)
    }
    return(list(
      status = status,
      turns = turns,
      results = results,
      background = background$tasks
    ))
  }
  last <- turns[[length(turns)]]
  pending_results <- inherits(last, "ellmer::UserTurn") &&
    any(vapply(
      last@contents,
      inherits,
      logical(1),
      what = "ellmer::ContentToolResult"
    ))
  dangling_calls <- inherits(last, "ellmer::AssistantTurn") &&
    any(vapply(
      last@contents,
      inherits,
      logical(1),
      what = "ellmer::ContentToolRequest"
    ))
  # A model that has answered has nothing left to say, unless tasks it started
  # have ended since.
  if (!pending_results && !dangling_calls && !length(background$tasks)) {
    return(NULL)
  }
  # Pending results stay in the conversation as their own turn, ahead of the
  # question. They must not travel with the question instead: ellmer answers
  # every call of a conversation that ends on the model's calls with "Chat
  # ended before the tool could be invoked", so the calls would be answered
  # twice, first as never run.
  results <- background$messages
  plan <- list(
    status = status,
    turns = turns,
    results = results,
    background = background$tasks
  )
  # No call is run to read offloaded results with, so the ones the model has
  # not read are given in full, as far as the bound and context policy allow.
  expanded <- wrap_up_fit_full_results(agent, state, status, turns, results)
  if (!is.null(expanded)) {
    plan$results <- expanded$results
    plan$full <- expanded$full
    return(plan)
  }
  if (!limit_wrap_up_fits(agent, state, status, results)) {
    return(NULL)
  }
  plan
}

# Expands offloaded results within both the byte/character bound and the
# context policy's `max_tokens` (as well as usage token ceilings). When dense
# ASCII, CJK, emoji or truncation notes make the estimated request larger than
# allowed, reduces the character allowance until it fits or falls back to
# leaving the references in place.
wrap_up_fit_full_results <- function(agent, state, status, turns, results) {
  room <- floor(wrap_up_results_room(agent, status, results))
  if (!is.numeric(room) || is.na(room) || room <= 0) {
    return(NULL)
  }
  private <- agent$.__enclos_env__$private
  policy_max <- private$.context_policy$max_tokens

  # Compute the tightest token ceiling on the expanded request, if any.
  token_cap <- policy_max
  limits <- state$limits
  if (!is.null(limits)) {
    remaining <- usage_limits_remaining(limits, private$current_run_usage())
    limit_room <- unlist(remaining[c("max_input_tokens", "max_total_tokens")])
    if (length(limit_room) && all(is.finite(limit_room))) {
      token_cap <- min(c(token_cap, min(limit_room) - 1))
    }
  }

  for (attempt in seq_len(6L)) {
    full <- wrap_up_full_results(agent, state, turns, room)
    if (is.null(full)) {
      return(NULL)
    }
    with_full <- c(
      results,
      full$messages,
      if (!is.null(full$note)) list(full$note)
    )
    estimated <- limit_wrap_up_estimate_turns(
      agent,
      status,
      full$turns,
      with_full
    )
    fits_policy <- is.null(policy_max) ||
      (!is.na(estimated) && estimated <= policy_max)
    if (
      fits_policy &&
        limit_wrap_up_fits(agent, state, status, with_full, full$added)
    ) {
      return(list(full = full, results = with_full))
    }
    if (
      is.na(estimated) ||
        is.null(token_cap) ||
        token_cap <= 0 ||
        estimated <= 0 ||
        room <= 1
    ) {
      return(NULL)
    }
    next_room <- floor(room * (token_cap / estimated) * 0.9)
    if (next_room >= room) {
      next_room <- floor(room / 2)
    }
    if (next_room <= 0) {
      return(NULL)
    }
    room <- next_room
  }
  NULL
}

# Characters of offloaded results the answer request may carry: the bound,
# and no more than the policy's context limit leaves after the request as it
# stands.
wrap_up_results_room <- function(agent, status, results) {
  policy <- agent$.__enclos_env__$private$.context_policy
  if (is.null(policy)) {
    return(0)
  }
  budget <- wrap_up_results_budget(policy)
  if (is.null(policy$max_tokens)) {
    return(budget)
  }
  needed <- limit_wrap_up_estimate(
    agent,
    c(results, list(limit_wrap_up_message(status)))
  )
  if (is.na(needed)) {
    return(0)
  }
  min(
    budget,
    max(0, (policy$max_tokens - needed) * context_estimate_bytes_per_token)
  )
}

# Whether the run's limits leave room for the answer request.
limit_wrap_up_fits <- function(
  agent,
  state,
  status,
  results = list(),
  added = character()
) {
  # The request count is not checked again. Delegates get a budget that leaves
  # this answer its request, so only one that went on asking for tools in its
  # own answer can have used it, and the lead still answers then.
  # Results given in full in their place are counted whole, on top of the
  # references they stand in for.
  limit_wrap_up_affords(
    agent,
    state,
    c(results, list(limit_wrap_up_message(status)), as.list(added))
  )
}

# Whether the token and cost ceilings leave room for a request that adds
# `messages`: none may be reached, and the input and total ceilings must leave
# more than the conversation is estimated to take.
limit_wrap_up_affords <- function(agent, state, messages) {
  usage <- agent$.__enclos_env__$private$current_run_usage()
  settings <- S7::props(state$limits)
  settings$max_requests <- NULL
  settings$max_tool_calls <- NULL
  ceilings <- do.call(UsageLimits, settings)
  if (!is.null(usage_limit_status(usage, ceilings, require_followup = TRUE))) {
    return(FALSE)
  }
  remaining <- usage_limits_remaining(ceilings, usage)
  room <- unlist(remaining[c("max_input_tokens", "max_total_tokens")])
  if (!length(room)) {
    return(TRUE)
  }
  isTRUE(limit_wrap_up_estimate(agent, messages) < min(room))
}

# The estimated size in tokens of a request that adds `messages`, or NA.
# Estimated here, from the Chat as it stands, whichever estimator the context
# policy uses (a provider count would be a request of its own) and without
# recording a frame snapshot for a request that is not made.
limit_wrap_up_estimate <- function(agent, messages) {
  private <- agent$.__enclos_env__$private
  tryCatch(
    local_context_estimate(
      system_prompt = private$.chat$get_system_prompt(),
      tools = private$.chat$get_tools(),
      turns = private$.chat$get_turns(),
      messages = c(waiting_hook_context(agent), messages),
      use_usage = TRUE,
      usage_after = private$.usage_stale_turns,
      frame_snapshots = private$.frame_snapshots
    ),
    error = function(error) NA_real_
  )
}

# Local estimate of an expanded wrap-up request directly from its candidate
# `turns` (without anchoring on pre-expansion reported usage or double-counting
# replaced previews).
limit_wrap_up_estimate_turns <- function(agent, status, turns, results) {
  private <- agent$.__enclos_env__$private
  tryCatch(
    local_context_estimate(
      system_prompt = private$.chat$get_system_prompt(),
      tools = private$.chat$get_tools(),
      turns = turns,
      messages = c(
        waiting_hook_context(agent),
        results,
        list(limit_wrap_up_message(status))
      ),
      use_usage = FALSE,
      usage_after = private$.usage_stale_turns,
      frame_snapshots = private$.frame_snapshots
    ),
    error = function(error) NA_real_
  )
}

# Starts the answer pass. Returns the stream to read, or NULL if the run ends
# as it stands.
limit_wrap_up_start <- function(
  agent,
  state,
  tool_mode,
  stream_mode,
  stream_type,
  structured,
  extraction
) {
  plan <- limit_wrap_up_plan(agent, state, structured, extraction)
  if (is.null(plan)) {
    return(NULL)
  }
  private <- agent$.__enclos_env__$private
  chat <- private$.chat
  state$wrap_up_done <- TRUE
  state$wrap_up_active <- TRUE
  # A lead that waits for this run lets an answer started in time finish.
  state$wrap_up_started_at <- run_clock()
  state$wrap_up_answered <- FALSE
  state$wrap_up_requests <- 0L
  state$wrap_up_saved <- list(
    turns = plan$turns,
    response_parts = state$response_parts
  )
  # The run is wrapping up whatever limit it reached, so the calls refused
  # from here on are not taken for a tool loop.
  set_wrap_up_pending(state, plan$status)
  tryCatch(
    {
      background_mark_collected(plan$background)
      if (!is.null(plan$full)) {
        chat$set_turns(plan$full$turns)
      }
      private$should_stop <- FALSE
      private$stop_reason <- NULL
      private$stop_requested_by <- NULL
      reset_stream_controller(private$current_stream_controller)
      state$response_parts <- character()
      state$wrap_up_reason <- plan$status$reason
      private$start_async_stream(
        messages = c(
          plan$results,
          list(run_instruction(
            limit_wrap_up_message(plan$status),
            "wrap_up"
          ))
        ),
        tool_mode = tool_mode,
        stream = stream_mode,
        controller = private$current_stream_controller,
        structured = NULL,
        stream_type = stream_type
      )
    },
    error = function(error) {
      restore_error <- limit_wrap_up_end(agent, state, plan$status$reason)
      if (!is.null(restore_error)) {
        rlang::cnd_signal(restore_error)
      }
      NULL
    }
  )
}

# Whether the run may ask for its answer now. The first request was checked as
# it was planned; the limit that allowed it does not hold for those after it,
# but the budgets it could not go past still do. `pending` holds the refusals
# that request would send. Text from hooks among them still waits to be sent,
# so the estimate counts it already.
limit_wrap_up_may_ask <- function(agent, state, pending) {
  asked <- state$wrap_up_requests
  pending <- Filter(
    function(content) !is_run_instruction(content, "hook_context"),
    pending
  )
  asked < limit_wrap_up_max_requests &&
    is.null(tree_usage_status(agent)) &&
    (asked == 0L || limit_wrap_up_affords(agent, state, pending))
}

# Counts an answer request that is about to be sent. The last one goes without
# tools: the model asked for them in both requests before it.
limit_wrap_up_ask <- function(agent, state) {
  private <- agent$.__enclos_env__$private
  state$wrap_up_requests <- state$wrap_up_requests + 1L
  if (state$wrap_up_requests == 1L) {
    private$record_run_event(private$agent_event(
      "limit_wrap_up",
      reason = state$wrap_up_reason,
      request_number = state$request_number
    ))
  }
  if (state$wrap_up_requests == limit_wrap_up_max_requests) {
    state$wrap_up_saved$tools <- private$.chat$get_tools()
    private$.chat$set_tools(list())
  }
  invisible(NULL)
}

# `turns` as the conversation keeps them after an answer that took more than
# one request: the calls refused since `asked`, the turns the answer was asked
# with, are marked as not run. An answer made without tools loses its
# reasoning, which does not hold once they are back; no request has sent it.
wrap_up_answered_turns <- function(state, turns, asked, without_tools) {
  last <- length(turns)
  for (t in setdiff(seq_len(last), seq_along(asked))) {
    contents <- lapply(turns[[t]]@contents, mark_not_run_result, state = state)
    if (without_tools && t == last) {
      contents <- Filter(
        function(content) !inherits(content, "ellmer::ContentThinking"),
        contents
      )
    }
    turns[[t]]@contents <- contents
  }
  turns
}

# Ends the answer pass: tools that were taken away come back, and requests
# that gave no answer are taken back. Keep a stop that arrived during the
# pass, or restore the limit that prompted it.
limit_wrap_up_end <- function(agent, state, reason = state$wrap_up_reason) {
  private <- agent$.__enclos_env__$private
  saved <- state$wrap_up_saved
  state$wrap_up_active <- FALSE
  if (is.null(saved)) {
    return(invisible(NULL))
  }
  state$wrap_up_saved <- NULL
  chat <- private$.chat
  answered <- isTRUE(state$wrap_up_answered)
  tools_error <- if (!is.null(saved$tools)) {
    tryCatch(
      {
        chat$set_tools(saved$tools)
        NULL
      },
      error = identity
    )
  }
  turns_error <- if (!answered || state$wrap_up_requests > 1L) {
    tryCatch(
      {
        # Requests whose turns are taken back were still made and paid for.
        usage <- private$current_run_usage()
        chat$set_turns(
          if (answered) {
            wrap_up_answered_turns(
              state,
              chat$get_turns(),
              asked = saved$turns,
              without_tools = !is.null(saved$tools)
            )
          } else {
            saved$turns
          }
        )
        preserve_run_usage(agent, usage)
        NULL
      },
      error = identity
    )
  }
  if (!answered) {
    # An answer cut off part way is not the run's response, but it goes in
    # what the run hands back (run_handback()).
    state$wrap_up_partial <- paste(state$response_parts, collapse = "")
    state$response_parts <- saved$response_parts
  }
  restore_error <- tools_error %||% turns_error
  if (!is.null(restore_error)) {
    state$reason <- "error"
    record_run_failure(agent, "wrap_up_restore", restore_error)
    return(restore_error)
  }
  if (!isTRUE(private$should_stop)) {
    private$should_stop <- TRUE
    private$stop_reason <- reason
  }
  state$reason <- private$stop_reason %||% "interrupted"
  invisible(NULL)
}
