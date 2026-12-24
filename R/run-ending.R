#' @include value-properties.R
NULL

# The stop and failure reasons deputy sets, grouped by the ending they map to.
# `run_ending_for()` reads these; the tests read them too.
run_ending_limit_reasons <- c(
  "request_limit",
  "tool_call_limit",
  "input_token_limit",
  "output_token_limit",
  "total_token_limit",
  "cost_limit",
  "cost_unavailable",
  "time_limit",
  "tool_loop",
  "wrap_up_requested"
)

run_ending_failure_reasons <- c(
  "error",
  "provider_error",
  "file_checkpoint_error",
  "delegation_error",
  "batch_error",
  "setup_error",
  "setup_failed"
)

run_ending_stop_by <- c(
  "caller",
  "hook",
  "permission",
  "approval",
  "parent",
  "delegation",
  "abandoned"
)

# The finish reasons of a whole response, in lower case. The first three are
# ellmer's own names. ellmer passes on any word it doesn't know, so the rest
# are the words gateways and older or local servers use for the same thing.
# Any other reason is a response that was cut off.
run_ending_finished_reasons <- c(
  "success",
  "tool_use",
  "stop_sequence",
  "stop",
  "end_turn",
  "complete",
  "completed",
  "eos",
  "eos_token",
  "tool_call",
  "tool_calls",
  "function_call"
)

# No reason at all is a finished response: many gateways and local servers
# report none.
is_cut_off_finish_reason <- function(reason) {
  is_nonempty_string(reason) &&
    !tolower(reason) %in% run_ending_finished_reasons
}

# A response its provider took back. Its tool calls must not run.
withdrawn_finish_reasons <- c("content_filter", "schema_enforcement_failed")

# The finish reason of a model's response as a plain string, or NULL when
# there is none. A refusal has ellmer's name for it, "content_filter",
# whichever way the provider reports it.
turn_finish_reason <- function(turn) {
  if (!inherits(turn, "ellmer::AssistantTurn")) {
    return(NULL)
  }
  # ellmer marks a reason it doesn't know with I().
  reason <- as.character(turn@finish_reason)
  if (!is.null(turn_refusal(turn)) || identical(tolower(reason), "refusal")) {
    return("content_filter")
  }
  if (is_nonempty_string(reason)) reason
}

# What was said when the provider or the model declined to answer: a string,
# empty when it came without words, or NULL when the raw response shows no
# refusal. ellmer 0.5.2 reads an OpenAI refusal as an empty finished answer
# and a prompt that Gemini blocked as a response without a finish reason, but
# keeps the raw response in the turn's `json`.
turn_refusal <- function(turn) {
  if (!inherits(turn, "ellmer::AssistantTurn")) {
    return(NULL)
  }
  field <- function(x, name) if (is.list(x)) x[[name]]
  json <- turn@json

  # OpenAI's Responses API: a part of the message.
  for (output in field(json, "output")) {
    for (part in field(output, "content")) {
      if (identical(field(part, "type"), "refusal")) {
        return(refusal_words(field(part, "refusal")))
      }
    }
  }
  # Chat completions: a field beside the content, usually null.
  for (choice in field(json, "choices")) {
    message <- field(choice, "message") %||% field(choice, "delta")
    if (is_nonempty_string(field(message, "refusal"))) {
      return(field(message, "refusal"))
    }
  }
  # Gemini's generateContent API: the prompt was blocked.
  feedback <- field(json, "promptFeedback")
  if (is_nonempty_string(field(feedback, "blockReason"))) {
    return(refusal_words(field(feedback, "blockReasonMessage")))
  }
  NULL
}

refusal_words <- function(words) {
  if (is_nonempty_string(words)) words else ""
}

run_ending_stop_reasons <- c(
  interrupted = "caller",
  hook_requested_stop = "hook",
  permission_denied = "permission",
  approval_pending = "approval",
  parent_completed = "parent",
  delegation_stopped = "delegation",
  not_started = "delegation",
  abandoned = "abandoned"
)

# An optional string field: NULL, or one non-missing string.
ending_optional_text <- function(value, arg) {
  if (!is.null(value) && !rlang::is_string(value)) {
    cli_abort("{.arg {arg}} must be NULL or one non-missing string")
  }
  value
}

