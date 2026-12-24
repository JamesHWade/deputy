#' @include value-properties.R run-usage.R run-ending.R
NULL

# Agent result and event types for deputy

#' Create an agent event
#'
#' @description
#' [Agent]`$run()` yields these events as the agent works, and an
#' [AgentResult] keeps them in `events`. Each event has a `type`, a
#' `timestamp` and a named list of `data`. Check `event$type` to tell events
#' apart, and read data fields directly with `$`, for example `event$text`. A
#' field that isn't there returns `NULL`. Events are read-only.
#'
#' @param type Event type (see the "Event types" section).
#' @param ... Named event data. Names must be unique and can't be `type`,
#'   `timestamp` or `data`.
#' @prop timestamp When the event was created, as a `POSIXct` value.
#' @prop data Named list of event data.
#' @return An `AgentEvent` object.
#'
#' @section Event types:
#' * `"start"`: the run started. `task`.
#' * `"request_start"`, `"request_end"`, `"request_error"`: a model request
#'   started, finished or failed, with the provider, model and request
#'   number. `"request_error"` carries the original `condition`. ellmer's HTTP
#'   retries are not separate requests.
#' * `"text"`: a streamed chunk of the reply. `text`, `is_complete`.
#' * `"text_complete"`: the full reply. `text`.
#' * `"content"`: other content from the provider. `content`, `content_type`.
#' * `"tool_start"`: a tool call is about to run. `tool_call_id`,
#'   `tool_name`, `tool_input`.
#' * `"tool_end"`: a tool call finished. `tool_call_id`, `tool_name`,
#'   `tool_result`, `tool_error`.
#' * `"provider_tool_call"`: the provider ran one web search or page fetch
#'   itself. The event is recorded once the response is in, after the call
#'   ran. `tool_name` (`"web_search"` or `"web_fetch"`), `query` or `url`,
#'   `provider`, `request_number`.
#' * `"turn"`: a turn finished. `turn`, `turn_number`.
#' * `"permission"`, `"hook"`: a permission decision or hook result.
#' * `"approval"`: a tool call is waiting for approval. `approval_id`, `path`,
#'   `tool_name`, `tool_input`, `reason`.
#' * `"trusted_result"`: a trusted tool returned a value (see
#'   [TrustedResults]). `result_id`, `result_type`, `tool_name`, `value`.
#' * `"compaction_start"`, `"compaction"`: automatic compaction started or
#'   finished. `"compaction_error"`: one of its attempts gave no summary.
#' * `"limit_wrap_up"`: the model is given one more request to answer with
#'   what it has: a request, tool-call or time limit or a tool loop was
#'   reached in the middle of a run (see [UsageLimits]), or
#'   `$request_wrap_up()` was called. `reason` is the run's stop reason, and
#'   `request_number`.
#' * `"background_wait"`: the model has answered, and the run waits for the
#'   background tasks it started (see [background_tools()]). `task_ids`,
#'   `agents`.
#' * `"fallback"`: a fallback Chat took over after a transient error.
#'   `fallback_index`, `provider`, `model`, `condition`, `usage`,
#'   `tools_left_out`, the names of provider tools it can't use, and
#'   `files_left_out`, the uploaded files it can't open, or `NULL`.
#' * `"structured_attempt"`: one attempt at structured output, with the
#'   `value`, whether it was `valid` and any `feedback`. It may hold sensitive
#'   data.
#' * `"file_checkpoint"`: a file checkpoint was created at the start of the
#'   run. `checkpoint_id`, `name`.
#' * `"run_error"`: the run failed. `phase` and the original `condition`.
#' * `"usage"`: the run's usage. `usage`, `limits`.
#' * `"stop"`: the run ended. `reason`, `cost`, `usage`, and `limit` (details
#'   of the usage limit that stopped the run, or `NULL`).
#'
#' Events also carry the `run_id`. All but `"text"`, `"text_complete"` and
#' `"content"` carry `agent_id`, `session_id` and `run_context` too, plus
#' parent and delegation IDs in subagent runs.
#'
#' @examples
#' # Create a start event
#' AgentEvent("start", task = "Analyze data.csv")
#'
#' # Create a text event
#' event <- AgentEvent("text", text = "Hello", is_complete = FALSE)
#' event$text
#'
#' @export
AgentEvent <- S7::new_class(
  "AgentEvent",
  package = "deputy",
  properties = list(
    type = readonly_property("type", S7::class_character),
    timestamp = readonly_property("timestamp", S7::new_S3_class("POSIXct")),
    data = readonly_property("data", S7::class_list)
  ),
  constructor = function(type, ...) {
    if (!is_nonempty_string(type)) {
      cli_abort("{.arg type} must be one non-empty string")
    }
    data <- list(...)
    fields <- names(data)
    if (
      length(data) > 0L &&
        (is.null(fields) ||
          anyNA(fields) ||
          !all(nzchar(fields)) ||
          anyDuplicated(fields) > 0L)
    ) {
      cli_abort("Event data must have unique, non-empty names")
    }
    if (any(fields %in% c("type", "timestamp", "data"))) {
      cli_abort(
        "Event data cannot replace {.arg type}, {.arg timestamp}, or {.arg data}"
      )
    }
    value <- S7::new_object(
      S7::S7_object(),
      type = type,
      timestamp = Sys.time(),
      data = data
    )
    freeze_value(value)
  }
)

