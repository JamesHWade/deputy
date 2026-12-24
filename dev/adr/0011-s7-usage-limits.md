# Use S7 values for usage accounting and run limits

Decision date: 2026-09-06. Baseline: `b556b2d`.
Issue: [#121](https://github.com/JamesHWade/deputy/issues/121), a bounded slice of
[#119](https://github.com/JamesHWade/deputy/issues/119).
Builds on [ADR-0009](0009-s7-value-contracts.md) and
[ADR-0010](0010-s7-results-permissions.md). Amended 2026-12-23 (#325): a cost
limit needs a price before the first request, and hosts can supply prices.

## Decision and interface

`AgentUsage(...)` and `UsageLimits(...)` are Deputy-owned S7 values with
read-only stored properties. Their constructor arguments and `$` property
reads retain their names. S7 namespaced identities replace the S3 list classes;
there are no parallel list constructors or mutable compatibility facades.
AgentResult's usage property and runtime limit checks require the S7 values.

`S7::prop()` and `@` provide property access. `S7::props()` produces a plain
named-list snapshot for reporting, JSON projection, and explicit new-value
construction. It replaces whole-object list indexing and `unclass()`; it does
not serialize class identity or automatically reconstruct a value. Stored
properties use the construction marker and setter from ADR-0009, including
initially NULL limits and the derived total-token count. Printing retains
stdout capture, cli width handling, and invisible return.

## Accounting invariants

Requests and tool calls normalize to nonnegative scalar integers within R's
integer range. Input, output, and cached token counts normalize to nonnegative
finite scalar doubles. Total tokens are computed from input plus output at
construction; cached input is recorded separately and is not added twice.
Costs are nonnegative finite doubles or `NA_real_` for incomplete provider
reporting. An unknown cost remains unknown through sums and applicable
differences, and configured cost limits still fail closed.

Provider conversation snapshots retain their internal cost-record and token
evidence attributes. These numeric records let a later run exclude incomplete
costs from earlier turns, distinguish an unreported dispatch from no new work,
and preserve a newly reported zero cost. `S7::props()` exposes only the public
metric properties. These implementation attributes are ordinary R values,
not mutable provider environments or an additional public value class.
Original ellmer turns, token evidence, and cost reports remain producer-owned.

Accounting functions construct new usage records. After context replacement,
preserved usage subtracts the authoritative runtime tool counter from its
external subtotal without changing a caller's record. Automatic compaction
counts requests at dispatch and constructs a settlement record with zero
requests before adding reported resources, so request counts are not doubled.

Amended 2026-12-23 (#326): a run's tool calls are those that reached Deputy
plus those the provider ran. The two have separate counters, because a run
waits for a result only for the first kind. Provider-run calls are counted
from the request contents in each response, never from results, which Claude
can return a response later. A response that was stopped or failed part way is
counted when the run settles.

## Budget invariants

Limit fields retain their scalar validation and NULL-versus-zero distinction.
Merging per-run overrides constructs a new validated value: non-NULL fields
override defaults, unset fields inherit defaults, and `on_exceed` comes from
the override. This is configuration resolution, not an authority intersection.

Delegation still subtracts current usage and outstanding reservations, then
intersects the remaining request allowance with the child definition. Parallel
waves divide remaining token and cost budgets into separate child values and
release reservations on settlement. Source limits remain unchanged. The
limits of a parallel wave's children use stop behavior; the aggregate retains
its configured stop/error behavior. An Agent's default limits remain read-only
after construction.

### Answering at a limit is the default (#332, 2026-12-23)

`on_exceed` defaults to `"wrap_up"`. A request, tool-call or time limit used
to end a run without an answer after its work had been paid for. The host who
sets a limit now gets an answer for one request more; `"stop"` is the hard
ceiling. Token and cost limits still stop hard.

Request accounting stays exact. A child's allowance is its `max_requests` plus
its answer request, taken from what its lead has left, so a lead and all its
delegates stay within the lead's `max_requests` plus the lead's own answer
request. A lead with one request left gives a child that one with stop
behavior. Before this, a child given the whole remainder used the lead's answer
request for its own.

The default does not reach places where the extra request has no one to answer
or no room: `parallel_delegate()` children make one request with no tools; a
structured run's product is its value; an agent with an `approval_dir` pauses
for approval instead; and a delegation graph's shared budget is a ceiling its
members cannot see, so no answer request is made once it is spent. A graph
route follows its own limits, and `"stop"` on the graph applies to its routes.

A run that repeats itself is told before it is stopped. The third and fourth
identical results carry a note, added as the tool returns so that no earlier
turn is edited, and the fifth ends the run as `"tool_loop"`. By then the model
has read the note twice. Hooks and trusted results receive the tool's own
value. Annotations about effects cannot tell polling from being stuck, so a
tool says that it polls with `polling_hint`.

The model is not shown its budget. It is told when it is time to answer.

Request and tool boundaries still enforce discrete counts, except that calls
the provider runs are known only from its response, so one response can exceed
`max_tool_calls`; the next request is then refused. Token and cost
limits remain observed thresholds: a response, or a response from each active
child in a wave, can exceed a threshold before it is reported. The S7 migration
does not introduce preflight token estimates or change this scheduling rule.

## Persistence and verification

RDS serialization preserves the S7 class, frozen properties, NULL limits,
unknown costs, nested result/event values, and internal numeric accounting
evidence. Fresh-process tests load Deputy before reading and exercising these
objects; R CMD check runs the same contract against the installed package.
Old S3 RDS records are not silently accepted as new S7 values. Callers can
construct new values from validated fields; total tokens are recomputed rather
than accepted as a separate constructor argument.

Session schema version 2 is unchanged: it persists conversation and evidence,
not usage limits or an active run's spent budget. Restoring a session keeps the
receiver's limits and obtains usage from the restored provider turns.

The external history-recovery experiment projects usage in run records, trial
rows, events, compactions, and summary attempts to plain properties before
writing JSON. Its manifest remains serializable without registering a global
jsonlite method or persisting internal provider evidence attributes. JSON
round-trip tests retain metric values and unknown costs as null rather than zero.

Regression tests cover read-only and bulk assignment, plain projections,
rejection of S3 lookalikes, unknown and zero costs, compaction accounting,
default inheritance, parallel allocation, and delegated reservations. Existing
streaming, fallback, tracing, resumed-session, and observed-limit tests exercise
the same runtime paths. The PR records local and remote validation at its exact
head using released dependencies. Remaining value families stay in #119.

## Cost limits need a price

Amended for #325. ellmer's price table lacks some models, and prices others too
low. Deputy keeps no price table: prices are ellmer's job, or the host's.

- **No price, no request.** A run with `max_cost_usd` and
  `on_unknown_cost = "stop"` ends with `cost_unavailable` before its first
  request when ellmer can't price the model. `check_model_price()` runs when a
  run starts, before each request and before each compaction summary, so
  subagents, retained agents, graph members, jobs and fallback Chats are covered
  by the run kernel. Usage is then a known zero, not `NA`.
- **How deputy asks.** ellmer exports no price lookup. Its exported `models_*()`
  functions add its prices to the models a provider lists, so
  `ellmer_model_rates()` calls one with `httr2::with_mocked_responses()` and a
  reply that lists the one model. Nothing is sent and no key is read. Only a
  definite "no price" stops a run; a provider without such a function, or a
  lookup that fails, leaves the first response to decide as before. An exported
  lookup in ellmer should replace this.
- **Host prices.** `Agent$new(prices = )` holds rates by model name. The cost
  goes on the ellmer turn (`apply_model_price()`), so usage, limits, `$cost()`
  and saved sessions agree. `current_run_usage()` applies it before it reads,
  because another agent of a graph can sample a run between ellmer recording a
  response and calling the request callback. Responses from before the run keep
  their cost, since another model may have written them. Subagents and adopted
  Chats use the lead's or owner's prices.
- **Prices that are too low warn; they don't mark the cost.** A lower-bound
  field on `AgentUsage` was considered. It would not stop a run any earlier, and
  its absence would read as "this cost is right", which deputy can't promise:
  long-context steps need facts deputy doesn't have for every model, and
  OpenAI's cache writes aren't told apart. Every usage record and saved format
  would also carry a field that goes away once ellmer's prices are right. A run
  with a cost limit warns once per charge it saw (`cost_too_low`), and
  `?UsageLimits` lists the known gaps.