#' How an agent run ended
#'
#' @description
#' An [AgentResult] carries a `RunEnding` in its `ending` property. It says
#' how the run ended and holds only what that ending has, so you can act on an
#' ending without reading the `stop_reason` string:
#'
#' * `RunEndingAnswered`: the model finished its answer.
#' * `RunEndingStopped`: someone or something stopped the run. `by` says who,
#'   and `reason` is the reason they gave.
#' * `RunEndingLimit`: the run reached a limit. `reason` names it, and `field`,
#'   `actual` and `limit` give the [UsageLimits] field, the figure reached and
#'   the figure allowed, when the limit has them. `wrapped_up` is `TRUE` when
#'   the model was given one more request, without tools, to answer with what
#'   it had (with `on_exceed = "wrap_up"`, or after `$request_wrap_up()`), and
#'   the result's `response` is that answer (see [UsageLimits]). A run ended
#'   by `$request_wrap_up()` has the reason `"wrap_up_requested"`.
#' * `RunEndingCutOff`: the provider ended the response before the answer was
#'   finished: it reached a length limit, was refused, paused or broke off.
#'   `finish_reason` says why, and `refusal` is what was said with a refusal.
#'   The result's `stop_reason` is still `"complete"`, since the run was not
#'   stopped, and its `response` is the text that came.
#' * `RunEndingFailed`: an error ended the run. `error` is the condition, when
#'   there is one, and `phase` says where it came from.
#'
#' `RunEnding` is the parent class; use it to test for any ending with
#' `S7::S7_inherits(x, RunEnding)`. Agents create these values. You only need
#' the constructors to build an [AgentResult] yourself, for example in a test.
#'
#' Endings are read-only. Read a property with `$` (a missing one gives
#' `NULL`), `@` or [S7::prop()].
#'
#' @section Which ending a stop reason gives:
#'
#' * `"complete"`: answered, or cut off when the last response has a finish
#'   reason that doesn't mean a finished answer (see below).
#' * `"request_limit"`, `"tool_call_limit"`, `"input_token_limit"`,
#'   `"output_token_limit"`, `"total_token_limit"`, `"cost_limit"`,
#'   `"cost_unavailable"`, `"time_limit"`, `"tool_loop"`,
#'   `"wrap_up_requested"`: a limit.
#' * `"error"`, `"provider_error"`, `"file_checkpoint_error"` and the reasons
#'   a failed delegation or batch gives: failed.
#' * Anything else: stopped. `by` is `"caller"` for `$interrupt()`, `"hook"`
#'   for a hook that stopped the run, `"permission"` for a denied call that
#'   asked to stop it, `"approval"` for a run waiting for an approval,
#'   `"parent"` for a subagent whose lead finished, `"delegation"` for a batch
#'   whose subagents were stopped, and `"abandoned"` for a stream nobody read
#'   to its end. A reason you pass to `$interrupt()` or return from a hook is
#'   kept in `reason`, and whoever gave it is credited in `by`, whatever the
#'   reason says.
#'
#' @section When the provider ends a response early:
#'
#' A response is finished when its finish reason is one of ellmer's
#' `"success"`, `"tool_use"` and `"stop_sequence"`, a word that other servers
#' use for the same thing, such as `"eos_token"`, or missing, as it is from
#' many gateways and local servers. With any other finish reason the answer was
#' cut off, including one Deputy has never seen. These are the known ones, and
#' what you can do:
#'
#' * `"max_tokens"`: the answer reached the output limit. Raise `max_tokens` in
#'   the chat's `ellmer::params()`, ask for a shorter answer, or ask the agent
#'   to go on.
#' * `"context_window"`: the conversation filled the model's context window.
#'   Compact it with `$compact()`, or start a new one.
#' * `"content_filter"`: the provider or the model refused, or the provider
#'   held the answer back. Don't use the text that came. Show `refusal`, or a
#'   message of your own. The same request will probably be refused again,
#'   though another model may answer it. Gemini can also refuse with an HTTP
#'   error, which ends the run as failed.
#' * `"pause_turn"`: Claude paused a long turn that used a tool it runs itself,
#'   such as web search. It goes on only when it is sent the same content with
#'   no new message, which ellmer can't do, so Deputy doesn't continue the
#'   turn. A new message can fail if a search was still waiting. Run the task
#'   again from the conversation as it was before, with a smaller question or a
#'   lower `max_uses` on the tool.
#' * `"schema_enforcement_failed"`: Claude's output didn't match the schema it
#'   was given. Don't use the answer. Run the task again.
#' * `"requires_continuation"`: Gemini stopped part way through a long answer
#'   and waits for a request that ellmer can't make. Ask for a shorter answer.
#' * `"MALFORMED_FUNCTION_CALL"`, `"UNEXPECTED_TOOL_CALL"` and similar: Gemini
#'   wrote a tool call that couldn't be read. Run the task again. If it keeps
#'   happening, give the tool simpler arguments.
#' * `"failed"`, `"cancelled"`, `"error"` and anything else: the provider broke
#'   off. Treat the text as incomplete and run the task again.
#'
#' The response stays in the conversation. To leave it out, keep
#' `agent$get_turns()` from before the run and give it to `$set_turns()`.
#'
#' Tool calls in a response that ended with `"content_filter"` or
#' `"schema_enforcement_failed"` are not run, and the run ends there. A `Stop`
#' hook can't send a run on after a response that was cut off, and with `type`
#' no data is extracted from it.
#'
#' @param by Who or what stopped the run: one of `"caller"`, `"hook"`,
#'   `"permission"`, `"approval"`, `"parent"`, `"delegation"` or
#'   `"abandoned"`.
#' @param reason For `RunEndingStopped()`, the reason the stopper gave, or
#'   `NULL`. For `RunEndingLimit()`, the limit's stop reason, such as
#'   `"request_limit"` or `"time_limit"`. For `RunEndingFailed()`, the failure's stop reason,
#'   `"error"` by default.
#' @param field The [UsageLimits] field that was reached, such as
#'   `"max_requests"`, or `NULL`.
#' @param actual The figure the run reached, or `NULL`. `NA` when it is
#'   unknown, as the cost is for `"cost_unavailable"`.
#' @param limit The figure the limit allowed, or `NULL`.
#' @param wrapped_up `TRUE` if the model answered in the extra request that a
#'   request, tool-call or time limit or a tool loop allows when
#'   `on_exceed = "wrap_up"`, or that `$request_wrap_up()` asks for, `FALSE`
#'   (the default) otherwise.
#' @param finish_reason The provider's finish reason, as ellmer names it, such
#'   as `"max_tokens"` or `"pause_turn"`. Any non-empty string.
#' @param refusal What the provider or the model said when it refused, or
#'   `NULL`. ellmer doesn't pass on the explanation Claude streams.
#' @param error The condition that ended the run, or `NULL`.
#' @param phase Where the run failed, such as `"initialization"` or
#'   `"stream"`, or `NULL`.
#' @return A `RunEnding` object of the class named.
#' @seealso [AgentResult]
#' @examples
#' result <- AgentResult(response = "Done")
#' result$ending
#'
#' stopped <- AgentResult(stop_reason = "interrupted")
#' S7::S7_inherits(stopped$ending, RunEndingStopped)
#' stopped$ending$by
#'
#' RunEndingLimit("request_limit", field = "max_requests", actual = 5, limit = 5)
#' @name RunEnding
#' @export
RunEnding <- S7::new_class("RunEnding", package = "deputy", abstract = TRUE)

