# What current models offer, and how deputy handles each today

> **About this note.** Written by an AI research agent (Claude) for [Which features do current models offer, and how does deputy handle each today?](https://github.com/JamesHWade/deputy/issues/313), part of [the map of deputy's behavior against current models](https://github.com/JamesHWade/deputy/issues/312). It lives on a throwaway branch that is never merged. No live model was called. Check the linked source before relying on a claim.
>
> The scripts run offline. From the root of a deputy checkout: `RR=dev/research/feature-coverage/scripts Rscript dev/research/feature-coverage/scripts/<name>.R`.

For map #312, ticket #313. Checked 2026-12-23 against deputy a8a7cbed and ellmer 0.5.2. This extends the first pass; it doesn't repeat it. Section 2 explains the levels, short references and test marks.

## 1. Summary

The table has 68 generally available features. Each row counts once, at its worst level.

| Level | Rows |
|---|---|
| Broken | 14 |
| Not possible | 31 |
| Carried | 16 |
| Checked | 3 |
| Offered | 4 |

Most "not possible" rows stop at ellmer, not deputy. deputy only refuses provider tools outright (D:agent-tool-execution.R:58-66).

### Breakage in deputy itself

1. **`parallel_chat(agent)` skips every check.** An Agent has the class `Chat` (D:agent.R:349), so ellmer accepts it. A readonly Agent ran a destructive tool the model asked for. A `PreToolUse` hook that denies everything never fired, and usage stayed at zero [T3b, T3]. The same tool is refused under `$run_sync()` [T3b]. `batch_chat(agent)` also runs outside deputy, without the agent's tools [T2].
2. **Provider tools in `api_args$tools` escape the check, and turn up at the wrong time.**
   - deputy never looks at them, so requests from a readonly Agent carried Claude code execution, an OpenAI hosted shell and Gemini code execution [T1].
   - Once a function tool is registered, ellmer drops them silently [T1].
   - They come back whenever deputy takes the tools away: the wrap-up answer, structured output, tool-less subagents and the compaction summary [T8].
   - The check for registered provider tools reads only the name. Code execution named `web_search` was accepted [T3].
3. **A tool's image disappears above 64 KB** if the tool returns it the ordinary ellmer way. The model gets a text reference [T13]. The 2 MB image limit only applies inside `ContentToolResult()`.
4. **Unfinished answers look finished.** `pause_turn`, `schema_enforcement_failed`, and Gemini `requires_continuation` and `failed` all give `RunEndingAnswered` [T6, T10].
5. **Some subagents lose request settings.** A subagent with a `provider/model` name starts a new chat, without the lead's data residency, user ID, safety identifier or safety settings [T11]. The help says definitions can't carry extra arguments (D:agent-definition.R:180-183), but nothing warns that the lead's are dropped. `DelegationPolicy(chat = )` avoids it (D:agents-multi-helpers.R:259-261).
6. **Attached files don't survive compaction.** The summary sees "[uploaded file]: [application/pdf]" and "<PDF document>", not the file [T8].

### Breakage deputy inherits from ellmer

- Claude's reasoning is lost between tool rounds (#321).
- OpenAI's `phase` marker is lost, and an OpenAI refusal looks like an empty success.
- Claude citations aren't sent back, including the `encrypted_index` Anthropic says to return [T4].
- Cost is wrong for cache writes, long context, fast tiers and US-only inference (#325).

### Gaps in reach that matter most

- Provider tools other than web search and fetch (#326), and tool search (#327).
- Claude's memory, computer and browser tools, which the host runs. ellmer can send the definition but can't run the call [T9].
- Citations on documents the host supplies.
- Async tools (#329, #331), and instructions added mid-conversation (#319).

### One correction to the first pass

Native images in tool results **are** possible. A tool that returns `ContentToolResult(value = list(<raw provider block>))` has the block sent as written, through deputy, on all three providers [T2, T6]. It also works for Claude `search_result` blocks with citations on. This relies on ellmer passing the value through unchanged, which its documentation doesn't promise (inference).

## 2. Coverage table

### How to read it

- **Levels** follow map #312. *Broken*: ellmer or deputy loses it or reports it wrongly. *Not possible*: a host can't use it through released ellmer and deputy. *Carried*: a host can turn it on and deputy keeps it. *Checked*: permissions, hooks or limits apply. *Offered*: deputy has its own argument or function.
- A row takes its **worst** level when providers differ. The cell says which provider.
- **api_args** means the host passes the field in `api_args` when making the chat.
- **Provider cells** give status and exact name. "GA" for Gemini and OpenAI often means "documented with no beta or preview label"; neither publishes a status field for every page. That is an inference. Claude pages do publish a status.

Short references:

| Mark | Meaning |
|---|---|
| `C/` | `https://platform.claude.com/docs/en/` |
| `O/` | `https://developers.openai.com/api/docs/guides/` |
| `OR` | `https://developers.openai.com/api/reference/resources/responses/methods/create` |
| `G/` | `https://aistudio.google.com/docs/` |
| `GR` | `https://aistudio.google.com/api-reference/interactions-api/create-interaction` |
| `E:` | ellmer v0.5.2 source, `R/` in https://github.com/tidyverse/ellmer/tree/v0.5.2 |
| `D:` | deputy at a8a7cbed, `R/` |
| `B1`, `B2`, `B3` | First pass: `first-pass-claude.md`, `first-pass-openai-gemini.md`, `first-pass-ellmer.md` beside this file (each cites its own URLs) |
| `[T1]` to `[T13]` | My offline checks, `scripts/t1.R` to `scripts/t13.R`: installed ellmer 0.5.2, deputy loaded from source, fake keys, a local mock server |


**Evidence shared by every "carried through `api_args`" row.** The fields reach the request from an Agent and from its clone [T1]. ellmer merges them last (E:provider.R:146, E:provider-google-interactions.R:75). deputy copies the host's chat whole (D:agent-requests.R:158-184), and subagents that copy the lead's chat keep the fields (D:agents-multi-helpers.R:4-17, [T11]). Two exceptions apply to all of them: subagents with a `provider/model` name start a new chat without them (D:agents-multi-helpers.R:281-285, [T11]), and `batch_chat()` drops them [T10].

### A. Reasoning and request settings

| Feature | Claude | OpenAI | Gemini | ellmer 0.5.2 | deputy today | Ticket |
|---|---|---|---|---|---|---|
| Effort | GA `output_config.effort` (B1 §2) | GA `reasoning.effort` (B2 §2) | GA `thinking_level` (B2 §2) | Yes, `params(reasoning_effort=)` (B3 §1) | **Carried.** Subagents take `AgentDefinition(params=)` (D:agent-definition.R:176-183) | #322 |
| Reasoning kept between tool rounds | GA; signed `thinking` blocks | GA; `reasoning` items | GA; `thought` steps | Claude: lost by default (E:provider-claude.R:965). OpenAI, Gemini: yes (B3 §2) | **Broken** on Claude; inherited from ellmer. Carried on the others | #321 |
| Reasoning summaries | GA `thinking.display: "summarized"` | GA `reasoning.summary` | GA `thinking_summaries` | Claude: api_args. Others: set automatically (B3 §1, E:provider-google-interactions.R:95-99) | **Carried.** Arrive as `content` events (D:agent-stream.R:428-434) | #322 |
| Reasoning mode and carry-over | None | GA `reasoning.mode`, `reasoning.context` (B2 §2) | None | api_args | **Carried** (inference: nested fields merge, B3 §1) | #322 |
| Commentary or final answer marker | None; Claude puts progress in `thinking` blocks (B1 §2) | GA message `phase` (B2 §3) | None found | Dropped on replay (B3 §2) | **Broken** on OpenAI; inherited | #322 |
| Output cap, stop sequences, seed | GA `max_tokens`, `stop_sequences` | GA `max_output_tokens` | GA `max_output_tokens`, `stop_sequences`, `seed` | Yes, `params()` (B3 §1) | **Carried** | None needed |
| Text verbosity | None | GA `text.verbosity` | None | api_args; `params(text=)` collides with structured output (B3 §1) | **Carried** | #322 |
| Instructions added mid-conversation | GA `role: "system"` in `messages` (C/build-with-claude/mid-conversation-system-messages) | GA `configuration_update` item (O/keep-prefix-unchanged) | Preview `system_input` | No turn type for it. `api_args$messages` and `$input` are ignored, as unnamed lists are (E:utils.R:157) | **Not possible** | #319 |
| Token probabilities | None | GA `top_logprobs`, `include` value `message.output_text.logprobs` | Not found in Interactions (GR) | Yes, `params(log_probs=, top_logprobs=)`; values only in `turn@json` [T5] | **Carried** [T5]. OpenAI says to remove them when effort isn't `none` (O/latest-model/gpt-6-astra), and 6.2 Sol rejects `none` (B2 §2), so they are out of reach on 6.2 Sol (inference) | None needed |
| Model limits from the API | GA Models API: `max_input_tokens`, `max_tokens`, `capabilities` (C/about-claude/models/overview) | Not checked | Not checked | No context length in 0.5.2 (B3 §10) | **Not possible** | #317 |
| Token counting | GA | GA `/responses/input_tokens` | GA, `generateContent` side only | Yes, `$token_count()` (E:chat.R:250) | **Offered** (D:agent.R:1515, D:agent-context.R:112-163) | #317 |

### B. Delivery: streaming, background, batch, live

| Feature | Claude | OpenAI | Gemini | ellmer 0.5.2 | deputy today | Ticket |
|---|---|---|---|---|---|---|
| Text streaming | GA | GA | GA | Yes | **Offered**, `$run()` (D:agent.R:844) | None needed |
| Tool-input streaming | GA `eager_input_streaming` | GA argument delta events | v1beta only | Deltas not surfaced (B3 §6) | **Not possible** | #329 |
| Background responses | None | GA `background` (O/background) | GA `background`, needs `store: true` (G/background-execution) | api_args sends it. A streamed reply works; a queued reply without streaming errors [T5]. No poll, cancel or resume | **Carried, streamed only** [T1, T5]. If the connection drops, neither ellmer nor deputy can fetch the finished answer | **New: background** |
| Long decode | None | None | GA `continuation_token`, status `requires_continuation` (G/long-decode) | Stops with an unknown reason | **Broken.** A partial answer is reported as `RunEndingAnswered` [T6] (D:run-ending.R:325-331) | #324 |
| Webhooks | None for messages | GA `response.completed` (O/webhooks) | Preview | No | **Not possible** in deputy; a host can receive them itself | **New: background** |
| Persistent connection and steering | None | GA WebSocket mode, `response.steer` (O/websocket-mode, O/steering) | Not checked for models | No; HTTP only | **Not possible** | **New: live** |
| Live voice and video | None | GA Realtime and Live (O/realtime, O/live) | GA `gemini-live-1` (G/live-api); not on `gemini-4-neon` | No | **Not possible** | **New: live** |
| Batches | GA `/messages/batches`, half price (C/build-with-claude/batch-processing) | GA `/v1/batches` (O/batch) | GA, `generateContent` only (G/batch-api) | Yes, `batch_chat()`. It drops tools [T2] and `api_args` [T10] | **Broken.** `batch_chat(agent)` is accepted, runs outside deputy's limits, and drops the agent's tools without a word [T2] | **New: batch and parallel helpers** |

### C. Caching, compaction and stored state

| Feature | Claude | OpenAI | Gemini | ellmer 0.5.2 | deputy today | Ticket |
|---|---|---|---|---|---|---|
| Prompt caching | GA `cache_control`, 5m or 1h | GA, automatic; `prompt_cache_options`, `prompt_cache_key` | GA, implicit only on Gemini 4; `cache_control` can opt out | Claude: `cache=` argument. OpenAI, Gemini: api_args. No per-block markers on OpenAI (B3 §3) | **Carried** [T1] | #314 for hits, #325 for cost |
| Cache diagnostics | GA `diagnostics.previous_message_id` (C/build-with-claude/cache-diagnostics) | GA `prompt_cache_options.comparison_response_id` (O/prompt-caching/diagnostics) | None found | A fixed value passes [T1], but the ID must change on every request | **Not possible** in a run (inference) | #318 |
| Server-side compaction | Beta | GA `context_management` (O/compaction) | None for models | Request passes; the returned `compaction` item aborts the turn (E:provider-openai.R:375, B3 §9) | **Not possible** | #320 |
| Automatic truncation | None | GA `truncation: "auto"` (OR) | None | api_args | **Carried** [T1] | #320 |
| Conversation held by the provider | Beta threads | GA `previous_response_id`, `conversation` (O/conversation-state) | GA `previous_interaction_id`, `store` (G/interactions-overview) | The ID passes, but ellmer still sends the full history (B3 §9) and answers tool calls with the item ID, not `call_id` (E:provider-openai.R:359, 617, 630) | **Not possible** without duplicated history | **New: stored conversations** |

### D. Tool calls

| Feature | Claude | OpenAI | Gemini | ellmer 0.5.2 | deputy today | Ticket |
|---|---|---|---|---|---|---|
| Function tools | GA | GA | GA | Yes | **Checked**: permissions, hooks, limits (D:permission-evaluation.R) | None needed |
| Limit on parallel calls | GA `tool_choice.disable_parallel_tool_use` | GA `parallel_tool_calls` | Not found | api_args | **Carried** [T1, T12] | #329 |
| Tool choice | GA `auto`, `none`; `any` and `tool` rejected by Opus and Sonnet 5.5 and later, and Fable 5.1 and later (B1 §3) | GA `tool_choice`, `allowed_tools` | GA `auto`, `any`, `none`, `validated` | api_args only (B3 §6) | **Carried.** It stays in the request when deputy removes the tools [T12]; whether providers reject that is untested | #329, #332 |
| Strict schemas | GA `strict: true` | GA `strict` | GA `validated` choice | Always on for OpenAI; can't be set for Claude (B3 §6) | **Not possible** on Claude | #329 |
| Input examples | GA `input_examples` | None | None | No (B3 §6) | **Not possible** | #329 |
| Async tools | GA `tool_result.status: "running"`, `wait_20261101` (C/agents-and-tools/tool-use/async-tools) | GA `async: true` (O/async-tool-calling) | None found | No field for it | **Not possible** | #329, #331 |
| Programmatic tool calls | GA `allowed_callers` | GA `programmatic_tool_calling` | None found | No; `caller` is lost on replay (B3 §4) | **Not possible** | #329 |
| Free-form tools with grammars | None | GA `type: "custom"` | None found | Response aborts the turn (B3 §4) | **Not possible** | #329 |
| Tool search and namespaces | GA `tool_search_tool_*`, `defer_loading` | GA `tool_search`, `namespace` | Preview | No (B3 §4, §6) | **Not possible** | #327 |
| Images and documents in tool results | GA `image`, `document`, `search_result` blocks | GA image and file objects | GA images, documents, audio, video | Ordinary content goes in a user message after the results. **Correction to the first pass:** `ContentToolResult(value = list(<raw provider block>))` is sent natively [T2, T6] | **Broken above 64 KB** when a tool returns an ellmer image, PDF or content list directly, or a raw block: the model gets a text reference instead [T7, T9, T13]. The image limits (2 MB, 4 images) only apply inside `ContentToolResult()` (D:tool-rich-results.R:112-114, D:tool-result-store.R:227-249), though the help says they are separate (D:context-policy.R:51-59). Smaller results are carried, both ways [T2, T6] | #329 |

### E. Tools the provider runs

| Feature | Claude | OpenAI | Gemini | ellmer 0.5.2 | deputy today | Ticket |
|---|---|---|---|---|---|---|
| Web search | GA `web_search_20260318` | GA `web_search` | GA `google_search` | Yes; Claude version is the older `web_search_20250305` [T12] | **Checked once, at registration** (D:agent-tool-execution.R:50-119). Calls don't fire `PreToolUse` and don't count toward `max_tool_calls` [T12] | #326 |
| Web fetch | GA `web_fetch_20260318` | GA, page opening inside `web_search` | GA `url_context` | Yes | **Checked once, at registration**, as above | #326 |
| Code execution | GA `code_execution_20260521` | GA `code_interpreter` | GA `code_execution` | Result aborts the turn (E:provider-claude.R:527, E:provider-openai.R:375, [T5, T6]) | **Not possible.** Refused (D:agent-tool-execution.R:58-66) [T1] | #326 |
| File search | None | GA `file_search` | GA `file_search` | Result aborts the turn [T5, T6] | **Not possible**; refused [T1] | #326 |
| Hosted shell and provider-hosted skills | GA `container.skills`, needs code execution (C/build-with-claude/skills-guide) | GA `shell`, skills (O/tools-shell, O/tools-skills) | Not checked | `container` passes [T1]; results abort the turn [T5] | **Not possible** | #326, #328 |
| Hosted MCP | Beta | GA `mcp` with `require_approval` (O/tools-connectors-mcp) | GA `mcp_server` in v1 (GR) | Result aborts the turn [T5]; Gemini's tool settings are dropped (E:provider-google-interactions.R:210-216) | **Not possible**; refused [T1]. deputy's own MCP tools are the alternative | #326 |
| Maps | None | None | GA `google_maps` | Step aborts the turn [T6] | **Not possible**; refused [T1] | #326 |
| Image generation tool | None | GA `image_generation` | None as a tool | Result becomes `ContentImageInline` [T5] | **Not possible** next to any function tool; refused when registered [T1] | #326 |
| Limit on provider tool calls | Per tool, `max_uses` | GA `max_tool_calls`, built-in tools only | Not found | OpenAI: api_args | **Carried** on OpenAI [T1] | #326 |

### F. Provider-defined tools the host runs

| Feature | Claude | OpenAI | Gemini | ellmer 0.5.2 | deputy today | Ticket |
|---|---|---|---|---|---|---|
| Memory | GA `memory_20250818` (C/agents-and-tools/tool-use/memory-tool) | None | None | No. The definition can be sent, but the model's call errors: a provider tool can't have an R function [T9] | **Not possible**; refused [T1] | **New: host-run provider tools** |
| Shell, text editor, patches | GA `bash_20250124`, `text_editor_20250728` | GA `shell` with `environment.type: "local"`, `apply_patch` | None | No, for the same reason; OpenAI's calls abort the turn [T5, T9] | **Not possible**; refused [T1]. deputy's own file and shell tools exist | #330 |
| Computer use | GA `computer_toolset_20260801` | GA `computer` (O/tools-computer-use) | GA `computer_use` (G/computer-use) | No. OpenAI and Gemini calls abort the turn [T5, T6]. Claude's required `toolset_name` is dropped on replay [T9] | **Not possible**; refused [T1] | **New: host-run provider tools** |
| Browser use | GA `browser_toolset_20260801` (C/agents-and-tools/tool-use/browser-use-tool) | Through `computer` | `computer_use`, `environment: "browser"` | No, as above | **Not possible** | **New: host-run provider tools** |

### G. Files and media the host sends

| Feature | Claude | OpenAI | Gemini | ellmer 0.5.2 | deputy today | Ticket |
|---|---|---|---|---|---|---|
| Uploaded files, by ID | GA Files API, no beta header (C/build-with-claude/files) | GA `file_id` (O/file-inputs) | GA Files API, deleted after 48 hours (G/files) | Yes, `chat$file_upload()` (E:chat.R:315) | **Broken in places.** Works in `$chat()`, one-content `$run()`, and after saving and loading [T4]. The Agent has no `$file_upload()` [T2]. Compaction keeps only "[uploaded file]" [T8]. Forks omit it (D:context-fork.R:256-262). The local size estimate counts 15 tokens for any upload [T4] | **New: files and media** |
| Images | GA | GA | GA | Yes | **Carried** [T4, T6]; kept in history (D:delegation-content-records.R:402-404) | None needed |
| PDFs and other documents | GA `document`; CSV and Office need code execution or conversion | GA `input_file`, many types | GA `document` | Yes. Claude CSV, JSON and Excel uploads become `container_upload` (E:provider-claude.R:866-875) | **Carried** for PDF and text [T4]. `container_upload` needs the code execution tool deputy refuses | **New: files and media** |
| Audio input | None | GA `input_audio`, `gpt-6.3-astra` only (O/audio-understanding) | GA `audio` | Gemini: uploads only. OpenAI: wrong part type, `input_file` (E:provider-openai.R:602-606, [T5]) | **Not possible** on OpenAI. Carried on Gemini [T6] | **New: files and media** |
| Video input | None | GA `input_video_reference` with `video_read`, `gpt-6.3-astra` only (O/tools-video-understanding) | GA `video` | Gemini: uploads only. OpenAI: no; the reply aborts the turn [T5] | **Not possible** on OpenAI. Carried on Gemini [T6] | **New: files and media** |
| Media detail | None found | GA `detail` | GA `resolution` per item (G/media-resolution) | OpenAI uploads fixed at `auto` (E:provider-openai.R:603). Gemini: no field | **Not possible** on Gemini | **New: files and media** |

### H. What comes back

| Feature | Claude | OpenAI | Gemini | ellmer 0.5.2 | deputy today | Ticket |
|---|---|---|---|---|---|---|
| Structured output | GA `output_config.format` | GA `text.format` | GA `response_format` | Yes; removes all tools for that request (E:chat.R:1051) | **Offered**, `type =` (D:agent.R:833-857) | #334 |
| Citations on the host's documents | GA `citations: {enabled: true}`; not with structured output (C/build-with-claude/citations) | Through `file_search` only | Through `file_search` only | No field on `ContentPDF`, `ContentDocument` or uploads [T4]. Works for `search_result` blocks a tool returns raw [T2] | **Not possible** for documents. Carried for raw search results [T2] | **New: citations** |
| Citations in replies | GA; web search `encrypted_index` "must be passed back" (C/agents-and-tools/tool-use/web-search-tool) | GA `url_citation`, `file_citation`, `container_file_citation` | GA URL, file and place annotations | Become `ContentCitation`. OpenAI and Gemini: URLs only (E:provider-openai.R:423-427, E:provider-google-interactions.R:501-505) [T5, T6]. Claude: dropped on replay (E:provider-claude.R:797-805) [T4] | **Broken** on replay and for file citations; inherited. deputy keeps the ones it gets in events, sessions and history [T4, T10, T12] | **New: citations** |
| Image output | None | Through `image_generation` | GA, but only on image models, not Gemini 4 (G/models/gemini-4-neon) | Yes, `ContentImageInline` [T5, T6] | **Carried** in turns and saved sessions; no run event announces it [T5] | **New: image and audio output** |
| Audio output | None | Separate endpoints, Realtime, Live | GA on speech models, not Gemini 4 | `audio` aborts the turn [T6] | **Not possible** | **New: image and audio output** |
| Refusals | GA stop reason `refusal`, `stop_details` | GA `refusal` content part | HTTP 400, code `safety` (G/safety-settings) | Claude: yes, details lost when streaming (E:provider-claude.R:415-421). OpenAI: empty "success" (B3 §5) | **Broken** on OpenAI (reported as answered). Claude: `RunEndingCutOff` [T10]. Gemini: run errors [T6] | #324 |
| Pauses and failed schemas | GA `pause_turn`, `schema_enforcement_failed` | `incomplete` reasons (B2 §6) | Status `failed`, `incomplete` | Unknown reasons only warn | **Broken.** `pause_turn`, `schema_enforcement_failed` and Gemini `failed` all give `RunEndingAnswered` [T6, T10] | #324 |
| Length and window cut-offs | GA `max_tokens`, `model_context_window_exceeded` | GA `max_output_tokens` | GA `incomplete` | Yes | **Offered**, `RunEndingCutOff` (D:run-ending.R:38-47) | #324 |

### I. Price, speed, identity and safety

| Feature | Claude | OpenAI | Gemini | ellmer 0.5.2 | deputy today | Ticket |
|---|---|---|---|---|---|---|
| Cost of ordinary use | GA prices | GA prices | GA prices | Several gaps: cache writes, long-context steps, missing models (B3 §8) | **Broken**; inherited. An unknown price is reported as unknown (D:provider-usage.R:15-35) | #325 |
| Faster service | GA `speed: "fast"` on Fable 5.2 and Opus 5.5, at a premium price (C/about-claude/pricing#fast-mode-pricing) | GA `service_tier: "fast"` at 2x, `"ultrafast"` at 3x (O/fast-mode, O/ultrafast-mode, https://developers.openai.com/api/docs/models/gpt-6.2-sol) | Preview | api_args. `chat_openai(service_tier=)` refuses `"fast"` [T7] | **Broken cost.** The request works [T1], but Claude fast, OpenAI `fast` and `ultrafast` are priced at the standard rate [T7], so `max_cost_usd` stops late | #325 |
| Cheaper service | Priority Tier `service_tier` is legacy (C/api/service-tiers) | `flex` is winding down and absent from 6.2 Astra and Sol (O/flex-processing) | Preview | `chat_openai(service_tier=)`; others api_args | **Carried** [T1]; `flex` is priced correctly [T7] | None needed |
| Data residency | GA `inference_geo`, "us" costs 1.1x (C/build-with-claude/data-residency) | Set on the project; 10% uplift (O/data-residency) | Not checked | api_args; Claude's 1.1x isn't priced [T7] | **Broken for subagents** with a `provider/model` name, which lose it [T11], and for batches [T10]. Otherwise carried [T1] | **New: request settings** |
| End-user and request identifiers | GA `metadata.user_id` | GA `metadata`, `safety_identifier` | GA `user_metadata` | api_args | **Broken for subagents** with a `provider/model` name, as above [T11]. Otherwise carried [T1] | **New: request settings** |
| Safety settings and moderation | None | GA `moderation`; scores in the response (O/moderation) | GA `safety_settings` (G/safety-settings) | api_args; scores only in `turn@json` [T5] | **Broken for subagents**, as above. Otherwise carried [T1, T5] | **New: request settings** |
| Fast typed decisions | None | GA `/v1/decisions`, `gpt-6-luna` only (O/decisions) | `decisions-api` page, own models (G/decisions-api) | No | **Not possible**; a separate endpoint, not part of an agent run | None needed |

## 3. Betas and previews

None of these needs a decision now. The last column says what would make us look again.

### Claude

Headers and names are from the first pass and the linked pages.

| Feature | Marker | Look again when |
|---|---|---|
| Server-side compaction (C/build-with-claude/compaction) | `compact-2026-09-04`, `compact-2026-01-12` | #320 chooses who writes the summary, or ellmer accepts the `compaction` block |
| Context editing (C/build-with-claude/context-editing) | `context-management-2025-06-27` | #318 shows that deputy's own trimming costs reasoning or cache hits. The request already passes |
| Tool changes mid-conversation | `inline-tools-2026-09-15`, `mid-conversation-tool-changes-2026-07-01` | It leaves beta, or #319 needs it |
| Turn-scoped system messages | `mid-conversation-system-clear-at-2026-08-21` | ellmer supports system messages in the conversation |
| Controls for reasoning tied to history | `thinking-binding-controls-2026-08-01` | #318 finds 400 errors after deputy's edits |
| Per-message effort (C/build-with-claude/effort-per-message) | `mid-conversation-output-config-2026-07-01` | #322 wants effort to change within a run |
| Thinking updates and titles (C/build-with-claude/thinking/titles) | `thinking-display-updates-2026-08-18`, `thinking-display-titles-2026-12-01` | #322 picks how progress is shown |
| Task budgets (C/build-with-claude/task-budgets) | `task-budgets-2026-03-13` | #332 wants the model to see its limits |
| Fallback to another model (C/build-with-claude/refusals-and-fallback) | `server-side-fallback-2026-07-01`, `fallback-credit-2026-07-01` | #323 or #324 wants the provider to switch models |
| Resumable messages (C/build-with-claude/resumption) | `resumption-2026-10-08`, launched December 22 | It leaves beta. It would change how #324 handles pauses |
| Message threads (C/build-with-claude/message-threads) | `message-threads-2026-08-12` | The stored-conversations ticket is taken up |
| Hosted MCP (C/agents-and-tools/mcp-connector) | `mcp-client-2026-11-21` | #326 allows hosted MCP and ellmer's MCP work lands (tidyverse/ellmer#991) |
| Advisor tool (C/agents-and-tools/tool-use/advisor-tool) | `advisor-tool-2026-03-01` | #326 defines how to approve provider tools that call another model |
| MCP tunnels | `mcp-tunnels-2026-06-22` | Hosted MCP is allowed |
| Fast mode on Opus 5 | `fast-mode-2026-02-01`, research preview | Not needed; Opus 5 isn't a model that counts |

### OpenAI

| Feature | Marker | Look again when |
|---|---|---|
| Persistent reasoning (O/persistent-reasoning) | `reasoning.experimental.persistent`, 24-hour deadline, hosted `clock` tool | Background responses are supported |
| Hosted subagents (O/responses-multi-agent) | `OpenAI-Beta: responses_multi_agent=v1` | It leaves beta and exposes per-subagent tool calls, so deputy could check them |
| Discounted background windows (O/background) | `background_options.completion_window: "2h"` or `"8h"` | Background responses are supported |
| Agents API (O/agents-api/overview) | Public beta | Out of scope: OpenAI runs the agent |
| Transparent backgrounds in images (O/tools-image-generation) | Preview | Image output is taken up |
| Cyber access (O/daybreak), Reserved Tier (O/reserved-tier) | Approval or sales contract | A user has access. `access_programs` already passes [T1] |

### Gemini

| Feature | Marker | Look again when |
|---|---|---|
| Provider tools with function tools (G/tool-combination) | Preview | It is GA. This matters most: deputy almost always has function tools |
| Structured output with tools (G/structured-output) | Preview, Gemini 3 and 4 | #334 wants one request for both |
| Tool search (G/tool-retrieval) | Preview, v1beta | #327 needs all three providers |
| Instructions and tools added mid-conversation (G/mid-conversation-instructions) | Preview, v1beta, `system_input` | #319 needs all three providers |
| Flex and priority service (G/flex-inference, G/priority-inference) | Preview | They are GA, for #325's prices |
| Webhooks (G/webhooks) | Preview | Background responses are supported |
| YouTube links as input (G/video-understanding) | Preview | The files ticket is taken up |
| Streamed tool arguments, video output, `labels`, `environment` (`https://aistudio.google.com/api-reference/interactions-api/create-interaction`) | v1beta only | They reach v1 |
| Full-duplex live voice, `gemini-live-duplex-1` (G/live-api) | v1beta | The live ticket is taken up |

## 4. Features that fit no existing ticket

| Proposed ticket | The decision it needs |
|---|---|
| **Files and media the host sends** | Decide how an Agent uploads files, and what compaction, forks, subagents and size estimates do with an attached file, including audio, video and detail settings. |
| **Citations** | Decide whether deputy waits for ellmer to turn on document citations and send them back, or documents the raw `search_result` route, and which citation types a host sees. |
| **ellmer's batch and parallel helpers** | Decide whether an Agent refuses `parallel_chat()` and `batch_chat()`, or runs them under its permissions, hooks and limits. Not a provider feature, but the most serious gap found here. |
| **Provider-defined tools the host runs** | Decide whether deputy supports Claude's memory tool and the three providers' computer and browser tools, and what permission each action needs. |
| **Request settings that must reach every request** | Decide how data residency, user IDs, safety settings and service tier reach subagents and batches, and whether deputy warns when they don't. |
| **Background and resumable responses** | Decide whether a run can start a background response, reconnect to it, and cancel it at the provider, including webhooks. |
| **Conversations stored by the provider** | Decide whether to decline `previous_response_id`, `conversation` and `previous_interaction_id`, since deputy owns the history and ellmer resends it. |
| **Live sessions and persistent connections** | Decide whether to decline realtime voice, OpenAI's WebSocket mode and steering a running reply, since ellmer has only HTTP requests. |
| **Image and audio output** | Decide whether deputy reports generated images as run events, and whether audio output is out of scope, since no model that counts returns either without a tool. |

The last three look like quick "no" decisions (my view).

### Findings for tickets that exist

- **#326:** also decide what to do with `api_args$tools`, and check a provider tool's type, not only its name.
- **#329:** the 64 KB image loss is a bug that can be fixed on its own. Raw blocks give a native route today.
- **#324:** add `schema_enforcement_failed`, Gemini `requires_continuation` and Gemini `failed`.
- **#325:** add Claude `speed: "fast"`, OpenAI `fast` and `ultrafast`, and Claude `inference_geo`.
- **#332:** a `tool_choice` set in `api_args` stays in the wrap-up request, after deputy has removed the tools [T12].

### Looked at and left out

These are separate endpoints, account features or automatic behavior, not settings for an agent run: OpenAI's moderation, transcription, speech, image, embeddings and content-provenance endpoints; Gemini's music, video and transcription models; managed agents on all three providers; API tracing; Claude's text watermark; data-retention programs. OpenAI's Predicted Outputs work only on models that shut down on January 14, 2027 (O/predicted-outputs).

## 5. What I could not confirm

- **Nothing here was run against a live model.** My checks show what ellmer and deputy send, and how they read replies I wrote from the documentation. A provider might still reject a request that looks right.
- **For the live probes (#318), these are worth testing:** raw image and `search_result` blocks in tool results; a leftover `tool_choice` with no tools; Claude's reaction when citations or `toolset_name` go missing; background streaming through ellmer.
- **GA status for OpenAI and Gemini is mostly inferred** from the absence of a beta or preview label. Claude's pages state a status.
- **Nested OpenAI and Gemini settings** (`reasoning.mode`, `reasoning.context`) are inferred to pass from ellmer's merge code. I didn't build each one.
- **Not read in full:** Gemini steering, Gemini skills, OpenAI's Models API, and the reply formats for OpenAI's `clock` and `namespace` tools.
- **Canceling a background run:** I assume deputy only closes the connection and the provider keeps working and charging. Not tested.
- **Not covered:** Bedrock, Vertex, Azure and Foundry, where features and beta headers differ.
- **ellmer's development version:** the first pass says it now sends provider tools in batches and rejects R tools there. I didn't recheck that.
- **Model list:** `gemini-helium` became generally available on December 18 (https://ai.google.dev/gemini-api/docs/changelog). The map counts only Gemini 4, so someone should decide whether it counts.
