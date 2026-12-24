# How an agent run ended

An
[AgentResult](https://jameshwade.github.io/deputy/reference/AgentResult.md)
carries a `RunEnding` in its `ending` property. It says how the run
ended and holds only what that ending has, so you can act on an ending
without reading the `stop_reason` string:

- `RunEndingAnswered`: the model finished its answer.

- `RunEndingStopped`: someone or something stopped the run. `by` says
  who, and `reason` is the reason they gave.

- `RunEndingLimit`: the run reached a limit. `reason` names it, and
  `field`, `actual` and `limit` give the
  [UsageLimits](https://jameshwade.github.io/deputy/reference/UsageLimits.md)
  field, the figure reached and the figure allowed, when the limit has
  them. `wrapped_up` is `TRUE` when the model was given one more request
  to answer with what it had, and the result's `response` is that answer
  (see
  [UsageLimits](https://jameshwade.github.io/deputy/reference/UsageLimits.md)).
  A run ended by `$request_wrap_up()` has the reason
  `"wrap_up_requested"`.

- `RunEndingCutOff`: the provider ended the response before the answer
  was finished: it reached a length limit, was refused, paused or broke
  off. `finish_reason` says why, and `refusal` is what was said with a
  refusal. The result's `stop_reason` is still `"complete"`, since the
  run was not stopped, and its `response` is the text that came.

- `RunEndingFailed`: an error ended the run. `error` is the condition,
  when there is one, and `phase` says where it came from.

`RunEnding` is the parent class; use it to test for any ending with
`S7::S7_inherits(x, RunEnding)`. Agents create these values. You only
need the constructors to build an
[AgentResult](https://jameshwade.github.io/deputy/reference/AgentResult.md)
yourself, for example in a test.

Endings are read-only. Read a property with `$` (a missing one gives
`NULL`), `@` or
[`S7::prop()`](https://rconsortium.github.io/S7/reference/prop.html).

## Usage

``` r
RunEnding()

RunEndingAnswered()

RunEndingStopped(by, reason = NULL)

RunEndingLimit(
  reason,
  field = NULL,
  actual = NULL,
  limit = NULL,
  wrapped_up = FALSE
)

RunEndingCutOff(finish_reason, refusal = NULL)

RunEndingFailed(reason = "error", error = NULL, phase = NULL)
```

## Arguments

- by:

  Who or what stopped the run: one of `"caller"`, `"hook"`,
  `"permission"`, `"approval"`, `"parent"`, `"delegation"` or
  `"abandoned"`.

- reason:

  For `RunEndingStopped()`, the reason the stopper gave, or `NULL`. For
  `RunEndingLimit()`, the limit's stop reason, such as `"request_limit"`
  or `"time_limit"`. For `RunEndingFailed()`, the failure's stop reason,
  `"error"` by default.

- field:

  The
  [UsageLimits](https://jameshwade.github.io/deputy/reference/UsageLimits.md)
  field that was reached, such as `"max_requests"`, or `NULL`.

- actual:

  The figure the run reached, or `NULL`. `NA` when it is unknown, as the
  cost is for `"cost_unavailable"`.

- limit:

  The figure the limit allowed, or `NULL`.

- wrapped_up:

  `TRUE` if the model answered in the extra request that a request,
  tool-call or time limit or a tool loop allows unless `on_exceed` is
  `"stop"` or `"error"`, or that `$request_wrap_up()` asks for, `FALSE`
  (the default) otherwise.

- finish_reason:

  The provider's finish reason, as ellmer names it, such as
  `"max_tokens"` or `"pause_turn"`. Any non-empty string.

- refusal:

  What the provider or the model said when it refused, or `NULL`. ellmer
  doesn't pass on the explanation Claude streams.

- error:

  The condition that ended the run, or `NULL`.

- phase:

  Where the run failed, such as `"initialization"` or `"stream"`, or
  `NULL`.

## Value

A `RunEnding` object of the class named.

## Which ending a stop reason gives

- `"complete"`: answered, or cut off when the last response has a finish
  reason that doesn't mean a finished answer (see below).

- `"request_limit"`, `"tool_call_limit"`, `"input_token_limit"`,
  `"output_token_limit"`, `"total_token_limit"`, `"cost_limit"`,
  `"cost_unavailable"`, `"time_limit"`, `"tool_loop"`,
  `"wrap_up_requested"`: a limit.

- `"error"`, `"provider_error"`, `"file_checkpoint_error"` and the
  reasons a failed delegation or batch gives: failed.

- Anything else: stopped. `by` is `"caller"` for `$interrupt()`,
  `"hook"` for a hook that stopped the run, `"permission"` for a denied
  call that asked to stop it, `"approval"` for a run waiting for an
  approval, `"parent"` for a subagent whose lead finished,
  `"delegation"` for a batch whose subagents were stopped, and
  `"abandoned"` for a stream nobody read to its end. A reason you pass
  to `$interrupt()` or return from a hook is kept in `reason`, and
  whoever gave it is credited in `by`, whatever the reason says.

## When the provider ends a response early

A response is finished when its finish reason is one of ellmer's
`"success"`, `"tool_use"` and `"stop_sequence"`, a word that other
servers use for the same thing, such as `"eos_token"`, or missing, as it
is from many gateways and local servers. With any other finish reason
the answer was cut off, including one Deputy has never seen. These are
the known ones, and what you can do:

- `"max_tokens"`: the answer reached the output limit. Raise
  `max_tokens` in the chat's
  [`ellmer::params()`](https://ellmer.tidyverse.org/reference/params.html),
  ask for a shorter answer, or ask the agent to go on.

- `"context_window"`: the conversation filled the model's context
  window. Compact it with `$compact()`, or start a new one.

- `"content_filter"`: the provider or the model refused, or the provider
  held the answer back. Don't use the text that came. Show `refusal`, or
  a message of your own. The same request will probably be refused
  again, though another model may answer it. Gemini can also refuse with
  an HTTP error, which ends the run as failed.

- `"pause_turn"`: Claude paused a long turn that used a tool it runs
  itself, such as web search. It goes on only when it is sent the same
  content with no new message, which ellmer can't do, so Deputy doesn't
  continue the turn. A new message can fail if a search was still
  waiting. Run the task again from the conversation as it was before,
  with a smaller question or a lower `max_uses` on the tool.

- `"schema_enforcement_failed"`: Claude's output didn't match the schema
  it was given. Don't use the answer. Run the task again.

- `"requires_continuation"`: Gemini stopped part way through a long
  answer and waits for a request that ellmer can't make. Ask for a
  shorter answer.

- `"MALFORMED_FUNCTION_CALL"`, `"UNEXPECTED_TOOL_CALL"` and similar:
  Gemini wrote a tool call that couldn't be read. Run the task again. If
  it keeps happening, give the tool simpler arguments.

- `"failed"`, `"cancelled"`, `"error"` and anything else: the provider
  broke off. Treat the text as incomplete and run the task again.

The response stays in the conversation. To leave it out, keep
`agent$get_turns()` from before the run and give it to `$set_turns()`.

Tool calls in a response that ended with `"content_filter"` or
`"schema_enforcement_failed"` are not run, and the run ends there. A
`Stop` hook can't send a run on after a response that was cut off, and
with `type` no data is extracted from it.

## See also

[AgentResult](https://jameshwade.github.io/deputy/reference/AgentResult.md)

## Examples

``` r
result <- AgentResult(response = "Done")
result$ending
#> <RunEndingAnswered>

stopped <- AgentResult(stop_reason = "interrupted")
S7::S7_inherits(stopped$ending, RunEndingStopped)
#> [1] TRUE
stopped$ending$by
#> [1] "caller"

RunEndingLimit("request_limit", field = "max_requests", actual = 5, limit = 5)
#> <RunEndingLimit>
#>   reason: request_limit
#>   field: max_requests
#>   actual: 5
#>   limit: 5
#>   wrapped_up: FALSE
```
