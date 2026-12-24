# Create an agent run result

An `AgentResult` describes one finished run.
[Agent](https://jameshwade.github.io/deputy/reference/Agent.md)`$run_sync()`,
`$run_async()` and `$last_run()` return one; you rarely need to create
it yourself. It holds the final response, the conversation turns, every
[AgentEvent](https://jameshwade.github.io/deputy/reference/AgentEvent.md),
usage and cost, and IDs that link the run to its agent and session.

Results are read-only. Read fields with `$`, for example
`result$response`, or use
[`result_n_turns()`](https://jameshwade.github.io/deputy/reference/result_n_turns.md),
[`result_tool_calls()`](https://jameshwade.github.io/deputy/reference/result_tool_calls.md),
[`result_tool_results()`](https://jameshwade.github.io/deputy/reference/result_tool_results.md),
[`result_text_chunks()`](https://jameshwade.github.io/deputy/reference/result_text_chunks.md)
and
[`result_is_success()`](https://jameshwade.github.io/deputy/reference/result_is_success.md).

`ending` says how the run ended in terms of its own classes, so a host
need not parse `stop_reason`; see
[RunEnding](https://jameshwade.github.io/deputy/reference/RunEnding.md).

`finish_reason` is the provider's finish reason for the run's final
response, such as `"success"` or `"max_tokens"`, or `NULL` if there was
none. `cut_off` is `TRUE` when the provider ended that response before
the answer was finished: it reached a length limit, was refused, paused
or broke off.
[RunEnding](https://jameshwade.github.io/deputy/reference/RunEnding.md)
lists the reasons and what to do about each. Without another stop
reason, the result has a
[RunEndingCutOff](https://jameshwade.github.io/deputy/reference/RunEnding.md)
ending, its `stop_reason` is `"complete"`, since the run wasn't stopped,
and
[`result_is_success()`](https://jameshwade.github.io/deputy/reference/result_is_success.md)
is `FALSE`. A cut-off wrap-up answer keeps its
[RunEndingLimit](https://jameshwade.github.io/deputy/reference/RunEnding.md)
ending and also has `cut_off = TRUE`.

`gathered` is set when the run ended without an answer: it was stopped,
hit a limit with no wrap-up, its wrap-up answer was cut off, or the
provider ended its last response before any text of an answer. It is
what the run had gathered, unsummarised, as one text for whoever asked
for the work: a line saying why there is no answer, what it wrote as it
worked (and any wrap-up answer cut off part way), then the results of
its tool calls that finished, the latest first, each labelled with its
tool and arguments, and the calls that returned nothing. Results a
[ContextPolicy](https://jameshwade.github.io/deputy/reference/ContextPolicy.md)
kept outside the conversation are given as their text, not as
references. It is at most four times the policy's
`max_tool_result_bytes` characters (at least 64 KiB), the latest results
first. A lead's delegation outcome gives it as the `answer` (see
[DelegationOutcome](https://jameshwade.github.io/deputy/reference/DelegationOutcome.md));
a host whose own tool runs a subagent with `$continue_agent_async()`
should hand it to its model when `response` is not an answer. `NULL`
when the run answered, is waiting for an approval, or gathered nothing.

`usage` covers this run only, but `cost` covers the whole conversation,
including earlier runs and turns that compaction removed from the model
context.

## Usage

``` r
AgentResult(
  response = NULL,
  turns = list(),
  cost = list(input = 0, output = 0, cached = 0, total = 0, complete = TRUE, missing =
    0L),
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
)
```

## Arguments

- response:

  Final text response, or `NULL`.

- turns:

  List of ellmer turns in the model context when the run ended.

- cost:

  Cost summary (as from
  [Agent](https://jameshwade.github.io/deputy/reference/Agent.md)`$cost()`),
  or `NULL`. `total` is `NA` if some responses had no cost.

- events:

  List of
  [AgentEvent](https://jameshwade.github.io/deputy/reference/AgentEvent.md)
  objects.

- duration:

  Run time in seconds, or `NULL`.

- stop_reason:

  Why the run stopped: `"complete"` if nothing stopped it (see
  `cut_off`), otherwise a reason such as `"request_limit"`,
  `"interrupted"` or `"error"`.

- structured_output:

  Extracted structured data, if any.

- session_id, run_id, agent_id, agent_name, parent_agent_id,
  parent_run_id, delegation_id:

  Optional ID strings linking the run to its session and agent and, for
  a subagent, to the parent run and delegation.

- usage:

  [AgentUsage](https://jameshwade.github.io/deputy/reference/AgentUsage.md)
  for this run only, or `NULL`.

- run_context:

  The run's `run_context`, a named list.

- ending:

  How the run ended, as a
  [RunEnding](https://jameshwade.github.io/deputy/reference/RunEnding.md)
  object, or `NULL` to derive it from `stop_reason` and `finish_reason`.
  The five classes are
  [`RunEndingAnswered()`](https://jameshwade.github.io/deputy/reference/RunEnding.md),
  [`RunEndingStopped()`](https://jameshwade.github.io/deputy/reference/RunEnding.md),
  [`RunEndingLimit()`](https://jameshwade.github.io/deputy/reference/RunEnding.md),
  [`RunEndingCutOff()`](https://jameshwade.github.io/deputy/reference/RunEnding.md)
  and
  [`RunEndingFailed()`](https://jameshwade.github.io/deputy/reference/RunEnding.md).

- finish_reason:

  The provider's finish reason for the final response, or `NULL`. With
  no `ending`, a `stop_reason` of `"complete"` and a cut-off
  `finish_reason` give a
  [RunEndingCutOff](https://jameshwade.github.io/deputy/reference/RunEnding.md)
  ending.

- gathered:

  What a run that ended without an answer had gathered, as one string,
  or `NULL`.

## Value

An `AgentResult` object.

## Examples

``` r
result <- AgentResult(response = "Done", events = list(
  AgentEvent("text", text = "Done")
))
result_is_success(result)
#> [1] TRUE
result_text_chunks(result)
#> [1] "Done"
```
