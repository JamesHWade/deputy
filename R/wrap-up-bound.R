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
# is wrapping up too and is about to answer, and while it runs it uses the
# run's budget and its retained conversation. So when this run's subagents
# are still running at the end of the wait, it waits once more as long; then
# it stops them (they stop waiting for their own calls at once) and waits for
# them to end, so none outlives the run, before it gives up on any call.
#
# The grace periods bound tool work, not answers. A subagent whose own answer
# request has started when the second wait ends is not stopped then: its
# answer is the most its lead can get, and it is on its way. It gets one more
# grace period, and is stopped if it has not answered by then, so a run waits
# at most three grace periods for work it had started (and as long again for
# subagents stopped then to end, which they do at once). A model request that
# has not begun to answer holds R itself, and no timer can end it sooner; the
# request's own limits (ellmer's `ellmer_timeout_s`, or a host's stall limit)
# bound that. A subagent stopped before it answered hands back what it had
# gathered (wrap-up-handback.R).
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

unfinished_call_result <- function(grace) {
  structure(
    list(
      result = ellmer::ContentToolResult(
        error = paste0(
          "Not finished: the run was wrapping up and stopped waiting for ",
          "this call after ",
          format(round(grace, 1)),
          " seconds. Its result, if it comes, is not used."
        ),
        extra = list(deputy_interrupted = TRUE)
      )
    ),
    class = "deputy_unfinished_call"
  )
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
    refused[[request@id]] <- reason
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
  id <- content@request@id
  reason <- if (is_nonempty_string(id) && id %in% names(refused)) {
    refused[[id]]
  }
  if (is.null(reason) || !endsWith(content@error, reason)) {
    return(content)
  }
  extra <- content@extra
  extra$deputy_interrupted <- TRUE
  content@extra <- extra
  content
}

# The bound on one run's admitted calls, made with the run's state.
call_bound <- function(state) {
  bound <- state$call_bound
  if (is.null(bound)) {
    bound <- new.env(parent = emptyenv())
    bound$calls <- list()
    bound$next_id <- 0L
    bound$phase <- "waiting"
    bound$cancel <- NULL
    state$call_bound <- bound
  }
  bound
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
  waited <- run_clock() - (state$wrap_up_signal$fired_at %||% run_clock())
  call_bound_after(agent, state, max(0, grace - waited), function() {
    call_bound_grace_over(agent, state, grace)
  })
}

call_bound_after <- function(agent, state, delay, callback) {
  bound <- call_bound(state)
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

call_bound_grace_over <- function(agent, state, grace) {
  bound <- call_bound(state)
  if (!length(bound$calls)) {
    bound$phase <- "done"
    return(invisible(NULL))
  }
  if (length(foreground_subagents(agent))) {
    # The calls may be waiting for subagents that are about to answer.
    bound$phase <- "subagents"
    call_bound_after(agent, state, grace, function() {
      call_bound_stop_subagents(agent, state, grace)
    })
    return(invisible(NULL))
  }
  call_bound_give_up(agent, state, grace)
}

# Stops this run's subagents, which stop waiting for their own calls, and
# gives up on the calls still running once they have ended, or after another
# `grace` seconds. Subagents already making their answer request are stopped
# only if they are still running then.
call_bound_stop_subagents <- function(agent, state, grace) {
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
  wait <- new.env(parent = emptyenv())
  wait$answering <- running[vapply(
    running,
    function(id) isTRUE(subagent_answering(private$active_subagents[[id]])),
    logical(1)
  )]
  stop_subagents(setdiff(running, wait$answering))
  wait$deadline <- run_clock() + grace
  poll <- function() {
    running <- foreground_subagents(agent)
    # Calls waiting for a subagent settle a few event-loop turns after it.
    if (!length(running)) {
      call_bound_after(agent, state, min(grace, 0.1), function() {
        call_bound_give_up(agent, state, grace)
      })
    } else if (run_clock() >= wait$deadline) {
      late <- intersect(wait$answering, running)
      if (length(late)) {
        # Their answers did not come in time: they are stopped now, and hand
        # back what they gathered once they have ended.
        wait$answering <- character()
        stop_subagents(late)
        wait$deadline <- run_clock() + grace
        call_bound_after(agent, state, min(grace, 0.05), poll)
      } else {
        call_bound_give_up(agent, state, grace)
      }
    } else {
      call_bound_after(agent, state, min(grace, 0.05), poll)
    }
  }
  poll()
}

# Whether `child`'s run has started the answer request its wrap-up leaves.
subagent_answering <- function(child) {
  if (is.null(child)) {
    return(FALSE)
  }
  private <- child$.__enclos_env__$private
  isTRUE(private$run_active) &&
    !isTRUE(private$should_stop) &&
    isTRUE(private$current_run_state$wrap_up_active)
}

call_bound_give_up <- function(agent, state, grace) {
  bound <- call_bound(state)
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
  call_bound_stop_subagents(agent, state, wrap_up_grace())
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
