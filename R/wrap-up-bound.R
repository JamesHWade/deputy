# How long a run that wraps up waits for the tool calls it had already started.
#
# Calls that are running when a run starts to wrap up may finish. ellmer waits
# for every call of a response before it goes on, and an ellmer tool call is a
# promise nothing can cancel, so a slow call would hold the answer for as long
# as it runs. Each asynchronous call is therefore given to ellmer as a promise
# of its own, which settles with the call's result or, once the run has waited
# long enough, with a result saying the call did not finish. ellmer sees only
# that promise: a result that arrives later goes nowhere, and never reaches
# the conversation, the tool's post-processing or a later run.
#
# A call that is waiting for a subagent is a different matter: the subagent
# is wrapping up too, and while it runs it uses the run's budget and its
# retained conversation. Every wait is measured from the wrap-up request, and
# the subagents' waits run at the same time as their lead's. When the grace
# period ends, the lead stops each subagent that has not started its answer
# request (it stops waiting for its own calls at once and makes no request),
# and gives one more grace period to each that has: its answer is the most
# its lead can get, and it is on its way. One still answering at the end of
# that is stopped too. A subagent stopped before it answered hands back what
# it had gathered (wrap-up-handback.R). The lead waits for the subagents it
# stopped to end, which they do at once, before it gives up on any call, so
# none outlives the run. So a lead has its subagents back one grace period
# after the request, or two when one was answering, and then makes its own
# answer request.
#
# A subagent asked by its lead leaves that choice to the lead: its own wait
# for its calls ends a moment after its lead's, so it does not start an
# answer request its lead is about to stop. One whose lead does not wait for
# it (a synchronous delegation, say) ends its own wait and answers.
#
# The grace periods bound tool work and subagents, not the lead's own answer:
# its answer request is not timed. A model request that has not begun to
# answer holds R itself, and no timer can end it sooner; the request's own
# limits (ellmer's `ellmer_timeout_s`, or a host's stall limit) bound that.
#
# Synchronous tools block R itself and are not bounded.

#' @include limit-wrap-up.R
NULL

# Seconds a run that wraps up waits for work it had already started: its
# running tool calls and its background tasks. `options(deputy.wrap_up_grace
# = )` sets it.
wrap_up_grace <- function() {
  grace <- getOption("deputy.wrap_up_grace", 60)
  if (
    !is.numeric(grace) ||
      length(grace) != 1L ||
      is.na(grace) ||
      grace < 0 ||
      !is.finite(grace)
  ) {
    cli::cli_warn(c(
      "{.code options(deputy.wrap_up_grace)} must be one non-negative number of seconds.",
      "i" = "Using 60 seconds."
    ))
    return(60)
  }
  grace
}

unfinished_call_token <- new.env(parent = emptyenv())

unfinished_call_result <- function(grace) {
  structure(
    list(
      token = unfinished_call_token,
      result = ellmer::ContentToolResult(
        error = paste0(
          "Not finished: the run was wrapping up and stopped waiting for ",
          "this call after ",
          format(round(grace, 1)),
          " seconds. It may still have taken effect."
        ),
        extra = list(deputy_interrupted = TRUE)
      )
    ),
    class = "deputy_unfinished_call"
  )
}

is_unfinished_call <- function(x) {
  inherits(x, "deputy_unfinished_call") &&
    is.list(x) &&
    identical(x$token, unfinished_call_token)
}

# Calls a run refused without running them: when it was wrapping up, at a
# time or budget limit, or once it had been stopped or had ended. ellmer gives
# each an error result in the refusal's words and nothing else, so the run
# keeps each call's ID with its reason, and its result is marked
# `extra$deputy_interrupted`, like a call cut off before it returned, wherever
# the run hands it on: as it streams (governed_run_stream()), in the turn the
# run keeps it in (retain_pending_tool_results()), and so in the cards a lead
# shows for its subagent's calls. A call that ran and failed is not marked.
refuse_not_run_call <- function(state, request, reason) {
  if (
    is.environment(state) &&
      inherits(request, "ellmer::ContentToolRequest") &&
      is_nonempty_string(request@id)
  ) {
    refused <- state$not_run_calls %||% list()
    refused[[length(refused) + 1L]] <- list(
      key = tool_request_key(request),
      reason = reason
    )
    state$not_run_calls <- refused
  }
  ellmer::tool_reject(reason)
}

