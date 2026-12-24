# ADR-0034: Subagent records saved with the host conversation

Status: accepted for implementation in #238. Builds on ADR-0017, ADR-0020,
ADR-0022, ADR-0032 and ADR-0033. Amended 2026-12-23 (#303): records are saved
only in the history `chat_server()` keeps, which withdraws the #252 support for
hosts that run their own turn loop (see the last sections).

## Context

ADR-0033 puts descendant tool cards in the lead's shown transcript, so
shinychat saves and replays them with the conversation. The rest of a child's
evidence (its task, its outcome as Deputy observed it, its full transcript with
tool displays, usage, manifest and lineage) lived only in the lead's in-memory
delegation records, so a reload kept the cards and lost the records behind
them. #238, following the subagent workflow proposals in
posit-dev/shinychat#423 and posit-dev/commons#398, asks for child records,
display evidence and lineage to persist with the parent conversation and to
restore read-only, repeating no tool.

shinychat 0.5.0 exposes `chat$history$on_save(fn)`, `$on_restore(fn)` and
`$conversation_id()`. `on_save` gets an empty list each time the active
conversation is saved (after each response and before a switch) and its result
is stored beside the turns; `on_restore` gets it back after a conversation
becomes active. Before each reply, `chat_server()` also sets the client's
`conversation_id` binding when the client has one, so in-flight work keeps the
conversation it started in. The file store writes `values` with
`jsonlite::toJSON(auto_unbox = TRUE)` and reads them with
`fromJSON(simplifyVector = FALSE)`, which loses R's types. Saved values come
back from storage Deputy doesn't control.

## Decision

- **Delegations record their host conversation.** `Agent$conversation_id` is a
  settable field, `NULL` by default, that shinychat sets before each reply.
  Admission copies the lifecycle owner's value into the delegation record as
  `host_conversation_id`; graph descendants are admitted by the root, so they
  carry the root's value. The outcome's runtime facts include it for hosts;
  the compact outcome the model reads drops it. Deputy's wrapped Chat keeps
  using the session ID for ellmer's own `conversation_id`.
- **One adapter saves and restores.** `subagent_chat_history(chat, lead,
  requester)` registers `on_save` and `on_restore`. A save exports, through the
  lead's disclosure (authorize, then `redact`), every settled delegation whose
  depth-one ancestor ran in the active conversation, after the children
  restored for it earlier, and stores them as one record. Children still
  running are named and saved next time.
- **Records are scoped to the conversation, not the process.** The record is a
  `$export_subagents()`-shaped history whose `scope` is the lead's
  `delegation_scope` plus `chat_conversation_id`. Agent and session IDs change
  on reload, so they are not part of it. Reading checks the scope and the
  conversation ID exactly and authorizes the requester against that scope;
  so does `status()`, whose counts and problems describe the record, and a
  requester refused gets none of them. Nor does `status()` count a record
  saved under a scope the lead has since left; the next save replaces it.
- **A typed encoding survives any store.** The record is saved as one JSON
  string inside a versioned envelope (`format`, `version`, `codec`,
  `conversation_id`, `data`). The codec covers exactly the portable data
  inspection allows (NULL, logical, integer, double, complex, character, raw,
  lists, pairlists, and names/dim/dimnames), with finite doubles (and each
  part of a complex number) as their IEEE 754 bits in hex, NA, NaN and
  infinities spelled out, strings that aren't
  valid UTF-8 (marked "bytes", or invalid bytes under another mark) as
  base64 of their bytes with their mark, and raw vectors as base64, so a
  round trip is exact. Version 1 saved finite doubles as `%.17g` decimal
  text, which reads back exactly only where R parses numbers with extended
  precision: on arm64 macOS, 1e300 came back a different number. Version 2
  saves the bits and still reads version 1; version 3 compresses the text (see
  the last section). Decoding builds only those
  types; it never uses `unserialize()` or `jsonlite::unserializeJSON()`, which
  can load namespaces or construct closures from stored text.
- **Restore validates everything and runs nothing.** The envelope, the decoded
  record, its scope and keys, every child's settled status (where the redacted
  view still reports one) and every transcript record (through
  `inspection_replay()`) are checked before anything reads them. A
  record that fails is dropped and reported; the next save starts from the
  conversation's live children. A record from a newer format version is saved
  back unchanged and not added to. Restored records never create delegation
  records, handles or agents; they are read through `delegation_history()`,
  which authorizes again every time.