#' @rdname RunEnding
#' @export
RunEndingAnswered <- S7::new_class(
  "RunEndingAnswered",
  parent = RunEnding,
  package = "deputy",
  constructor = function() {
    value <- S7::new_object(S7::S7_object())
    freeze_value(value)
  }
)

#' @rdname RunEnding
#' @export
RunEndingStopped <- S7::new_class(
  "RunEndingStopped",
  parent = RunEnding,
  package = "deputy",
  properties = list(
    by = readonly_property("by", S7::class_character),
    reason = readonly_property(
      "reason",
      S7::new_union(S7::class_character, NULL)
    )
  ),
  constructor = function(by, reason = NULL) {
    by <- match.arg(by, run_ending_stop_by)
    value <- S7::new_object(
      S7::S7_object(),
      by = by,
      reason = ending_optional_text(reason, "reason")
    )
    freeze_value(value)
  }
)

#' @rdname RunEnding
#' @export
RunEndingLimit <- S7::new_class(
  "RunEndingLimit",
  parent = RunEnding,
  package = "deputy",
  properties = list(
    reason = readonly_property("reason", S7::class_character),
    field = readonly_property(
      "field",
      S7::new_union(S7::class_character, NULL)
    ),
    actual = readonly_property(
      "actual",
      S7::new_union(S7::class_numeric, NULL)
    ),
    limit = readonly_property(
      "limit",
      S7::new_union(S7::class_numeric, NULL)
    ),
    wrapped_up = readonly_property("wrapped_up", S7::class_logical)
  ),
  constructor = function(
    reason,
    field = NULL,
    actual = NULL,
    limit = NULL,
    wrapped_up = FALSE
  ) {
    reason <- match.arg(reason, run_ending_limit_reasons)
    if (!is.null(actual) && (!is.numeric(actual) || length(actual) != 1L)) {
      cli_abort("{.arg actual} must be NULL or one number")
    }
    if (
      !is.null(limit) &&
        (!is.numeric(limit) || length(limit) != 1L || is.na(limit))
    ) {
      cli_abort("{.arg limit} must be NULL or one non-missing number")
    }
    if (!rlang::is_bool(wrapped_up)) {
      cli_abort("{.arg wrapped_up} must be TRUE or FALSE")
    }
    value <- S7::new_object(
      S7::S7_object(),
      reason = reason,
      field = ending_optional_text(field, "field"),
      actual = actual,
      limit = limit,
      wrapped_up = wrapped_up
    )
    freeze_value(value)
  }
)

