# ellmer 0.5.2: what callers can and can't use

**Basis**
- `file:line` refs are tag v0.5.2 (815d3d1e), `R/` in https://github.com/tidyverse/ellmer/tree/v0.5.2.
- [T] = I ran installed CRAN 0.5.2 offline with built request bodies or mocked responses. No live calls.
- [D] = provider docs fetched today. Unmarked = read from source.

## Most important
1. **Claude reasoning is dropped between tool rounds by default.** `as_json(ContentThinking)` returns nothing when the text is `""`, before it checks the signature (provider-claude.R:965). Claude 4.7 and later, including the default Sonnet 5.5, return empty text plus a signature by default [D]. The signed block is missing from the next request [T]. Anthropic says Claude then loses that reasoning, possibly without an error [D].
   - Not fixed on main; I found no issue for it.
   - Workaround: `api_args = list(thinking = list(type = "adaptive", display = "summarized"))`. The body is correct [T]; live effect untested.
2. **Unknown response blocks abort the turn** after the request has been made.
3. **`api_args$tools` is silently ignored once any tool is registered** [T]. `modifyList()` skips unnamed lists (utils.R:157). `include` behaves the same.

## 1. params()
- **Standard:** temperature, top_p, top_k, frequency_penalty, presence_penalty, seed, max_tokens, log_probs, stop_sequences, reasoning_effort, reasoning_tokens (params.R:29).
- **Unsupported standard names:** dropped with an `ellmer_unsupported_params` warning. Names in `...` pass through unchecked (params.R:67).
- **Claude (:261):** effort becomes adaptive thinking plus `output_config.effort`; tokens become `enabled`/`budget_tokens`.
  - Claude 4.7+ rejects budgets, and temperature other than 1 [D]. ellmer doesn't warn.
  - Setting both leaks a top-level `budget_tokens` [T].
- **OpenAI (provider-openai.R:190, 221):** effort becomes `reasoning{effort, summary:"auto"}`. No reasoning_tokens, seed, stop_sequences, top_k or presence_penalty.
- **Gemini (provider-google-interactions.R:97, 123):** effort becomes `thinking_level`; no budget. Vertex takes both (provider-google.R:314).
- **OpenAI verbosity:** use `api_args`. `params(text = )` collides with structured output [T].

## 2. Thinking
- **Claude:** non-empty signed and redacted blocks replay correctly [T]. Unsigned thinking is resent as `<thinking>` text (:969).
- **OpenAI:** encrypted reasoning is requested for o*, gpt-5* and gpt-6* and replayed verbatim [T] (:202, :514). The message `phase` is dropped [T]; OpenAI says to preserve it, naming GPT-5.4/5.5 [D].
- **Gemini:** thought steps replay verbatim [T] (interactions:231). **Vertex:** signatures survive only on function calls (provider-google.R:456).
- **Chat Completions:** only with `preserve_thinking = TRUE`.
- **`contents_record()`/`contents_replay()`:** preserves signatures [T]. A plain jsonlite round trip fails with "Unsupported version 1", because the version becomes an integer [T].
- **`set_turns()`:** stores turns unchanged (chat.R:82).
- **Switching providers:** Claude thinking goes to OpenAI as a bare `{"signature":…}` item, and Gemini thoughts go to Claude as signed thinking [T].

## 3. Caching
- **Claude:** `cache = "5m"` (default), `"1h"` or `"none"`. Breakpoints go on the system prompt and the last block of the last turn (:225, :788), with one TTL for both. Other placements: only top-level `cache_control` through `api_args`.
- **OpenAI:** no argument; `prompt_cache_key` passes through params [T]. Per-block breakpoints: not possible.
- **Gemini:** cached reads are counted; no cache controls.