- **Bounded, with omissions counted.** `max_bytes` (16 MiB by default) bounds
  a conversation's whole record, scope and bookkeeping included, so a saved
  record is always readable; a scope alone over the bound saves no record.
  Children are also kept within what the lead's disclosure `max_bytes` lets
  `delegation_history()` replay (each view as replay projects it, with every
  artifact reference marked `"unresolved"`, and its transcript again as
  replayed turns). Children are kept in order; one that doesn't fit is kept
  without its transcript (`retention$transcript = "omitted"`) or left out;
  if the whole record is still too large, the newest child loses its
  transcript, then is left out, and so on, and the record counts both; a child whose outcome alone is over the disclosure bound is left out
  and counted. A transcript the redactor removes, from a live child or a
  saved one, is marked and counted as omitted the same way, and `restored()`
  marks one the current redactor removes on read as omitted too, so
  `retention$transcript` never says `"included"` without one. Counts survive
  later saves: the record lists the live children
  it left out (running, oversized or dropped for space) by the same digest
  as its saved children. A later save counts each again from the lead's
  records while the lead still has it, and otherwise, as for another
  session's lead or a child released since, keeps it counted as left out, as
  it does saved children it drops. The disclosure budget starts from the
  empty history's own size
  (schema, scope, containers), and a record that can't fit even that saves
  nothing. A record saved under a larger disclosure bound than the lead now has
  is restored without transcripts rather than refused, with as many of its
  oldest outcomes as the current bound holds (found by bisection, since fewer
  children only make the history smaller); children listed without their
  transcripts on request stay marked `"not_requested"`. A save that fails (for
  example, a requester the disclosure refuses) keeps the last good record for
  that conversation, since shinychat rebuilds `values` from scratch on every
  save, and `status()` reports the failure for that conversation, including a
  new conversation's first save, which has no record to keep.
- **Saved children are redacted again on every save.** Children carried from
  an earlier save pass through the current `redact` before they are written
  back, with their references marked "unresolved" first, as replay shows
  them, so a stricter policy also cleans what is stored. Every save needs a
  requester the disclosure authorizes for the conversation's own scope, the
  one `delegation_history()` reads the record with; otherwise the save keeps
  the last good record without showing anything to the redactor. Live
  records are read only for a requester the lead's live scope allows as
  well, asked before the lead's records are looked up. A requester it
  refuses saves the record's children again, with the children the last
  save left out still pending and counted, whether or not the lead has live
  children in the conversation, so the outcome doesn't tell that requester
  whether there are any (a reopened conversation whose new lead has none
  saves the same way). Children saved under
  another scope (a lead moved since with `set_delegation_sources(scope = )`)
  are not carried, redacted or counted: the save replaces them with the
  current scope's live children. Children are matched
  across saves by a SHA-256 digest of their delegation ID, kept beside the
  views, so matching survives a redactor that removes the ID itself. A live
  child always replaces its saved copy: when it can't be saved now (running,
  or over the disclosure bound) the copy goes and the child is counted once,
  as pending.
- **The panel follows the open conversation.** `subagent_chat_server(conversation
  = )` shows live children whose records say they ran in the open
  conversation (by `host_conversation_id`, read before redaction, so a
  redactor may leave it out of the views) and saved children that aren't
  live, listing saved ones without
  transcripts and replaying a transcript only when that child is selected,
  reading and bounding that child alone (`restored(delegation_id = )`), so
  the others' transcripts can't push it over a bound tighter than the save's. It
  reads and bounds only the open conversation's live records, so other
  conversations' children can't push its list over the disclosure bound, and
  it doesn't read the lead-wide event stream, whose other conversations'
  events could; it reads the selected child's events on their own.
  Saved children are authorized for the conversation's own scope, so a
  requester the lead's live scope refuses (after a reload changed its agent
  and session IDs, say) still sees them, with no live reader, and a
  requester refused the saved records still sees the live ones.

