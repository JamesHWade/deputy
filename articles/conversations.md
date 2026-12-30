# Conversations and context

An agent keeps its conversation between runs, like an ellmer chat, so a
follow-up task can build on the last one. Long conversations eventually
outgrow the model’s context window, and big tool results fill it faster.
This article covers what the agent remembers, how Deputy keeps the
context small, and how to save a conversation and pick it up later.

## Two views of the conversation

Deputy keeps two lists of turns:

- `agent$get_turns()` is the whole conversation, every message and tool
  call. This is what you show a user or store.
- `agent$get_context_turns()` is what the model receives on its next
  request. After compaction it is shorter: older turns are replaced by
  one message with a summary.

Until the first compaction the two are the same. Code that measures the
model’s context should use `get_context_turns()`. `set_turns()` replaces
the conversation with the turns you give it and discards any summary.

## Compaction

Every agent has a `ContextPolicy`. When a run starts and the context is
estimated at more than 75,000 tokens, Deputy asks the model to summarize
the older turns. The model then works from:

1.  the system prompt and tools, unchanged;
2.  one user message with the summary, followed by the user’s latest
    message from the removed turns, word for word and with its images
    and files. Files from earlier messages are listed by name;
3.  the most recent turns, as they were.

Inside a run, Deputy waits until the context passes 1.25 times that
size, then compacts between two rounds of tool calls. A long task can
compact several times, and the user’s request stays in the context each
time.

The default is the same for every model. Set a lower `max_tokens` for a
model with a small context window, such as many local models. Leave room
for the model’s reply and for a large tool result: Deputy can’t look up
the window, and doesn’t compact for you when the provider rejects a
prompt as too long. Set a higher one for a large model if you would
rather compact less often than save cost.

``` r

library(deputy)

agent <- Agent$new(
  chat = ellmer::chat("openai/gpt-6.2-sol"),
  tools = tools_file(),
  context_policy = ContextPolicy(max_tokens = 150000)
)
```

`compact_to` sets how much of `max_tokens` the recent turns may take up
afterwards, 0.2 by default. Every later request sends those turns again,
so a larger share costs more.

Some providers and gateways can’t count tokens. Deputy then estimates
the size from the usage the provider reported for its latest response
plus what was added since. An uploaded file counts by its type and size,
for example 3,000 tokens for each 50 KB of a PDF, or 30,000 if its size
isn’t known. `ContextPolicy(estimator = "provider")` instead turns
automatic compaction off for those providers.

`ContextPolicy(max_tokens = NULL)` turns automatic compaction off. The
summary request goes to the agent’s model at the end of the
conversation, so the provider can read the rest from its prompt cache.
It counts against the run’s limits and can be interrupted with the run.
Deputy only makes it when the run has at least one more request to
answer with. The summary isn’t part of the system prompt, so
`set_system_prompt()` doesn’t affect it; `compaction_summary()` returns
it.

With Claude, compaction also takes the model’s thinking out of the turns
that stay in the context, because Claude accepts thinking only after the
exact conversation it was written in. `get_turns()` keeps it.

If the model asks for a tool instead, gives an empty or cut-off reply,
or the provider refuses the request, Deputy asks once more with the
older turns as text. If that fails too, the run stops by default and the
context is left as it was. `fallback = "text"` instead falls back to a
truncated copy of the old turns and emits a `Notification` with code
`"compact_fallback"`. To send summaries to a second provider when the
first is down, list it in `summary_fallback_chats`:

``` r

policy <- ContextPolicy(
  max_tokens = 64000,
  summary_fallback_chats = list(ellmer::chat("anthropic/claude-sonnet-5-5"))
)
```

Summary fallbacks receive the excerpt as text without tools. Whenever
Deputy quotes turns as text, it leaves out the model’s thinking and any
tool-result references found only there. This also applies to the local
copy made with `fallback = "text"`. The original turns stay available in
`agent$get_turns()`.

