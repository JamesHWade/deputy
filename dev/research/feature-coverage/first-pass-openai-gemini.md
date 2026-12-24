**OpenAI and Gemini for agent-runtime maintainers, checked 2026-12-23 against primary docs**

Both model names are confirmed current: `gpt-6.2-sol` and `gemini-4-neon`.

Tags: [M] model behavior, [P] request parameter or API rule, [R] response content or type.
URL prefixes: **O** = `https://developers.openai.com/api/docs` (platform.openai.com/docs redirects there). **G** = `https://aistudio.google.com/docs` (ai.google.dev/gemini-api/docs redirects there).

## Most consequential changes
1. GPT-6.2+ drops reasoning items when earlier history is edited (O/guides/latest-model/gpt-6.2-astra).
2. GPT-6.2+ places top-level `instructions` after `input` and never caches them (O/guides/prompt-caching).
3. Tool calling on GPT-6.2 Sol and Astra requires the Responses API (O/guides/latest-model/gpt-6.2-astra).
4. From Jan 12, 2027, Gemini 4 cache writes cost 1.25x input, with a per-request opt-out (G/caching#gemini-4-caching-pricing-changes).
5. New stop signals: OpenAI `steered` and `reasoning_deadline_exceeded`; Gemini `CONTINUATION` and `requires_continuation`.

## 1. Models

**OpenAI.** All rows: 1,050,000 context, 922,000 max input, 128,000 max output. Above 272K input tokens, the whole request costs 2x input and cache, 1.5x output. (O/models, O/pricing)

| ID | $/Mtok in / cached / out |
|---|---|
| `gpt-6.3-astra` (flagship, Dec 11) | 8 / 0.40 / 40 |
| `gpt-6.2-sol` (Nov 17) | 2 / 0.10 / 10 |
| `gpt-6.2-astra` | 8 / 0.40 / 40 |
| `gpt-6.1-terra` | 1 / 0.05 / 5 |
| `gpt-6-luna` | 0.10 / 0.01 / 0.50 |
| `gpt-5.6-sol` (alias `gpt-5.6`) | 5 / 0.50 / 30 |
| `gpt-5.6-terra` | 2 / 0.20 / 12 |
| `gpt-5.6-luna` | 0.20 / 0.02 / 1.20 |

Shutdowns (O/deprecations):
- Gone since Dec 11, 2026: `gpt-5`, `-mini`, `-nano`, `-pro`, `o3`.
- Jan 14, 2027: `gpt-4o`, `gpt-4.1` and their minis.
- Apr 1, 2027: `gpt-5.1`, `gpt-5.3-codex`, `gpt-5.4-nano`.
- No 5.6 or 6.x text model is listed.

**Gemini.** Gemini 4 has one shared 1,048,576-token window for input, thinking and output. Output is 65,536 per request, more with long decode. (G/models/gemini-4-neon, G/pricing)

| ID | Status | $/Mtok in / cached / out |
|---|---|---|
| `gemini-4-neon` | GA Nov 18, paid tier only | 3 / 0.15 / 15 |
| `gemini-4-carbon` | GA Nov 10, paid tier only | 4 / 0.20 / 20 |
| `gemini-helium` | GA Dec 18 | 1.50 / 0.075 / 7.50 |
| `gemini-4-hydrogen` | GA Nov 12 | 1.50 / 0.075 / 7.50 |

- I found no long-context price step for Gemini 4. `gemini-3.1-pro-preview` has one at 200K: $2 to $4 in, $12 to $18 out (G/pricing).
- Silent rerouting instead of errors: `gemini-4-argon` to Carbon, `gemini-2.5-pro` to `gemini-3.8-flash`, `gemini-2.5-flash` to `gemini-3.5-flash-lite` (G/deprecations).

## 2. Reasoning

**OpenAI** (O/guides/reasoning unless noted)
- [P] `reasoning.effort`: `none|minimal|low|medium|high|xhigh|max`, varying by model; documented default `medium`. 6.2 Sol rejects `none` (O/models/gpt-6.2-sol). 6.3 Astra takes `low` to `max`.
- [P] `reasoning.mode: standard|pro` (not 6.3 Astra); `reasoning.context: auto|current_turn|all_turns`.
- [P] `reasoning.summary` is opt-in. [R] It returns `summary_text` entries inside the `reasoning` item.
- [R] With `store:false`, reasoning items carry `encrypted_content` by default. Replay them in order with their function calls and outputs, or use `previous_response_id`.
- [P] What breaks on edits: "Starting with GPT-6.2, the Responses API drops reasoning items after mid-conversation edits to the conversation history (prefix edits), certain model changes (including downgrades), or changes to the end user or organization." (O/guides/latest-model/gpt-6.2-astra)
  - This is not an error. [R] It is reported in `input_transformations`, with reason `prefix_mismatch`, `model_mismatch`, `end_user_mismatch`, `organization_mismatch` or `turn_boundary` (https://developers.openai.com/api/reference/resources/responses/methods/create).
- [P] A `configuration_update` input item changes effort or `text.format` mid-conversation without breaking the prefix (GPT-6+) (O/guides/keep-prefix-unchanged).
- [P] With reasoning on, omit `temperature`, `top_p`, `top_logprobs` (O/guides/latest-model/gpt-6-astra).

**Gemini**
- [P] `thinking_level`: Neon and Hydrogen `low|medium|high|xhigh`, default `high`; Carbon `low|medium|high`, default `medium`; Helium adds `minimal`. Thinking can't be turned off on Gemini 4. `thinking_budget` is deprecated; sending both returns 400 (G/thinking).
- [P] Signatures, `generateContent`: return `thoughtSignature` in the same part. A signature missing from the current turn's first function call of each step returns 400; earlier turns aren't validated. Interleaving parallel calls and responses (FC1, FR1, FC2, FR2) also returns 400. For foreign history, `"skip_thought_signature_validator"` is an accepted dummy (G/thought-signatures?generate-content=true).
- [R] Streaming: a signature can arrive in an empty text part, so read to the finish reason (same page).
- [P] Interactions API, stateless: replay all steps unchanged, including `thought` steps (G/thinking).
- [P] `temperature`, `top_p`, `top_k` are deprecated: in-range values are ignored, out-of-range return 400 (G/whats-new-gemini-4-neon). Ending a request on a prefilled `model` turn returns 400 (G/whats-new-gemini-3.6).

## 3. Tool use

**OpenAI** (O/guides/function-calling unless noted)
- [P] `parallel_tool_calls` (false means at most one). `strict` needs `additionalProperties:false` and all fields required. When omitted, Responses normalizes to strict where it can.
- [P] `type:"custom"` freeform tools with optional `lark` or `regex` grammar. [R] `custom_tool_call`.
- [P] `tool_choice` type `allowed_tools` narrows tools while keeping the cached list.
- [P] Tool search (gpt-5.4+): `tool_search` plus `defer_loading:true`, run by the server or client (O/guides/tools-tool-search).
- [P] Programmatic tool calling: `programmatic_tool_calling`, with per-tool `allowed_callers`. [R] `program` and `program_output` items, and `caller` on function calls. The docs advise direct calls for writes and approvals (O/guides/tools-programmatic-tool-calling).
- [P] `async:true` on function and custom tools, GPT-6 Astra and later (O/guides/async-tool-calling).
- [P] `function_call_output.output` accepts image and file objects.
- [R] Assistant messages carry `phase: "commentary"|"final_answer"`. Preserve it on replay: "Missing or dropped `phase` can cause preambles to be treated as final answers" (O/guides/reasoning).
- [P] Hosted subagents, beta: `multi_agent.enabled`, header `OpenAI-Beta: responses_multi_agent=v1` (O/guides/responses-multi-agent).

**Gemini**
- [P] Parallel and sequential calls. Tool choice `auto|any|none|validated`. Keep about 10–20 tools active (G/function-calling).
- [P] Tool retrieval, preview: `defer_loading` plus `{"type":"tool_search"}`, Interactions `v1beta` only (G/tool-retrieval).
- [P] Mid-conversation changes, preview: a `system_input` step with `added_tools` and `removed_tools` (G/mid-conversation-instructions).
- [P] Function results can hold images, documents, audio and video on Gemini 3+ (G/function-calling).
- Not found in the pages read: a phase marker, freeform tools, programmatic tool calling.

## 4. Hosted tools

**OpenAI.** 6.2 Sol supports web search, file search, code interpreter, hosted shell, apply_patch, skills, computer use, MCP, tool search and image generation (O/models/gpt-6.2-sol).
- [R] `shell_call`: hosted container (no network by default) or `environment.type:"local"` (O/guides/tools-shell).
- [R] `apply_patch_call` carries V4A diffs that your code applies (O/guides/tools-apply-patch).
- [P] MCP: `require_approval`, `allowed_tools`, `defer_loading` (O/guides/tools-connectors-mcp).
- [P] `max_tool_calls` limits built-in tools only (API reference above).

**Gemini.** `google_search`, `url_context`, `code_execution`, `file_search`, `computer_use`, `google_maps`, and `mcp_server` (Streamable HTTP only) (G/function-calling, G/google-search).
- Combining built-ins with function calling is **preview** on Gemini 3 and 4 (G/tool-combination). Interactions supports it directly. `generateContent` needs `include_server_side_tool_invocations:true` and `VALIDATED` mode; `AUTO` isn't supported. Return every tool part with its `id` and signature (G/tool-combination?generate-content=true).

## 5. Context management

**OpenAI**
- Caching is automatic from 1,024 tokens. On GPT-5.6+: [P] `prompt_cache_options` (`mode: implicit|explicit`, `ttl: "30m"|"12h"`, `prewarm`) and `prompt_cache_breakpoint`. Writes cost 1.25x (30m) or 2.5x (12h). `prompt_cache_key` is optional on 5.6+. `prompt_cache_retention` applies only to 5.5 and older. Invalidators: model, tools, `parallel_tool_calls`, `text.format`, effort, verbosity, compaction (O/guides/prompt-caching).
- Compaction: [P] `context_management:[{type:"compaction",compact_threshold:N}]`; a `compaction_trigger` item; or `POST /responses/compact`. [R] An encrypted `compaction` item, to be treated as opaque (O/guides/compaction).
- [P] `truncation: auto|disabled`, default `disabled`, which returns 400 on overflow (API reference above).
- Token counting: `POST /v1/responses/input_tokens` (O/guides/token-counting).
- Background: `background:true`, with cheaper `2h` and `8h` completion windows in beta (O/guides/background).
- WebSocket: connection-local state works with `store=false`; "up to roughly 40% faster" with 20+ tool calls (O/guides/websocket-mode). `response.steer` redirects a running turn, GPT-6 family only (O/guides/steering).

**Gemini**
- Gemini 4 has implicit caching only: 4,096-token minimum, 95% read discount. Invalidators include `thinking_level`, tool changes and stripped signatures. Opt out of the coming write charge with `cache_control:{"mode":"off"}` on every turn (G/caching).
- Interactions API is GA and recommended; `generateContent` is "legacy" but supported. `store` defaults to true (55 days paid, 1 day free). `store=false` rules out `previous_interaction_id` and background. Resend `tools` and `system_instruction` every turn (G/interactions-overview).
- For compaction triggers, use `usage.initial_input_tokens`; `total_input_tokens` sums across hops (G/long-decode).
- Token counting is `count_tokens` on the `generateContent` side only (G/tokens).
- I found no compaction endpoint for models. Only the managed Antigravity agent auto-compacts, at about 135K tokens (G/antigravity-agent).

## 6. Finish reasons and refusals

**OpenAI** (API reference above)
- [R] `status`: `completed`, `failed`, `in_progress`, `cancelled`, `queued`, `incomplete`.
- [R] `incomplete_details.reason`: `max_output_tokens`, `max_messages`, `content_filter`, `steered`, `reasoning_deadline_exceeded`.
- [R] Refusal: an output content part of `type:"refusal"`, not a status.
- [R] Error code `misalignment_policy_violation`: HTTP 403, or an error mid-stream. Docs say stop dispatching actions and don't retry automatically. Chat Completions isn't covered (O/guides/safety-checks/misalignment-monitoring).

**Gemini**
- [R] `finishReason` (https://aistudio.google.com/api-reference/generate-content/generate-content): `FINISH_REASON_UNSPECIFIED`, `STOP`, `MAX_TOKENS`, `SAFETY`, `RECITATION`, `LANGUAGE`, `OTHER`, `BLOCKLIST`, `PROHIBITED_CONTENT`, `SPII`, `MALFORMED_FUNCTION_CALL`, `IMAGE_SAFETY`, `IMAGE_PROHIBITED_CONTENT`, `IMAGE_OTHER`, `NO_IMAGE`, `IMAGE_RECITATION`, `UNEXPECTED_TOOL_CALL`, `TOO_MANY_TOOL_CALLS`, `MISSING_THOUGHT_SIGNATURE`, `MALFORMED_RESPONSE`, `ESCALATION`, `PUP_LIMITED_DISABLED`, `CONTINUATION`.
- [R] Prompt blocks appear separately as `blockReason`: `SAFETY`, `OTHER`, `BLOCKLIST`, `PROHIBITED_CONTENT`, `IMAGE_SAFETY` (same page).
- [R] Interactions `status`: `in_progress`, `requires_action`, `completed`, `failed`, `cancelled`, `incomplete`, `requires_continuation` (G/interactions-overview, G/long-decode). Tool failures are lowercase error codes such as `malformed_function_call` and `malformed_tool_call` (G/api-errors).

## 7. Harness guidance

**OpenAI: remove**
- "configurations with leaner system prompts improved evaluation scores by roughly 10–15% while reducing total tokens by 41–66%" (internal coding evals) (O/guides/prompt-guidance-gpt-5p6)
- Repeating "ask first" or "wait for approval" "can cause unnecessary approval requests for safe, expected actions" (same page).
- "Previous models needed encouragement to run tests and check their work. GPT-6 Astra does that on its own, so the same instructions can lead to unnecessary testing." (https://developers.openai.com/blog/rethinking-skills-and-prompts-for-gpt-6-astra)

**OpenAI: add**
- Persistence: "Avoid stopping to end the turn while the task is incomplete or if there is an authorized next step you can take" (O/guides/latest-model/gpt-6.2-astra)
- Preambles: "a short visible preamble before the first tool call, then sparse outcome-based updates at major phase changes" (prompt-guidance-gpt-5p6)
- Effort: "Start with `medium` for a new integration." (gpt-6.2-astra guide)
- Subagents: "The model may delegate less often than desired for your workflow. Specify when and how much it should use subagents" (O/guides/latest-model/gpt-6-astra)
- Compaction: "Compact after major milestones rather than every turn." (prompt-guidance-gpt-5p6). Custom compaction: put the compacted item at the end of context, not before recent turns (O/guides/keep-prefix-unchanged).
- Verification (5.6): "Give GPT-5.6 access to tools that can validate the output" (prompt-guidance-gpt-5p6)
- Budgets: "Set a deadline and a maximum number of function calls for the whole task." (O/guides/function-calling)

**Gemini: remove**
- "it's generally not necessary to have the model outline, plan, or detail reasoning steps in the returned response itself" (G/prompting-strategies)
- "Remove hardcoded low caps (such as 8,192) or raise `max_output_tokens` to 65,536." (G/whats-new-gemini-4-neon)
- "Do not require the model to output text before tool calls." (G/function-calling)

**Gemini: add**
- Effort: "pick the lowest `thinking_level` that meets your quality bar" (G/thinking)
- Verification: Carbon works best "when it can test its own changes against a real feedback loop"; for subagents, use Carbon as "lead orchestrator and verifier" (https://ai.google.dev/learn/gemini-4-carbon-developer-guide)
- Persistence, with a caution: "High persistence increases success rates but risks higher token costs or loops." (G/prompting-strategies)

## Unconfirmed
- Everything here is from documentation; I made no API calls.
- "Not found" items mean absent from the pages I read, not confirmed unsupported.
- `phase` guidance names GPT-5.4, 5.5 and 5.6. The API reference says to preserve it without naming models. I found no 6.2-specific statement.
- I read the OpenAI computer-use, web-search and file-search guides only in part.