## Consequences

- Reopening a conversation brings back its cards (ADR-0033) and the subagent
  records behind them. The model-facing delegation outcomes stay in the lead's
  model context as tool results, separate from both.
- Host-started runs (`continue_agent()`, `parallel_delegate()`) are saved with
  the conversation in `conversation_id` when they start; a host starting them
  outside a reply sets it first.
- Artifacts a child offloaded to disk are kept as references
  (`availability = "unresolved"` on replay); their bytes are not copied into
  conversation storage.
- A host that changes its `delegation_scope`, in shape or by moving the lead,
  can no longer read earlier records; the next save replaces them with the
  live children.
- Each save rewrites the conversation's whole record. Hosts with many large
  displays should lower `max_bytes` or rely on the named omissions.

## Only `chat_server()` history

Amended for #303. From #252, `subagent_chat_history()` also worked without
`chat`: it returned `on_save` and `on_restore` for the host to pass to
`chat_enable_history()`, and took the open conversation's ID from the host.
shinychat after 0.5.1 makes `chat_enable_history()` an error and says an app
with its own chat loop "has no history to wire up".

We considered keeping the callbacks for hosts that store conversations
themselves, and asking shinychat to keep a way to attach history. Both leave
Deputy defining how a conversation is identified, saved and reopened, which is
shinychat's job, and no known app used the callbacks. So `chat` is required,
and `conversation_id` and the returned callbacks are gone. A host with its own
loop can still show subagent tool calls (ADR-0033); to save records it moves to
`chat_server()`.

shinychat's "new chat" (and deleting the open conversation) empties the
client's turns without calling `on_restore`, so an Agent whose conversation is
emptied still sets `conversation_id` back to `NULL`. `chat_server()` sets it
again before the next reply.

## Exchange history after shinychat 0.5.1

shinychat after 0.5.1 saves a conversation as a tree of exchanges, where
editing or retrying a message starts a sibling. Deputy registers the same
`chat$history` callbacks for either format, and saves the same record in both:

- `on_save` runs when an exchange starts and when it settles. Its result is
  stored with that exchange when it differs from the parent's, so each version
  of an edited reply restores the records it was saved with.
- `on_restore` also runs before an edited message is sent again, with the
  records from before the original exchange. The next save adds the lead's live
  records, so no branch loses a subagent that ran in the session.
- An exchange that ran a subagent stores a full copy of the records so far,
  where 0.5.1 kept one copy per conversation. A long conversation with many
  delegations therefore takes more space, and shinychat deletes the oldest
  conversations once the history passes `history_options(max_store_mb = )`,
  100 MB by default. `on_restore` sees only one exchange's values, so Deputy
  can't store the differences instead. Hosts can raise that limit or lower
  `max_bytes`, and records are compressed (next section).

## Compressed records

Record version 3 saves the JSON text of version 2 as one gzip member in base64
(codec `deputy_portable_json_gzip`). In a four-reply conversation where each
reply ran a subagent, the records went from 342 KB to 29 KB. That test repeats
one tool result; its first reply alone went from 19 KB to 5 KB.

- **`max_bytes` counts the text before compression.** It bounds what Deputy
  holds and decodes, and what is kept or left out doesn't depend on how well a
  record compresses.
- **The same record gives the same text.** shinychat stores an exchange's
  values only when their JSON differs from the parent's, so the gzip header
  carries no time or system.
- **Decompression is bounded and checked.** Saved text comes from storage
  Deputy doesn't control, and `memDecompress()` has no limit, so the member is
  read through a connection and refused past twice `max_bytes`, the bound the
  saved text already had. The result must match the member's size and CRC-32,
  since a gzip connection returns what it could read of a damaged one.
- **Versions 1 and 2 still read,** and are saved as version 3 the next time. An
  earlier Deputy treats version 3 as a newer format: it keeps the record
  unchanged and doesn't show it.
