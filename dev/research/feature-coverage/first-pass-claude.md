# Claude models and Messages API for agent-runtime maintainers (checked 2026-12-23)

Paths starting with `/` are under `https://platform.claude.com/docs/en`. Tags: **[M]** model behavior, **[P]** request parameter or header, **[T]** response type or field. Everything was read on the live page unless marked unconfirmed.

**Changes most likely to break a client library**
- Editing earlier turns, `system` or `tools` now returns 400 on the newest models (topic 2).
- Forced `tool_choice` returns 400 on the newest models (topic 3).
- API version `2026-10-21` rejects sampling parameters on every model (topic 2).
- There is a new stop reason, `schema_enforcement_failed` (topic 6).

## 1. Models
Sources: /models/overview, /about-claude/pricing, /about-claude/model-deprecations

All four rows have 1M context and 128K max output. Prices are USD per MTok.

| ID | In / out | Cache write 5m / 1h | Cache read | Default effort |
|---|---|---|---|---|
| `claude-fable-5-2` | 8 / 40 | 10 / 16 | 0.20 | high |
| `claude-opus-5-6` (Dec 21) | 4 / 20 | 5 / 8 | 0.20 | medium |
| `claude-sonnet-5-6` (Dec 21) | 2 / 10 | 2.50 / 4 | 0.10 | medium |
| `claude-haiku-5-5`, prompt ≤100K | 0.10 / 0.50 | 0.125 / 0.20 | 0.01 | medium |
| `claude-haiku-5-5`, prompt >100K | 0.50 / 2.50 | 0.625 / 1 | 0.05 | medium |

- **Still active:** Fable 5.1 and 5; Opus 5.5, 5, 4.8, 4.7 and 4.6; Sonnet 5.5, 5 and 4.6; Haiku 4.5 (200K context, 64K output).
- **Deprecated:** `claude-opus-4-5-20251101` retires 2027-01-22.
- **Retired:** Sonnet 4.5 (2026-11-30), Opus 4.1, Opus 4 and Sonnet 4. Retired models return 404.
- **Data retention:** Opus 5.6 requires 30-day retention unless the organization is eligible for ZDR (/release-notes/overview).

## 2. Thinking
Sources: /build-with-claude/thinking/reference/configuration, /build-with-claude/effort, /build-with-claude/preserved-thinking/prefix-checks

| Item | Status |
|---|---|
| **[P]** `thinking:{type:"adaptive"}` | GA. It is the default when omitted on 5.x, but off when omitted on Opus 4.8 and earlier and Sonnet 4.6. |
| **[P]** `{type:"enabled",budget_tokens}` | 400 on 4.7+. Deprecated on 4.6. The only mode on Opus 4.5 and Haiku 4.5. |
| **[P]** `{type:"disabled"}` | 400 on Fable 5.x, Opus 5.6/5.5 and Sonnet 5.6/5.5. Allowed at `high` or lower on Opus 5 and Haiku 5.5. |
| **[P]** `output_config.effort` | GA: `low`, `medium`, `high`, `xhigh`, `max`. No `xhigh` on 4.6. "Effort is a behavioral signal, not a strict token budget." |
| **[P]** Per-message effort | Beta `mid-conversation-output-config-2026-07-01`. Keeps the cache (/build-with-claude/effort-per-message). |
| **[P]** `thinking.display` | `omitted` (default on 4.7+) or `summarized`. Beta: `updates` (`thinking-display-updates-2026-08-18`), `titles` (`thinking-display-titles-2026-12-01`). |
| **[M]** Interleaved thinking | Automatic with adaptive on 4.6+, no header (/build-with-claude/thinking/interleaved). |
| **[T]** `thinking`, `redacted_thinking` | Stream deltas are `thinking_delta` and `signature_delta`. |

