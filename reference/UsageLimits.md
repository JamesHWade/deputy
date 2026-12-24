# Set usage limits for a run

`UsageLimits()` caps what one run of an
[Agent](https://jameshwade.github.io/deputy/reference/Agent.md) may use:
model requests, tool calls, tokens, estimated cost and time. Each run
starts counting from zero, so earlier turns in the conversation, or in a
loaded session, don't count against it. A `NULL` field sets no limit.

When a run reaches a request, tool-call or time limit, the model gets
one more request to answer with what it has. Set `on_exceed = "stop"`
for a hard stop.

## Usage

``` r
UsageLimits(
  max_requests = NULL,
  max_tool_calls = NULL,
  max_input_tokens = NULL,
  max_output_tokens = NULL,
  max_total_tokens = NULL,
  max_cost_usd = NULL,
  on_exceed = c("wrap_up", "stop", "error"),
  on_unknown_cost = c("stop", "continue"),
  max_seconds = NULL
)
```

## Arguments

- max_requests:

  Maximum model requests, counting failed requests, compaction
  summaries, structured-output extraction and corrections. ellmer's own
  HTTP retries don't count separately.

- max_tool_calls:

  Maximum tool calls the model may request. Denied calls and calls the
  provider runs count too.

- max_input_tokens:

  Maximum input tokens.

- max_output_tokens:

  Maximum output tokens.

- max_total_tokens:

  Maximum input plus output tokens. Cached input tokens are reported
  separately and aren't added again.

- max_cost_usd:

  Maximum estimated cost in US dollars. The model needs a price: without
  one the run ends with `"cost_unavailable"` before its first request,
  unless `on_unknown_cost = "continue"`. See "Cost limits and prices".

- on_exceed:

  What happens when a limit is reached. Each choice returns an
  [AgentResult](https://jameshwade.github.io/deputy/reference/AgentResult.md)
  whose `stop_reason` names the limit, such as `"request_limit"`,
  `"tool_call_limit"` or `"cost_limit"`. `"wrap_up"` (the default) first
  makes one more request, so the model can answer with what it has.
  `"stop"` makes no further request. `"error"` stops too, then signals
  an error that inherits from `deputy_budget` (see
  [deputy-errors](https://jameshwade.github.io/deputy/reference/deputy-errors.md))
  instead of returning the result, which is still available from
  `$last_run()`.

- on_unknown_cost:

  What happens when `max_cost_usd` is set and the model has no price, or
  the cost of a response is unknown. `"stop"` (the default) ends the run
  with `"cost_unavailable"`. `"continue"` lets the run go on. The limit
  is then checked against the cost that is known
  ([AgentUsage](https://jameshwade.github.io/deputy/reference/AgentUsage.md)'s
  `known_cost_usd`), and a subagent's budget is what that leaves.

- max_seconds:

  Maximum seconds of elapsed time for one run, counted from the moment
  the run starts; the run stops with `"time_limit"`. All time counts,
  including time spent waiting on the model, on tools, and on hooks, for
  example for a person to answer. Time measured is the R process's
  elapsed time, so changing the system clock does not affect it; whether
  time the computer spends asleep counts depends on the operating
  system. A retained agent's time limit applies to each task it is
  given, not to all of them together. A subagent can use at most what is
  left of its lead's time.

## Value

A `UsageLimits` object.

## Cost limits and prices

Costs are estimates. Deputy has no prices of its own: it uses ellmer's,
or the ones you give the agent with `prices` (see
[Agent](https://jameshwade.github.io/deputy/reference/Agent.md)).

A cost limit needs a price. When ellmer can't price the model, the run
ends with `"cost_unavailable"` and a warning before it sends a request.
You can then:

- run
  [`ellmer::models_update_prices()`](https://ellmer.tidyverse.org/reference/models_update_prices.html),
  which downloads ellmer's current price table. It adds models that are
  newer than your installed ellmer, but the newest models may not be in
  it yet.

- give the price yourself, as in
  `Agent$new(chat, prices = list("claude-opus-5-6" = c(input = 4, output = 20)))`.

- set `on_unknown_cost = "continue"`, and rely on the other limits.

Deputy can check this in advance for Anthropic, DeepSeek, Google Gemini,
Google Vertex, Groq, Mistral and OpenAI. With any other provider, the
run stops after the first response if its cost is unknown.

ellmer's price can also be too low, and then the run goes over
`max_cost_usd` by what is missing. ellmer 0.5.2 leaves out:

|  |  |
|----|----|
| **Charge** | **Warning** |
| Web searches the provider runs, which have a fee for each search | yes |
| Claude's fast mode (`speed = "fast"`) | yes |
| OpenAI's `"fast"` tier, and other faster tiers of some models | yes |
| Claude's US-only inference (`inference_geo = "us"`) | yes |
| Claude's one-hour cache writes, which are priced as five-minute ones | yes |
| The higher price of long prompts, such as over 100,000 tokens on Claude Haiku 5.5 or 272,000 on GPT-6 | for models Deputy knows |
| OpenAI's cache writes, which are priced as ordinary input | no |

A run with a cost limit warns once when it sees one of these, and says
that it cost at least the reported amount. The reported cost leaves them
out in every run. If one applies to all your requests, include it in
`prices`.

## How limits combine

Limits passed to `Agent$new()` apply to every run. Limits passed to a
single run take any `NULL` field from the agent's limits, so they can't
remove a limit the agent sets. A single run keeps its own `on_exceed`
and `on_unknown_cost`; the agent's values for those don't replace them.
Subagent runs are also capped by what is left of the lead's budget.

## When a limit ends a run

With `on_exceed = "wrap_up"`, the default, a run that reaches
`max_requests`, `max_tool_calls` or `max_seconds` before the model has
answered starts no more tool calls and lets the ones that are running
finish. The model then gets one more request, with a short instruction
to answer now with what it has and say what it could not check. Its
answer becomes the result's `response`. The `stop_reason` still names
the limit, and `ending$wrapped_up` is `TRUE`.

The model still sees its tools in that request, because changing them
would cost its reasoning and the prompt cache, but its calls are not
run. A call it makes anyway is refused and it is asked once more to
answer. If it asks for tools again, it gets a last request without any.
Tools the provider runs itself, such as its own web search, are not
Deputy's to refuse and may still run in those requests.

Some runs end without that request:

- a run that reaches `max_input_tokens`, `max_output_tokens`,
  `max_total_tokens` or `max_cost_usd`, or that has less left under a
  token limit than its conversation is estimated to take. The extra
  request is what those limits are there to prevent.

- a run in a delegation graph that has spent the graph's budget.

- a run with a structured output `type`, a task of
  `LeadAgent$parallel_delegate()`, and a run of an agent with an
  `approval_dir`, which pauses for approval when it can.

- a run that has answered, or that was stopped for another reason.

If the model gives no answer, the run still ends on the limit.

`Agent$request_wrap_up()` asks for the same answer at a time the host
chooses, whatever `on_exceed` is. It wins over request, tool-call and
time limits: the run answers and ends with `"wrap_up_requested"`, even
past `max_requests`, and with `on_exceed = "error"` no error is
signaled. Token and cost limits stay hard.

## How far a run can go past a limit

- `max_requests`: by one request with `"wrap_up"`, so a run limited to 5
  may make 6, and by up to three when its model goes on asking for
  tools. With `"stop"` or `"error"`, not at all. All of them count in
  the run's usage. A lead and everything it delegates stay within the
  lead's limit plus one, or a few more when a model goes on asking for
  tools.

- `max_tool_calls`: no call past the limit runs in R. A refused call
  still counts in `usage$tool_calls`. Web searches and page fetches that
  the provider runs itself (see
  [`tools_web()`](https://jameshwade.github.io/deputy/reference/tools_web.md))
  count too, but the agent sees them only once the response arrives, so
  a run can go over by the calls in one response. To cap them
  beforehand, set a limit on the tool, such as
  `ellmer::claude_tool_web_search(max_uses = 3)`.

- Token and cost limits: by one response, because usage is known only
  when the response arrives. When subagents or background tasks run at
  the same time, each of them can go over by one response.

- `max_seconds`: by as long as the request or tool call under way takes.
  With `"wrap_up"`, the run waits at most a minute for running calls
  (`options(deputy.wrap_up_grace = )`, in seconds), and then the answer
  request takes its own time.

## Repeated tool calls

When the same tool call returns the same result three times in a row,
the model is told so in that result, and again at the fourth. At the
fifth, the run ends with `"tool_loop"`, and with `"wrap_up"` the model
answers first, as it does for a limit. Identical calls in one response
count once.

A tool that is meant to be called again until something changes, such as
one that reads a job's status, can say so with `polling_hint = TRUE` in
its
[`ellmer::tool_annotations()`](https://ellmer.tidyverse.org/reference/tool_annotations.html).
Its calls are never counted as repeats. The run's limits still apply to
them.

## Subagents

A
[LeadAgent](https://jameshwade.github.io/deputy/reference/LeadAgent.md)'s
subagents use the lead's `on_exceed`. A task gets what is left of the
lead's budget, less the request the lead keeps for its own answer. Tasks
sent in one reply share it equally. Retained agents, background tasks
and graph routes have limits of their own. The lowest of the limits that
apply to a task counts, and a task stops hard when that limit was set
with `"stop"`. `"stop"` on a delegation graph applies to all its routes.

## Telling the model its limits

The model is told when it is time to answer, not what its limits are or
how much is left. A running count can make a model cut its work short.
If the model should plan around a limit, say so in the task or the
system prompt, for example "You can make about 10 searches, so start
with the most useful ones."

The object is read-only: read fields with `$` and create a new one to
change a limit.

## See also

`Agent$request_wrap_up()` to end a run with an answer at a time of your
choosing.

## Examples

``` r
UsageLimits(max_requests = 5, max_tool_calls = 10)
#> <UsageLimits>
#>   max_requests: 5
#>   max_tool_calls: 10
#>   max_input_tokens: unlimited
#>   max_output_tokens: unlimited
#>   max_total_tokens: unlimited
#>   max_cost_usd: unlimited
#>   on_exceed: wrap_up
UsageLimits(max_cost_usd = 0.25, on_exceed = "error")
#> <UsageLimits>
#>   max_requests: unlimited
#>   max_tool_calls: unlimited
#>   max_input_tokens: unlimited
#>   max_output_tokens: unlimited
#>   max_total_tokens: unlimited
#>   max_cost_usd: 0.25
#>   on_exceed: error
# A hard stop: no answer request
UsageLimits(max_requests = 5, on_exceed = "stop")
#> <UsageLimits>
#>   max_requests: 5
#>   max_tool_calls: unlimited
#>   max_input_tokens: unlimited
#>   max_output_tokens: unlimited
#>   max_total_tokens: unlimited
#>   max_cost_usd: unlimited
#>   on_exceed: stop
UsageLimits(max_seconds = 600)
#> <UsageLimits>
#>   max_requests: unlimited
#>   max_tool_calls: unlimited
#>   max_input_tokens: unlimited
#>   max_output_tokens: unlimited
#>   max_total_tokens: unlimited
#>   max_cost_usd: unlimited
#>   max_seconds: 600
#>   on_exceed: wrap_up
```
