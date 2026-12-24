# deputy

A provider-agnostic framework for building agentic AI workflows in R,
built on ellmer. This glossary fixes the vocabulary used in issues,
commits, and documentation.

## Language

### Agents

**Agent**: The runtime object that drives a conversation with an LLM,
executes tool calls, and enforces permissions. Always the R6 object,
never a spec or a role. *Avoid*: assistant, bot, LLM

**AgentDefinition**: A declarative specification of an agent — name,
prompt, tools, model, skills — loaded from a Deputy definition file or
constructed in code. A definition is not runnable on its own; it
describes an Agent that a LeadAgent can instantiate. *Avoid*: agent
config, agent spec, custom agent

**LeadAgent**: An Agent that can delegate work to subagents. The only
kind of Agent that acts on an AgentDefinition. *Avoid*: orchestrator,
supervisor, parent agent

**Subagent**: An Agent instantiated by a LeadAgent to carry out one
delegated task, with its own conversation and its own permissions.
Subordinate for the duration of the delegation only. *Avoid*: child
agent, worker, sub-agent (hyphenated)

**Delegation**: The act of a LeadAgent handing a task to a subagent and
receiving its result. *Avoid*: dispatch, handoff, spawning

### Conversation state

**Run**: One invocation of an Agent against a task, ending when the
model stops, a limit is reached, or it is interrupted. An Agent may
perform many runs over its lifetime. *Avoid*: execution, invocation,
call

**Ending**: How a run ended: answered, stopped, hit a limit, cut off by
the provider, or failed. A read-only S7 value on the run’s result that
holds only what that ending has (ADR-0036). *Avoid*: outcome, status,
stop reason (the string it replaces as the thing to act on)

**Pass**: One stretch of a run from a model request to the next stop. A
run has one pass unless a `Stop` hook sends it on. *Avoid*: round,
attempt, second run

**Turn**: A single exchange within a run — one model response and any
tool calls it requested. *Avoid*: step, iteration, round

**Selected conversation**: The complete path of turns currently chosen
by the host, including material removed from model context and subagent
activity shown with those turns. *Avoid*: model context, conversation
snapshot

**Model context**: The instructions and turns currently supplied to the
model. It may contain summaries or result markers in place of material
in the selected conversation. *Avoid*: selected conversation, transcript

**Note**: Content a host adds to a turn of the selected conversation
after it was recorded, such as the result of checking an answer. Notes
are shown and saved with the conversation but never enter model context;
the Agent’s `notes` function recognizes them in turns the host supplies.
*Avoid*: annotation, aside, label (for the concept)

**Conversation state**: Retained turns, originals of tool results
cleared from model context, and the installed summary used to
reconstruct the selected conversation from the current Chat. Its
transitions keep those records consistent with changes to model context.

**Conversation snapshot**: The serialized contents of an Agent’s
selected conversation and model context, written to and read from disk
by `save_session()` and `load_session()`. Concerns what was said, not
who is saying it. The host owns durable storage and branches. *Avoid*:
session, session file, saved session, conversation state

**Compaction**: Replacing older turns in model context with one user
message that holds a summary and the user’s latest request from those
turns, to reduce input size. The complete selected conversation remains
available through `get_turns()`; `get_context_turns()` exposes only the
current model context. *Avoid*: truncation, pruning, summarization

**Checkpoint**: A recorded state of the files in the workspace,
restorable by rewinding. Concerns the filesystem, never the
conversation. *Avoid*: snapshot, save point

### Control

**Tool**: A function exposed to the model, carrying a description and
annotations that declare its effects. *Avoid*: function, capability,
action

