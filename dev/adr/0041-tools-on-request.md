# ADR-0041: Tools on request

Status: implemented. Extends ADR-0007 (tool registration).

## Problem

Every registered tool's definition goes out with every model request. Forty
small tools are about 15,000 characters each time, an MCP server can be far
more, and models choose less well from a long list. Providers have hosted tool
search, but ellmer does not support it, each works differently, and
OpenAI-compatible gateways have none.

A host could write its own `call_tool(name, arguments)` tool today. It would be a
hole: the policy sees `call_tool`, so a denylist entry for the real tool does
nothing.

## Contract

`tools_on_request(tools, max_results)` returns two ordinary ellmer tools.

| Tool | Returns |
|------|---------|
| `search_tools(query)` | best matches with name, description and argument schema; how many matched; names of the next 20 |
| `call_tool(name, arguments)` | what the named tool returns |

The tool list is fixed for the conversation. Adding found tools to it instead
would change the start of the prompt on every search, which discards the prompt
cache, and ellmer has no public way to do it between tool rounds.

- `arguments` is JSON text. OpenAI's strict mode refuses an object whose
  properties are not declared, so text is the one shape all providers take. An
  object is accepted if a model sends one.
- `name` lists the names as an enum up to 100 names and 4,000 characters. Beyond
  that `search_tools` names the servers and packages the tools come from.
- Search has no model call and no index beyond words. Exact names come first.
  Otherwise each query word scores 2 in a name or 1 in the title, description,
  server or package, weighted by how rare it is. Ties keep the host's order.
- Compaction can drop a schema the model found earlier. Both descriptions,
  which are never compacted, tell it to search again.

## A call is read, not nested

Deputy reads a `call_tool` request as a request for the tool it names, before
anything else looks at it. The alternative was the dispatcher that serves R
sessions (`r_session_tool_dispatcher()`), which makes an inner request with its
own record. That gives two records and two counts for one thing the model did,
needs `call_tool` exempted from every policy, and cannot suspend for approval.

So one request is one record and counts once toward `max_tool_calls`. A
`search_tools` call counts too. The real name, arguments, annotations and
native marker go through the ordinary path: denylist and allowlist, modes,
`can_use_tool`, hooks, path checks, file checkpoints, stall detection,
offloading, durable approval, and the lead's or owner's restrictions.
Records, events and hook contexts carry `called_through = "call_tool"`. A
`tool_denylist` entry for `call_tool` denies every call made through it.

A call that cannot run is rejected before permissions and hooks, so they never
see malformed input: an unknown name (with similar names), text that is not a
JSON object, or arguments that break the schema (each problem named, with the
schema). It still counts. Limits such as `minimum` and `$ref` are left to the
tool or server. Valid arguments are converted by the rules ellmer uses for
`convert = TRUE`. ellmer's converter is internal, so the rules are repeated
here, and a test compares the values both ways.

`search_tools` carries a private marker: like the reader of offloaded results
it skips the allowlist and works in read-only and plan modes. A denylist,
callback or hook can still stop it.

## What is shown and what is stored

The model's context keeps the `call_tool` request it made. Everything a host
reads shows the tool: streams, tool observers, `get_turns()`, `last_turn()`,
`AgentResult`, subagent records, approvals. A shown request has
`extra$deputy_on_request`, and `set_turns()` and `add_turn()` use it to restore
the `call_tool` request, so saved chats and shinychat history round-trip. The
JSON is written again from the shown arguments rather than kept beside them, so
arguments a host redacts stay redacted. It can differ in spacing, which costs
one prompt-cache miss.

## Refused at setup

- Tools that run at the provider, delegate or manage background tasks, ask a
  person, or are already a lookup.
- A producer named in `TrustedResults`. Other tools on request are checked by
  that policy as if they were registered.
- One name both registered and on request, half of a pair, or halves of two.
  An agent has one lookup; a second would need its own tool names.
- Another agent's MCP connection or R session, as for registered tools.

`disallowed_tools` in a definition also removes tools on request. Approvals and
jobs fingerprint them with the registered ones.

## Not included

- Provider-hosted search, which needs ellmer support.
- Evidence of how well each model uses `call_tool`. The provider no longer
  enforces the tool's schema, so weaker models may need the correction round.
- ellmer's own trace span and its warning about failed calls say `call_tool`.
- R sessions and MCP Console cells call registered tools only.