# `content`, marked when it is the result of a call `state`'s run refused.
mark_not_run_result <- function(state, content) {
  refused <- if (is.environment(state)) state$not_run_calls
  if (
    !length(refused) ||
      !inherits(content, "ellmer::ContentToolResult") ||
      is.null(content@request) ||
      !is_nonempty_string(content@error) ||
      isTRUE(content@extra$deputy_interrupted)
  ) {
    return(content)
  }
  key <- tool_request_key(content@request)
  matched <- any(vapply(
    refused,
    function(entry) {
      identical(entry$key, key) && endsWith(content@error, entry$reason)
    },
    logical(1)
  ))
  if (!matched) {
    return(content)
  }
  extra <- content@extra
  extra$deputy_interrupted <- TRUE
  content@extra <- extra
  content
}

# The bound on one run's admitted calls and pending post-tool hooks, made
# with the run's state.
call_bound <- function(state) {
  bound <- state$call_bound
  if (is.null(bound)) {
    bound <- new.env(parent = emptyenv())
    bound$calls <- list()
    bound$hooks <- list()
    bound$next_id <- 0L
    bound$phase <- "waiting"
    bound$cancel <- NULL
    state$call_bound <- bound
  }
  bound
}

# `value`, a pending PostToolUse hook promise, bounded by the same wrap-up
# grace period as admitted tool calls so a slow hook cannot hold the answer
# request past the cutoff. When abandoned, `on_abandon()` runs so late hook
# settlement cannot mutate the run.
wrap_up_bound_hook <- function(agent, value, on_abandon = NULL) {
  private <- agent$.__enclos_env__$private
  state <- private$current_run_state
  if (
    !promises::is.promising(value) ||
      is.null(state) ||
      is.null(state$wrap_up_signal) ||
      isTRUE(state$finished)
  ) {
    return(value)
  }
  bound <- call_bound(state)
  if (identical(bound$phase, "done")) {
    if (is.function(on_abandon)) {
      on_abandon()
    }
    promises::catch(value, function(error) NULL)
    return(promises::promise_resolve(NULL))
  }
  promises::promise(function(resolve, reject) {
    bound$next_id <- bound$next_id + 1L
    id <- as.character(bound$next_id)
    hook <- new.env(parent = emptyenv())
    hook$settled <- FALSE
    give_up <- function(grace) {
      if (hook$settled) {
        return(invisible(FALSE))
      }
      hook$settled <- TRUE
      bound$hooks[[id]] <- NULL
      if (is.function(on_abandon)) {
        on_abandon()
      }
      resolve(NULL)
      invisible(TRUE)
    }
    bound$hooks[[id]] <- give_up
    promises::then(
      value,
      onFulfilled = function(result) {
        if (!hook$settled) {
          hook$settled <- TRUE
          bound$hooks[[id]] <- NULL
          resolve(result)
        }
      },
      onRejected = function(error) {
        if (!hook$settled) {
          hook$settled <- TRUE
          bound$hooks[[id]] <- NULL
          reject(error)
        }
      }
    )
    if (is.null(bound$listening)) {
      bound$listening <- TRUE
      wrap_up_signal_listen(state$wrap_up_signal, function() {
        call_bound_start(agent, state)
      })
    }
  })
}

# `value`, a call's promise, as one that also settles when the run stops
# waiting for it.
wrap_up_bound_call <- function(agent, value, execution_id = NULL) {
  private <- agent$.__enclos_env__$private
  state <- private$current_run_state
  if (
    !promises::is.promising(value) ||
      is.null(state) ||
      is.null(state$wrap_up_signal) ||
      isTRUE(state$finished) ||
      !is.null(private$.approval_dir)
  ) {
    return(value)
  }
  bound <- call_bound(state)
  promises::promise(function(resolve, reject) {
    bound$next_id <- bound$next_id + 1L
    id <- as.character(bound$next_id)
    call <- new.env(parent = emptyenv())
    call$settled <- FALSE
    give_up <- function(grace) {
      if (call$settled) {
        return(invisible(FALSE))
      }
      call$settled <- TRUE
      bound$calls[[id]] <- NULL
      if (is_nonempty_string(execution_id)) {
        private$trusted_arguments[[execution_id]] <- NULL
      }
      resolve(unfinished_call_result(grace))
      invisible(TRUE)
    }
    bound$calls[[id]] <- give_up
    promises::then(
      value,
      onFulfilled = function(result) {
        if (!call$settled) {
          call$settled <- TRUE
          bound$calls[[id]] <- NULL
          resolve(result)
        }
      },
      onRejected = function(error) {
        if (!call$settled) {
          call$settled <- TRUE
          bound$calls[[id]] <- NULL
          reject(error)
        }
      }
    )
    if (is.null(bound$listening)) {
      bound$listening <- TRUE
      wrap_up_signal_listen(state$wrap_up_signal, function() {
        call_bound_start(agent, state)
      })
    }
  })
}

