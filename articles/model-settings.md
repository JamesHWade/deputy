# Model settings

Deputy has no arguments of its own for reasoning effort, service tiers
or data residency. You set them on the ellmer chat you give the agent,
and Deputy sends them with every model request the agent makes:

- [`ellmer::params()`](https://ellmer.tidyverse.org/reference/params.html)
  holds the settings ellmer gives one name for all providers, such as
  `reasoning_effort`.
- `api_args` holds a provider’s own fields, under the names its API
  uses. Register tools with the agent’s `tools` argument, not through
  `api_args`.

This article covers the settings that matter most for agents. It
describes ellmer 0.5.2 and what the providers documented in December
2026. Providers change these fields often, so follow the links before
you rely on one.

## Set the reasoning effort

``` r

agent <- Agent$new(
  ellmer::chat(
    "anthropic/claude-opus-5-5",
    params = ellmer::params(reasoning_effort = "medium")
  ),
  tools = tools_preset("minimal")
)
```

The same argument works for Claude, OpenAI and Gemini models. The levels
a model accepts, and its default, are in the provider’s documentation:
[Claude](https://platform.claude.com/docs/en/build-with-claude/effort),
[OpenAI](https://developers.openai.com/api/docs/guides/reasoning),
[Gemini](https://aistudio.google.com/docs/thinking).

### Keep one effort for a conversation

Choose the effort before the first message and leave it. All three
providers say that changing it can lose the prompt cache, and then you
pay the full price for the whole conversation again.

When part of the work needs more or less thought, give that part to a
subagent with its own effort:

``` r

lead <- LeadAgent$new(
  chat = ellmer::chat(
    "anthropic/claude-opus-5-5",
    params = ellmer::params(reasoning_effort = "high")
  ),
  sub_agents = list(
    agent_definition(
      name = "searcher",
      description = "Finds the files that mention a topic",
      prompt = "List the files that match. Don't explain them.",
      tools = tools_preset("minimal"),
      model = "anthropic/claude-haiku-5-5",
      params = ellmer::params(reasoning_effort = "low")
    )
  )
)
```

`params` needs a `"provider/model"` name, or a
[`DelegationPolicy()`](https://jameshwade.github.io/deputy/reference/DelegationPolicy.md)
that builds the chats. See
[Subagents](https://jameshwade.github.io/deputy/articles/multi-agent.md)
for the forms `model` takes.

If you do need another effort in the middle of a conversation, replace
the chat:

``` r

agent$set_chat(
  ellmer::chat(
    "anthropic/claude-opus-5-5",
    params = ellmer::params(reasoning_effort = "high")
  )
)
```

The agent keeps its system prompt, tools, messages and tool results. The
model loses its reasoning from earlier turns, as well as the cache.
Every other setting comes from the new chat, so repeat the ones you
still want.

## Show progress while the model thinks

Many current models think between tool calls and write nothing until the
final answer. An app that shows only text then looks stuck. To show what
the model is working on, ask the provider for reasoning summaries.

Claude sends them when `display` is `"summarized"`:

``` r

chat <- ellmer::chat(
  "anthropic/claude-sonnet-5-5",
  api_args = list(
    thinking = list(type = "adaptive", display = "summarized")
  )
)
```

For OpenAI and Gemini, ellmer asks for summaries whenever you set
`reasoning_effort`:

``` r

chat <- ellmer::chat(
  "openai/gpt-6.2-sol",
  params = ellmer::params(reasoning_effort = "medium")
)
```

``` r

chat <- ellmer::chat(
  "google_gemini/gemini-4-neon",
  params = ellmer::params(reasoning_effort = "medium")
)
```

To keep the model’s default effort and still get summaries, pass
`api_args = list(reasoning = list(summary = "auto"))` for OpenAI, or
`api_args = list(generation_config = list(thinking_summaries = "auto"))`
for Gemini.

### Read them from a run

Summaries arrive in `$run()` as `"content"` events that hold an
[`ellmer::ContentThinking`](https://ellmer.tidyverse.org/reference/Content.html).
A summary can come in several pieces:

``` r

agent <- Agent$new(chat, tools = tools_preset("minimal"))

coro::loop(for (event in agent$run("Which files are in this folder?")) {
  if (event$type == "content") {
    if (S7::S7_inherits(event$content, ellmer::ContentThinking)) {
      cat("[thinking] ", event$content@thinking, "\n", sep = "")
    }
  } else if (event$type == "tool_start") {
    cat("[tool] ", event$tool_name, "\n", sep = "")
  } else if (event$type == "text") {
    cat(event$text)
  }
})
```

Without summaries there are no such events. The run still reports each
model request (`"request_start"`) and each tool call (`"tool_start"`,
`"tool_end"`), and showing those is often enough to tell a user that
work is going on.

### Read them from a stream

With `$stream()` and `$stream_async()`, ask for content objects:

``` r

stream <- agent$stream("Which files are in this folder?", stream = "content")

coro::loop(for (chunk in stream) {
  if (S7::S7_inherits(chunk, ellmer::ContentThinking)) {
    cat("[thinking] ", chunk@thinking, "\n", sep = "")
  } else if (S7::S7_inherits(chunk, ellmer::ContentText)) {
    cat(chunk@text)
  }
})
```

Don’t combine summaries with the default, `stream = "text"`. The
summaries then arrive as ordinary text, mixed with the answer (though
`agent$last_run()$response` keeps only the answer). In a Shiny app,
[`shinychat::chat_server()`](https://posit-dev.github.io/shinychat/r/reference/chat_app.html)
already asks for content objects and shows the summaries in panels of
their own.

### On Claude, summaries also change what is sent back

With summaries on, ellmer sends Claude’s earlier thinking back with the
next request, so the model keeps its reasoning between tool calls. With
them off, ellmer 0.5.2 drops it.

Anthropic [checks that
thinking](https://platform.claude.com/docs/en/build-with-claude/preserved-thinking/prefix-checks).
If the system prompt, the tools or the messages before it have changed,
Claude Opus 5.6, Sonnet 5.6 and Fable 5.2 refuse the request with HTTP
400 (“bound to a different conversation”), and the 5.5 models may. So
with summaries on:

- Keep the system prompt and tools the same for the whole conversation.
  Deputy itself adds only to the end of it, and takes the thinking out
  of the turns it keeps when it compacts.
- Expect two kinds of request to go without that thinking: one for
  structured output (`type =`), and the last one of a run that reached
  its limit and kept asking for tools. Neither has your tools, so Claude
  could refuse the thinking. Deputy leaves it out, and sends it again
  with the next request.
- Load a saved session into a chat with the same provider, address and
  credentials. Deputy saves the thinking with the session, and drops it
  if any of those differ.
- Load the saved session in the `bind` function of a [background
  job](https://jameshwade.github.io/deputy/articles/background-jobs.md)
  that continues a conversation. The job won’t start if the conversation
  has changed, and missing thinking counts as a change.

## Account, user and safety settings

These settings describe your account or your user rather than the model.
Put them in `api_args` when you create the chat:

``` r

chat <- ellmer::chat(
  "anthropic/claude-sonnet-5-5",
  api_args = list(
    inference_geo = "us",
    metadata = list(user_id = "u-4821")
  )
)
```

``` r

chat <- ellmer::chat(
  "openai/gpt-6.2-sol",
  base_url = "https://eu.api.openai.com/v1",
  api_args = list(safety_identifier = "u-4821")
)
```

``` r

chat <- ellmer::chat(
  "google_gemini/gemini-4-neon",
  api_args = list(
    safety_settings = list(
      list(type = "harassment", threshold = "block_medium_and_above")
    )
  )
)
```

| Setting | Claude | OpenAI | Gemini |
|----|----|----|----|
| Where requests are processed | [`inference_geo`](https://platform.claude.com/docs/en/build-with-claude/data-residency) | a [project setting](https://developers.openai.com/api/docs/guides/data-residency) and a regional `base_url` |  |
| Your end user | `metadata$user_id` | `safety_identifier` |  |
| Safety |  | `moderation` | [`safety_settings`](https://aistudio.google.com/docs/safety-settings) |
| Speed and price | [`speed`](https://platform.claude.com/docs/en/build-with-claude/fast-mode) | [`service_tier`](https://developers.openai.com/api/docs/guides/fast-mode) | `service_tier` (preview) |

An empty cell means we found no such field in the provider’s request
documentation. For the end user, send an opaque ID and never a name or
an email address.

Three things to know:

- **Cost.** ellmer calculates cost from its own price list, which
  doesn’t cover every tier or region. Claude’s `speed = "fast"` and
  US-only processing are counted at the standard price, for example.
  `max_cost_usd` can then stop a run later than you meant it to. Deputy
  warns when it sees such a charge;
  [`?UsageLimits`](https://jameshwade.github.io/deputy/reference/UsageLimits.md)
  lists them.
- **Token counting.** Before some requests, Deputy asks the provider to
  count the conversation’s tokens. ellmer sends the conversation for
  that without your `api_args`. If a setting such as `inference_geo`
  must apply to all content you send, use
  `ContextPolicy(max_tokens = NULL)`, which turns off automatic
  compaction and the counting it needs.
- **Subagents.** A subagent that runs on a copy of the lead’s chat keeps
  these settings. So does one that names a `"provider/model"` on the
  lead’s provider, except for settings tied to a model, such as `speed`;
  a warning names what it runs without. On another provider it gets none
  of them, and it is an error if the lead’s chat has a data residency
  setting, or uses a gateway or a regional address. See
  [Subagents](https://jameshwade.github.io/deputy/articles/multi-agent.md).

When subagents run on another provider, or need settings of their own,
build the chats yourself with one function:

``` r

new_chat <- function(model) {
  ellmer::chat(
    model,
    api_args = list(
      inference_geo = "us",
      metadata = list(user_id = "u-4821")
    )
  )
}

lead <- LeadAgent$new(
  chat = new_chat("anthropic/claude-opus-5-5"),
  sub_agents = list(
    agent_definition(
      name = "reader",
      description = "Reads one file and answers a question about it",
      prompt = "Answer only from the file.",
      model = "anthropic/claude-haiku-5-5"
    )
  ),
  delegation_policy = DelegationPolicy(
    chat = function(definition, context) new_chat(definition$model)
  )
)
```

The function decides everything about the subagent’s chat, so pass on
`definition$params` too if your definitions use it.

## Citations

When a provider returns citations with its answer, you get each one as
an
[`ellmer::ContentCitation`](https://ellmer.tidyverse.org/reference/Content.html):
in `"content"` events during the run, and in the answer’s contents
afterward (`agent$last_turn()@contents`).

| Provider | What ellmer 0.5.2 gives you |
|----|----|
| Claude | Web pages from web search, and from web fetch with `ellmer::claude_tool_web_fetch(citations = TRUE)`; search results your tools return. Each has the quoted text |
| OpenAI | Web pages from web search |
| Gemini | Web pages from Google Search and URL context |

Citations are for your app to show. OpenAI, for example, requires web
citations to be visible and clickable. ellmer keeps them in the
conversation but doesn’t send them back to the model.

### Let Claude cite what a tool returns

Claude can also cite your own text, such as passages from a search over
your notes. Return them from the tool as `search_result` blocks with
citations on:

``` r

search_notes <- ellmer::tool(
  function(query) {
    notes <- find_notes(query) # your own search, one row per passage
    if (nrow(notes) == 0) {
      return("No notes match.")
    }
    ellmer::ContentToolResult(
      value = lapply(seq_len(nrow(notes)), function(i) {
        list(
          type = "search_result",
          source = notes$url[[i]],
          title = notes$title[[i]],
          content = list(list(type = "text", text = notes$text[[i]])),
          citations = list(enabled = TRUE)
        )
      })
    )
  },
  name = "search_notes",
  description = "Search the lab notes. Returns the passages that match.",
  arguments = list(query = ellmer::type_string("Words to look for.")),
  annotations = ellmer::tool_annotations(
    read_only_hint = TRUE,
    open_world_hint = FALSE
  )
)

agent <- Agent$new(
  ellmer::chat("anthropic/claude-sonnet-5-5"),
  tools = list(search_notes)
)
result <- agent$run_sync("At what temperature did the sample melt?")

for (event in result$events) {
  if (
    event$type == "content" &&
      S7::S7_inherits(event$content, ellmer::ContentCitation)
  ) {
    citation <- event$content
    cat(citation@extra$title, ": ", citation@cited_quote, "\n", sep = "")
  }
}
```

For these citations, `@source` is empty; the title and source you gave
are in `@extra`. Some limits apply:

- This is Claude’s own format, and other providers reject it or read it
  as plain data. ellmer passes it through unchanged today but doesn’t
  document that, so keep a test for it in your app.
- Return only `search_result` blocks from the tool, and turn citations
  on for all of them or none.
- Keep results small. A tool result over the `max_tool_result_bytes`
  limit of your
  [`ContextPolicy()`](https://jameshwade.github.io/deputy/reference/ContextPolicy.md)
  is replaced by a reference, and there is nothing left to cite.
- Claude rejects citations together with structured output, so don’t
  pass `type` to the same run.

Citations on a PDF you attach have to wait for ellmer:
`content_pdf_file()` has no way to turn them on. Until then, extract the
text and return it through a tool like the one above.

## Long answers and background responses

OpenAI and Gemini can finish a response in the background, after the
connection that asked for it has closed. ellmer can start one, but can’t
fetch it later:

``` r

agent <- Agent$new(
  ellmer::chat(
    "openai/gpt-6.2-sol",
    api_args = list(background = TRUE)
  )
)
result <- agent$run_sync("Summarize the arguments for and against.")
```

Both providers then keep the response on their servers for a while.
Gemini also needs `store = TRUE`.

- **Works:** a reply that streams to the end, with `$run()`,
  `$run_sync()`, `$chat()` and `$stream()`. You gain little over an
  ordinary request.
- **Doesn’t work:** picking up a reply after the connection drops. The
  run fails and keeps the text that had arrived in
  `agent$last_run()$response`. The provider may still finish the answer
  and charge for it.
- **Doesn’t work:** canceling. `$interrupt()` closes the connection, and
  nothing tells the provider to stop.
- **Doesn’t work:** `$compact()` and structured output (`type =`). They
  don’t stream, so ellmer gets a reply that hasn’t been written yet.

To let work outlive the R process that asked for it, use
[`job_create()`](https://jameshwade.github.io/deputy/reference/job_create.md)
and
[`job_run()`](https://jameshwade.github.io/deputy/reference/job_run.md).
They keep the task on disk and run it in a worker, with any provider.
See [Background
jobs](https://jameshwade.github.io/deputy/articles/background-jobs.md).

## What Deputy doesn’t do

- **Conversations stored by the provider**, such as OpenAI’s
  `previous_response_id` and Gemini’s `previous_interaction_id`. Deputy
  keeps the conversation itself, so that it can compact it, save it and
  show you what the model was sent. ellmer sends the full history with
  every request, so a stored copy would only add to it.
- **Realtime voice and persistent connections**, such as OpenAI’s
  Realtime API and WebSocket mode, and Gemini’s Live API. ellmer makes
  ordinary HTTP requests.
- **Image and audio output.** Deputy never asks for either. If a model
  returns an image, it stays in the conversation as an
  [`ellmer::ContentImageInline`](https://ellmer.tidyverse.org/reference/Content.html).
  For charts, let the model write R code instead; see [Running R
  code](https://jameshwade.github.io/deputy/articles/code-execution.md).