- **[M] Progress notes.** On Fable 5.x, Opus 5.5/5.6 and Sonnet 5.5/5.6, longer text between tool calls arrives as `thinking` blocks, empty by default. A text-only client looks silent (/build-with-claude/thinking/progress-updates).
- **Returning blocks.** Within a tool loop, return every block unchanged and in order, including empty ones; otherwise 400. Current models keep earlier thinking and bill it as input. Only Haiku 4.5 strips it (/build-with-claude/thinking/reference/context-and-caching).
- **Editing history.** Changing `system`, `tools` or any earlier message invalidates later thinking blocks.
  - Always 400 on Fable 5.2, Opus 5.6 and Sonnet 5.6. Possibly 400 on Fable 5.1, Opus 5.5, Sonnet 5.5 and Haiku 5.5.
  - Client-side truncation, or clearing old tool results, counts as an edit. Server-side compaction and context editing do not.
  - Changing effort, `max_tokens` or cache markers does not count.
  - "Put every update in a new message at the end, and leave it there."
  - Beta control: `thinking.block_binding.prefix_mismatch_behavior: "error"|"drop_block"`, with response field `input_transformations` (header `thinking-binding-controls-2026-08-01`).
  - Advice to libraries: "Don't hide the 400 error" (/build-with-claude/preserved-thinking/change-tools-or-instructions).
- **Model switching.** Blocks the new model cannot read are dropped, unbilled. No earlier model reads Opus 5.6's blocks.
- **Sampling.** On version `2026-10-21`, `temperature`, `top_p` and `top_k` return 400 on every model. On `2023-06-01`, 4.7+ models reject non-default values (/api/migration-2026-10-21).
- **Prefill.** A final `assistant` message is rejected on 4.6+.

## 3. Tool use
Sources are under /agents-and-tools/tool-use/

| Feature | Status and names |
|---|---|
| Parallel calls **[M]** | On by default. Return all results in one user message, before any text. Turn off with `tool_choice.disable_parallel_tool_use` (parallel-tool-use). |
| Strict **[P]** | GA, `strict: true` (strict-tool-use). |
| Eager streaming **[P]** | GA, per-tool `eager_input_streaming: true`. Input may be invalid JSON (fine-grained-tool-streaming). |
| Tool search **[P/T]** | GA, 4.5+. `tool_search_tool_regex_20251119` or `tool_search_tool_bm25_20251119`, plus `defer_loading: true`. Returns `tool_reference` blocks and keeps the cache. Tool choice degrades "once you exceed 30–50 available tools" (tool-search-tool). |
| Programmatic calling **[P/T]** | GA. `allowed_callers: ["code_execution_20260120"]`, response field `tool_use.caller`. Replies must contain only `tool_result` blocks (programmatic-tool-calling). |
| Examples **[P]** | GA, `input_examples` (define-tools). |
| Async tools **[P]** | GA since Dec 9, on Opus 4.8+, Sonnet 5+, Haiku 5.5 and Fable 5+. Send `tool_result` with `status:"running"`, then the final result later. `end_turn` can arrive while a call is still running (async-tools). |
| Tool results **[P]** | `text`, `image`, `document`, `search_result` and `tool_reference` blocks; `is_error` (handle-tool-calls). |
| Forced `tool_choice` **[P]** | `any` and `tool` return 400 on Fable 5.1/5.2, Opus 5.5/5.6 and Sonnet 5.5/5.6. Also 400 with `budget_tokens` thinking (define-tools). |

## 4. Server-side and Anthropic-defined tools
Sources: /agents-and-tools/tool-use/tool-reference, /agents-and-tools/tool-use/server-tools

| Tool | Type string | Status |
|---|---|---|
| Web search, web fetch | `web_search_20260318`, `web_fetch_20260318` | GA |
| Code execution | `code_execution_20260521` | GA |
| Memory (you execute it) | `memory_20250818` | GA |
| Computer use (you execute it) | `computer_toolset_20260801` | GA. Older `computer_*` types are beta and rejected by newer models. |
| MCP connector | `mcp_servers` + `mcp_toolset` | Beta `mcp-client-2026-11-21`. HTTP servers only. Returns `mcp_tool_use` and `mcp_tool_result` (/agents-and-tools/mcp-connector). |
| Advisor | `advisor_20260301` | Beta `advisor-tool-2026-03-01` (/agents-and-tools/tool-use/advisor-tool) |

- **`pause_turn` [T].** The server loop hit its iteration limit (default 10). Append the assistant content unchanged, resend the same `tools`, add no user message, and return the `container` ID.
- **Mixed server and client calls** stop with `tool_use`. Reply with only `tool_result` blocks; the server result comes in the next response.
- **Server tool errors** arrive inside the result block with HTTP 200, not as `is_error`.