The agent’s own model continues the task. See [Fallbacks, tracing and
evaluation](https://jameshwade.github.io/deputy/articles/runtime-integration.md)
for how to switch models for the task.

### Watch or control compaction

`agent$last_compaction()` reports the most recent compaction: how the
summary was made (`"llm"`, `"text"`, `"hook"` or `"custom"`), how many
turns were replaced, what it cost, and each attempt.

Two hook events surround it. A `PreCompact` hook can cancel the
compaction or supply its own summary with
[`HookResultPreCompact()`](https://jameshwade.github.io/deputy/reference/HookResultPreCompact.md);
a `PostCompact` hook sees the result:

``` r

agent$add_hook(HookMatcher(
  event = "PostCompact",
  callback = function(result, context) {
    cli::cli_inform("Summarized {result$turns_compacted} turns ({result$method}).")
    NULL
  }
))
```

To compact on demand, call `agent$compact()`. It runs straight away,
outside any run. `keep_last` sets how many recent turns to keep, and
`summary` lets you write the summary yourself. Deputy keeps a turn or
more extra when that is needed to keep a tool call with its result.

### Clear old tool results

Tool results are often the bulk of a long conversation, and old ones are
rarely needed word for word. `agent$microcompact()` replaces every tool
result before the last few turns (two by default) with a short marker,
without a model request:

``` r

agent$microcompact(keep_last = 6, keep_tools = "read_csv")
```

`keep_tools` names tools whose results are never cleared. Like
compaction, this only changes the model’s context: `get_turns()` and
saved conversations keep the original results.

With current models, prefer compaction. Clearing a result changes the
conversation from that point on, so the provider reads the rest again
without its prompt cache, and Claude can no longer use the thinking that
came after it. Compaction pays that price once, and leaves a summary of
what it removed.

## Files and images

Put a file in the message with one of ellmer’s functions, such as
[`ellmer::content_pdf_file()`](https://ellmer.tidyverse.org/reference/content_pdf_file.html)
or
[`ellmer::content_image_file()`](https://ellmer.tidyverse.org/reference/content_image_url.html),
or upload it once and send only its ID:

``` r

file <- agent$file_upload("report.pdf", expires_in_h = 24 * 14)
agent$run_sync(list(file, "Summarize this report."))
agent$run_sync("Which figures changed most?")
```

An upload is stored at the provider, under your account. It makes
requests smaller but not cheaper: the provider reads the whole file for
every request until compaction removes it. `agent$file_list()`,
`agent$file_get()` and `agent$file_delete()` manage your uploads. Only
your code can upload or delete a file; the model has no tool for it.

**How long uploads last.** 48 hours unless you set `expires_in_h`, up to
90 days with Claude and 30 with OpenAI, or `Inf`. Gemini always deletes
them after 48 hours. While the model’s context holds a file that is
gone, every request fails. `agent$compact()` removes files in older
messages. If the file came with the latest message, start a new
conversation. For a conversation that people may come back to later,
send the file in the message instead.

**After compaction**, files sent with the user’s latest message stay.
Earlier ones leave the model’s context, since one report can be larger
than everything else compaction keeps. The model gets a list of their
names and the messages they came with, so it can ask for one again.
`agent$get_turns()` still has them.

**With another provider or account**, an upload can’t be opened. When an
agent moves to a fallback Chat, or you call `agent$set_chat()`, a note
that names the file takes its place, and the `"fallback"` event lists
the files in `files_left_out`. A session loaded into an agent on another
account isn’t changed, so its requests fail while an upload is in the
context. Files sent in the message work everywhere the format does.

**What each provider reads.** Images and PDFs work with Claude, OpenAI
and Gemini. Claude opens uploaded CSV, Excel, JSON and XML files only in
its code execution tool, so send text formats with
[`ellmer::content_document_file()`](https://ellmer.tidyverse.org/reference/content_document_file.html).
Sound and video work with Gemini only, as uploads. OpenAI’s `detail`
setting applies to
[`ellmer::content_image_url()`](https://ellmer.tidyverse.org/reference/content_image_url.html);
uploaded images use `"auto"`, and there is no setting for Gemini’s media
resolution.

## Large tool results

A single tool result can be bigger than is sensible to send to the
model. When one exceeds 64 KiB, Deputy saves it to disk and gives the
model a preview (its beginning and end) and a `deputy://tool-result/...`
reference instead. Deputy also gives the model a
`deputy_read_tool_result` tool, so it can read the stored result a chunk
at a time if it needs more.

Images, PDFs and other files that a tool returns have limits of their
own: 2 MiB in total and four images for each result. The model sees
those within the limits, however long the text beside them is. When
something is over a limit, the whole result is saved and a note tells
the model what was left out.

An agent with tools has `deputy_read_tool_result` from the start, and
you see it in `agent$get_tools()`: adding it later would change what the
model has already seen. It costs about 200 tokens. A
[`ContextPolicy()`](https://jameshwade.github.io/deputy/reference/ContextPolicy.md)
that saves no results leaves it out.

Your code gets the full value back with `resolve_tool_result()`:

``` r

value <- agent$resolve_tool_result("deputy://tool-result/...")
```

[`ContextPolicy()`](https://jameshwade.github.io/deputy/reference/ContextPolicy.md)
sets the size limit (`max_tool_result_bytes`), the limits on images and
files (`max_tool_result_images` and `max_tool_result_image_bytes`), and
where results are stored (`offload_dir`). By default they go in Deputy’s
user cache directory. They are plain files that stay until you delete
them with `agent$clear_tool_results()`, for example when the
conversation ends; after that, the conversation keeps only their
previews.

If tool results hold data that must not be written to disk, turn this
off:

``` r

policy <- ContextPolicy(
  max_tool_result_bytes = NULL,
  max_tool_result_images = NULL,
  max_tool_result_image_bytes = NULL
)
```

Then nothing is saved, and every result stays in the model’s context in
full.

Code that reads the conversation afterwards, to check an answer against
the results its tools returned, can find saved results with
[`tool_result_reference()`](https://jameshwade.github.io/deputy/reference/tool_result_reference.md)
and put back what the tool returned (its value, its error or its content
objects) with `restore_tool_result()`:

``` r

for (turn in agent$get_turns()) {
  for (content in turn@contents) {
    if (!is.null(tool_result_reference(content))) {
      content <- agent$restore_tool_result(content)
    }
  }
}
```

## Save and restore a conversation

`save_session()` writes the conversation to an RDS file, and
`load_session()` restores it into an agent:

``` r

agent$save_session("review.rds")

later <- Agent$new(
  chat = ellmer::chat("openai/gpt-6.2-sol"),
  tools = tools_file(),
  permissions = permissions_readonly()
)
later$load_session("review.rds")
later$run_sync("Pick up where we left off.")
```

The file holds both views of the conversation, the system prompt, any
compaction summary, copies of stored tool results, the run context, and
file checkpoint history if checkpointing is on. It holds no tools,
permissions or hooks: the receiving agent’s own configuration applies,
so loading a conversation never grants an agent more than it was created
with.

A saved conversation is a snapshot, not a database. Where you keep it,
who may load it, and how you handle branches are up to your application.

## In a Shiny app

shinychat’s conversation history works with compaction. It stores and
restores the whole conversation (`get_turns()`), while the model keeps
receiving the compacted context. See [Shiny
chat](https://jameshwade.github.io/deputy/articles/example-shiny-chat.md)
for an app that tells users when older messages have been summarized.
