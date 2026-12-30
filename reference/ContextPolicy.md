# Configure automatic context management

Sets when an
[Agent](https://jameshwade.github.io/deputy/reference/Agent.md) compacts
its conversation and when large tool results are moved out of the model
context. By default, the agent compacts at the start of a run when the
context exceeds about 75,000 tokens, or inside a run when it exceeds
about 94,000. It saves tool results larger than 64 KiB to disk, leaving
a preview (the beginning and end of a text) and a
`deputy://tool-result/...` reference in the context. The model can read
the rest with the `deputy_read_tool_result` tool, and you can with
[Agent](https://jameshwade.github.io/deputy/reference/Agent.md)`$resolve_tool_result()`.
An agent with tools of its own has that tool from the start, unless its
policy saves no results.

## Usage

``` r
ContextPolicy(
  max_tokens = 75000L,
  compact_to = 0.2,
  fallback = c("error", "text"),
  max_tool_result_bytes = 64 * 1024,
  offload_dir = NULL,
  summary_fallback_chats = list(),
  max_tool_result_image_bytes = 2 * 1024 * 1024,
  max_tool_result_images = 4L,
  estimator = c("auto", "provider"),
  max_tokens_in_run = NULL
)
```

## Arguments

- max_tokens:

  Estimated context size, in tokens, that triggers compaction. `NULL`
  turns automatic compaction off. The default is the same for every
  model. Lower it to well below the context window of a model with a
  small one, such as many local models: Deputy can't look the window up.
  Raise it for a large model when fewer compactions, and so more of the
  original conversation, matter more to you than cost.

- compact_to:

  After compaction, the recent turns that are kept take up at most about
  this fraction of `max_tokens`, 0.2 by default. Must be between 0
  and 1. The model's latest reply always stays, whatever its size. Every
  later request sends the kept turns again, so a larger fraction costs
  more.

- fallback:

  What to do if the model can't write the summary. `"error"` (the
  default) stops with an error and leaves the conversation unchanged.
  `"text"` uses a plain summary built from the start of each turn
  instead.

- max_tool_result_bytes:

  Size, in bytes, above which a tool result is saved to disk and
  replaced in the model context by a preview and a reference. Images and
  files in a result don't count here; they have the limits below.
  Compaction applies the same limit to tool results and tool call
  arguments in the turns it summarizes, and a subagent answer longer
  than 8 KiB is saved the same way. `NULL` turns this off. With it and
  both image limits `NULL`, nothing is written to disk: use that when
  tool results hold data that must not be stored, and the model gets
  long subagent answers cut at 8 KiB.

- offload_dir:

  Directory for saved tool results; each session gets its own
  subdirectory. A relative path is resolved against the R working
  directory when the policy is created. `NULL` uses Deputy's user cache
  directory. Saved results are plain files, readable by your user
  account, and stay until
  [Agent](https://jameshwade.github.io/deputy/reference/Agent.md)`$clear_tool_results()`
  deletes them.

- summary_fallback_chats:

  A list of ellmer Chats to try, in order, if the agent's own Chat fails
  to write the summary during automatic compaction with a transient
  error. Each must have no turns or tools. They get the excerpt as text,
  without tools or reasoning, and don't change the agent's Chat. Manual
  `$compact()` doesn't use them.

- max_tool_result_image_bytes:

  Maximum total size of the images, PDFs and other files kept in one
  tool result's model context, 2 MiB by default. They count their
  encoded size, about a third more than the size of the file; images
  given by URL count only the URL. Text files count as text instead.
  Images and files over the limit stay in the saved result, and a note
  tells the model what was left out. `NULL` removes the limit.

- max_tool_result_images:

  Maximum number of images kept in one tool result's model context, 4 by
  default. `0` moves all images out; `NULL` removes the limit. PDFs and
  other files don't count as images.

- estimator:

  How to measure the context when the provider can't count tokens (some
  gateways answer the counting request with HTTP 404). `"auto"` (the
  default) asks the provider first and otherwise estimates: the usage
  the provider reported for its latest response, plus an estimate of
  what was added since, including a longer system prompt or new tools.
  Without reported usage, everything is estimated. Estimates assume
  three bytes of text per token, a fixed amount per image and per
  document page, so they run high for typical text. `"provider"` uses
  only the provider's count, so automatic compaction doesn't run when
  the provider can't count.

- max_tokens_in_run:

  Estimated context size, in tokens, above which a run compacts between
  a tool call and the request that carries its result. Below it,
  compaction waits for the start of the next run, so the model finishes
  the task with all of its earlier steps in view and the provider's
  prompt cache is not lost. It must be at least `max_tokens`. `NULL`
  (the default) uses 1.25 times `max_tokens`. Ignored when `max_tokens`
  is `NULL`. Read the policy's `$max_tokens_in_run` for the value in
  effect; the property itself keeps `NULL` so the default follows
  `max_tokens` when you change it.

## Value

A `ContextPolicy` object.

## Details

After a compaction the model gets the same system prompt and tools, then
one user message with the summary and the user's latest message from the
removed turns, word for word and with its images and files, then the
most recent turns as they were. The user's request stays in the context
this way however often a run compacts. A tool call is never separated
from its result. Claude's thinking is taken out of the turns that stay,
because Claude accepts it only after the exact conversation it was
written in. The removed turns stay available from
[Agent](https://jameshwade.github.io/deputy/reference/Agent.md)`$get_turns()`
and in saved sessions.

Automatic compaction runs at the start of a run. Within a run it runs
between rounds of tool calls only when the estimated context has passed
`max_tokens_in_run`. It waits while there is less to remove than it
would keep, for example when a long system prompt takes up most of the
context.

The model writes the summary at the end of the conversation, so the
provider can read the rest from its prompt cache. That request counts
toward the run's
[UsageLimits](https://jameshwade.github.io/deputy/reference/UsageLimits.md).
It is only made when it leaves the run at least one more request to
answer with; otherwise the run goes on without compacting, or uses the
plain summary with `fallback = "text"`. If summarizing fails or is
cancelled, the conversation is left as it was.
[Agent](https://jameshwade.github.io/deputy/reference/Agent.md)`$last_compaction()`
describes the latest compaction, including every summary attempt.

The limits on tool results are the same whether a tool returns an ellmer
content object such as
[`ellmer::content_image_file()`](https://ellmer.tidyverse.org/reference/content_image_url.html),
a list of them, or an
[ellmer::ContentToolResult](https://ellmer.tidyverse.org/reference/Content.html).
When some items of a list are over a limit, the model still gets the
others, and the whole list is saved. A `ContentToolResult` can also hold
image or PDF blocks written in the provider's own format. They count
toward the same limits, but the model gets either all of the blocks or
only the reference.

The `"compaction_start"` run event records `estimate_source`,
`"provider"` or `"estimate"`. Usage reported before a compaction or a
`$microcompact()`, or saved in a session, isn't reused until the
provider reports usage for the smaller context. A token-counting request
that fails with HTTP 404, 405 or 501 isn't repeated for the same
provider and base URL.

The policy is read-only: read fields with `$`, and create a new policy
to change one (the example shows how). The Chats in
`summary_fallback_chats` are copied, so later changes to your Chat
objects don't affect the policy. Saved sessions don't include the
policy; `$load_session()` keeps the loading agent's policy.

## Examples

``` r
policy <- ContextPolicy(max_tokens = 16000, fallback = "text")
policy$max_tokens
#> [1] 16000
settings <- S7::props(policy)
settings$max_tokens <- 24000L
do.call(ContextPolicy, settings)
#> <ContextPolicy>
#>   compact at: 24000 tokens
#>   in a run: 30000 tokens
#>   compact to: 20%
#>   estimator: auto
#>   fallback: text
#>   summary fallback Chats: 0
#>   offload above: 65536 bytes
```