## 5. Context management

| Feature | Status and rules |
|---|---|
| Prompt caching **[P]** | GA. Prefix order is tools, system, messages. Up to 4 breakpoints with a 20-block lookback. Top-level `cache_control` gives automatic caching. TTL is 5m or 1h, counted from request start. Minimum is 512 tokens on 5.x (Sonnet 5: 1,024) and up to 4,096 on older models. Tool-definition changes invalidate everything; `tool_choice`, thinking and top-level effort changes invalidate at least messages (/build-with-claude/prompt-caching). |
| Cache diagnostics **[P]** | GA, `diagnostics:{previous_message_id}` (/build-with-claude/cache-diagnostics). |
| Compaction, on demand **[P/T]** | Beta `compact-2026-09-04`, `compaction:{type:"summarize"}`. Returns a `compaction` block and stop reason `compaction`. "Use on-demand compaction wherever it is available" (/build-with-claude/compaction). |
| Compaction, threshold **[P]** | Beta `compact-2026-01-12`, edit `compact_20260112`. Trigger defaults to 150K, minimum 50K (/build-with-claude/compaction-threshold). |
| Context editing **[P]** | Beta `context-management-2025-06-27`: `clear_tool_uses_20250919`, `clear_thinking_20251015`. Clearing breaks the cache from that point (/build-with-claude/context-editing). |
| Context awareness **[M]** | Only Sonnet 4.5 and Haiku 4.5. "No other model receives these tags" (/build-with-claude/context-windows). |
| Task budgets **[P]** | Beta `task-budgets-2026-03-13`, `output_config.task_budget`, minimum 20,000 tokens. "soft hint, not a hard cap" (/build-with-claude/task-budgets). |
| Token counting | GA endpoint; an estimate. Rejects most server tools (/build-with-claude/token-counting). |
| Resumable Messages **[P]** | Beta `resumption-2026-10-08`, launched Dec 22 (/build-with-claude/resumption). |

