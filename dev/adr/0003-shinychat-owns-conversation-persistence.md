# Hosts own conversation persistence

Revised 2026-09-05: shinychat integration is optional and does not block Deputy
implementation or evaluation.

The host owns durable conversation history, identity, branch selection and
storage. Deputy consumes the selected context and owns permissions, run limits,
execution state and session snapshots. A host using shinychat keeps shinychat's
conversation format and branch semantics.

## Why

An Agent's compacted model context is not a complete conversation archive.
ADR-0017 separates it from the retained selected transcript and includes both in
explicit snapshots. A host owns durable retention and authorized retrieval of
original evidence. Coupling this boundary to an unreleased shinychat API would block
headless workers and history-recovery work that already runs with caller-owned
records and released ellmer APIs.

The original decision chose shinychat as the universal persistence owner. This
revision retains host ownership without requiring every host to use that store.
It does not introduce a Deputy conversation database or copy shinychat's tree.

## Implementation boundary

- Continue bounded recovery with caller-owned records, as exercised in
  `inst/examples/history-recovery/`. This example is the current producer, not
  a new public persistence API.
- The host binds owner, conversation, Agent and selected branch before exposing
  history tools. Stable source IDs and revisions support stale-reference checks;
  reads preserve provenance and enforce per-response and aggregate budgets.
- Retrieved history supplies evidence. Current host policy supplies execution
  authority; conversation text and saved metadata cannot restore permissions.
- `Agent$save_session()` and `load_session()` remain supported execution
  snapshots. Schema 3 retains compacted turns alongside working context; the host owns
  the snapshot lifecycle and durable history. Session IDs and host conversation IDs require explicit mapping.
- Branch restoration and hosted resume must be proved against the chosen host's
  history producer. The recovery fixture alone does not establish durable
  storage, branch editing or restart behavior for a production host.

## shinychat integration

Amended 2026-12-23 (#66): an adapter that creates, loads and branches shinychat
conversations outside a Shiny session is not planned. No app needs one.

Hosts using shinychat keep conversations in the history `chat_server()`
manages, and Deputy saves subagent records with them (ADR-0034). If a worker
ever needs to continue a shinychat conversation, use public, released APIs
under ADR-0004, never private tree fields or store helpers, and keep the same
authorization, revision and bounded-read behavior as other host-supplied
history.

Implementation and evaluation under #112 can proceed independently. Live-model
quality conclusions still require authorized repeated trials; removing the
shinychat prerequisite does not supply that evidence.

Native Chat-protocol history does not need the headless adapter. ADR-0017 fixes
#146 by retaining the complete selected conversation in `Agent$get_turns()`
while model context remains compacted. shinychat still owns its store and tree.
