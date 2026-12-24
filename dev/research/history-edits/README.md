# Where deputy edits what the model already saw

> **About this note.** Written by an AI research agent (Claude) for [Where does deputy edit what the model already saw?](https://github.com/JamesHWade/deputy/issues/314), part of [the map of deputy's behavior against current models](https://github.com/JamesHWade/deputy/issues/312). It lives on a throwaway branch that is never merged. No live model was called. Check the linked source before relying on a claim.
>
> The scripts run offline. From the root of a deputy checkout: `RR=dev/research/history-edits/scripts Rscript dev/research/history-edits/scripts/<name>.R`.

Checked 2026-12-23. deputy at `a8a7cbed`, ellmer 0.5.2 (`815d3d1e`, the CRAN release).

How to read the citations:

- `R/x.R:n` is deputy. `ellmer/R/x.R:n` is ellmer v0.5.2.
- **[wire]** means I captured the real request body from a run against a local server. No provider was called.
- **[inference]** means I reasoned it out and no source says it directly.
- Provider links are to the pages I read today.

## 1. Summary

1. **The edits are common, and three happen without the host asking.** These are automatic compaction, the tool that reads large results back, and a hook's `additional_context`. All three can happen in the middle of a tool loop, right before results go back to the model.
2. **A change to the system prompt or the tools alone breaks every earlier Claude block.** Anthropic says so directly. Opus 5.6 and Sonnet 5.6 answer with a 400. The change does not have to touch a message.
3. **deputy's defaults hide the problem on Claude today.** Claude 4.7 and later return empty thinking text by default, and ellmer drops empty thinking blocks even when they are signed. So nothing invalid is sent, and all of Claude's earlier reasoning is lost. Turning on `display = "summarized"`, or an ellmer fix, would expose the 400s.
4. **Once exposed, the 400 repeats.** deputy keeps sending the invalid blocks, so every later run of that conversation fails until the edit is undone or the thinking is removed. Chat fallback does not help, because it ignores 400s (`R/agent-requests.R:331-341`). **[inference]** from the code and Anthropic's rules.
5. **GPT-6.2 and later are documented to drop the reasoning, not to fail.** They list what they dropped in `input_transformations`. ellmer sends encrypted reasoning by default, so by these rules deputy users lose reasoning now, without a warning. ellmer keeps the list in `last_turn()@json$input_transformations`. Whether a tools-only change counts is not settled.
6. **Wrap-up breaks at the worst moment.** The final answer request has no tools, so every earlier block mismatches. The answer's own thinking then mismatches on every later run, when the tools are back. Both Anthropic and OpenAI say to keep the tools and set `tool_choice` to none instead.
7. **Gemini documents no such check.** One sentence in its docs suggests that removing a tool the history used may return a 400. That could affect wrap-up and structured output. It needs a probe.
8. **Two paths were not on the ticket's list.** Hook `additional_context` goes into the system prompt. And one agent that serves several conversations carries the result reader tool from one conversation into the next.

Four edits happen while a tool call is open, when Claude requires the turn's thinking: hook context, the result reader, wrap-up and in-run compaction. They carry the most risk.

## 2. Every place deputy makes an edit

Three rules decide what survives. "Block" means a signed Claude thinking block or an OpenAI encrypted reasoning item.

- **System or tools changed:** every block made before the change fails. Blocks made after it pass.
- **An earlier turn changed:** blocks before that turn pass. Blocks after it fail.
- **The change is undone:** the old blocks pass again. Blocks made while the change was in place fail.

ellmer reads the system prompt, turns and tools again for each request in a tool loop (`ellmer/R/chat.R:909-919`, `:1272`). So a change made by a tool or hook takes effect on the next request of the same run. **[wire]** `claude-skill-midrun`.

### Edits deputy makes on its own

| Trigger | Where | What changes | When | What survives |
|---|---|---|---|---|
| Automatic compaction at run start. Context is over `max_tokens` (default 32,000) | `R/agent-stream.R:546`, `R/agent-context.R:325`, `:422`, `R/conversation-state.R:529`, `:672-721` | System gains the summary. Older turns are removed. The reader tool may be added | Between runs | No kept block. New ones pass. **[wire]** `*-compact` |
| Automatic compaction inside a run. Context is over `max_tokens_in_run` (default 1.25 × `max_tokens`) | `R/agent-requests.R:55-85`, `R/compaction-run.R:147-149` | Same | In a tool loop, after the results settle and before they are sent | No kept block, including the open turn's own. deputy keeps that turn's messages (`R/agent-context.R:283-293`), but its thinking no longer matches. **[wire]** `*-midcompact` |
| First tool result over `max_tool_result_bytes` (default 64 KB) | `R/agent-tool-execution.R:396`, `:434-445` | Tools gain `deputy_read_tool_result` | In a tool loop | No earlier block, including the one that made this call. **[wire]** `*-reader` |
| `PreToolUse` or `PostToolUse` hook returns `additional_context` | `R/agent-tool-callbacks.R:231`, `:483`, `R/agent.R:2869-2905` | System gains "# Hook Additional Context". Repeated text is added once | In a tool loop | No earlier block. **[wire]** `*-hook-*` |
| Wrap-up, first part. Opt-in through `on_exceed = "wrap_up"`, or the host calls `$request_wrap_up()` | `R/limit-wrap-up.R:564`, `:566` | Tools become empty. Offloaded results are expanded in place. The instruction is appended | In a tool loop, for the answer request | None in that request. **[wire]** `*-wrap`, `*-wrap-big` |
| Wrap-up, second part | `R/limit-wrap-up.R:612`, `:631`, `R/wrap-up-results.R:439` | Tools and stored results are put back | When the answer ends | Earlier blocks pass again. The wrap-up answer's own thinking fails in every later run. **[wire]** `*-wrap` |
| Structured extraction and its corrections | `R/agent-stream.R:725-749`, `R/structured-run.R:47`, `ellmer/R/chat.R:1272` | ellmer sends no tools when a `type` is set. The output format is added. Instructions are appended | After the task, before the run ends | None in that request. Earlier blocks pass in the next run. The extraction's own thinking fails there. **[wire]** `*-structured` |
| Run start of an agent that was retained and released | `R/agent-run-state.R:210-212`, `R/agent-tool-execution.R:6-23` | Tool order only. The reader moves to the end | Between runs | None, if a tool had been registered after the reader. **[wire]** `claude-reorder` shows the same reorder on retention |

### Edits the host asks for

| Trigger | Where | What changes | When | What survives |
|---|---|---|---|---|
| `$compact()` | `R/agent.R:2159` | As automatic compaction | Between runs. Errors during a run | No kept block. **[wire]** |
| `$microcompact()` | `R/agent.R:2217`, `R/conversation-state.R:398-472` | Old tool results become a marker | Between runs. Errors during a run | Blocks up to the first cleared result. Later ones fail. **[wire]** `*-micro` |
| `$load_skill()` | `R/skills.R:550`, `:557` | Tools and system | Any time, including from a tool | No earlier block. **[wire]** `*-skill` |
| `$set_system_prompt()` | `R/agent.R:1451`, `R/agents-multi.R:207` | System | Any time | No earlier block, unless the old prompt comes back. **[wire]** `*-prompt` |
| `$register_tool()`, `$register_tools()`, `$set_tools()` | `R/agent.R:1603`, `:1618`, `:1478` | Tools. `$set_tools()` moves the reader to the end | Any time | No earlier block |
| `$set_permission_mode()` | `R/permission-policy.R:397-412` | Tools, but only by removing provider-run web tools when web access is lost | Any time | No earlier block in that case. Otherwise no edit, because refused tools stay in the list. **[wire]** `*-mode` for the no-edit case |
| `$load_mcp()` | `R/tools-mcp.R:199-201`, `R/agent-tool-execution.R:29-40` | Tools. Dead server handles are removed | Any time | No earlier block, unless every definition and its position come back the same **[inference]** |
| Lead `$register_sub_agent()` | `R/agents-multi.R:335`, `:362` | System only. The delegation tool's text stays the same | Any time | No earlier block. **[wire]** `*-lead` |
| Installing or releasing graph routes | `R/delegation-graph.R:322-344`, `:346-399` | Tools of the root and members | Between runs | No earlier block. Release undoes the change. **[wire]** `*-graph` |
| Registering `delegation_tool()` or `background_tools()` | `R/agent.R:1618` | Tools | Host setup | No earlier block |
| `$release_agent()` | `R/owned-conversations.R:822-843` | The owner loses its tools for that agent | Any time that agent is idle | No block made while they were there. **[wire]** `*-retained-owner` |
| `$load_session()`, `$restore_session()` | `R/agent-session.R:180-192` | Turns and system are restored. Tools stay the current agent's. The reader is added if needed and never removed | Between runs. Errors during a run | All blocks if the tools match. **[wire]** `*-saveload`. None if they differ. **[wire]** `*-saveload-newtools`, `claude-reader-leak` |
| `$set_turns()`, including shinychat restoring a saved chat | `R/agent.R:1395`, `R/conversation-state.R:339-355` | Turns are replaced. A compaction summary leaves the system prompt | Any time | After an earlier compaction, blocks made before it pass and blocks made after it fail. **[wire]** `*-shinyrestore` |
| `$set_chat()` | `R/agent-requests.R:458-588`, `:597-617` | Provider, model and possibly system. All thinking is removed | Between runs | None is sent, so nothing can fail. **[wire]** `openai-to-claude` |
| Calling `$initialize()` again | `R/agent.R:299-316` | System and tools | Host setup | No earlier block |

Notes:

- "Any time" setters check only who owns the conversation, not whether a run is active (`R/owned-conversations.R:869-895`). A tool or hook that calls one edits the current run.
- A host that serves several conversations with one agent hits the reader problem. Conversation A gets the reader. When the host restores conversation B, its tools now include the reader, and B's blocks fail. **[wire]** `claude-reader-leak`.

### Paths I checked that make no edit

| Path | Why |
|---|---|
| Ordinary runs and tool loops | Requests only grow. **[wire]** `*-none` |
| Run start | Nothing adds a date, mode or context to the system prompt. `SessionStart` and `UserPromptSubmit` hooks change nothing sent (`R/agent-run-state.R:274-320`) |
| `Stop` hook that sends a run on | Appends a message (`R/agent-stream.R:774-798`) |
| `PostToolUse` `updated_tool_output` and `suppress_output` | Change events only (`R/agent-tool-callbacks.R:478-481`) |
| Offloading, trusted results, "not run" results | The value is replaced before it is first sent, or only host-side fields change (`R/wrap-up-bound.R:111-133`) |
| Interrupted runs | Missing tool results are appended (`R/agent-requests.R:114-147`, `R/wrap-up-handback.R:43-88`) |
| Background tasks | The tools do not change during a run, and results arrive as tool results. **[wire]** `*-background` |
| Continuing a retained agent | A changed prompt or tool list is refused (`R/owned-conversations.R:360`). **[wire]** `*-retained` |
| Fresh subagents and `$parallel_delegate()` | Set up before their first request (`R/delegation-binding.R:430-462`, `R/agents-multi-helpers.R:4-18`) |
| `adopt_chat(history = "retain")` | Prompt, tools and thinking are copied as they are (`R/chat-composition.R:57-60`). **[wire]** `*-adopt` |
| Context forks | All thinking is removed and the child has its own prompt and tools (`R/context-fork.R:396-424`, `R/delegation-content-records.R:254-261`). Nothing can fail, and all reasoning is lost. **[wire]** `*-fork` |
| Delegation history replay | Read-only. Never sent |
| Fallback chats | Same prompt, turns and tools (`R/agent-requests.R:385-393`). The model changes, which is a separate rule. Thinking is **not** removed, so another provider's blocks are sent. Claude thinking would reach OpenAI as a bare `{"signature": …}` item (`ellmer/R/provider-openai.R:514-520`) |
| `$set_model()` | Model only (`R/agent.R:1548`) |
| Durable approvals | The pending call is the last thing in the history, so no block follows it. This holds even when the host edits the arguments (`R/agent-approval.R:375-386`). **[wire]** `*-approval-approve`, `*-approval-edited` |
| Jobs | No setter calls in `R/agent-job*.R`. They use ordinary runs and approvals (`R/agent-job-worker.R:450`, `:462`). The host rebuilds the agent, so a different prompt or tool list is still an edit |
| The summary request | Uses a separate chat with no history, prompt or tools (`R/agent-context.R:44-46`) |
| Notes and subagent activity cards | Never sent (`R/turn-notes.R`, `R/delegation-activity.R`) |

## 3. What each provider documents

### Claude

Sources: [prefix checks](https://platform.claude.com/docs/en/build-with-claude/preserved-thinking/prefix-checks), [change tools or instructions](https://platform.claude.com/docs/en/build-with-claude/preserved-thinking/change-tools-or-instructions), [fix a mismatch](https://platform.claude.com/docs/en/build-with-claude/preserved-thinking/fix-bound-to-a-different-conversation).

| Model | A mismatched block gives |
|---|---|
| Opus 5.6, Sonnet 5.6, Fable 5.2, Mythos 5.2 and 5.1 | 400 |
| Opus 5.5, Sonnet 5.5 (ellmer's default), Haiku 5.5, Fable 5.1 | "Possible 400". Otherwise the block reaches the model and is billed |
| Opus 5 and earlier | Not checked |

**What counts as an edit**

- "A prefix check fails if `system`, `tools`, or an earlier message changed after Claude produced a block." So a system or tools change alone is enough. One word in a tool description counts.
- Each block is compared with what was sent when it was made, not with the last request. Putting the old value back makes old blocks valid again.
- Removing the tools for one last request counts, because `tools` changed. The documented way is `tool_choice: {"type": "none"}` with `tools` left alone.
- Your own summary, or cutting old turns, makes the kept turns' thinking invalid.

**What does not count**

- `model`, `effort`, `max_tokens`, `tool_choice`, `metadata`, `thinking.display` "and other parameters". Only system, tools and messages are compared. `output_config.format` is not named, so I read it as not counting **[inference]**. It does break the cache ([structured outputs](https://platform.claude.com/docs/en/build-with-claude/structured-outputs)).
- JSON formatting, key order and `cache_control`.
- A `defer_loading: true` tool that nothing has used yet.
- Compaction at a token threshold and context editing, because the API does them.

**Dropping thinking instead of editing**

- You may leave out the oldest blocks, the newest or all of them. A gap in the middle makes later blocks invalid.
- Claude loses that reasoning, "even when there's no error" ([tool use](https://platform.claude.com/docs/en/build-with-claude/thinking/reference/tool-use)).
- While a tool call is open, sending the turn's thinking is "Required" ([thinking blocks](https://platform.claude.com/docs/en/build-with-claude/thinking/reference/blocks#send-thinking-blocks-back)). The pages do not say which error, if any, follows when all of it is missing. ellmer does this on every tool loop with Claude's defaults. **[wire]** `claude-blank`.
- ellmer leaving out an empty block does not make a gap for later requests, because the next block was made without it. It does make a gap when one response holds an empty block followed by a block with text. **[inference]**

**Ways to change things without an edit**

| Need | Name | Status | Models | Can ellmer 0.5.2 send it? |
|---|---|---|---|---|
| New instructions | `role: "system"` message in `messages` ([docs](https://platform.claude.com/docs/en/build-with-claude/mid-conversation-system-messages)) | GA | Fable 5+, Opus 4.8+, Sonnet 5.5+, Haiku 5.5 | No. ellmer drops a later system turn without a warning (`ellmer/R/provider-claude.R:771`). **[wire]** |
| An instruction for one turn | `clear_at: "next_user_message"` | Beta `mid-conversation-system-clear-at-2026-08-21` | Same | No |
| Add or remove tools | `tool_addition`, `tool_removal` | Beta `inline-tools-2026-09-15` or `mid-conversation-tool-changes-2026-07-01` | Same | No |
| No tools for one request | `tool_choice: {"type": "none"}` | GA | All | Only when the Chat is created, through `api_args`. It cannot be switched for one request |
| Clear old results | `clear_tool_uses_20250919` | Beta `context-management-2025-06-27` | See [context editing](https://platform.claude.com/docs/en/build-with-claude/context-editing) | Probably, through `api_args` and `beta_headers` **[inference]** |
| Summarize and keep recent thinking | [On-demand compaction](https://platform.claude.com/docs/en/build-with-claude/compaction-on-demand). System and tools must stay the same | Beta `compact-2026-09-04` | Models in the table above that run the check | No. A `compaction` block is an error (`ellmer/R/provider-claude.R:526-530`) |
| Accept the loss | `thinking.block_binding.prefix_mismatch_behavior: "drop_block"` | Beta `thinking-binding-controls-2026-08-01` | Models that run the check | Yes, through `api_args` and `beta_headers`. **[wire]** `claude-dropblock` |

`"drop_block"` is a stopgap. Anthropic warns that it costs output tokens and breaks the cache from the first dropped block. The header adds `input_transformations` to the response. ellmer keeps it in `last_turn()@json`, checked offline with a made-up stream.

### OpenAI

Sources: [keep the prefix unchanged](https://developers.openai.com/api/docs/guides/keep-prefix-unchanged), [reasoning](https://developers.openai.com/api/docs/guides/reasoning), [prompt caching](https://developers.openai.com/api/docs/guides/prompt-caching), [structured outputs](https://developers.openai.com/api/docs/guides/structured-outputs).

| Model | An edit gives |
|---|---|
| GPT-6.2 and later | Reasoning after the edit is removed. No error. `input_transformations` lists it as `prefix_mismatch` |
| GPT-5.6 to 6.1 | Not removed for an edit **[inference]**, because the rule is "starting with 6.2" |
| Before GPT-5.6 | By default only the current turn's reasoning is used (`turn_boundary`) |

**What counts**

- Shortening a tool result, rewriting a developer message, replacing old turns with a summary, or deleting a message.
- `tools` and `text.format`: the prefix page says that updating them can change the prefix. The reasoning page defines `prefix_mismatch` only as a change to "the history before the reasoning item". So the docs do not settle whether a tools-only change removes reasoning. This is probe O3.
- ellmer sends the system prompt as the first `input` message, with role `system`, not as `instructions`. **[wire]** So every deputy system prompt edit rewrites history. OpenAI's exemption for `instructions` on 6.2 does not apply.

**What does not count:** appending items, and `tool_choice`, which OpenAI recommends for this purpose. Reasoning kept after OpenAI's own compaction stays valid.

**Ways to change things without an edit**

| Need | Name | Models | Can ellmer 0.5.2 send it? |
|---|---|---|---|
| New instructions | Append a `developer` message | All | Nearly. A `SystemTurn` placed later in the turns is sent as a `system` message there. **[wire]** |
| An instruction for one request | Top-level `instructions`, placed after `input` | GPT-6.2+ | Only fixed at Chat creation |
| Add tools | `additional_tools` item | See [tool search](https://developers.openai.com/api/docs/guides/tools-tool-search) | No |
| Limit or turn off tools | `tool_choice`: `allowed_tools` or `"none"` | All | Only fixed at Chat creation |
| Change effort or output format | `configuration_update` item | "Supported GPT-6 and later" | No |
| Summarize | `/responses/compact`, `context_management`, `compaction_trigger` | See [compaction](https://developers.openai.com/api/docs/guides/compaction) | No. A `compaction` item is an error (`ellmer/R/provider-openai.R:374-378`) |
| Own summary | Put it at the end of the context, not before recent turns | All | Yes, as an ordinary message. deputy puts it in the system prompt instead |

ellmer also rebuilds OpenAI's output items. It drops `phase` and uses the item `id` as the `call_id` (`ellmer/R/provider-openai.R:359`, `:500-512`). If one response holds two reasoning items with a message or call between them, the second item's history may not match. **[inference]** Probe O1 checks this.

### Gemini

Sources: [thinking](https://aistudio.google.com/docs/thinking), [thought signatures](https://aistudio.google.com/docs/thought-signatures?generate-content=true), [mid-conversation instructions](https://aistudio.google.com/docs/mid-conversation-instructions), [caching](https://aistudio.google.com/docs/caching).

- **No page says that an edited prompt, tool list or earlier turn invalidates a thought signature.** The documented cost is a cache miss.
- **Interactions API**, which `chat_google_gemini()` uses: you "MUST always resend all `thought` blocks exactly as they were received". The result of not doing so is not stated.
- **`generateContent`**, which `chat_google_vertex()` uses: Gemini 3 and 4 return a 400 when the current turn's first function call in a step has no signature. Earlier turns are not checked. Gemini 2.5 does not require signatures.
- deputy's compaction and microcompaction leave the thoughts they keep unchanged. **[wire]** `gemini.R`.
- **A possible 400:** "The API validates history against each request's `tools` list, so dropping a removed tool returns HTTP 400 on later turns." This is written about `removed_tools`. It may also cover wrap-up and structured output, which send no tools while the history holds calls. This is probe G1.

| Need | Name | Status | Models | Can ellmer 0.5.2 send it? |
|---|---|---|---|---|
| New instructions, tool changes | `system_input` step with `added_tools`, `removed_tools`. Only before a user message, never in a tool loop | Preview, `v1beta`, Interactions only | Gemini 4 Carbon, Neon, Hydrogen, and Helium | No. A later system turn is dropped without a warning. **[wire]** |
| No tools for one request | `generation_config.tool_choice: "none"` | Documented | See [function calling](https://aistudio.google.com/docs/function-calling) | Only fixed at Chat creation **[inference]** |

## 4. Offline proof

I ran real deputy agents against a local server that plays both APIs. The server signs each reasoning block it returns. For every later request, a script compares what comes before each block with what was sent when the block was made. This applies the documented rule. It does not test the providers.

Model names were `claude-opus-5-6` and `gpt-6.2-sol`, with fake keys. Both providers gave the same result in every case below. `SIG-n` is the block returned for request n.

**No edit** (`*-none`): all blocks pass, in a tool loop and across runs. So deputy and ellmer add no differences of their own.

**Compaction** (`*-compact`, `$compact(keep_last = 4)` after two runs)

```
before: system = "Base prompt."
        user one | SIG-1, answer | user two | SIG-2, call | result
after:  system = "Base prompt.\n\n<!-- deputy-compaction-summary:v1 … -->\n## Previous Conversation Summary\nSUMMARY…"
        user two | SIG-2, call | result | SIG-3, answer | user three
SIG-2: mismatch (system and history)    SIG-3: mismatch (system and history)
```

**Microcompaction** (`*-micro`)

```
before: "content": "small result"
after:  "content": "[Old tool result cleared to save context.]"
SIG-1 (made the call): passes    SIG-2, SIG-3 (after the result): mismatch (history)
```

**Skill load** (`*-skill`)

```
system: "Base prompt."  ->  "Base prompt.\n\n# Skill: demo\nFollow the demo."
tools:  look            ->  look, demo_tool
SIG-1, SIG-2: mismatch (system and tools)    SIG-3 (after the load): passes
```

**Wrap-up** (`*-wrap`, `max_requests = 2`)

```
request 2, tool loop:      tools = look    SIG-1 passes
request 3, answer request: tools = none    SIG-1, SIG-2 mismatch (tools)
                           last message: "A run limit was reached, so no more tools are available. …"
request 4, next run:       tools = look    SIG-1, SIG-2 pass    SIG-3 (the wrap-up answer): mismatch (tools)
```

With an offloaded result (`*-wrap-big`), the first result also grows from about 4,600 to 12,000 characters for the answer request, then shrinks back.

**Claude's default display** (`claude-blank`): the open tool round is sent as `user | tool_use | tool_result`. The signed block is missing.

The scripts are in `scripts/`: `common.R`, `main.R`, `more.R`, `extra.R`, `extra2.R`, `extra3.R`, `gemini.R`, `ellmer.R` and `diff.R`. Each takes under 15 seconds. The captured bodies are in a `history-edits` folder in the temporary directory.

## 5. Probe plan

**Method.** Record one short history per provider through deputy: a tool round, then a second question that needs thought. Save it with `$snapshot_session()`. For each probe, restore it into a new agent, make one edit, and send one request. Read `last_turn()@json$input_transformations`.

- Claude chats use `thinking = list(type = "adaptive", display = "summarized")` and the `thinking-binding-controls-2026-08-01` header. The header alone only adds the report.
- OpenAI chats set `reasoning_effort`, which makes ellmer ask for a visible summary.
- C4, C5, C6, O4 and G1 need a tool call that is still open. deputy restores sessions only between runs, so put those turns in a plain ellmer Chat and send the result from there.
- Cap replies that record a history at 4,000 output tokens and the rest at 1,024.
- A tool round makes thinking likely, not certain. If the recorded history holds no signed block, record it again before going on.

### Claude Opus 5.6

| # | Setup | Expected | What another result means | Calls |
|---|---|---|---|---|
| C1 | Record the history, no edit | Empty report | ellmer or deputy alters blocks. Fix that first | 3 |
| C2 | Compact, then continue. Once with the setting unset, once with `drop_block` | 400, then success with every kept block listed | Success when unset: the docs do not match this account, and the risk is lost quality, not failure | 2 |
| C3 | New history at Claude's default display: an open tool round, then compact and continue | Success, empty report | A 400 in the tool round: ellmer's default Claude tool loop is broken now. A 400 after compaction: hidden thinking gives no protection | 3 |
| C4 | Wrap-up as deputy does it, setting unset. Then the same with tools kept and `tool_choice` none | 400, then success with an empty report | If `tool_choice` none also fails, wrap-up needs another design | 2 |
| C5 | Wrap-up with `drop_block`, then one more run with the tools back | The second report lists only the wrap-up answer's thinking | More blocks listed: undoing an edit does not restore old blocks | 2 |
| C6 | Add the reader tool in an open tool round, `drop_block` | Success, the open round's block listed | A 400: `drop_block` cannot rescue an open tool round | 1 |
| C7 | Add one line to the system prompt only, `drop_block` | Every block listed | None listed: hook context and lead registration are safe | 1 |
| C8 | Microcompact, `drop_block` | Only blocks after the cleared result listed | All listed: clearing costs more than documented | 1 |
| C9 | Add `output_config.format`, keep the tools, setting unset. Needs a hand-built body | Success, empty report | A 400: structured output is an edit even with the tools kept | 1 |

### Claude Haiku 5.5

| # | Setup | Expected | What it tells us | Calls |
|---|---|---|---|---|
| H1 | Record two turns, then change the system prompt, setting unset | 400, or success with `thinking_mismatch_allowed` | Which of the two "possible 400" results this account gets. Anthropic says it promises nothing about later requests | 3 |

### GPT-6.2 Sol

| # | Setup | Expected | What another result means | Calls |
|---|---|---|---|---|
| O1 | Record the history, no edit | Empty report | ellmer's rebuilt items (`phase`, `call_id`) already cost reasoning | 3 |
| O2 | Compact, then continue | Kept items listed as `prefix_mismatch` | None listed: compaction is safe here | 1 |
| O3 | Add one tool, nothing else | Open. Listed, or empty | Empty: the reader, routes and wrap-up are safe on OpenAI | 1 |
| O4 | Wrap-up without tools. Then with tools kept and `tool_choice` none | Same as O3, then empty | If `tool_choice` none removes items too, wrap-up always costs reasoning | 2 |
| O5 | Change the system prompt only | All listed | None listed: the first message is not compared | 1 |
| O6 | Microcompact | Only items after the result listed | All listed: clearing costs more than documented | 1 |
| O7 | Add `text.format`, keep the tools. Needs a hand-built body | Open. Listed, or empty | Listed: structured output costs reasoning even with the tools kept | 1 |
| O8 | Append a later `SystemTurn` | Empty | Listed: ellmer has no safe way to add instructions | 1 |
| O9 | No `reasoning_effort`, so no visible summary. Record two calls, compact, continue | Same as O2 | A difference: visibility matters on OpenAI | 3 |

### Gemini 4 Neon

| # | Setup | Expected | What it tells us | Calls |
|---|---|---|---|---|
| G1 | A tool call, then the result with no tools. If that fails, send it again with tools | Open | A 400: wrap-up and structured output fail on Gemini after any tool call | 2-3 |
| G2 | A second turn, then compact and continue | Success | A 400: Gemini checks more than it documents. Success does not prove the thoughts were used, because Gemini reports nothing | 2 |

### Cost

Prices per million tokens, input and output: Opus 5.6 $4 and $20, Haiku 5.5 $0.10 and $0.50 ([Claude pricing](https://platform.claude.com/docs/en/about-claude/pricing)). GPT-6.2 Sol $2 and $10 ([OpenAI pricing](https://developers.openai.com/api/docs/pricing)). Gemini 4 Neon $3 and $15 ([Gemini pricing](https://aistudio.google.com/docs/pricing)).

| Provider | Calls | Input tokens | Output tokens | Likely cost | If every reply hits its cap |
|---|---|---|---|---|---|
| Opus 5.6 | 16 | 32,000 | 14,400 | $0.42 | $0.82 |
| Haiku 5.5 | 3 | 5,000 | 4,000 | under $0.01 | $0.01 |
| GPT-6.2 Sol | 14 | 28,000 | 12,100 | $0.18 | $0.38 |
| Gemini 4 Neon | 5 | 10,000 | 5,000 | $0.11 | $0.21 |
| **Total** | **38** | | | **about $0.72** | **about $1.42** |

Token counts are my estimates, at about 2,000 input tokens a call for the likely cost and 3,000 for the cap. I counted refused requests as if they were billed.

**If only a few can run:** C1, C2, C3, C4, O1, O2, O3 and G1. That is 17 or 18 calls and about $0.45. It covers everything [ticket 318](https://github.com/JamesHWade/deputy/issues/318) requires except compaction without a visible summary on GPT-6.2 Sol. Add O9 for that, about $0.05.

## 6. What I could not confirm

- **No provider behavior was tested.** Everything about Claude, OpenAI and Gemini comes from their pages.
- **Claude:** what happens when all thinking is missing from an open tool round. The docs say "Required" in one place and "even when there's no error" in another (C3).
- **Claude:** whether `output_config.format` counts as an edit. No page names it (C9).
- **OpenAI:** whether changing only `tools` or `text.format` removes reasoning (O3, O7).
- **OpenAI:** whether ellmer's rebuilt output items cause a mismatch (O1).
- **Gemini:** whether an edit affects how thoughts are used, and whether a request without tools fails after a tool call (G1).
- **Context editing through ellmer on Claude.** The request fields can be set. I did not check that ellmer handles the response.
- **`$load_mcp()` with a real server.** I read the code but did not run it.
- **Vertex.** I read the rules for `generateContent` but built no Vertex request bodies.
- **Whether a refused request is billed.** I found no page that says.
