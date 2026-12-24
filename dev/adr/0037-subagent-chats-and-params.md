# ADR-0037: Host-built subagent chats and definition params

Status: Accepted for implementation in #252 (closes #237). Amended by #336:
what a `"provider/model"` subagent keeps of the lead's chat.

## Context

A definition chose a subagent's model but not its request parameters. `"inherit"`
and bare-id definitions clone the lead's Chat, which keeps the lead's
`ellmer::params()`; ellmer 0.5.0 has no public setter (`Chat$set_model()` changes
only the name and params live on the private `Model`). `"provider/model"`
definitions use `ellmer::chat()` defaults and lose the lead's provider,
endpoint and credentials, which rules them out for gateway clients built outside
ellmer. Hosts also could not inspect what a subagent ran with.

## Decision

`DelegationPolicy(chat = function(definition, context))` builds every subagent's
Chat when set, whatever the definition's model form, `parallel_delegate()`
responders included. `context` mirrors the resource factory's: delegation IDs,
`agent_name`, the child run context, the lead's `delegation_scope` as `scope`
and `working_dir`. Executable client configuration (credentials, gateways,
headers) stays with the host and out of `AgentDefinition` and its YAML, as
ADR-0013 and ADR-0019 require. The returned Chat is treated like a clone: it
must be an ellmer Chat that is not the lead's, not owned by a live Agent
(`chat_owners()`) and not owned by a retained conversation; Deputy clears its
turns, tools and tool callbacks before installing the definition's prompt and
tools. Any failure is a `deputy_delegation_binding` error during preparation,
so the binding is released and nothing is requested.

`AgentDefinition(params = )` carries the standard `ellmer::params()` arguments,
validated by `ellmer::params()`; `extra_args` are refused because they are not
portable. Without a factory, a `"provider/model"` definition passes them to
`ellmer::chat(params = )`. A clone-form definition cannot apply them, so
registering one with params on a lead without a factory fails
(`LeadAgent$new()` and `register_sub_agent()`) rather than dropping them. With
a factory, Deputy hands params to the factory inside the definition and neither
merges nor overrides; the manifest records what the Chat actually carries.

Deputy YAML stays version 1 with an optional `params` mapping (scalars, and a
string sequence for `stop_sequences`), written only when non-empty.

`DelegationManifest` moves to schema 2 with `provider` (the provider's name)
and `params` (standard params read through the public `get_model_object()`,
without `extra_args`); version-1 records are no longer accepted. The
definition ID digest covers provider and params. `policies$binding$chat`
records `"host factory"` or `"default"`; the function itself is never recorded,
and credentials never are.

### Settings of the lead's chat (#336)

A `"provider/model"` definition used to call `ellmer::chat()` with nothing but
params, so the subagent lost the lead's endpoint, credentials, headers,
residency, user identifiers, safety settings and service tier without a word.
Now, without a factory (`R/request-settings.R`):

- On the lead's provider (matched by ellmer's provider name), the child Chat is
  `ellmer::Chat$new()` on the lead's own public `Provider` value with a new
  `Model`. `account_request_fields` lists the `api_args` it carries: residency
  and retention, user identifiers, safety and service tier. Everything else
  counts as a model setting and is left out, so an unknown field is named in
  the notice rather than sent to a model that may reject it. The definition's
  params are the only source of params.
- Azure, Bedrock and Portkey connections are built for one model. The child
  goes through `ellmer::chat()` with the carried fields and headers, and is
  refused if the new endpoint differs from the lead's.
- On another provider nothing is carried, because fields and credentials don't
  mean the same thing there. The definition is refused when the lead has a
  field in `boundary_request_fields`, or an endpoint outside
  `public_api_hosts`. `LeadAgent$new()` and `register_sub_agent()` check this,
  and it is checked again before each request, since `set_chat()` can move the
  lead.
- What is left out is named in one warning per session for each definition, and
  in `policies$binding$chat_settings` (`carried`, `left_out`). Values never
  appear in either.
- A fallback changes the lead's Chat during an outage. `.fallback_settings`
  keeps the settings of the Chats it replaced, so a definition on the first
  provider still finds its connection.

Refusing, rather than warning, is for the losses that can't be undone. Data sent
outside a region or past a gateway can't be called back, and a warning in a
server log is easily missed. Model ids on gateways and routers look like
`"anthropic/claude-sonnet-5-5"`, so a host can leave its gateway without meaning
to. The cost is that a host which mixes, say, a Bedrock lead with an OpenAI
subagent on purpose must say so with a factory. A factory's Chat is the host's
decision and isn't compared with the lead's. `store` isn't a reason to refuse:
ellmer already asks OpenAI and Gemini not to store responses.

## Consequences

Retained conversations, graphs, `adopt_chat()` and context forks are unchanged:
the host already builds those Agents. A future public ellmer params setter would
let clone-form definitions apply params without a factory; the registration
check is the place to relax.