# Read convenience for streaming consumers. Assignment uses S7 properties and
# remains read-only; this does not restore the old list or subtype classes.
# Scope replacement registration so it does not bind `$` in Deputy's
# namespace, which makes codetools treat every field name as a variable.
local({
  S7::method(`$`, AgentEvent) <- function(x, name) {
    if (name %in% c("type", "timestamp", "data")) {
      return(S7::prop(x, name))
    }
    x@data[[name]]
  }
})

S7::method(print, AgentEvent) <- function(x, ...) {
  cli::cat_line(cli::cli_format_method({
    cli::cli_text("<AgentEvent: {x$type} >")
    cli::cli_div(theme = list(div = list("margin-left" = 2)))
    cli::cli_text("timestamp: {format(x$timestamp, \"%Y-%m-%d %H:%M:%S\")}")

    # Print type-specific fields
    fields <- names(x@data)
    for (field in fields) {
      value <- x@data[[field]]
      if (S7::S7_inherits(value, AgentUsage)) {
        value <- paste0(
          "requests=",
          value$requests,
          ", tool_calls=",
          value$tool_calls,
          ", tokens=",
          value$total_tokens,
          ", cost_usd=",
          format_cost(value$cost_usd)
        )
      } else if (S7::S7_inherits(value, UsageLimits)) {
        configured <- Filter(
          Negate(is.null),
          S7::props(value)[c(usage_limit_fields(), usage_time_fields())]
        )
        value <- paste0(
          paste(
            paste0(names(configured), "=", unlist(configured)),
            collapse = ", "
          ),
          if (length(configured) > 0L) ", " else "",
          "on_exceed=",
          value$on_exceed
        )
      } else if (!is.atomic(value)) {
        value <- paste0("<", class(value)[[1L]] %||% "list", ">")
      } else {
        value <- paste(as.character(value), collapse = ", ")
      }
      if (is.character(value) && length(value) == 1L && nchar(value) > 80) {
        value <- truncate_string(value, 80)
      }
      cli::cli_text("{field}: {value}")
    }
  }))
  invisible(x)
}