# The run started to wrap up: wait `grace` seconds from then.
call_bound_start <- function(agent, state) {
  bound <- call_bound(state)
  if (!identical(bound$phase, "waiting")) {
    return(invisible(NULL))
  }
  bound$phase <- "grace"
  grace <- wrap_up_grace()
  asked_at <- state$wrap_up_signal$fired_at %||% run_clock()
  ends_at <- asked_at + grace
  if (identical(state$wrap_up_pending$by, "parent")) {
    # The lead's timer runs first and decides whether this run answers.
    ends_at <- ends_at + wrap_up_lead_first
  }
  call_bound_after(agent, state, max(0, ends_at - run_clock()), function() {
    call_bound_grace_over(agent, state, grace, asked_at + grace)
  })
}

# Seconds a subagent's own wait outlasts its lead's.
wrap_up_lead_first <- 0.1

call_bound_after <- function(agent, state, delay, callback) {
  bound <- call_bound(state)
  if (is.function(bound$cancel)) {
    try(bound$cancel(), silent = TRUE)
    bound$cancel <- NULL
  }
  bound$cancel <- later::later(
    function() {
      bound$cancel <- NULL
      # A timer outlives nothing: once the run has ended it does nothing,
      # so it can never touch a later run's calls or subagents.
      if (!isTRUE(state$finished)) {
        callback()
      }
    },
    delay
  )
  invisible(NULL)
}

# The grace period that began with the wrap-up request ended at `cutoff`.
call_bound_grace_over <- function(agent, state, grace, cutoff) {
  bound <- call_bound(state)
  if (!length(bound$calls) && !length(bound$hooks)) {
    bound$phase <- "done"
    return(invisible(NULL))
  }
  if (length(foreground_subagents(agent))) {
    # The calls may be waiting for subagents.
    call_bound_stop_subagents(agent, state, grace, cutoff)
    return(invisible(NULL))
  }
  call_bound_give_up(agent, state, grace)
}

# Yields zero-delay event-loop ticks so promises chained from settled
# subagents (delegation cleanup -> tool result -> wrap_up_bound_call) settle
# before giving up on any remaining calls or hooks.
call_bound_drain <- function(agent, state, grace, remaining = 16L) {
  bound <- call_bound(state)
  if (!length(bound$calls) && !length(bound$hooks)) {
    bound$phase <- "done"
    return(invisible(NULL))
  }
  if (remaining <= 0L) {
    return(call_bound_give_up(agent, state, grace))
  }
  call_bound_after(agent, state, 0, function() {
    call_bound_drain(agent, state, grace, remaining - 1L)
  })
}

