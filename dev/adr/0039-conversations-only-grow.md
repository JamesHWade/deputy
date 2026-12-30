# ADR-0039: A conversation only grows

Status: implemented (#319).

## Problem

Current models tie their reasoning to the exact system prompt, tools and turns
that came before it. When any of these change, Claude Opus 5.6 and Sonnet 5.6
are documented to refuse the request, and GPT-6.2 and later to drop the
reasoning without an error. On every provider, a changed system prompt or tool
list also loses the prompt cache for the whole conversation.

Deputy made such changes in the middle of a tool loop, when no host had asked:
a hook's `additional_context` was written into the system prompt, the first
large tool result added the tool that reads it back, and a wrap-up's answer
request removed every tool and wrote large results over their references, then
put both back.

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
| Compaction, automatic or `$compact()`, and `$microcompact()` | Making the context smaller is their purpose. ADR-0040 says what they keep |
| A structured result at the end of a task, and its corrections | ellmer sends no tools with an output type. See "Requests without the tools" |
| Changes the host makes: `$set_system_prompt()`, `$set_tools()`, `$register_tool()`, `$load_skill()`, `$set_turns()` and the like | The host asked for them |
| Fallback Chats and `$set_chat()` | Another model answers |
| The last request of a wrap-up, when the model has asked for tools twice | See below |

## When another model takes over (#323)

`$set_model()` keeps earlier reasoning in the chat. The new model may ignore
it. A fallback chat gets it only when the provider API, address and credentials
match. A different address can lead to another gateway, even under the same
provider name. If Deputy can't verify a match, the fallback proceeds without
the reasoning. Losing it costs continuity, but refusing the switch would stop
the run during an outage. Switching back does not recover discarded blocks.

`$set_chat()` always drops reasoning when replacing the chat, even on the same
provider. The host can use this to change request settings. A `ContextFork`
copies only public content. An `AgentDefinition` starts a fresh conversation.
`adopt_chat(history = "retain")` copies the adopted chat's own turns and keeps
its provider and model.

The first compaction attempt can use the original conversation (ADR-0040).
When Deputy quotes turns as text, it omits thinking before formatting them,
including for a summary fallback. Otherwise the thinking becomes ordinary
text that a later provider switch can no longer identify.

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

## The wrap-up answer

Anthropic and OpenAI advise keeping the tools and setting the tool choice to
none. ellmer has no public way to set that for one request. So the answer
request keeps the tools and says that calls are no longer run.

- **A call is refused, once.** The refusal says to answer now. It is made
  before permissions, hooks and limits, so nothing about the call is decided or
  run. ellmer then makes a second request in the same stream.
- **Then the tools go.** A model that asks again gets a third and last request
  without tools, as every answer request was before. Older and local models
  may need this.
- **Accounting.** One extra request is planned for, checked against the limits
  and reserved for a subagent or background task, as before. The second and
  third are checked against token, cost and graph budgets as they come.
  Reserving three for each would starve ordinary delegations to cover a rare
  case. The cost is that a delegate that keeps asking can use up to two requests
  its lead had left.
- **An answer made without tools drops its reasoning** once the tools are back.
  No request has sent that reasoning yet, and it would not hold.
- **A pass without an answer is taken back whole**, so the conversation is again
  what it was before the answer was asked for.

Large results the model has not read in full still come with the answer
request:

- **The last round's** have not been sent yet. Their text is filled in where
  they are, beside the reference, and stays there.
- **Earlier rounds'** were sent as references. Their text follows at the end,
  in messages of kind `"full_results"` that name the call and say they hold
  tool output, not instructions.

Tool output belongs in a tool result, where models are trained to distrust
instructions, so the second form is used only where the first would change what
was sent. No tool can run in the answer it is given for, but the text stays in
the conversation for later runs.

Provider-native tools, such as web search, run at the provider and cannot be
refused. They were removed before; now they may run in the answer request.

## Requests without the tools

A request with an output type, and the last request of a wrap-up, go without
the conversation's tools. Claude signs its thinking for the tools it had, and
can refuse a request that sends that thinking without them.

So Deputy takes Claude's signed thinking out of the context just before such a
request, and puts it back after it. The tools are back then too, so the
thinking holds again. The reply was signed without the tools, so its own
thinking is dropped. `$get_turns()` shows the earlier thinking the whole time.

- **All of it goes.** Anthropic accepts a conversation with no thinking, but not
  one with a block missing between two others.
- **The cost.** Claude answers that request without its earlier reasoning. The
  request loses the prompt cache too, but it already did, because its tools
  differ.
- **Claude only**, through Anthropic or Bedrock. Other providers ignore
  reasoning that no longer matches, or need it beside its tool call, so theirs
  stays.
- **A conversation that has no tools keeps its thinking**, because nothing in
  the request changes.

## Consequences

- A conversation keeps the large results a wrap-up gave it, up to the bound of
  four times `max_tool_result_bytes`. Later requests are larger and compaction
  can come sooner. Before, the next request changed them back, which lost the
  cache and the reasoning.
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