#' Create an agent run result
#'
#' @description
#' An `AgentResult` describes one finished run. [Agent]`$run_sync()`,
#' `$run_async()` and `$last_run()` return one; you rarely need to create it
#' yourself. It holds the final response, the conversation turns, every
#' [AgentEvent], usage and cost, and IDs that link the run to its agent and
#' session.
#'
#' Results are read-only. Read fields with `$`, for example
#' `result$response`, or use [result_n_turns()], [result_tool_calls()],
#' [result_tool_results()], [result_text_chunks()] and [result_is_success()].
#'
#' `ending` says how the run ended in terms of its own classes, so a host need
#' not parse `stop_reason`; see [RunEnding].
#'
#' `finish_reason` is the provider's finish reason for the run's final
#' response, such as `"success"` or `"max_tokens"`, or `NULL` if there was none.
#' `cut_off` is `TRUE` when the provider ended that response before the answer
#' was finished: it reached a length limit, was refused, paused or broke off.
#' [RunEnding] lists the reasons and what to do about each. Without another
#' stop reason, the result has a [RunEndingCutOff] ending, its `stop_reason` is
#' `"complete"`, since the run wasn't stopped, and [result_is_success()] is
#' `FALSE`. A cut-off wrap-up answer keeps its [RunEndingLimit] ending and also
#' has `cut_off = TRUE`.
#'
#' `gathered` is set when the run ended without an answer: it was stopped,
#' hit a limit with no wrap-up, its wrap-up answer was cut off, or the provider
#' ended its last response before any text of an answer. It is what
#' the run had gathered, unsummarised, as one text for whoever asked for the
#' work: a line saying why there is no answer, what it
#' wrote as it worked (and any wrap-up answer cut off part way), then the
#' results of its tool calls that finished, the latest first, each labelled
#' with its tool and arguments, and the calls that returned nothing. Results a
#' [ContextPolicy] kept outside the conversation are given as their text, not
#' as references. It is at most four times the policy's
#' `max_tool_result_bytes` characters (at least 64 KiB), the latest results
#' first. A lead's delegation outcome gives it as the `answer` (see
#' [DelegationOutcome]); a host whose own tool runs a subagent with
#' `$continue_agent_async()` should hand it to its model when `response` is
#' not an answer. `NULL` when the run answered, is waiting for an approval, or
#' gathered nothing.
#'
#' `usage` covers this run only, but `cost` covers the whole conversation,
#' including earlier runs and turns that compaction removed from the model
#' context.
#'
#' @param response Final text response, or `NULL`.
#' @param turns List of ellmer turns in the model context when the run ended.
#' @param cost Cost summary (as from [Agent]`$cost()`), or `NULL`. `total` is
#'   `NA` if some responses had no cost.
#' @param events List of [AgentEvent] objects.
#' @param duration Run time in seconds, or `NULL`.
#' @param stop_reason Why the run stopped: `"complete"` if nothing stopped it
#'   (see `cut_off`), otherwise a reason such as `"request_limit"`,
#'   `"interrupted"` or `"error"`.
#' @param structured_output Extracted structured data, if any.
#' @param session_id,run_id,agent_id,agent_name,parent_agent_id,parent_run_id,delegation_id
#'   Optional ID strings linking the run to its session and agent and, for a
#'   subagent, to the parent run and delegation.
#' @param usage [AgentUsage] for this run only, or `NULL`.
#' @param run_context The run's `run_context`, a named list.
#' @param finish_reason The provider's finish reason for the final response,
#'   or `NULL`. With no `ending`, a `stop_reason` of `"complete"` and a cut-off
#'   `finish_reason` give a [RunEndingCutOff] ending.
#' @param gathered What a run that ended without an answer had gathered, as
#'   one string, or `NULL`.
#' @param ending How the run ended, as a [RunEnding] object, or `NULL` to
#'   derive it from `stop_reason` and `finish_reason`. The five classes are [RunEndingAnswered()],
#'   [RunEndingStopped()], [RunEndingLimit()], [RunEndingCutOff()] and
#'   [RunEndingFailed()].
#' @return An `AgentResult` object.
#' @examples
#' result <- AgentResult(response = "Done", events = list(
#'   AgentEvent("text", text = "Done")
#' ))
#' result_is_success(result)
#' result_text_chunks(result)
#' @export
AgentResult <- S7::new_class(
  "AgentResult",
  package = "deputy",
  properties = list(
    response = readonly_property(
      "response",
      S7::new_union(NULL, S7::class_character)
    ),
    turns = readonly_property("turns", S7::class_list),
    cost = readonly_property(
      "cost",
      S7::new_union(NULL, S7::class_list)
    ),
    events = readonly_property("events", S7::class_list),
    duration = readonly_property(
      "duration",
      S7::new_union(NULL, S7::class_numeric)
    ),
    stop_reason = readonly_property("stop_reason", S7::class_character),
    structured_output = readonly_property("structured_output", S7::class_any),
    session_id = readonly_property(
      "session_id",
      S7::new_union(NULL, S7::class_character)
    ),
    run_id = readonly_property(
      "run_id",
      S7::new_union(NULL, S7::class_character)
    ),
    usage = readonly_property(
      "usage",
      S7::new_union(NULL, AgentUsage)
    ),
    agent_id = readonly_property(
      "agent_id",
      S7::new_union(NULL, S7::class_character)
    ),
    agent_name = readonly_property(
      "agent_name",
      S7::new_union(NULL, S7::class_character)
    ),
    parent_agent_id = readonly_property(
      "parent_agent_id",
      S7::new_union(NULL, S7::class_character)
    ),
    parent_run_id = readonly_property(
      "parent_run_id",
      S7::new_union(NULL, S7::class_character)
    ),
    delegation_id = readonly_property(
      "delegation_id",
      S7::new_union(NULL, S7::class_character)
    ),
    run_context = readonly_property("run_context", S7::class_list),
    ending = readonly_property("ending", RunEnding),
    finish_reason = readonly_property(
      "finish_reason",
      S7::new_union(NULL, S7::class_character)
    ),
    cut_off = readonly_property("cut_off", S7::class_logical),
    gathered = readonly_property(
      "gathered",
      S7::new_union(NULL, S7::class_character)
    )
  ),
  constructor = function(
    response = NULL,
    turns = list(),
    cost = list(
      input = 0,
      output = 0,
      cached = 0,
      total = 0,
      complete = TRUE,
      missing = 0L
    ),
    events = list(),
    duration = NULL,
    stop_reason = "complete",
    structured_output = NULL,
    session_id = NULL,
    run_id = NULL,
    usage = AgentUsage(),
    agent_id = NULL,
    agent_name = NULL,
    parent_agent_id = NULL,
    parent_run_id = NULL,
    delegation_id = NULL,
    run_context = list(),
    ending = NULL,
    finish_reason = NULL,
    gathered = NULL
  ) {
    ids <- list(
      session_id = session_id,
      run_id = run_id,
      agent_id = agent_id,
      agent_name = agent_name,
      parent_agent_id = parent_agent_id,
      parent_run_id = parent_run_id,
      delegation_id = delegation_id
    )
    for (name in names(ids)) {
      if (!is.null(ids[[name]]) && !is_nonempty_string(ids[[name]])) {
        cli_abort("{.arg {name}} must be NULL or one non-empty string")
      }
    }
    if (!is_nonempty_string(stop_reason)) {
      cli_abort("{.arg stop_reason} must be one non-empty string")
    }
    if (
      !is.null(response) &&
        (!is.character(response) || length(response) != 1L || is.na(response))
    ) {
      cli_abort("{.arg response} must be NULL or one non-missing string")
    }
    if (
      !is.null(gathered) &&
        (!is.character(gathered) || length(gathered) != 1L || is.na(gathered))
    ) {
      cli_abort("{.arg gathered} must be NULL or one non-missing string")
    }
    if (
      !is.null(duration) &&
        (!is.numeric(duration) ||
          length(duration) != 1L ||
          !is.finite(duration) ||
          duration < 0)
    ) {
      cli_abort("{.arg duration} must be NULL or one finite nonnegative number")
    }
    if (
      !is.list(events) ||
        !all(vapply(events, S7::S7_inherits, logical(1), class = AgentEvent))
    ) {
      cli_abort("{.arg events} must be a list of AgentEvent objects")
    }
    run_context <- normalize_run_context(run_context)
    if (!is.null(ending) && !S7::S7_inherits(ending, RunEnding)) {
      cli_abort("{.arg ending} must be NULL or a RunEnding")
    }
    finish_reason <- ending_optional_text(
      finish_reason %||%
        if (S7::S7_inherits(ending, RunEndingCutOff)) {
          ending$finish_reason
        },
      "finish_reason"
    )
    if (!is.null(finish_reason)) {
      finish_reason <- as.character(finish_reason)
    }
    ending <- ending %||%
      run_ending_for(stop_reason, finish_reason = finish_reason)
    value <- S7::new_object(
      S7::S7_object(),
      response = response,
      turns = turns,
      cost = cost,
      events = events,
      duration = duration,
      stop_reason = stop_reason,
      structured_output = structured_output,
      session_id = session_id,
      run_id = run_id,
      usage = usage,
      agent_id = agent_id,
      agent_name = agent_name,
      parent_agent_id = parent_agent_id,
      parent_run_id = parent_run_id,
      delegation_id = delegation_id,
      run_context = run_context,
      ending = ending,
      finish_reason = finish_reason,
      cut_off = S7::S7_inherits(ending, RunEndingCutOff) ||
        is_cut_off_finish_reason(finish_reason),
      gathered = gathered
    )
    freeze_value(value)
  }
)

