# Compaction: when, how much, by whom, and where the summary goes

> **About this note.** Written by an AI research agent (Claude) for [How do other runtimes decide when to compact?](https://github.com/JamesHWade/deputy/issues/317), part of [the map of deputy's behavior against current models](https://github.com/JamesHWade/deputy/issues/312). It lives on a throwaway branch that is never merged. No live model was called. Check the linked source before relying on a claim.
>
> The scripts run offline. From the root of a deputy checkout: `RR=dev/research/compaction/scripts Rscript dev/research/compaction/scripts/<name>.R`.

Research for JamesHWade/deputy#317, which feeds the decision in #320. Read on 2026-12-23. No live model calls were made.

**How to read the citations.** `R/...` paths are deputy at `a8a7cbed`. `name@sha path:line` is a shallow clone of that public repository at that commit: [codex@c38deaa](https://github.com/openai/codex/tree/c38deaa), [agents-sdk@9143a2b](https://github.com/openai/openai-agents-python/tree/9143a2b), [gemini-cli@6506765](https://github.com/google-gemini/gemini-cli/tree/6506765), [pydantic-ai@57ced53](https://github.com/pydantic/pydantic-ai/tree/57ced53), [langchain@1583a3f](https://github.com/langchain-ai/langchain/tree/1583a3f), [openhands@124beb3](https://github.com/OpenHands/software-agent-sdk/tree/124beb3), [opencode@8d3fd1b](https://github.com/sst/opencode/tree/8d3fd1b4), [btw@ab7fd35](https://github.com/posit-dev/btw/tree/ab7fd35), [ellmer@ce55a47](https://github.com/tidyverse/ellmer/tree/ce55a479a49357361b74344b92eb13290ca40df3) (main, unreleased). "Inference" marks my reading, not a source's statement.

## 1. What matters most for the decision

1. **32,000 tokens is far below every token-based default I found.** Others start at 135K to 450K, or at 50% to 90% of the window (sections 2 and 3). Anthropic's own threshold compaction defaults to 150,000 and refuses less than 50,000 ([threshold](https://platform.claude.com/docs/en/build-with-claude/compaction-threshold#parameters)).
2. **But 32K does nothing for one long run.** Deputy cuts only at a user message, and during a run it always keeps everything since the last one (`R/agent-context.R:271-323`). I checked this offline with a fresh run of 60 tool rounds, about 357,000 estimated tokens: 0 of 120 turns could be removed. With two earlier exchanges, only their 4 turns could (script: `scripts/midrun.R`). So a long first run grows until the provider rejects it. I found no code in `R/` that compacts and retries after that rejection. Changing the trigger alone does not fix this. The cut must be allowed between tool rounds.
3. **A share of the window is not enough. Price steps matter more.** Haiku 5.5 costs 5 times as much per token once a prompt passes 100,000 tokens. OpenAI's GPT-6 models double input prices past 272,000. Both apply to the whole request. Anthropic measured a 45-turn Haiku session at $0.082 with a 90,000 trigger and $0.272 with the 150,000 default ([cost guide, ref. 18](https://platform.claude.com/docs/en/about-claude/models/optimizing-for-cost-and-intelligence#refs)). Its advice is a trigger "a little below 100,000 minus your prompt's largest growth between requests".
4. **On cost alone, 75K to 200K is a flat valley for Opus 5.6 and GPT-6.2 Sol.** In my model of a 60-round run, costs in that range differ by about 7%. 32K costs about 40% more than the best, and never compacting costs 28% more on Opus and 47% more on Sol (section 4).
5. **How the summary is requested matters as much as the trigger.** Deputy re-sends the old turns as new text, so nothing is read from the cache. For 100K tokens on Opus that is about $0.49, against $0.08 when the request reuses the conversation's own prefix. Claude Code, PydanticAI and opencode reuse it (sources in section 2). Anthropic measured the same effect on Sonnet 5: summarizing 81,000 tokens cost $0.04 from the cache and $0.21 without it ([cost guide, ref. 18](https://platform.claude.com/docs/en/about-claude/models/optimizing-for-cost-and-intelligence#refs)).
6. **No other runtime whose placement I could see puts its summary in the system prompt.** Deputy does (`R/conversation-state.R:72-102`). The others use a user message or the provider's block. Changing the system prompt breaks the cache for everything after the tools, and breaks signed thinking in the turns that are kept.
7. **Only provider compaction keeps the kept turns' reasoning valid.** Anthropic says thinking kept after your own summary "fails the prefix check" ([overview](https://platform.claude.com/docs/en/build-with-claude/compaction#choose-how-to-compact)). OpenAI drops it, unless the summary goes at the end of the context ([keep prefix](https://developers.openai.com/api/docs/guides/keep-prefix-unchanged)). ellmer cannot use either provider's compaction yet: it errors on the returned block ([ellmer#1152](https://github.com/tidyverse/ellmer/issues/1152), open).
8. **There is a way round for deputy's own summary: keep no old turns as turns.** opencode writes the recent part as text inside the summary message. Anthropic says that if you send "only your summary and the next instruction, as one user message", no earlier thinking is sent and later thinking is valid ([thinking](https://platform.claude.com/docs/en/build-with-claude/compaction-thinking-blocks#own-summary)).
9. **The window is not available for OpenAI models through ellmer.** `Chat$get_max_context_length()` exists only on ellmer main. It works for Claude, Gemini, OpenRouter and local servers. It returns `NA` for OpenAI, Bedrock and Portkey. ellmer's price file holds the price steps, but only as row names and through an internal function. Output limits are not in ellmer (section 5).

**A default that fits this evidence (inference, for #320 to accept or reject).** Take the smallest of three numbers:

- a fixed cap near 150,000;
- about 70% of the known window, which protects small local models. Today's 32,000 is larger than some local windows, so it never fires for them;
- the price step minus the largest expected growth in one round, for example 90,000 on Haiku 5.5.

For an unknown window, use only the fixed cap, and compact once and retry if the provider says the prompt is too long. PydanticAI and opencode do that.

## 2. How other runtimes do it

"Window share" is of the model's context window. All defaults are from source or official docs.

| Runtime | Default trigger | What counts | Kept word for word | Who writes the summary, and its limit | Where it goes | Large tool results | Unknown window | Provider compaction |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| **Deputy today** | 32,000 at the start of a run, 40,000 inside a run | provider token count, else reported usage plus 3 bytes a token | up to 16,000 tokens, cut only at a user message | same model with no tools or system prompt; "under 500 words" | end of the **system prompt** | over 64 KiB saved to disk with a preview | not looked up | no |
| **Claude Code / Agent SDK** [C1] | 400K on current 1M models; the context limit otherwise | conversation, system prompt, tools | recent exchanges; amount not published | same model; its request repeats system, tools and history, then an instruction | not published | Bash output cut at 30,000 characters; MCP text over 50,000 characters saved to a file | assumes a size and warns; a variable sets it | not stated |
| **OpenAI Codex** [C2] | the smaller of the config value and 90% of the window: 244,800 for a 272K entry, 450,000 for a 500K entry | total usage of the history | provider path: user messages up to 64,000 tokens; local path: user messages up to 20,000 | provider on OpenAI, Azure, Bedrock and Google Cloud; else same model, "handoff summary", no word limit | local path: **last** message, user role | cut to 10,000 tokens per call | warns, assumes 272,000 | **yes**, first choice |
| **OpenAI Agents SDK** [C3] | none in the core; sandbox agents 90% of the window; compaction session at 10 non-user items | sandbox: provider's rendered tokens | decided by the provider | provider; the session uses `gpt-6-luna` by default | provider's item | optional trimmer: outside the last 2 user turns, over 500 characters becomes a 200-character preview | 240,000 fixed | **yes**, the only kind |
| **Gemini CLI** [C4] | 50% of the token limit | last reported prompt tokens, else an estimate | last 30% of the history by characters, cut at a user turn | a utility model, XML `<state_snapshot>`, then a second checking request; no length limit | **first** message, user role, plus a model reply | function responses share 50,000 tokens; older ones saved to a file | assumes 1,048,576 | no; Gemini has none |
| **PydanticAI** [C5] | none by default; `CompactionThreshold()` is 85% of the window | last reported usage plus about 4 characters a token | the turn being answered, with its tool results | the provider (`NativeCompaction`); a portable summarizer is planned; a separate package has others | provider's item | separate package | does not compact, warns once, but compacts and retries on overflow | **yes** |
| **LangChain** [C6] | none (`trigger=None`); tokens, messages or fraction | reported usage or an approximate count | 20 messages, tool pairs together | any chat model you pass; sections for intent, summary, artifacts and next steps; no length limit | **first** message, human role | separate middleware clears old results past 100,000 tokens, keeping 3 | a fraction raises an error | not in this middleware |
| **OpenHands** [C7] | 240 events (80 in presets), or the model's input limit | event count and tokens | first 2 events, plus about half the size | a separate condenser model; named sections; "concise", no limit | user role, after the first events | none here; a hard reset shortens long events | events only, no token trigger | none found |
| **opencode** [C8] | window minus 15%, at least 16,000 tokens free | reported usage plus an estimate since | 15,000 tokens, **as text inside the summary message** | same model or a `compaction` agent's model; fixed template; no word limit; started 60,000 tokens early in the background | **first** message, user role | cut at 2,000 lines or 50 KiB | never compacts early; compacts on overflow, aiming for 200,000 | **optional** per model |
| **btw (R)** [C9] | none | shows a token count only | everything | none | none | not checked | not looked up | no |

Sources:

- **[C1]** Default thresholds and gateways: [model config](https://code.claude.com/docs/en/model-config#default-auto-compact-thresholds). Summary request: [prompt caching](https://code.claude.com/docs/en/prompt-caching#compacting-the-conversation). Kept content: [agent loop](https://code.claude.com/docs/en/agent-sdk/agent-loop#automatic-compaction), [what survives](https://code.claude.com/docs/en/context-window#what-survives-compaction). Output limits and `CLAUDE_CODE_MAX_CONTEXT_TOKENS`: [environment variables](https://code.claude.com/docs/en/env-vars). The page says Anthropic tunes 400K "per model for the best cost and performance". The window is raised for a conversation whose fixed prompt passes about 180K.
- **[C2]** codex@c38deaa, under `codex-rs/`: trigger `protocol/src/openai_models.rs:627-638`; counting `core/src/session/context_window.rs:114-140`; windows `models-manager/models.json`; unknown model `models-manager/src/model_info.rs:100-137`; provider choice `model-provider/src/capabilities.rs:44-56`; kept messages `core/src/compact_remote_v2.rs:100` and `core/src/compact.rs:71,778-898`; prompt `prompts/templates/compact/prompt.md`.
- **[C3]** agents-sdk@9143a2b: `src/agents/sandbox/capabilities/compaction.py:12,155-171,200-237`; `src/agents/memory/openai_responses_compaction_session.py:42,73-75,126`; `src/agents/extensions/tool_output_trimmer.py`; `src/agents/model_settings.py:191-196`.
- **[C4]** gemini-cli@6506765, `packages/core/src/`: `context/chatCompressionService.ts:45,433-486,528-684,715-727,836-925`; `core/tokenLimits.ts`; `prompts/snippets.ts:898`. It throws the summary away if the result is larger than the original (`:916-925`).
- **[C5]** pydantic-ai@57ced53: `docs/capabilities/compaction.md:9-162,255-258,335`; `pydantic_ai_slim/pydantic_ai/capabilities/compaction_threshold.py:20,75-81`; window lookup `pydantic_ai_slim/pydantic_ai/_genai_prices.py:50-82`.
- **[C6]** langchain@1583a3f, `libs/langchain_v1/langchain/agents/middleware/`: `summarization.py:55-114,286,465-476,676-701,836-842`; `context_editing.py:35,57-77`. It gives the summarizer only the last 4,000 tokens of the old part by default (`:114`).
- **[C7]** openhands@124beb3: `openhands-sdk/openhands/sdk/context/condenser/llm_summarizing_condenser.py:64-67,119-177,306-420`; `openhands-sdk/openhands/sdk/event/condenser.py:121-133`; `openhands-tools/openhands/tools/preset/gpt5.py:61`.
- **[C8]** opencode@8d3fd1b, `packages/core/src/`: `session/compaction.ts:40-48,122-170,174-213,270-272,297-300,1224-1253`; `session/runner/to-llm-message.ts:438-450`; `tool-output.ts:14-15`. The 60,000 lead is based on its own observation that writing a summary takes 30 to 60 seconds (`compaction.ts:154-159`).
- **[C9]** btw@ab7fd35: a search for "compact", `set_turns` and `token_count` found no compaction; token display at `R/btw_client_app_core.R:602-628`.

Two patterns stand out:

- Cost pulls triggers below the window. Claude Code moved from the full 1M to 400K "to lower the cost of long sessions" ([notice](https://code.claude.com/docs/en/model-config#compaction-near-400k-on-a-1m-model)). Codex sets its catalog window to 272,000 for several models that allow 872,000. That number equals OpenAI's price step. That this is the reason is an inference.
- Length limits in words are rare. Among the runtimes above, only deputy sets one. Anthropic offers one prompt that says "Stay under 1,000 words by cutting finished tasks first", for Sonnet 5.6, and warns that it can drop file paths ([Sonnet 5.6 guide](https://platform.claude.com/docs/en/build-with-claude/prompt-engineering/prompting-claude-sonnet-5-6#keep-early-details)).

## 3. The providers' own compaction

### Anthropic, on demand (beta `compact-2026-09-04`) — the form Anthropic recommends

"Use on-demand compaction wherever it is available" ([overview](https://platform.claude.com/docs/en/build-with-claude/compaction#choose-how-to-compact)). Unless noted, facts are from [compaction on demand](https://platform.claude.com/docs/en/build-with-claude/compaction-on-demand).

Request: the ordinary request, plus one field.

```json
{ "model": "claude-opus-5-6", "max_tokens": 16000, "system": "...", "tools": [],
  "messages": ["...the turns to summarize..."],
  "compaction": { "type": "summarize", "instructions": "optional, up to 16,384 characters; replaces the default prompt" } }
```

Response:

```json
{ "content": [{ "type": "compaction", "content": "<readable summary>", "signature": "..." }],
  "stop_reason": "compaction",
  "usage": { "input_tokens": 0, "output_tokens": 0,
             "iterations": [{ "type": "compaction", "input_tokens": 144, "output_tokens": 276 }] } }
```

- **Trigger and minimum.** You decide. No minimum is documented.
- **What to send back.** The block, unchanged and with its signature, first in `messages`, in place of exactly the messages it covers. The beta header is needed on every request that carries it. Recent turns can follow word for word ([keep recent turns](https://platform.claude.com/docs/en/build-with-claude/compaction-keep-recent-turns)).
- **Where to cut.** No tool call may be left open. A cut between tool rounds is allowed, so this would fix point 2 of section 1.
- **Reasoning.** Thinking in kept turns stays valid if a preserved-thinking model wrote the summary, the kept turns directly follow the summarized ones unchanged, and `system` and `tools` do not change ([conditions](https://platform.claude.com/docs/en/build-with-claude/compaction-thinking-blocks)). Deputy can add its result-reader tool while compacting (`R/agent-context.R:500-513`), which breaks the last condition.
- **Cost.** Billed as an ordinary request, reported only in `usage.iterations`. The top-level counts are zero, so a client that reads only those records no cost.
- **Streaming.** The block arrives whole in one `content_block_start`.
- **Failure.** A 200 with empty `content` and another `stop_reason`. It is still billed. For Opus 5.6 set `max_tokens` to at least 16,000, because at 4,096 "it often returned no summary" ([Opus 5.6 guide](https://platform.claude.com/docs/en/build-with-claude/prompt-engineering/prompting-claude-opus-5-6#compaction-summaries)).
- **Lost.** Images, documents and fetched URLs in the summarized part.
- **Not allowed with it.** `context_management`, `stop_sequences`, `output_config.format`, or a forced `tool_choice`.
- **Models.** Fable 5 and later, Opus and Sonnet 4.6 and later, Haiku 5.5. Not Haiku 4.5. Offered on the Claude API, Bedrock, Google Cloud and Foundry ([background](https://platform.claude.com/docs/en/build-with-claude/compaction-background), front matter).
- **Background use.** Send the request, keep working on the full history, and swap the block in when it arrives ([background](https://platform.claude.com/docs/en/build-with-claude/compaction-background)).

### Anthropic, at a threshold (beta `compact-2026-01-12`)

From [compaction at a token threshold](https://platform.claude.com/docs/en/build-with-claude/compaction-threshold).

- Request: `context_management: {edits: [{type: "compact_20260112", trigger: {type: "input_tokens", value: 150000}, pause_after_compaction: false, instructions: null}]}`. The default is 150,000 and the minimum 50,000. The whole prompt counts, including the system prompt and cached tokens.
- Response: a `{"type": "compaction", "content": "..."}` block opens the ordinary reply. Append the reply as usual. The API ignores everything before the block. When streaming, the summary comes in a single `compaction_delta`.
- Kept turns lose their thinking (overview table, linked above). The system prompt still applies, and re-sending the block costs nothing extra.
- In Anthropic's test on Opus 5.5 and Fable 5.2, editing `system` or `tools` right after such a compaction still returned a 400 ([cost guide](https://platform.claude.com/docs/en/about-claude/models/optimizing-for-cost-and-intelligence)).

### OpenAI (Responses API)

From the [compaction guide](https://developers.openai.com/api/docs/guides/compaction), the [create reference](https://developers.openai.com/api/reference/resources/responses/methods/create) and the [compact reference](https://developers.openai.com/api/reference/resources/responses/methods/compact).

| Form | Request | Response | Notes |
| --- | --- | --- | --- |
| Server-side | `context_management: [{"type": "compaction", "compact_threshold": 200000}]` | a `{"type": "compaction", "id", "encrypted_content"}` item in the same stream, then the reply | `compact_threshold` minimum is 1,000; the default is not documented; 200,000 is the guide's example |
| Explicit | last input item `{"type": "compaction_trigger"}` | the compaction item | does not carry added tools or configuration updates |
| Standalone | `POST /responses/compact` | `{"object": "response.compaction", "output": [...], "usage": {...}}` | returns a whole new input list; use it unedited; omit `instructions`; the input must still fit the window |

- **Client duties.** Append the output items in order. Items before the newest compaction item may then be dropped, but not with `previous_response_id`. Send the request's `tools` again.
- **Reasoning.** "Our systems retain subsequent reasoning items despite the prefix being changed" ([keep prefix](https://developers.openai.com/api/docs/guides/keep-prefix-unchanged)).
- **Readable?** No. The item is "opaque and not intended to be human-interpretable".
- **Storage.** Works with `store = false`, which ellmer sends by default (ellmer@ce55a47 `R/provider-openai.R`, `chat_body`).

### Gemini

I found no compaction option for the models. The likely doc addresses returned a 404. The hosted Antigravity agent compacts by itself at about 135,000 tokens ([Antigravity agent](https://aistudio.google.com/docs/antigravity-agent)). Deputy needs its own summary there.

### Keeping a readable record

- Anthropic's summary is plain text, so it can be stored and shown to developers. Do not show it to end users: the model can copy confidential system text into it ([Sonnet 5.6 guide](https://platform.claude.com/docs/en/build-with-claude/prompt-engineering/prompting-claude-sonnet-5-6#hide-summaries)).
- OpenAI's item is encrypted. The only readable record is the client's own copy of the removed turns.
- Deputy already keeps that copy (`R/conversation-state.R:270-275`). PydanticAI does the same: it keeps the full history and marks the item `summary` or `opaque` (pydantic-ai@57ced53 `docs/capabilities/compaction.md:20-26`). Inference: with that copy, provider compaction loses no record, only a readable summary on OpenAI.
- The copy is also needed to change provider, because each provider reads only its own item.

## 4. When to compact, and what it costs

### Provider guidance

- **Long contexts perform worse.** "As token count grows, accuracy and recall degrade, a phenomenon known as context rot" ([context windows](https://platform.claude.com/docs/en/build-with-claude/context-windows)). OpenAI: compaction "keeps the model sharp" ([deployment checklist](https://developers.openai.com/api/docs/guides/deployment-checklist#leverage-compaction)). Neither gives a token number for this decline.
- **Compact at milestones, not every turn** ([OpenAI prompt guidance](https://developers.openai.com/api/docs/guides/prompt-guidance-gpt-5p6)). Claude Code gives the same advice ([prompt caching](https://code.claude.com/docs/en/prompt-caching#compacting-the-conversation)).
- **Repeated compaction loses facts.** Sonnet 5.6 "can lose details from early messages after several compactions", and kept just under 80% of file paths with the default prompt ([guide](https://platform.claude.com/docs/en/build-with-claude/prompt-engineering/prompting-claude-sonnet-5-6#compaction)). This argues against a low trigger.
- **Do not clear old tool results on new models.** "Don't use the prune on models with preserved thinking" ([cost guide](https://platform.claude.com/docs/en/about-claude/models/optimizing-for-cost-and-intelligence#manage-the-context-lifecycle)). On Sonnet 5.6, clearing old thinking and tool results can make long tasks "cost several times as much". OpenAI strongly recommends shortening outputs "before they're sent to the model for the first time" ([keep prefix](https://developers.openai.com/api/docs/guides/keep-prefix-unchanged)).
- **On an older model the picture was different.** On Sonnet 5, on a long triage job, clearing long results at task boundaries cut cost 39%, compaction at 80,000 cut it 32%, and server-side context editing added 4%. On a short job, compaction saved 7% and context editing cost 73% more ([cost guide, ref. 28](https://platform.claude.com/docs/en/about-claude/models/optimizing-for-cost-and-intelligence#refs)).
- **Editing the system prompt is the worst edit.** 25 tokens added at its start or end read nothing from the cache and wrote all 101,000 tokens again (same page, ref. 18).

### Prices used (USD per million tokens)

| Model | Input | Output | Cache write | Cache read | Step |
| --- | --- | --- | --- | --- | --- |
| Opus 5.6 | 4 | 20 | 5 (5 minutes) | 0.20 | none |
| GPT-6.2 Sol | 2 | 10 | 2.50 (30 minutes) | 0.10 | over 272,000: 4 / 15 / 5 / 0.20 |
| Haiku 5.5 | 0.10 | 0.50 | 0.125 (5 minutes) | 0.01 | over 100,000: 0.50 / 2.50 / 0.625 / 0.05 |

Sources: [Anthropic pricing](https://platform.claude.com/docs/en/about-claude/pricing), [OpenAI pricing](https://developers.openai.com/api/docs/pricing). A step applies to the whole request, and cached tokens count toward it.

### Assumptions

- One run, 60 tool rounds, no pause long enough to lose the cache.
- 10,000 tokens of system prompt and tools, and a 1,000-token task.
- Each round writes 500 output tokens and adds a tool result. Run A adds 5,000 tokens a round, B 2,000, C 14,000.
- Each request reads the previous prompt from the cache and writes only what is new.
- A compaction leaves 2,000 tokens of summary and 10,000 recent tokens, and may cut between tool rounds. Deputy cannot do that today.
- "Cached" compaction reuses the conversation's prefix. "Re-sent" is deputy's way: old turns as new text, then a changed system prompt.
- 70% of the window is 700,000 for Claude, and 645,400 for Sol, using its 922,000 input limit.
- No quality loss is priced, except the extra rounds in the third table.

Check: the script rebuilds Anthropic's measured Haiku sessions to within 6%.

| Trigger | Script | Anthropic measured |
| --- | --- | --- |
| none | $0.728 | $0.729 |
| 150,000 | $0.271 | $0.272 |
| 90,000 | $0.079 | $0.082 |
| 50,000 | $0.071 | $0.075 |

### Results

Number of compactions in brackets.

| Run, model | 32K | 100K | 200K | 70% of window | Never |
| --- | --- | --- | --- | --- | --- |
| **A** (grows to 306K) Opus 5.6 | $4.38 (19) | **$3.09** (3) | $3.32 (1) | $3.97 (0) | $3.97 |
| A, GPT-6.2 Sol | $2.19 (19) | **$1.54** (3) | $1.66 (1) | $2.29 (0) | $2.29 |
| A, Haiku 5.5 | **$0.118** (19) | $0.125 (3) | $0.357 (1) | $0.626 (0) | $0.626 |
| **B** (grows to 129K) Opus 5.6 | $2.47 (9) | **$1.94** (1) | $2.06 (0) | $2.06 (0) | $2.06 |
| B, GPT-6.2 Sol | $1.23 (9) | **$0.97** (1) | $1.03 (0) | $1.03 (0) | $1.03 |
| B, Haiku 5.5 | **$0.070** (9) | $0.072 (1) | $0.170 (0) | $0.170 (0) | $0.170 |
| **C** (grows to 837K) Opus 5.6 | $10.96 (58) | **$6.36** (9) | $6.37 (4) | $8.57 (1) | $9.71 |
| C, GPT-6.2 Sol | $5.48 (58) | **$3.18** (9) | $3.19 (4) | $6.40 (1) | $8.62 |
| C, Haiku 5.5 | **$0.283** (58) | $0.308 (9) | $0.650 (4) | $1.408 (1) | $1.763 |

Run A at finer steps, cached / re-sent:

| Model | 32K | 50K | 75K | 90K | 125K | 150K | 200K | 250K |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Opus 5.6 | $4.38 / 6.31 | 3.44 / 5.00 | 3.17 / 4.63 | 3.16 / 4.61 | 3.11 / 4.17 | 3.25 / 4.55 | 3.32 / 4.21 | 3.57 / 4.70 |
| GPT-6.2 Sol | $2.19 / 3.15 | 1.72 / 2.50 | 1.59 / 2.32 | 1.58 / 2.31 | 1.56 / 2.09 | 1.62 / 2.27 | 1.66 / 2.11 | 1.78 / 2.35 |
| Haiku 5.5 | $0.118 / .162 | .096 / .133 | .093 / .127 | .095 / .129 | .198 / .315 | .294 / .440 | .357 / .458 | .446 / .576 |

Run A when the model needs extra rounds after each compaction to look things up again:

| Model | 32K, 1 extra | 32K, 2 extra | 100K, 1 extra | 100K, 2 extra | 200K, 2 extra |
| --- | --- | --- | --- | --- | --- |
| Opus 5.6 | $6.43 | $12.50 | $3.23 | $3.39 | $3.44 |
| GPT-6.2 Sol | $3.21 | $6.25 | $1.62 | $1.70 | $1.72 |
| Haiku 5.5 | $0.174 | $0.338 | $0.129 | $0.135 | $0.378 |

With 3 extra rounds, a 32K trigger never finishes: each compaction frees room for fewer rounds than it adds.

What this shows:

- 32K is the most expensive trigger for Opus in every run, and it is fragile.
- For Opus and Sol, 100K and 200K are close. Fewer compactions lose less detail, so 150K to 200K is a fair choice (inference).
- For Haiku, the trigger must be under 100,000 by at least one round's growth. A trigger of exactly 100,000 makes the summary request itself pay the higher price.
- For Sol, 200K is safely under the 272,000 step. 70% of the window is far past it.
- If deputy keeps re-sending old turns uncached, compaction costs more than never compacting on Opus in run A at every trigger tried ($4.17 at best, against $3.97). Fix the request before tuning the number.
- Real savings depend on how fast context grows. The model ignores thinking tokens beyond the 500 output tokens.

## 5. Where to learn a model's window, output limit and price steps

### Provider endpoints

| Provider | Window | Output limit | Price steps | Source |
| --- | --- | --- | --- | --- |
| Anthropic `GET /v1/models` | `max_input_tokens`, may be null | `max_tokens`, may be null | no | [Models API](https://platform.claude.com/docs/en/api/models/list) |
| Gemini models endpoint | `inputTokenLimit` | `outputTokenLimit` | no | [models reference](https://aistudio.google.com/api-reference/models) |
| OpenAI `GET /v1/models` | **no** | **no** | no | [model object](https://developers.openai.com/api/reference/resources/models/methods/retrieve): only `id`, `created`, `object`, `owned_by`, `shutdown_date` |

OpenAI publishes the numbers only on its model pages, for example 1,050,000 window, 922,000 input and 128,000 output for [GPT-6.2 Sol](https://developers.openai.com/api/docs/models/gpt-6.2-sol).

### ellmer main: `Chat$get_max_context_length()`

It is on main only, not in 0.5.2, the version deputy requires (`DESCRIPTION:60`). References are to ellmer@ce55a47.

- **How it works.** It lists the provider's models once per R session, finds the current model, and returns one integer or `NA` (`R/chat.R:280-292`, `R/provider.R:408-436`). The first call is a blocking network request. A failed listing is not cached, so each later call tries again.
- **Matching.** Exact ID, `:latest` removed, one unique `vendor/model` match, or the newest dated snapshot (`R/provider.R:438-466`).
- **`NA` when** the provider has no listing, the listing fails with an HTTP error, the model is not listed, or the field is missing.

| ellmer provider | Data source | Result |
| --- | --- | --- |
| Claude | `max_input_tokens` (`R/provider-claude.R:1129`) | value |
| Gemini | `inputTokenLimit` (`R/provider-google.R:1286`) | value |
| OpenAI | `context_window` in `/models` (`R/provider-openai-compatible.R:648`; `ProviderOpenAI` inherits it, `R/provider-openai.R:150-152`) | **`NA` for every OpenAI model**, because OpenAI does not send the field (inference from code and docs; not called) |
| Bedrock, Portkey | none (`R/provider-aws.R:302,938`; `R/provider-portkey.R:159`) | always `NA` |
| OpenAI-compatible gateway | `context_window` | a value only if the gateway adds that field |
| OpenRouter, Mistral, DeepSeek, vLLM, Posit | each one's own field, for example vLLM's `max_model_len` (`R/provider-vllm.R:126`) | value |
| llama.cpp | `n_ctx` (`R/provider-llamacpp.R:168-170`) | the loaded context |
| Ollama, LM Studio | the model's maximum (`R/provider-ollama.R:233,264-268`; `R/provider-lmstudio.R:181`) | the maximum the model supports, which may be **larger** than the context the server loaded (inference) |

Two cautions:

- The generic listing reads `created` and `owned_by` from every entry (`R/provider-openai-compatible.R:640-642`), and only "not implemented" and HTTP errors are caught (`R/provider.R:428-432`). A gateway that omits those fields could raise an error instead of giving `NA` (inference from the code). Deputy should catch it.
- On ellmer 0.5.2 the only similar data is `models_openrouter()$context_length`.

### ellmer's price file

`data-raw/prices.json` on ellmer main (4,636 rows, updated 2026-12-21) stores a step as a second row with a `variant`: `above_100k_tokens` for `claude-haiku-5-5`, `above_272k_tokens` for `gpt-6.2-sol` ([file](https://raw.githubusercontent.com/tidyverse/ellmer/refs/heads/main/data-raw/prices.json)). So the step size can be read from the row name. There are three limits:

- The reader, `prices_get()`, is internal (`R/prices.R:28`). Only `models_update_prices()` and `token_usage()` are exported.
- It has no windows, output limits or cache-write prices. It has no row for `claude-opus-5-6` yet.
- ellmer's own cost figures look up a variant only by OpenAI service tier (`R/provider-openai.R:399`), and with none for Claude, so they do not apply the steps. Deputy's cost limits therefore count too little above a step (inference).

### Public tables

I downloaded all three on 2026-12-23. No key was needed.

| Table | Yardstick coverage | Window | Output limit | Price steps |
| --- | --- | --- | --- | --- |
| [LiteLLM](https://raw.githubusercontent.com/BerriAI/litellm/main/model_prices_and_context_window.json) (7,761 entries) | all | 1,000,000 Claude; 922,000 input for OpenAI; 1,048,576 Gemini | 128,000 Claude and OpenAI; 1,048,576 Gemini | `..._above_100k_tokens`, `..._above_272k_tokens` |
| [models.dev](https://models.dev/api.json) (330 providers) | all | 1,000,000; 1,050,000 with `input` 922,000; 1,048,576 | 128,000; Neon 65,536; Carbon 32,768 | `tiers` with a numeric `size`: 100000, 272000 |
| [OpenRouter](https://openrouter.ai/api/v1/models) (489 models) | all | 1,000,000; 1,050,000; 1,048,576 | 128,000; Gemini 943,718 | `pricing.overrides[].min_prompt_tokens`: 100000, 272000 |

"All" means Fable 5.2, Opus and Sonnet 5.6 and 5.5, Haiku 5.5, GPT-6.3 Astra, GPT-6.2 Sol and Astra, GPT-6.1 Terra, GPT-6 Luna, and Gemini 4 Neon and Carbon.

- They agree on every window. They disagree on Gemini's output limit. Google's page says 65,536 by default and up to 1,048,576 with [long decode](https://aistudio.google.com/docs/long-decode).
- **An unknown or gateway model is simply absent** from all three. A gateway alias such as `my-opus` matches nothing. Matching part of a name would be a guess.
- A gateway may enforce a smaller window than the table says. Claude Code states that it "can't detect a lower limit that the gateway or the server behind it enforces" and asks the user to set it ([gateways](https://code.claude.com/docs/en/model-config#context-window-behind-a-gateway)).
- Runtimes do use such tables. PydanticAI reads windows from its `genai-prices` data and opencode from models.dev, with a bundled copy (pydantic-ai@57ced53 `pydantic_ai_slim/pydantic_ai/_genai_prices.py:50-82`; opencode@8d3fd1b `packages/core/src/models-dev.ts`). Codex and the Agents SDK ship their own.

**Lookup order that fits (inference).** A value the user sets; then `get_max_context_length()` if the installed ellmer has it; then a small table inside deputy for OpenAI, holding window, input limit and step; then "unknown". Fetching a table at run time would add a network call to a third party, so it should not be a default.

## 6. What deputy's compaction promises today

Keep or drop is for #320. "At risk" says what a change would touch.

| Promise | Where | At risk if... |
| --- | --- | --- |
| **Large tool results are recoverable.** Over 64 KiB, the value is saved to disk under its SHA-256, with a preview and a `deputy://tool-result/...` reference. | `R/context-policy.R:140`; `R/tool-result-store.R:3-19,227-262` | the limit falls. It is safe to lower, because the cut happens before the model first sees the result. Codex, Claude Code and opencode cut at about 10,000 tokens, 30,000 to 50,000 characters, and 50 KiB. |
| **References survive the summary.** Even if the model omits them, deputy adds up to 8 under "Recoverable tool results:", or one catalog for more. | `R/agent-context.R:435-475`; `R/compaction-evidence.R:78-126` | the provider writes the summary. Then deputy must put this list in the next user message. The provider's block cannot be edited, and `system` must not change. |
| **The reader tool appears when needed.** | `R/agent-context.R:500-513`; `R/agent-tool-execution.R:434` | kept reasoning matters. Register the reader from the start instead. |
| **Files from failed compactions are removed; replaced catalogs are retired.** | `R/compaction-run.R:45-48`; `R/compaction-evidence.R:195-247` | nothing, if kept |
| **Summary attempts.** The agent's own model first, then each `summary_fallback_chats` entry, only after a transport failure. Each attempt is isolated: no history, tools, system prompt or callbacks. | `R/compaction-run.R:170-247,404`; `R/agent-context.R:4-49` | the summary request reuses the cached prefix. That is the opposite of isolation. Fallback chats would remain for when the provider's way fails. |
| **Failure.** `"error"` stops the run and changes nothing. `"text"` uses the first 200 characters of each turn, and keeps references. | `R/compaction-evidence.R:264-299`; `R/agent-context.R:784-818` | nothing, if kept |
| **Cancelling never installs a partial summary.** | `R/compaction-run.R:127-131` | nothing, if kept |
| **Stale plans are refused.** If the host edits the history while a summary is written, the swap fails. | `R/conversation-state.R:506-527` | background compaction. It needs "only appended since" to be allowed. |
| **Usage counts.** The request is counted when sent, tokens and cost when settled, all within the run's limits. Earlier usage survives the swap. | `R/compaction-run.R:295-302,357-370`; `R/agent-context.R:495,539-541` | provider compaction. Its usage is only in `usage.iterations`, which ellmer would have to read. |
| **Size estimates restart after compaction.** | `R/agent-context.R:529-531`; `R/context-estimation.R:445-504` | nothing, if kept |
| **Hooks.** `PreCompact` may cancel or supply the summary, `PostCompact` sees the result, and `PostModelRequest` fires for the summary request. | `R/agent-context.R:381-408,573-585`; `R/compaction-run.R:371-380` | threshold compaction. There the provider decides mid-request, so `PreCompact` cannot run first. On-demand compaction keeps all three. |
| **Events and result.** `compaction_start` and `compaction` events; `$last_compaction()` with method, usage, attempts and summary text. | `R/compaction-run.R:106-112`; `R/agent-context.R:552-572`; `R/agent.R:1170` | OpenAI's item: there is no summary text to report. A new method value would be needed. |
| **`get_turns()` is the whole conversation; `get_context_turns()` is what the model sees.** Removed turns stay, without runnable tools. Cleared results are restored. | `R/conversation-state.R:270-275`; `R/agent.R:1342-1388`; `dev/adr/0017-conversation-and-model-context.md:21-33` | nothing. This is the readable record that OpenAI's opaque item needs. |
| **Saved sessions keep both views.** Schema 3 stores `turns`, `compacted_turns`, `cleared_tool_results`, `system_prompt` and `compaction_summary`; other schemas are refused. | `R/conversation-state.R:329-337`; `R/agent-session.R:19,68-70` | the summary leaves the system prompt, or a signed or encrypted block must be saved. Either needs a new schema. |
| **The summary sits in the system prompt** between marked, checksummed lines. It survives `set_system_prompt()` and is dropped by `set_turns()`. | `R/conversation-state.R:72-102,339-355` | this is the part the evidence argues against most |
| **`$compact()` works by hand** outside a run, without fallback chats. | `R/agent.R:2159`; `R/agent-context.R:744-781` | nothing, if kept |
| **`$microcompact()`** replaces older tool results with a marker, with no model call. It is refused during a run. Originals stay in memory and in saved sessions. | `R/agent.R:2217-2231`; `R/conversation-state.R:398-472` | see below |

**On `$microcompact()` (inference).** It edits earlier turns. On models with preserved thinking, Anthropic says not to do this, and later thinking can get a 400. OpenAI drops the reasoning after the edit. It also breaks the cache from the first cleared result. It still suits older, local and gateway models without signed reasoning, and a conversation that has been idle past its cache lifetime. That supports keeping it as an explicit host action and never running it automatically. The model is also given no reference to a cleared value, so it cannot ask for it back.

**Hidden today, visible later (inference).** Deputy's compaction changes the system prompt, sometimes the tools, and removes earlier turns. On Claude 5.6 and Fable 5.2 any of these invalidates signed thinking in kept turns. ellmer drops thinking blocks that have no text (`R/provider-claude.R:965`), and new Claude models return empty text by default ([thinking settings](https://platform.claude.com/docs/en/build-with-claude/thinking/reference/configuration)), which hides the problem. It can already appear when a host turns on summarized thinking, because ellmer does send those blocks back. It will appear widely once ellmer sends empty ones.

## 7. What I could not confirm

- **Nothing was tested against a live API.** Provider behavior is from documentation.
- **OpenAI's compaction price.** I found no statement of how the compaction pass is billed inside a `context_management` request, or how many tokens an encrypted item counts for later. The cost model assumes an ordinary request.
- **OpenAI's default `compact_threshold`.** The reference gives only a minimum of 1,000. PydanticAI's source says OpenAI "picks a server-side default".
- **Quality by trigger.** No source gives scores at 32K, 100K and 200K. "Context rot" is stated without a threshold. The choice between 100K and 200K rests on cost and on the count of compactions.
- **Real context growth in deputy runs.** The 2,000, 5,000 and 14,000 tokens a round are assumptions. Measured runs would settle which table row applies.
- **Claude Code internals.** Where its summary goes, how much it keeps, and whether it uses the API's own compaction are not in the pages I read.
- **`get_max_context_length()` for OpenAI.** `NA` follows from the code and the API reference. I did not call it.
- **Ollama and LM Studio.** I did not confirm how often the loaded context is smaller than the reported maximum.
- **ellmer's plans.** #1152 is open and last changed on 2026-09-15. I found no date or pull request for it.
- **btw's tool-result limits** were not checked.
- **LangChain's provider packages** may expose provider compaction. I checked only the agent middleware.

## Appendix: the cost script

Saved at `scripts/compaction_cost.py`. It has no inputs, uses no network, and runs in under a second with `python3 -I scripts/compaction_cost.py`.

```python
"""Cost of one 60-round agent run at different compaction triggers.

Input: none. Output: Markdown tables on stdout. No network, no model calls.
Prices are USD per million tokens, from the list-price pages, 2026-12-23.
"""

M = 1e6
# (input, output, cache write, cache read); `step` = prompt size above which the
# `long` prices apply to the whole request, output included.
MODELS = {
    "Opus 5.6": dict(base=(4, 20, 5, 0.20), step=None, long=None, limit=1_000_000, seventy=700_000),
    "GPT-6.2 Sol": dict(base=(2, 10, 2.5, 0.10), step=272_000, long=(4, 15, 5, 0.20),
                        limit=922_000, seventy=645_400),
    "Haiku 5.5": dict(base=(0.10, 0.50, 0.125, 0.01), step=100_000, long=(0.50, 2.50, 0.625, 0.05),
                      limit=1_000_000, seventy=700_000),
}


def price(model, prompt):
    m = MODELS[model]
    return m["long"] if m["step"] and prompt > m["step"] else m["base"]


def request(model, read, write, out, fresh=0):
    """One request: `read` from cache, `write` to cache, `fresh` uncached and not cached."""
    pin, pout, pw, pr = price(model, read + write + fresh)
    return (read * pr + write * pw + fresh * pin + out * pout) / M


def run(model, trigger, rounds=60, prefix=10_000, task=1_000, out=500, result=4_500,
        summary=2_000, keep=10_000, style="cached", extra=0):
    """Simulate one run. Returns (total USD, compactions, compaction USD, largest prompt).

    style "cached":    the summary request reuses the conversation's cached prefix, and system
                       and tools stay unchanged (provider on-demand compaction; Claude Code).
    style "resend":    the summary request sends the old turns as new text, and the summary goes
                       into the system prompt, so the whole new prefix is written again (Deputy today).
    keep:              recent tokens kept word for word (a number, or a share of the trigger if < 1).
    extra:             extra rounds after each compaction, to look things up again.
    Returns None when the run never ends: each compaction adds as many rounds as it makes room for.
    """
    cached, ctx = 0, prefix + task          # tokens in cache; tokens in the next prompt
    total = comp_cost = 0.0
    n_comp = peak = 0
    todo = rounds
    kept_target = keep if keep >= 1 else keep * (trigger or 0)
    while todo > 0:
        if trigger and ctx > trigger:
            kept = min(kept_target, ctx - prefix)
            if style == "cached":
                c = request(model, cached, ctx - cached, summary)
                cached = prefix              # system and tools still match
            else:
                c = request(model, 0, ctx - prefix - kept, summary)
                cached = 0                   # new system prompt: nothing matches
            comp_cost += c
            total += c
            n_comp += 1
            ctx = prefix + summary + kept
            todo += extra
            if n_comp > 20 * rounds:
                return None
        total += request(model, cached, ctx - cached, out)
        peak = max(peak, ctx)
        cached = ctx                         # the whole prompt is now cached
        ctx += out + result
        todo -= 1
    return total, n_comp, comp_cost, peak


def check_haiku():
    """Rebuild Anthropic's published Haiku 5.5 test (45 turns of 10,000 tokens, 5,000 system)."""
    print("| Trigger | This model | Anthropic measured |\n| --- | --- | --- |")
    for trigger, seen in ((None, 0.729), (150_000, 0.272), (90_000, 0.082), (50_000, 0.075)):
        cached, ctx, total = 0, 5_000, 0.0
        for _ in range(45):
            ctx += 10_000
            if trigger and ctx >= trigger:
                total += request("Haiku 5.5", cached, ctx - cached, 400)
                cached, ctx = 5_000, 5_400
            total += request("Haiku 5.5", cached, ctx - cached, 10)
            cached = ctx
        print(f"| {trigger or 'none'} | ${total:.3f} | ${seen:.3f} |")


def table(title, **kw):
    print(f"\n**{title}**\n")
    print("| Model | 32K | 100K | 200K | 70% of window | never |\n| --- | --- | --- | --- | --- | --- |")
    for name, m in MODELS.items():
        cells = []
        for trigger in (32_000, 100_000, 200_000, m["seventy"], None):
            res = run(name, trigger, **kw)
            if res is None:
                cells.append("never ends")
                continue
            usd, n, _, peak = res
            mark = " (over the window)" if peak + 500 > m["limit"] else ""
            cells.append(f"${usd:.3f} ({n}x){mark}" if trigger else f"${usd:.3f}{mark}")
        print(f"| {name} | " + " | ".join(cells) + " |")


if __name__ == "__main__":
    print("Check against a published measurement\n")
    check_haiku()
    table("A. 5K tokens a round (311K in all), cached summary request, 10K kept, 2K summary")
    table("B. 2K a round (131K in all), same policy", result=1_500)
    table("C. 14K a round (851K in all), same policy", result=13_500)
    table("D. As A, but summary re-sends old turns uncached and edits the system prompt; keeps 50% of the trigger",
          style="resend", keep=0.5, summary=700)
    table("E. As A, plus 1 extra round after each compaction", extra=1)
    table("E2. As A, plus 2 extra rounds after each compaction", extra=2)

    print("\n**F. Trigger just under the price step, run A**\n")
    print("| Model | Trigger | Cost |\n| --- | --- | --- |")
    for name, trigger in (("Haiku 5.5", 90_000), ("Haiku 5.5", 100_000), ("GPT-6.2 Sol", 260_000),
                          ("GPT-6.2 Sol", 272_000)):
        usd, n, _, peak = run(name, trigger)
        print(f"| {name} | {trigger:,} | ${usd:.3f} ({n}x, largest prompt {peak:,}) |")

    print("\n**H. Sweep of run A: cached summary request / re-sent and system prompt edited (10K kept in both)**\n")
    sweep = (32_000, 50_000, 75_000, 90_000, 125_000, 150_000, 200_000, 250_000)
    print("| Model | " + " | ".join(f"{t // 1000}K" for t in sweep) + " |\n|" + " --- |" * (len(sweep) + 1))
    for name in MODELS:
        print(f"| {name} | " + " | ".join(
            f"${run(name, t)[0]:.3f} / ${run(name, t, style='resend', summary=2_000)[0]:.3f}" for t in sweep) + " |")

    print("\n**G. One compaction at 100K tokens: the summary request alone**\n")
    print("| Model | Reads the cache | Re-sends as new text |\n| --- | --- | --- |")
    for name in MODELS:
        a = request(name, 95_000, 5_000, 2_000)
        b = request(name, 0, 90_000, 2_000)
        print(f"| {name} | ${a:.4f} | ${b:.4f} |")
```