On Opus 5.6, give compaction `max_tokens` of at least 16,000, or 64,000 at `xhigh`/`max` (https://claude.dev/blog/getting-the-most-out-of-opus-5-6/).

## 6. Stop reasons and refusals
Source: /build-with-claude/handling-stop-reasons

- **GA [T]:** `end_turn`, `max_tokens`, `stop_sequence`, `tool_use`, `pause_turn`, `refusal`, `model_context_window_exceeded`, `schema_enforcement_failed`.
- **Beta [T]:** `compaction`, `server_timeout`.
- **`schema_enforcement_failed`:** models later than 5.5. "Discard the response, and don't run its tool calls."
- **`refusal`:** HTTP 200 with `stop_details.category`: `cyber`, `bio`, `cryptanalysis`, `frontier_llm`, `reasoning_extraction`, `general_harms` or null (/build-with-claude/refusals-and-fallback).
- **Fallback [P]:** beta `server-side-fallback-2026-07-01`, `fallbacks: "default"` or up to 3 models. Returns a `fallback` block and `usage.iterations`. It does not cover rate limits or overload. Haiku 5.5 has no permitted fallback.
- "Cover every request path: Retry handlers, background workers, subagents, and model calls inside your tools each need their own fallback" (same page).

## 7. Mid-conversation instructions
Source: /build-with-claude/mid-conversation-system-messages

- **[P]** `{"role":"system"}` inside `messages`: GA, no header. Works on Fable 5+, Opus 4.8+, Sonnet 5.5+ and Haiku 5.5. **Not** Sonnet 5 or Opus 4.7. It must follow a user message (or an assistant turn ending in server-tool use).
- **[P]** Turn-scoped: `clear_at:"next_user_message"`, beta `mid-conversation-system-clear-at-2026-08-21`.
- **[P]** Tool changes: `tool_addition` and `tool_removal` blocks, beta `inline-tools-2026-09-15` or `mid-conversation-tool-changes-2026-07-01`.
- Keep third-party content in `tool_result`. Word messages as facts: "State what changed."

## 8. Harness guidance

The best single source is "Unhobbling agent harnesses" (Dec 8, 2026), cited as **UAH**: https://claude.dev/blog/unhobbling-agent-harnesses/. Its cost figures come from Anthropic's own toy support-desk benchmark.

**Remove or simplify**

| What | Key sentence | Source |
|---|---|---|
| Any stale scaffolding | "every component in a harness encodes an assumption about what the model can't do on its own" | https://www.anthropic.com/engineering/harness-design-long-running-apps |
| Context resets | "The resets had become dead weight." (Opus 4.5 vs Sonnet 4.5) | https://www.anthropic.com/engineering/managed-agents |
| Forced status updates | "If you force status messages on a schedule, such as after every three tool calls, prompt for progress updates instead." | /models/opus-5-6/migration-guide |
| Verification nagging | "Claude Opus 5 verifies its own work without being told to… The same applies to legacy harness scaffolding that adds separate verification steps." | /build-with-claude/prompt-engineering/prompting-claude-opus-5 |
| Per-call reviewers | "a reviewer that checks every tool call raised cost per ticket by ~89% and didn't improve accuracy" | UAH |
| "MUST use" language | "The fix is to soften any aggressive language." | /build-with-claude/prompt-engineering/claude-prompting-best-practices |
| Emphasis words | "Boosters are now a secondary, uncalibrated effort signal." | UAH |
| Over-prescriptive skills | "Skills developed for prior models are often too prescriptive for Claude Fable 5 and can degrade output quality." | /build-with-claude/prompt-engineering/prompting-claude-fable-5 |
| Forced delegation | "Avoid mandatory delegation." (raised cost ~55%) | UAH |
| History rewriting | "Apart from compaction and context editing, keep the history append-only" | /build-with-claude/prompt-engineering/prompting-claude-fable-5-2 |

**Add**

| What | Key sentence | Source |
|---|---|---|
| Effort first | "If work looks shallow, try higher effort before adding instructions." | UAH |
| Final check | "Run checks on finished work against clear completion criteria." | UAH |
| Delegation guidance | "Tell Claude when sub-agent delegation is worthwhile." | UAH |
| Non-blocking subagents | "Have the tool that starts a subagent return immediately." | /build-with-claude/prompt-engineering/prompting-claude-fable-5-1 |
| Unfinished background work | "wait for it to finish and return its output to the model as the next user message" | /build-with-claude/prompt-engineering/prompting-claude-opus-5-5 |
| Resource signals | "Show Claude the real time and token limits it should plan around." | UAH |
| Enforcement in code | "A prompt isn't a guarantee, so if a rule must always hold, also enforce it in your application." | /build-with-claude/prompt-engineering/prompting-claude-opus-5-6 |
| Context engineering | "finding the smallest possible set of high-signal tokens" | https://www.anthropic.com/engineering/effective-context-engineering-for-ai-agents |
| Long-run state | Commit to git and "write summaries of its progress in a progress file" (Nov 2025, Opus 4.5 era) | https://www.anthropic.com/engineering/effective-harnesses-for-long-running-agents |
| Tool design | "Provide extremely detailed descriptions."; "Consolidate related operations into fewer tools." | /agents-and-tools/tool-use/define-tools |

**Where Anthropic's own guidance conflicts**
- **Budget countdowns.** The Fable 5 guide says "Avoid surfacing explicit context-budget counts where possible." UAH says to show real limits, but shows that an undersized one makes Claude stop early.
- **Verification.** Opus 5 guidance removes it. The Fable 5 guide says fresh-context verifier subagents "tend to outperform self-critique."
- **Tool examples.** `input_examples` is a supported feature, yet a July 2026 post says "giving examples actually constrains them to a certain exploration space" (https://claude.dev/blog/the-new-rules-of-context-engineering-for-claude-5-generation-models/).
- **Tool breadth.** UAH prefers general tools such as shell or SQL, but adds "Keep narrow tools that enforce a boundary."

## Unconfirmed or not checked
- Effort levels on Opus 4.5 (`low` to `high` only) come from a bundled reference, not a live page: **unconfirmed**.
- I read documentation only and sent no API requests, so the 400 behaviors are as documented, not tested.
- Bedrock, Google Cloud and Foundry differ on many betas. I did not check each one.
- I did not check which of these features any particular client library exposes.