# Stops this run's subagents that had not started their answer request by
# `cutoff`, which stop waiting for their own calls, and gives up on the calls
# still running once they have ended. Subagents already answering then are
# given until one more grace period after `cutoff`, and stopped if they are
# still running then; subagents stopped are waited for until they unwind.
call_bound_stop_subagents <- function(
  agent,
  state,
  grace,
  cutoff = run_clock(),
  stop_all = FALSE
) {
  bound <- call_bound(state)
  bound$phase <- "stopping"
  private <- agent$.__enclos_env__$private
  reason <- state$wrap_up_pending$reason %||% "wrap_up_requested"
  stop_subagents <- function(ids) {
    for (id in ids) {
      child <- private$active_subagents[[id]]
      tryCatch(
        {
          interrupt_delegation(agent, id, reason, by = "parent")
          if (!is.null(child)) {
            abandon_admitted_calls(child)
          }
        },
        error = function(error) NULL
      )
    }
  }
  running <- foreground_subagents(agent)
  if (!length(running)) {
    return(call_bound_drain(agent, state, grace))
  }
  wait <- new.env(parent = emptyenv())
  wait$answering <- if (isTRUE(stop_all)) {
    character()
  } else {
    running[vapply(
      running,
      function(id) {
        isTRUE(subagent_answering(private$active_subagents[[id]], cutoff))
      },
      logical(1)
    )]
  }
  stopped_now <- setdiff(running, wait$answering)
  stop_subagents(stopped_now)
  settlement_grace <- max(grace, 2)
  wait$deadline <- if (length(wait$answering)) {
    cutoff + grace
  } else {
    run_clock() + settlement_grace
  }
  poll <- function() {
    running <- foreground_subagents(agent)
    # Calls waiting for a subagent settle a few event-loop turns after it.
    if (!length(running)) {
      call_bound_drain(agent, state, grace)
    } else if (run_clock() >= wait$deadline) {
      late <- intersect(wait$answering, running)
      if (length(late)) {
        # Their answers did not come in time: they are stopped now, and hand
        # back what they gathered once they have ended.
        wait$answering <- character()
        stop_subagents(late)
        wait$deadline <- run_clock() + settlement_grace
        call_bound_after(agent, state, min(grace, 0.05), poll)
      } else {
        call_bound_give_up(agent, state, grace)
      }
    } else {
      call_bound_after(agent, state, min(grace, 0.05), poll)
    }
  }
  # Give stopped subagents at least one event-loop tick to settle before
  # evaluating the deadline.
  call_bound_after(agent, state, 0, poll)
}

# Whether `child`'s run had started the answer request its wrap-up leaves by
# `before`, and is still making it.
subagent_answering <- function(child, before = Inf) {
  if (is.null(child)) {
    return(FALSE)
  }
  private <- child$.__enclos_env__$private
  state <- private$current_run_state
  isTRUE(private$run_active) &&
    !isTRUE(private$should_stop) &&
    isTRUE(state$wrap_up_active) &&
    isTRUE((state$wrap_up_started_at %||% -Inf) <= before)
}

call_bound_give_up <- function(agent, state, grace) {
  bound <- call_bound(state)
  if (is.function(bound$cancel)) {
    try(bound$cancel(), silent = TRUE)
    bound$cancel <- NULL
  }
  bound$phase <- "done"
  private <- agent$.__enclos_env__$private
  if (length(bound$calls)) {
    owned <- private$active_owned_tools
    run_context <- private$effective_run_context()
    try(cancel_active_mcp_tools(owned, agent, run_context), silent = TRUE)
    try(cancel_active_r_session_tools(owned, agent, run_context), silent = TRUE)
  }
  for (give_up in bound$calls) {
    give_up(grace)
  }
  for (give_up in bound$hooks) {
    give_up(grace)
  }
  invisible(NULL)
}

# A parent that stops waiting for this agent: its running calls are given up
# once its own subagents have stopped.
abandon_admitted_calls <- function(agent) {
  state <- agent$.__enclos_env__$private$current_run_state
  if (is.null(state) || isTRUE(state$finished)) {
    return(invisible(FALSE))
  }
  bound <- call_bound(state)
  if (identical(bound$phase, "stopping") || identical(bound$phase, "done")) {
    return(invisible(FALSE))
  }
  if (is.function(bound$cancel)) {
    bound$cancel()
    bound$cancel <- NULL
  }
  grace <- wrap_up_grace()
  if (!length(foreground_subagents(agent))) {
    call_bound_give_up(agent, state, grace)
    return(invisible(TRUE))
  }
  call_bound_stop_subagents(agent, state, grace, stop_all = TRUE)
  invisible(TRUE)
}

# The delegations this agent's calls may be waiting for: its running
# subagents other than its background tasks, which wait apart.
foreground_subagents <- function(agent) {
  private <- agent$.__enclos_env__$private
  ids <- names(private$active_subagents)
  background <- private$.background$tasks
  if (length(background)) {
    ids <- setdiff(
      ids,
      unlist(lapply(background, function(task) task$delegation_id))
    )
  }
  ids
}