register_dollar_prop(AgentResult)

#' Count the turns in a result
#'
#' @param result An [AgentResult].
#' @return The number of turns in `result$turns`.
#' @export
result_n_turns <- S7::new_generic("result_n_turns", "result", function(result) {
  S7::S7_dispatch()
})

S7::method(result_n_turns, AgentResult) <- function(result) {
  length(result@turns)
}

#' Get the tool calls from a result
#'
#' @description
#' Web searches and page fetches that the provider ran itself aren't included.
#' They are the `"provider_tool_call"` events in `result$events`.
#'
#' @param result An [AgentResult].
#' @return A list of `"tool_start"` events.
#' @export
result_tool_calls <- S7::new_generic(
  "result_tool_calls",
  "result",
  function(result) {
    S7::S7_dispatch()
  }
)

S7::method(result_tool_calls, AgentResult) <- function(result) {
  Filter(function(e) e$type == "tool_start", result@events)
}

#' Get the finished tool calls from a result
#'
#' @param result An [AgentResult].
#' @return A list of `"tool_end"` events.
#' @export
result_tool_results <- S7::new_generic(
  "result_tool_results",
  "result",
  function(result) {
    S7::S7_dispatch()
  }
)

S7::method(result_tool_results, AgentResult) <- function(result) {
  Filter(function(e) e$type == "tool_end", result@events)
}

