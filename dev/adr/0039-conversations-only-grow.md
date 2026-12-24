# ADR-0039: A conversation only grows

Status: implemented for hook context and the result reader. The wrap-up answer
follows (#319).

## Problem

Current models tie their reasoning to the exact system prompt, tools and turns
that came before it. When any of these change, Claude Opus 5.6 and Sonnet 5.6
are documented to refuse the request, and GPT-6.2 and later to drop the
reasoning without an error. On every provider, a changed system prompt or tool
list also loses the prompt cache for the whole conversation.

Deputy made such changes in the middle of a tool loop, when no host had asked:
a hook's `additional_context` was written into the system prompt, and the first
large tool result added the tool that reads it back.

## Rule

Once a conversation has started, Deputy only adds to its end. The system
prompt, the tools and the turns already sent change only when the host changes
them.

What Deputy has to say goes in a user message at the end, as a
`ContentRunInstruction`: ordinary text for the model, and a class of its own
for a host that shows the conversation.

The exceptions:

| Exception | Why |
|---|---|
| Compaction, automatic or `$compact()`, and `$microcompact()` | Making the context smaller is their purpose. Automatic compaction is its own ticket (#320) |
| A structured result at the end of a task, and its corrections | ellmer sends no tools with an output type |
| Changes the host makes: `$set_system_prompt()`, `$set_tools()`, `$register_tool()`, `$load_skill()`, `$set_turns()` and the like | The host asked for them |
| Fallback Chats and `$set_chat()` | Another model answers |

## Hook context

`PreToolUse` and `PostToolUse` are the hooks whose results carry
`additional_context`. The text follows the round's tool results, as a user
message of kind `"hook_context"` that starts by saying it comes from the
application and not from the user.

- **Not in the tool result.** There the model could not tell it from the
  tool's output, a tool could imitate it, and models are trained to distrust
  instructions in tool output. `PostToolUse` also answers after ellmer has
  built the result.
- **Not as a system message.** ellmer drops one for Claude and Gemini when it
  comes later in the conversation.
- **A new stream.** ellmer sends a round's results with no public way to add to
  them. So the run ends that stream before its request, stores the results,
  and goes on in a new stream that starts with the text. No request is added,
  the run's limits and events are the same, and a host reading the stream sees
  no break. A trace shows one more `invoke_agent` span, with the first marked
  as ended by `deputy_hook_context_due`.
- **Said once while it can be read.** The same text is not sent again while it
  is in the model's context. This is read from the turns, so nothing is saved
  for it, and text that compaction removed is said again when the hook next
  returns it.
- **Never lost.** Text that no request has carried yet waits for the next one:
  a wrap-up's answer request, the next run's message, or an approval's
  continuation. It is saved with the session, and dropped when the host
  replaces the conversation.

## The result reader

`deputy_read_tool_result` follows from three things, and from nothing a run
does. An agent has it when one of these is true:

1. It has a function tool and its `ContextPolicy` can save results.
2. An agent it retained, or can route to, meets the first condition. That
   agent's report can cite what it saved.
3. The conversation cites a saved result, whatever the tools are now.

`install_tools()` decides this each time the tool list is set, and puts the
reader last. So `$get_tools()`, delegation manifests, retained configurations
and approval records all show the tools the model is offered.

- **Not at the start of a run.** The records above are made before the first
  run, and would differ after it.
- **No memory.** An agent that serves several conversations offers each the
  tools it had there, and one that loses its tools loses the reader too.
- **Provider-native tools don't count.** Their results never reach Deputy.
- **Trusted results, permissions and approvals** knew the reader by Deputy's
  private marker already, and still do.

The definition is about 600 bytes in a request, or 150 to 200 tokens
(estimated, not counted by a provider). It is part of the cached prefix. Adding
it mid-conversation cost the whole cache once, and the reasoning.

## Consequences

- Claude's documentation warns that text after *every* tool result teaches the
  model to end its turn early. Sending the same text once avoids this for the
  usual hook. A hook that says something new after every call does not.
- Reasoning models before GPT-5.6 use only the reasoning since the last user
  message, so hook context in a tool loop hides the loop's earlier reasoning
  from them.
- A provider that refuses a user message right after a tool result refuses
  hook context, as it already refuses a wrap-up's instruction.
- A session saved by an earlier version was recorded without the reader unless a
  result had been saved. Its first request after loading has one more tool, as
  if the host had added one.
- `SessionStart` and `UserPromptSubmit` results still carry no context. A host
  can put such text in the message it sends.