#' @rdname RunEnding
#' @export
RunEndingCutOff <- S7::new_class(
  "RunEndingCutOff",
  parent = RunEnding,
  package = "deputy",
  properties = list(
    finish_reason = readonly_property("finish_reason", S7::class_character),
    refusal = readonly_property(
      "refusal",
      S7::new_union(S7::class_character, NULL)
    )
  ),
  constructor = function(finish_reason, refusal = NULL) {
    if (!is_nonempty_string(finish_reason)) {
      cli_abort("{.arg finish_reason} must be one non-empty string")
    }
    value <- S7::new_object(
      S7::S7_object(),
      finish_reason = as.character(finish_reason),
      refusal = ending_optional_text(refusal, "refusal")
    )
    freeze_value(value)
  }
)

#' @rdname RunEnding
#' @export
RunEndingFailed <- S7::new_class(
  "RunEndingFailed",
  parent = RunEnding,
  package = "deputy",
  properties = list(
    reason = readonly_property("reason", S7::class_character),
    error = readonly_property("error", S7::class_any),
    phase = readonly_property(
      "phase",
      S7::new_union(S7::class_character, NULL)
    )
  ),
  constructor = function(reason = "error", error = NULL, phase = NULL) {
    if (!is_nonempty_string(reason)) {
      cli_abort("{.arg reason} must be one non-empty string")
    }
    if (!is.null(error) && !inherits(error, "condition")) {
      cli_abort("{.arg error} must be NULL or a condition")
    }
    value <- S7::new_object(
      S7::S7_object(),
      reason = reason,
      error = error,
      phase = ending_optional_text(phase, "phase")
    )
    freeze_value(value)
  }
)

register_dollar_prop(RunEnding, missing_null = TRUE)

S7::method(print, RunEnding) <- function(x, ...) {
  values <- S7::props(x)
  cli::cat_line(cli::cli_format_method({
    cli::cli_text("<{S7::S7_class(x)@name}>")
    cli::cli_div(theme = list(div = list("margin-left" = 2)))
    for (name in names(values)) {
      value <- values[[name]]
      if (is.null(value)) {
        next
      }
      if (inherits(value, "condition")) {
        value <- conditionMessage(value)
      }
      cli::cli_text("{name}: {value}")
    }
  }))
  invisible(x)
}

# Maps a run's stop reason, and the facts behind it, to its ending. Every
# stop reason deputy sets lands on exactly one class here.
run_ending_for <- function(
  reason,
  by = NULL,
  limit_status = NULL,
  finish_reason = NULL,
  refusal = NULL,
  error = NULL,
  phase = NULL,
  wrapped_up = FALSE
) {
  if (identical(reason, "complete")) {
    if (is_cut_off_finish_reason(finish_reason)) {
      return(RunEndingCutOff(
        finish_reason,
        refusal = if (is_nonempty_string(refusal)) refusal
      ))
    }
    return(RunEndingAnswered())
  }
  if (is.null(by) && reason %in% run_ending_limit_reasons) {
    same <- identical(limit_status$reason, reason)
    return(RunEndingLimit(
      reason,
      field = if (same) limit_status$field,
      actual = if (same) limit_status$actual,
      limit = if (same) limit_status$limit,
      wrapped_up = isTRUE(wrapped_up)
    ))
  }
  if (is.null(by) && reason %in% run_ending_failure_reasons) {
    return(RunEndingFailed(reason, error = error, phase = phase))
  }
  # Who asked is recorded when the stop is requested, and that wins: a reason
  # is an open string, so a hook or a caller may give one of deputy's own
  # words. The word decides only when nobody was recorded.
  if (is.null(by)) {
    known <- unname(run_ending_stop_reasons[reason])
    by <- if (!is.na(known)) known else "caller"
  }
  RunEndingStopped(by, reason = reason)
}