#' Get the streamed text chunks from a result
#'
#' @param result An [AgentResult].
#' @return A character vector of text chunks in order, or `character()` if
#'   there were none.
#' @export
result_text_chunks <- S7::new_generic(
  "result_text_chunks",
  "result",
  function(result) {
    S7::S7_dispatch()
  }
)

S7::method(result_text_chunks, AgentResult) <- function(result) {
  text_events <- Filter(
    function(e) e$type == "text" && is.character(e$text),
    result@events
  )
  unlist(lapply(text_events, function(e) e$text), use.names = FALSE) %||%
    character()
}

#' Check whether a run completed
#'
#' @param result An [AgentResult].
#' @return `TRUE` if the model finished its answer: the stop reason is
#'   `"complete"` and the provider didn't refuse the answer or cut it short. It
#'   doesn't check what the answer says. The result's `ending` says why a run
#'   wasn't completed.
#' @export
result_is_success <- S7::new_generic(
  "result_is_success",
  "result",
  function(result) {
    S7::S7_dispatch()
  }
)

S7::method(result_is_success, AgentResult) <- function(result) {
  result@stop_reason == "complete" && !result@cut_off
}

S7::method(print, AgentResult) <- function(x, ...) {
  cli::cat_line(cli::cli_format_method({
    cli::cli_text("<AgentResult>")
    cli::cli_div(theme = list(div = list("margin-left" = 2)))
    cli::cli_text("status: {x@stop_reason}")
    if (x@cut_off) {
      cli::cli_text("cut off: {x@finish_reason}")
    }
    cli::cli_text("turns: {result_n_turns(x)}")
    cli::cli_text("tool_calls: {length(result_tool_calls(x))}")
    provider_calls <- sum(vapply(
      x@events,
      function(event) identical(event$type, "provider_tool_call"),
      logical(1)
    ))
    if (provider_calls > 0L) {
      cli::cli_text("provider_tool_calls: {provider_calls}")
    }

    if (!is.null(x@duration)) {
      cli::cli_text("duration: {round(x@duration, 2)} seconds")
    }

    if (!is.null(x@cost) && !is.null(x@cost$total)) {
      cli::cli_text("cost: {format_cost(x@cost$total)}")
    }

    if (!is.null(x@response)) {
      cli::cli_text("response: {truncate_string(x@response, 60)}")
    }
    if (!is.null(x@gathered)) {
      cli::cli_text("gathered: {nchar(x@gathered)} characters")
    }
    if (!is.null(x@session_id)) {
      cli::cli_text("session_id: {x@session_id}")
    }
    if (!is.null(x@run_id)) {
      cli::cli_text("run_id: {x@run_id}")
    }
    if (!is.null(x@agent_id)) {
      cli::cli_text("agent_id: {x@agent_id}")
    }
    if (!is.null(x@delegation_id)) {
      cli::cli_text("delegation_id: {x@delegation_id}")
    }
    if (!is.null(x@usage)) {
      cli::cli_text("requests: {x@usage$requests}")
      cli::cli_text("tokens: {x@usage$total_tokens}")
    }
    if (!is.null(x@structured_output)) {
      cli::cli_text(
        "  structured_output: <{class(x@structured_output)[[1L]]}>"
      )
    }
  }))
  invisible(x)
}

