# ADR-0040: Compaction keeps the system prompt and the user's request

Status: implemented (#320, #337). Amends ADR-0012 and ADR-0017.

## Problem

Compaction put its summary at the end of the system prompt and kept the last
turns.

- **It could not cut inside a long run.** Everything after the last user message
  was kept, so a task of many tool rounds grew until the provider refused it. In
  a 60-round run estimated at 357,000 tokens, nothing could be removed.
- **It lost the user's words** when it did cut: the request survived only as far
  as the summary repeated it.
- **It changed the system prompt**, which the model's reasoning and the prompt
  cache depend on (ADR-0039).
- **The summary request paid full price.** It sent the old turns as quoted text
  in a new conversation, so none of it came from the cache.
- **A bad summary was accepted**: an empty reply, one cut off by the output
  limit, or one bought with the run's last request.

## What the model gets

1. The system prompt and the tools, unchanged.
2. One user message: the summary, as a `ContentRunInstruction` of kind
   `"compaction_summary"`, then the latest message a person sent in the removed
   part, with the content objects they sent. Files and images are included.
3. The most recent turns, unchanged, starting with a reply of the model.

A cut can fall between any two complete rounds, so a run can compact any number
of times. `compaction_cuts()` never separates a call from its result, and the
latest reply always stays. Hook context, wrap-up instructions and a message that
continues an approval are not a person's words, so they are never taken for the
request.

`ConversationState` keeps the removed turns as before. `$get_turns()` returns
the complete conversation without the summary message, and
`$get_context_turns()` returns what the model gets.

**Files and images attached to older messages** leave the context (#337). The
summary message lists them, up to 20, by name, type and the start of the message
they came with, so the model can ask for one again. The list is read from the
complete conversation each time, so later compactions keep it, and a file that
is still in the context is not on it. The summary request sees the files and is
told they go.

Uploaded files are not kept either, though a reference is only about 50 bytes in
the request: the provider reads and bills the contents each time. At 3,000
tokens a page, five pages take up all of the 15,000 tokens a compaction keeps.

**Claude's thinking** is signed for the exact conversation before it. It is taken
out of the turns that stay, for Anthropic and Bedrock, and put back in its place
in `$get_turns()`. OpenAI drops reasoning that no longer matches and requires it
beside its tool call; Gemini requires its signatures on calls. Theirs stays.
A model that thinks with a fixed budget (Claude 4.6 and earlier) doesn't check
the conversation, but it isn't told apart: after a compaction inside a run it
goes on without thinking until the next user message, with no error.

## The summary request

It is the conversation up to the cut plus one user message that asks for the
summary, on a copy of the Chat with the same system prompt and tools. Everything
but the last message was sent before, so the provider can serve it from its
cache.

- **The tools are stand-ins** with the same definitions that always refuse. A
  reply that calls one is stopped before a second request.
- **A Chat with a provider-run tool**, such as web search, can't be stopped from
  using it, and is only asked over text.
- **The text form is the second try**: when the reply is a tool call, empty, cut
  off or refused, or the provider answers 400, 403, 404, 413 or 422. An uploaded
  file that has expired gives 403 or 404, and the text only names it. Then
  `summary_fallback_chats` if the provider can't be reached, and then the
  policy's `fallback`. Each attempt records its `form`.
- **The instruction follows a user message** when the cut comes after tool
  results. A provider that insists on alternating roles refuses it, and gets the
  text form.
- **It names parts and sets no length.** The parts are what the user asked for,
  what was done, decisions, files and identifiers, and what is unfinished.
- **It isn't made with the run's last request**, which would leave none to
  answer with.

The wire tests show that the request extends an earlier one, item by item, for
the Claude, OpenAI Responses and Gemini formats. Only a live call can show that
a provider serves it from its cache.

## Defaults

`max_tokens` is 75,000 for every model, and 1.25 times that inside a run.
`compact_to` is 0.2.

These come from a cost model over three workloads and three prices, not from
live runs. For a run of 60 rounds of 5,000 tokens, 75,000 is about 3% above the
cheapest trigger on Claude Opus 5.6 and GPT-6.2 Sol, and 2% on Haiku 5.5. The old
32,000 is 43% above it on Opus. A smaller kept part is always cheaper,
because every later request sends it again: for the same run, keeping 37,500
tokens costs a third more than keeping 10,000. 15,000 estimated tokens still
hold several rounds.

- **No table of models, prices or context windows.** ellmer has no public way to
  read a window, and a table would be wrong with the next release. The docs say
  when to raise the number and when to lower it.
- **Automatic compaction waits until it can remove as much as it keeps**, so a
  long system prompt or one large result does not cause a compaction every
  round.

## Alternatives

- **Keep the summary in the system prompt**: changes what reasoning and cache
  depend on, and gives a summary of untrusted tool output the authority of the
  host's own prompt.
- **Keep every user message**, as Codex does: a chat of many short messages
  keeps growing. The summary carries the older ones. This is the strongest case
  against the choice: an early condition the summary drops is gone from the
  model's context.
- **`$microcompact()` by default**: clearing results in place also changes every
  turn after them, and leaves nothing in their place. It stays the host's choice.
- **The providers' own compaction**: ellmer 0.5.2 has no content type for the
  block it returns, and stops with an error. Deputy would need ellmer to read,
  store and send it back.

## Consequences

- Sessions saved with the summary in the system prompt still load. The summary
  moves to the first message, and the cut moves to the nearest place that keeps
  a round together.
- `$set_system_prompt()` has nothing to do with the summary, so `keep_summary` is
  gone. `$set_turns()` still drops the summary.
- `$compact(keep_last = )` may keep more turns than asked, to keep a round
  together.
- A provider that rejects a prompt as too long still ends the run. The trigger is
  an estimate, and one very large result can pass both.