## 4. Server tools
- **Exported:** `claude_tool_web_search` (20250305), `claude_tool_web_fetch` (20250910), `openai_tool_web_search`, `google_tool_web_search`, `google_tool_web_fetch`. No code execution.
- **Classes:** `ContentToolRequestSearch`/`Fetch` and `ContentToolResponseSearch`/`Fetch`. They don't inherit from `ContentToolRequest`, so tool callbacks don't fire [T].
- **Raw tools:** unexported `ellmer:::ToolBuiltIn(name, json)` works beside other tools [T]. Gemini sends only the tool's type and drops its config (interactions:210).

| Unknown block | Result [T] |
|---|---|
| Claude `compaction`, `*code_execution_tool_result`, `tool_search_tool_result`, `mcp_tool_use`/`_result` | Error (:527) |
| Claude `server_tool_use` other than web search/fetch | Silently dropped (:608) |
| OpenAI `compaction`, `tool_search_call`, `mcp_call`, `code_interpreter_call`, `file_search_call`, `custom_tool_call`, `computer_call` | Error (:375) |
| Gemini unknown step | Error (:450) |
| `caller` on a programmatic `tool_use` | Lost on replay; kept in `turn@json` |

## 5. Finish reasons
Exposed as `AssistantTurn@finish_reason` (turns.R:149); unmapped values are wrapped in `I()`.
- **Claude (:447):** success, tool_use, max_tokens, context_window, stop_sequence, content_filter (refusal).
- **OpenAI (:311):** success, tool_use, max_tokens, content_filter.
- **Gemini (:551):** success, tool_use; every `incomplete` becomes max_tokens.
- **Handling (turns.R:370):** truncation, filtering and unknown reasons warn in chat and error in structured calls.
- **pause_turn:** warns and stops; **not continued** [T].
- **OpenAI refusals:** empty turn, `"success"`, no warning [T] ([#1265](https://github.com/tidyverse/ellmer/issues/1265)).
- **Streaming Claude:** only the stop reason, stop sequence and usage are kept from `message_delta` (:415), so other fields there are lost.

## 6. Tool calls
- **Execution:** sync is sequential; async is `"concurrent"` (default) or `"sequential"` (chat.R:519).
- **Strict:** always on for `chat_openai()` (:89); no way to set it for Claude (:944).
- **tool_choice, parallel_tool_calls:** `api_args` only.
- **Images/PDFs in results:** the result says "See `<tool-content>` below" and the media follows as user content [T] (chat-tools-content.R). Native media results: not possible.
- **Tool-input streaming:** deltas are not surfaced.
- **defer_loading, input_examples, allowed_callers:** not possible on `tool()` ([#1128](https://github.com/tidyverse/ellmer/issues/1128)).

## 7. Structured output
- **Native:** OpenAI, Gemini, and Claude 4.5+ (:1154).
- **Forced tool call:** older Claude, types with additional properties, and Bedrock Converse. Opus 5.5/5.6 and Sonnet 5.5/5.6 reject forced tool choice [D], so additional-properties types should fail there.
- **With thinking:** yes, on the native path. **With tools:** no; tools are removed whenever `type` is set (chat.R:1051).

## 8. Tokens and cost
- **Recorded:** input, output, cached_input only (tokens.R:5). Claude cache writes are folded into input. OpenAI reasoning tokens go only to OpenTelemetry and `turn@json`.
- **Cost gaps:**
  - Claude cache writes are always priced at 1.25x (:540). 1M one-hour write tokens on Opus 5.5 gives $5 [T]; list price is $8 [D].
  - OpenAI cache writes are counted as plain input [T]; GPT-5.6+ bills them at 1.25x or 2.5x [D].
  - **Long-context steps are never applied**, though the table has the rows. 300k input on gpt-6.1-terra gives $0.30 instead of $0.60 [T]. This also affects gpt-6.2-sol (above 272K) and Haiku 5.5 (above 100K).
- **Prices** (input/output/cached per 1M). Installed table is dated 2026-11-09, main's 2026-12-21:

| Model | 0.5.2 | main |
|---|---|---|
| claude-opus-5-5 | 4/20/0.20 | same |
| claude-sonnet-5-5 | 2/10/0.10 | same |
| claude-opus-5-6 | missing, cost `NA` [T] | **missing** (list 4/20/0.20 [D]) |
| gpt-6.2-sol | missing | 2/10/0.10, plus long-context rows |
| gemini-4-neon | missing | 3/15/0.15 |

  All listed prices match provider docs [D]. `models_update_prices()` should fetch main's table (same schema); not run.
- **Counting:** `chat$token_count(..., include = "new"/"complete")` uses the Claude, OpenAI and Gemini/Vertex endpoints. With history, "complete" is last-turn usage plus the new content (chat.R:250).

## 9. Server-side context management
- **Claude compaction:** the request passes with `beta_headers` and `api_args$context_management` [T], but the returned block errors. Not usable.
- **Claude context editing (clearing):** `api_args` plus `beta_headers`. It should work because it adds no content block (inference).
- **OpenAI:** `store = FALSE` is hard-coded but can be overridden. `previous_response_id` passes, but ellmer still resends the full history [T]. Compaction items error.
- **Client-side:** `on_request_start()` plus `set_turns()` is the supported route.
- **Open:** [#1152](https://github.com/tidyverse/ellmer/issues/1152) (compaction), [#1196](https://github.com/tidyverse/ellmer/issues/1196) (server state).

## 10. Model metadata
- **0.5.2:** only `models_openrouter()` reports `context_length`. Nothing reports max output or capabilities.

## 11. Defaults
- Claude `claude-sonnet-5-5`, max_tokens 32000 (:97, :306). OpenAI `gpt-6.1-terra` (:72) and Gemini `gemini-3.8-flash` (provider-google.R:71), no max_tokens sent.

# What main adds (26 commits, unreleased)
- `Chat$get_max_context_length()` and a `max_context_length` column in `models_*()`. Still no max output or capabilities.
- Batch calls pass built-in tools, and error on `tool()` tools.
- `.error` for truncated or filtered parallel/batch structured results; `null` allowed for optional strict enums; `OPENAI_BASE_URL`; `chat_llamacpp()`.
- **Unchanged:** the thinking drop, unknown-block errors, pause_turn and cost logic.

**Open PRs**
- [#1262](https://github.com/tidyverse/ellmer/pull/1262): OpenAI free-form custom tools (draft)
- [#991](https://github.com/tidyverse/ellmer/pull/991): hosted MCP (has conflicts)
- [#1258](https://github.com/tidyverse/ellmer/pull/1258): thinking-enabled field (draft)
- [#1186](https://github.com/tidyverse/ellmer/pull/1186): cache writes in OpenTelemetry
- [#975](https://github.com/tidyverse/ellmer/pull/975): thinking deltas (has conflicts)

**Open issues**
- [#1140](https://github.com/tidyverse/ellmer/issues/1140) and [#928](https://github.com/tidyverse/ellmer/issues/928): more OpenAI tools, file_search
- [#910](https://github.com/tidyverse/ellmer/issues/910): Gemini images in tool results
- [#880](https://github.com/tidyverse/ellmer/issues/880): model metadata
- [#1248](https://github.com/tidyverse/ellmer/issues/1248): `stream_async()` blocks until headers arrive

Code execution and programmatic tool calling ([#1020](https://github.com/tidyverse/ellmer/pull/1020)) was closed unmerged. My searches found no issue for pause_turn, one-hour cache pricing or long-context pricing.

# Inferences, not tested live
- Mismatched cross-provider thinking blocks will probably be rejected.
- Turning on `display = "summarized"` means signed thinking is replayed. Claude 5.5+ ties those blocks to the earlier system prompt, tools and messages, and can return a 400 if they change [D]. Swapping tools, changing the system prompt or compacting mid-conversation could then fail; today the dropped blocks hide this.
- Batch costs look overstated: I saw no batch rate applied for Claude or Gemini.