**Tool on request**: A tool the model isn’t shown until it searches for
it, given to
[`tools_on_request()`](https://jameshwade.github.io/deputy/reference/tools_on_request.md).
The model calls it through `call_tool`; everyone else sees a call to the
tool itself (ADR-0041). *Avoid*: deferred tool, hidden tool, dynamic
tool, catalog

**Tool annotation**: A declaration of a tool’s effects — whether it
reads only, destroys, reaches outside the workspace, or is safe to
retry. Annotations are what permissions reason about; they describe the
tool, not the caller. *Avoid*: tool metadata, hints, flags

**Permission mode**: The policy governing which tools an Agent may call
in a run. *Avoid*: security level, access mode, sandbox mode

**Trusted-code tool**: A tool that executes model-supplied R or shell
code with the current user’s authority. A separate process may improve
fault isolation, but does not make the code untrusted or confined.
*Avoid*: sandboxed tool, safe execution

**Trusted tool**: The one tool an Agent’s `TrustedResults` policy
designates to produce a named kind of result. Its verbatim return value
reaches the host as a `trusted_result` event and callback before any
model output. Registration fails when another tool could bypass it
(ADR-0030). *Avoid*: safe tool, verified tool, authoritative model
output

**Trusted result**: The value a trusted tool returned, together with its
result ID, type, tool call and arguments. It is host evidence, not model
text; a receipt may stand in for it in the conversation. *Avoid*:
answer, model result, summary

**OS sandbox**: A platform-enforced boundary that constrains an already
authorized process. Deputy delegates this boundary to MCP Console and
verifies the requested policy; permission modes do not substitute for
it. *Avoid*: permission mode, subprocess isolation

**Hook**: A callback fired at a named point in an Agent’s lifecycle,
able to observe a run and, at some points, alter or block it. *Avoid*:
callback, middleware, listener, interceptor

**Callback result**: A read-only S7 decision returned by a hook or
permission callback. Concrete HookResult and PermissionResult classes
carry continuation, denial, context, and presentation fields. The Agent
and HookRegistry interpret these values; nested output objects retain
their own reference semantics (ADR-0015).

**Approval continuation**: A durable Deputy control record for one
pending tool operation. It carries the source correlation, saved
authority, observed usage, host decision, and completed effect journal.
Inspection does not execute tools; only a pending record can be consumed
under current authority. Its supporting transcript uses the existing
session payload and ellmer content records. The host owns conversation
associations and reconciliation of indeterminate effects (ADR-0016).
*Avoid*: saved coroutine, conversation database, exactly-once execution

**Hook event**: The named lifecycle point a hook is registered against.
*Avoid*: trigger, lifecycle stage

**Skill**: A read-only configuration value bundling prompt text, tools,
and metadata that can be loaded into an Agent to specialize it, or
offered for the Agent’s model to load when a task needs it. Executable
tools retain their caller-owned state. *Avoid*: plugin, extension,
module, capability pack

**Background task**: A delegation to a retained agent that the owner’s
model starts and whose tool call returns before the delegation finishes.
The model collects, follows up on or cancels it by task ID. It belongs
to the run that started it: a model that answers first is given its
result and goes on, and no task outlives the run. It is not a job and
does not survive the process (ADR-0038). *Avoid*: background job, async
delegation, detached task

**DelegationInput**: An immutable task-specific brief: task,
constraints, evidence references, deliverable and stop conditions.
Evidence selects exact revisions from a scoped host snapshot;
instructions do not grant authority.

**DelegationManifest**: An immutable receipt for a delegation’s prepared
initial context, including resolved evidence and declarative policy
fingerprints. It is distinct from the current working context, retained
child transcript and provider wire framing.

## Delegation host binding

`DelegationPolicy` is host runtime configuration for child governance,
interactive routing and shared, exclusive or owned resources.
`DelegationResources` transfers cleanup responsibility for
factory-created tools to one delegation. These runtime objects are
separate from the portable binding receipt in `DelegationManifest`.

### Delegation inspection

`DelegationOutcome` separates bounded model answers and claims from
execution facts. `DelegationDisclosure` is the host
authorization/redaction boundary for child snapshots and artifacts. A
saved child history is read-only public ellmer evidence, never a
continuation or an access grant. See ADR-0020.

`DelegationObservation` bounds a lead’s transient event stream. A
`DelegationSubscription` is an authorized read cursor, not a job,
conversation owner or cancellation handle. Gaps require snapshot
recovery.