# The condition a result promise rejects with when a run left no result.
run_without_result_error <- function() {
  rlang::error_cnd(
    class = "deputy_error",
    message = "The run ended without an AgentResult"
  )
}

#' Get the result of a streamed run
#'
#' @description
#' `stream_result()` takes the stream that [Agent]`$stream_async()` returned
#' and gives a promise of that run's [AgentResult]. The promise resolves when
#' the run has finished, however it ended: a run that was stopped, hit a limit
#' or failed resolves too, and its `ending` says which. Draining the stream is
#' still what makes the run go; a stream that is never read never resolves.
#' The promise is rejected only when there is no result to give: the run could
#' not start, as when the agent was already running, or finishing it failed.
#'
#' @param stream A stream returned by `Agent$stream_async()`.
#' @return A promise of an [AgentResult].
#' @examples
#' \dontrun{
#' stream <- agent$stream_async(input$message)
#' promises::then(stream_result(stream), function(result) {
#'   if (!S7::S7_inherits(result$ending, RunEndingAnswered)) {
#'     shiny::showNotification(paste("The run ended early:", result$stop_reason))
#'   }
#' })
#' shinychat::chat_append("chat", stream)
#' }
#' @export
stream_result <- function(stream) {
  state <- attr(stream, "deputy_run_state", exact = TRUE)
  if (!is.environment(state)) {
    cli_abort(
      "{.arg stream} must be a stream returned by {.code Agent$stream_async()}"
    )
  }
  if (is.null(state$result_promise)) {
    state$result_promise <- promises::promise(function(resolve, reject) {
      if (!is.null(state$result)) {
        resolve(state$result)
      } else if (isTRUE(state$finished)) {
        reject(state$start_error %||% run_without_result_error())
      } else {
        state$resolve_result <- resolve
        state$reject_result <- reject
      }
    })
  }
  state$result_promise
}
