# A run's ending is a value, and hooks may wait

Status: Accepted. Amended 2026-12-23 (#324): a response is finished only when
its finish reason says so. Any other reason is a cut-off answer.

## Decision

A run's result says how the run ended as a value, and any hook may answer with
a promise. Both serve a host that drives an Agent through `stream_async()` and
must act on how a run ended, or check an answer before the run is over,
without parsing a reason string or composing a second run.

### Endings

`AgentResult` carries `ending`, one of five Deputy-owned, read-only S7 values
under the abstract `RunEnding`: `RunEndingAnswered`, `RunEndingStopped`,
`RunEndingLimit`, `RunEndingCutOff` and `RunEndingFailed`. Each holds only
what that ending has: who stopped the run and the reason they gave; which
limit and its figures; the provider's finish reason; the error and the phase
it came from.

`stop_reason` remains an open string. `result_is_success()` is
`stop_reason == "complete"` for an answer that wasn't cut off. Every reason Deputy sets maps to exactly one
ending in one internal function. A reason Deputy does not know, which can only
have come from `interrupt(reason)` or a hook's `stop_reason`, is a stopped
run. A run records who asked for a stop when the stop is requested, and that
record wins over what the reason's word usually means, so a made-up reason,
or one of Deputy's own words given by someone else, is still placed with its
asker; the asker is credited only when the run's final reason is the one they
gave. A parent's end is recorded as the parent's when it reaches a child, so
that case needs no rule of its own.

A cut-off answer is read from ellmer's normalised `finish_reason` on the last
assistant turn. Its `stop_reason` stays `"complete"`, since Deputy did not
stop the run.

### Responses the provider ended early

This section amends the rule above for #324. It listed three reasons as cut
off (`max_tokens`, `context_window`, `content_filter`) and took every other
one for an answer, so a paused Claude turn, output that failed its schema, an
OpenAI refusal and an unfinished Gemini response all looked answered.

- **The list is of finished reasons.** `RunEndingAnswered` needs one of
  ellmer's `success`, `tool_use` and `stop_sequence`, a word gateways and
  local servers use for the same thing, or no reason at all, which is what
  many of them send. Any other reason, known or not, is `RunEndingCutOff`,
  whose `finish_reason` takes any non-empty string. The two mistakes are not
  alike: a finished answer marked cut off is still there in full, while an
  unfinished one marked answered is acted on.
- **A refusal has one name, `content_filter`,** ellmer's own. ellmer 0.5.2
  drops the refusal part of an OpenAI response and reports `success`, and
  gives a prompt Gemini blocked no reason. Both are read from the turn's
  public `json`. The words go in `RunEndingCutOff$refusal`, not in `response`
  or the stream: they are not the answer that was asked for.
- **Tool calls in a withdrawn response do not run.** ellmer runs a response's
  calls whatever its finish reason. For `content_filter` and
  `schema_enforcement_failed` the request-end callback signals an error, which
  stops ellmer before the calls, and the run ends on the response rather than
  as failed. The next request reports each call as not run. With any other
  reason the calls run, since a gateway may have its own word for `tool_use`.
- **Deputy does not continue a paused turn.** Claude and Gemini resume one only
  from a request with no new user message, which ellmer cannot send. A `Stop`
  hook cannot send the run on either, since its message is a new one.
- **What follows from cut off is the same for every reason.** `cut_off` is
  `TRUE`, no data is extracted for `type`, a response without text hands back
  what the run gathered, and a delegation stays `"completed"` with a note for
  the lead's model. A wrap-up answer keeps its limit ending. A structured
  request that is refused fails, as it did, now with the refusal's words.

### Hooks may return a promise

A callback may return a promise of what it would have returned.
`HookRegistry$fire()` returns the first non-`NULL` result as before, or a
promise of it when a callback returned a promise; later hooks wait for an
earlier hook's promise. Callers follow one rule: a value is used at once, a
promise is waited for. Nothing becomes asynchronous unless a callback returns
a promise, so every existing hook, and every test that calls the tool
callbacks directly, behaves as before. Deputy's own two callers of the
tool-request callback follow the rule too: a tool called from a running R
session awaits the answer, and the operation a resumed approval restores
resolves it as it resolves the tool's own promise.

`HookMatcher(promise_timeout = 60)` bounds the wait. A promise that rejects or
does not settle in time is recorded as a hook error and counts as no answer;
for `PreToolUse` it denies the call, as any `PreToolUse` failure does. The
promise `fire()` returns never rejects.

Where each event waits:

| Event | Waits |
|---|---|
| `PreToolUse`, `PermissionRequest` | before the tool runs: ellmer awaits the request callback |
| `PostToolUse`, `PostToolUseFailure` | before the next model request, and at the end of a pass: ellmer does not await the result callback, so Deputy holds the promise |
| `PostModelRequest` | before the run goes on: ellmer awaits the request-end callback, and Deputy waits itself for a structured request, which ellmer's callbacks miss, and for a compaction summary request, once its usage is settled |
| `SessionStart`, `UserPromptSubmit` | before the first model request; in a delegate batch, before any task is admitted |
| `SubagentStart`, `SubagentStop` | around the delegated run |
| `PreCompact`, `PostCompact` | in automatic compaction; `$compact()` does not wait |
| `Stop`, `SessionEnd` | when the run ends in its own course |
| `Notification`, `ConfigChange` | never |

An `interrupt()` that arrives while a hook's promise is pending takes effect
when the promise settles: a pending tool does not start, a denied call that a
`PermissionRequest` hook then allows stays denied, `UserPromptSubmit` does not
fire after a pending `SessionStart`, and a pending `Stop` does not send the
run on. The one hook it cannot reach is `SessionEnd`: what that hook is told
is how the run ended, and an interrupt that arrives then changes nothing.

The check is of the stop, not of how a hook answered: a run that has been
stopped starts no more tools. A tool call is refused when the run is stopped
as the call comes in, before the permission policy or any hook is asked, and
again after each hook answers. So a callback that calls `interrupt()` itself
and answers with a plain value stops the call it was asked about too. That is
the one way a plain-value hook behaves differently from before, when the run
was stopped and the tool still ran. A hook's own "stop after this tool" is
asked for after those checks, so that tool runs.

A tool hook's promise can settle after its run is over, when the run failed
while the hook was pending. Its answer then changes nothing: a `PreToolUse`
or `PermissionRequest` answer rejects the call, and a `PostToolUse` or
`PostToolUseFailure` answer is dropped, so it cannot stop a later run.

### Stop and SessionEnd fire from the run's body

`finish_callback_run()` is split into settling the run (reason, usage, limit),
firing the two hooks, and the terminal accounting. A run that ends in its
body, a streamed run or a delegate batch, settles and fires both hooks there,
where a coroutine can wait. A run that ends outside its body (an error
signalled from the stream or the batch, an abandoned stream) fires them from
`finish_callback_run()` and does not wait, as before.

### Stop may send the run on

A `Stop` hook may return `HookResultStop(message)`. An answered run is then
asked again with that message in the same run: the same run id, limits, usage
and stream. `Stop` fires at every stop, with `context$stop_hook_active` set
once a hook has sent the run on, which is how a hook avoids doing so for ever;
Deputy adds no cap of its own beyond the run's limits. `SessionEnd` fires
once. The result's `response` is the last pass's text and its `turns` hold
every pass. Only an answered run is sent on: one that was stopped, hit a
limit, was cut off by the provider or failed ends as it stands, and so does a
delegate batch, which has no answer of its own.

### Limits, cost and the result beside the stream

- `stream()` and `stream_async()` take `usage_limits` for one run.
- `UsageLimits(on_unknown_cost = "continue")` lets a run with a cost limit go
  on when a response has no cost. The limit is then enforced against
  `AgentUsage@known_cost_usd`, the cost of the responses whose cost is known:
  equal to `cost_usd` when that is known, a lower bound when it is `NA`. One
  function says which cost a limit is checked against, and the limit check,
  a subagent's budget and a retained conversation's budget all read it.
- `PostModelRequest` fires after each model request with the run's usage: the
  task's requests, a structured request and a compaction summary request.
- `stream_result(stream)` gives a promise of the run's `AgentResult`. It
  resolves however the run ended. A stream refused before its run has an ID
  (the agent is running, or another Agent holds its Chat) has no result, so
  its promise is rejected with the error the stream gave.
- An `interrupt()` between `stream_async()` and the stream's first pull stops
  the run when it starts. The Agent holds every stream that is waiting to
  start, so one interrupt reaches them all; a clone holds none.

## Alternatives considered

- **A separate `fire_async()` that always returns a promise.** Every tool call
  would then cross the event loop even for a plain-value hook, changing the
  order in which concurrent tool calls start and breaking direct callers of
  the tool callbacks.
- **Making the tool callbacks coroutines.** The same cost, for the same reason.
- **Having ellmer await the tool-result callback.** A change in ellmer; holding
  the promise in Deputy needs none.
- **A second run for a follow-up.** It is what hosts did: two run ids, two
  charges, a result held back by hand, and a window between the runs in which
  the host looked idle.
- **Rejecting the result promise for a failed run.** A host would then need two
  code paths for one question. A failed run has a result, with a failed
  ending; the stream still rejects for whoever reads it.
- **Taking an unknown finish reason for an answer.** Anthropic's own examples
  do, and a gateway with its own word for "done" is then never marked cut off.
  But the reasons that Claude, OpenAI and Gemini document beyond ellmer's names
  all mean an unfinished response, and nothing would tell the host.
- **A sixth ending for a refusal.** It would differ from a cut-off answer only
  in `finish_reason`, and every host would have to handle both.
- **Leaving `result_is_success()` true for a cut-off answer.** That was the
  first decision here, to keep the function's meaning for existing callers.
  #324 reversed it: with refusals and paused turns counted as cut off, a check
  that passes them is a trap, and every example that used it needed a second
  check beside it. `ending` is still the precise account.
- **A cap on how often `Stop` may send a run on.** The run's limits already
  bound it, and `stop_hook_active` gives a hook what it needs to stop itself.

## Consequences

- A server whose word for a finished response Deputy does not know has its
  answers marked cut off, and loses `type` extraction and `Stop` hooks that
  send the run on, until the word is added to the list.
- A slow `Stop` hook holds the Agent as running: a second run, a session load
  and a manual compaction are refused until its promise settles or times out.
  A stream abandoned while a `Stop` hook is pending finishes then too.
- With tools run concurrently, other tool calls of the same response may start
  or finish while one call's hook waits.
- A run near a limit that is sent on ends at the limit, not with the fix.
- Records made with `S7::props()` gain a property each for limits and usage.
  A durable job's manifest holds such records and is compared with a live one
  by identity, so the version is raised with this change: a job saved by an
  earlier version is refused at the runtime-version check, as a job from any
  other version is, and is never compared field by field.
- `Stop` now fires before a run's descendants are told the parent completed,
  on the path where the run ends in its body.
- Deputy's approval review module refreshes on `SessionEnd`, since `Stop` may
  now fire more than once in a run.
