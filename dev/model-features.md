# Model features and what Deputy does with each

What current Claude, OpenAI and Gemini models offer, what released ellmer lets
a host use, and what Deputy does with it. Users read `vignettes/model-settings.Rmd`
instead; this file is for deciding and tracking the work.

Last full check: December 23, 2026, with ellmer 0.5.2 and Deputy at `a8a7cbed`.
Deputy's column was updated on December 24 for the changes made since (#379).
Provider names come from the providers' documentation on that day. Nothing here
was run against a live model.

## Levels

| Level | Meaning |
| --- | --- |
| offered | Deputy has its own argument or function. Only for features the providers share. |
| checked | Permissions, hooks and limits apply. Required for anything that acts or spends. |
| carried | A host can turn it on through ellmer, and Deputy doesn't lose it. |
| broken | It can be turned on, but ellmer or Deputy loses it or reports it wrongly. |
| no | A host can't use it through released ellmer and Deputy. |

A row takes its worst level when providers differ, and the cell says which
provider that is. The 68 rows today: 9 offered, 3 checked, 20 carried,
4 broken, 32 no.

*api_args* in the ellmer column means that the host passes the provider's own
field in `api_args`. Those fields are in every model request of an Agent, of a
subagent that copies the lead's chat, and after `$set_model()`. They are not in
requests that count tokens or in `batch_chat()`. A subagent whose definition
names a `"provider/model"` on the lead's provider gets the account settings
among them, such as data residency (#336).

The decision column holds a proposal until its ticket closes.

## Keeping this file current

Update a row in the pull request that changes it, and set its level from what
the merged code does. Go through the whole file when:

- Deputy raises its minimum ellmer version;
- a provider releases a model that Deputy's defaults follow;
- a beta in the last section becomes generally available.

To check a row, read the provider's current page. Then send the request through
an Agent to a local server and look at the request body, the events and the
turns. `tests/testthat/test-model-settings.R` has servers that answer in each
provider's streaming format. Change the date and versions above after a full
check only, and correct the counts whenever a level changes.

## Reasoning and request settings

| Feature | Claude | OpenAI | Gemini | ellmer 0.5.2 | Deputy today | Decision | Ticket |
| --- | --- | --- | --- | --- | --- | --- | --- |
| Effort | `output_config.effort` | `reasoning.effort` | `thinking_level` | `params(reasoning_effort =)` | carried; subagents have `AgentDefinition(params =)` | Set on the chat and fixed for a conversation. No Deputy argument | #322 |
| Reasoning kept between tool rounds | signed `thinking` blocks | `reasoning` items | `thought` steps | Claude: dropped unless summaries are on. Others: yes | broken on Claude | Document the summaries setting. Asked ellmer to send signed empty thinking (tidyverse/ellmer#1270). No use of its internals | #321 |
| Reasoning summaries | `thinking.display` | `reasoning.summary` | `thinking_summaries` | Claude: api_args. Others: automatic once effort is set, otherwise api_args | carried; `content` events | Document for each provider. No Deputy argument | #322 |
| Reasoning mode and carry-over | none | `reasoning.mode`, `reasoning.context` | none | api_args; merges with effort | carried | Host sets the mode. Fallbacks keep reasoning only on a matching API, address and credentials. Text excerpts omit it (ADR-0039) | #322, #323 |
| Commentary or final answer marker | none | message `phase` | none | dropped when the conversation is sent back | broken on OpenAI | Ask ellmer | #322 |
| Output cap, stop sequences, seed | `max_tokens`, `stop_sequences` | `max_output_tokens` | `max_output_tokens`, `stop_sequences`, `seed` | `params()`; warns when a provider lacks one | carried | Nothing to do | none |
| Text verbosity | none | `text.verbosity` | none | api_args; merges with structured output | carried | Leave to the host | #322 |
| Instructions added mid-conversation | `role: "system"` message | `configuration_update` item | preview | no turn type for it; `messages` and `input` in api_args are ignored | no | Deputy adds only to the end of a conversation, as user text | #319 |
| Token probabilities | none | `top_logprobs` | none found | `params(log_probs =)`; values in `turn@json` | carried; not on models that always reason | Nothing to do | none |
| Model limits from the API | Models API | not checked | not checked | no context length | no | One default for every model, no table of windows | #320 |
| Token counting | yes | `/responses/input_tokens` | `countTokens` | `$token_count()`, without api_args | offered; decides when to compact, with an estimate when there is no count | Keep, with a local estimate when there is no count | #320 |

## Streaming, background, batches and live sessions

| Feature | Claude | OpenAI | Gemini | ellmer 0.5.2 | Deputy today | Decision | Ticket |
| --- | --- | --- | --- | --- | --- | --- | --- |
| Text streaming | yes | yes | yes | yes | offered; `$run()`, `$stream()` | Nothing to do | none |
| Tool-input streaming | `eager_input_streaming` | argument delta events | v1beta only | not passed on | no | Wait for ellmer | #329 |
| Background responses | none | `background` | `background` with `store: true` | api_args; no poll, cancel or resume | broken: a streamed reply works; `$compact()` and structured output don't, and a dropped reply is lost | Don't build it. Jobs outlive a process | #340 |
| Long decode | none | none | `continuation_token` | unknown finish reason | no; a partial answer is reported as cut off | Report it as cut off | #324 |
| Webhooks | none for messages | `response.completed` | preview | no | no | The host receives them itself | #340 |
| Persistent connection and steering | none | WebSocket mode, `response.steer` | not checked | HTTP requests only | no | Decline | #341 |
| Live voice and video | none | Realtime, Live | `gemini-live-1` | no | no | Decline | #341 |
| Batches | `/messages/batches` | `/v1/batches` | `generateContent` only | `batch_chat()`; drops tools and api_args | no; refuses an Agent and names the alternatives | Refuse an Agent, and name the alternatives | #335 |

## Caching, compaction and stored conversations

| Feature | Claude | OpenAI | Gemini | ellmer 0.5.2 | Deputy today | Decision | Ticket |
| --- | --- | --- | --- | --- | --- | --- | --- |
| Prompt caching | `cache_control` | automatic; `prompt_cache_options`, `prompt_cache_key` | automatic | Claude: `cache =`. Others: api_args | carried; Deputy adds only to a conversation's end, and compaction starts a new cache | Stop editing what was already sent | #319; #325 for cost |
| Cache diagnostics | `diagnostics.previous_message_id` | `prompt_cache_options.comparison_response_id` | none found | api_args, but the ID would have to change with each request | no | Use only in probes | #318 |
| Compaction by the provider | beta | `context_management` | none | the returned `compaction` item ends the turn with an error | no | Deputy writes its own summary | #320 |
| Automatic truncation | none | `truncation` | none | api_args | carried | Leave to the host | #320 |
| Conversation stored by the provider | beta threads | `previous_response_id`, `conversation` | `previous_interaction_id` | api_args sends the ID, and ellmer still sends the whole history | no | Decline: Deputy keeps the history | #341 |

## Tool calls

| Feature | Claude | OpenAI | Gemini | ellmer 0.5.2 | Deputy today | Decision | Ticket |
| --- | --- | --- | --- | --- | --- | --- | --- |
| Function tools | yes | yes | yes | yes | checked | Nothing to do | none |
| Limit on parallel calls | `disable_parallel_tool_use` | `parallel_tool_calls` | not found | api_args | carried | Leave to the host | #329 |
| Tool choice | `auto`, `none`; newer models reject forced use | `tool_choice`, `allowed_tools` | `auto`, `any`, `none`, `validated` | api_args | carried; the tools stay when a run wraps up | Keep the tools in the last request | #319 |
| Strict schemas | `strict` | `strict` | `validated` choice | OpenAI: always on. Claude: can't be set | no on Claude | Wait for ellmer | #329 |
| Input examples | `input_examples` | none | none | no | no | Wait for ellmer | #329 |
| Async tools | `status: "running"` | `async: true` | none found | no | no | Wait for ellmer. Background tasks cover delegated work | #329, #331 |
| Programmatic tool calls | `allowed_callers` | `programmatic_tool_calling` | none found | no; `caller` is lost when sent back | no for the providers' own; `RSession` and MCP Console cells can call the tools a host picks | Keep Deputy's own version, and check each call as if the model had made it | #329 |
| Free-form tools with grammars | none | `type: "custom"` | none found | the call ends the turn with an error | no | Wait for ellmer | #329 |
| Tool search and namespaces | `tool_search_tool_*`, `defer_loading` | `tool_search`, `namespace` | preview | no | offered; `tools_on_request()` | A lookup that Deputy runs | #327 |
| Images and documents in tool results | `image`, `document`, `search_result` blocks | image and file objects | images, documents, audio, video | sent in a user message after the results, or natively as a raw block in `ContentToolResult()` | carried, up to `ContextPolicy()`'s limits; a note says what was left out | Apply the documented image limits however a tool returns the image | #329 |

## Tools the provider runs

| Feature | Claude | OpenAI | Gemini | ellmer 0.5.2 | Deputy today | Decision | Ticket |
| --- | --- | --- | --- | --- | --- | --- | --- |
| Web search | `web_search_20260318` | `web_search` | `google_search` | yes; Claude's older `web_search_20250305` | checked by the tool's type; calls count toward `max_tool_calls` and are events, but fire no hooks | Check the tool's type, count its calls | #326 |
| Web fetch | `web_fetch_20260318` | part of `web_search` | `url_context` | yes | checked, as above | As above | #326 |
| Code execution | `code_execution_20260521` | `code_interpreter` | `code_execution` | the result ends the turn with an error | no; refused by name | Refuse until ellmer can read the result | #326 |
| File search | none | `file_search` | `file_search` | the result ends the turn with an error | no; refused | As above | #326 |
| Hosted shell and provider-hosted skills | `container.skills` | `shell`, skills | not checked | the result ends the turn with an error | no; refused, also in api_args | Refuse in api_args too | #326 and #328 |
| Hosted MCP | beta | `mcp` | `mcp_server` | the result ends the turn with an error | no; refused | Use Deputy's own MCP tools | #326 |
| Maps | none | none | `google_maps` | the result ends the turn with an error | no; refused | Refuse | #326 |
| Image generation tool | none | `image_generation` | none | becomes `ContentImageInline` | no; refused | Refuse | #326 |
| Limit on provider tool calls | `max_uses` per tool | `max_tool_calls` | not found | Claude: tool argument. OpenAI: api_args | carried; the calls also count toward `max_tool_calls` | Count the calls toward `max_tool_calls` | #326 |

## Provider-defined tools the host runs

| Feature | Claude | OpenAI | Gemini | ellmer 0.5.2 | Deputy today | Decision | Ticket |
| --- | --- | --- | --- | --- | --- | --- | --- |
| Memory | `memory_20250818` | none | none | sends the definition, can't run the call | no; refused | Wait, and use file tools limited to a folder | #339 |
| Shell, text editor, patches | `bash_20250124`, `text_editor_20250728` | `shell` with a local environment, `apply_patch` | none | as above; OpenAI's call ends the turn with an error | no; refused. Deputy's own shell and file tools do the same work | Improve Deputy's own shell and file tools | #330 |
| Computer use | `computer_toolset_20260801` | `computer` | `computer_use` | as above; Claude's `toolset_name` is lost when sent back | no; refused | Wait for ellmer | #339 |
| Browser use | `browser_toolset_20260801` | through `computer` | `computer_use` with a browser | as above | no; refused | Wait for ellmer | #339 |

## Files and media the host sends

| Feature | Claude | OpenAI | Gemini | ellmer 0.5.2 | Deputy today | Decision | Ticket |
| --- | --- | --- | --- | --- | --- | --- | --- |
| Uploaded files, by ID | Files API | `file_id` | Files API, kept 48 hours | `$file_upload()` | offered; `$file_upload()`. The model is told about files it can no longer open | Offer the upload method; name lost files in the summary | #337 |
| Images | yes | yes | yes | yes | carried | Nothing to do | none |
| PDFs and other documents | `document` | `input_file` | `document` | yes; Claude spreadsheets need code execution | carried for PDF and text; the model is told about files compaction removed | Name lost files in the summary | #337 |
| Audio input | none | `input_audio`, one model | `audio` | Gemini: uploads. OpenAI: wrong part type | no on OpenAI; carried on Gemini | Carry what ellmer carries | #337 |
| Video input | none | `input_video_reference`, one model | `video` | Gemini: uploads. OpenAI: no | no on OpenAI; carried on Gemini | As above | #337 |
| Media detail | none found | `detail` | `resolution` | OpenAI: remote images only, uploads are always `auto`. Gemini: no | no on Gemini | As above | #337 |

## What comes back

| Feature | Claude | OpenAI | Gemini | ellmer 0.5.2 | Deputy today | Decision | Ticket |
| --- | --- | --- | --- | --- | --- | --- | --- |
| Structured output | `output_config.format` | `text.format` | `response_format` | yes; a separate request without tools | offered; `type =`. A type the model can't return is refused before the run starts | Refuse those types before the run starts | #334 |
| Citations on the host's documents | `citations` | through `file_search` | through `file_search` | no setting on PDFs or uploads; works for raw `search_result` blocks from a tool | no for documents; carried for search results | Document the `search_result` route, wait for ellmer on documents | #338 |
| Citations in replies | text, page and search locations | `url_citation` and file types | URL, file and place types | `ContentCitation`; OpenAI and Gemini: URLs only. Never sent back | broken for file citations and when sent back; the others are kept in events, sessions and history | Wait for ellmer | #338 |
| Image output | none | through `image_generation` | image models only | `ContentImageInline` | carried in turns and saved sessions; no run event | Keep what arrives, never ask for it | #341 |
| Audio output | none | separate endpoints | speech models only | ends the turn with an error | no | Decline | #341 |
| Refusals | stop reason `refusal` | `refusal` content part | HTTP 400 | Claude: yes. OpenAI: an empty reply | offered; one finish reason on every provider, and `result$ending$refusal` | One name for a refusal on every provider | #324 |
| Pauses and failed schemas | `pause_turn`, `schema_enforcement_failed` | `incomplete` reasons | status `failed`, `incomplete` | a warning for unknown reasons | offered; `RunEndingCutOff` | Report anything unfinished as cut off | #324 |
| Length and window cut-offs | `max_tokens`, `model_context_window_exceeded` | `max_output_tokens` | `incomplete` | yes | offered; `RunEndingCutOff` | Nothing to do | #324 |

## Price, speed, identity and safety

| Feature | Claude | OpenAI | Gemini | ellmer 0.5.2 | Deputy today | Decision | Ticket |
| --- | --- | --- | --- | --- | --- | --- | --- |
| Cost of ordinary use | prices | prices | prices | no price for GPT-6.2 and 6.3, Claude 5.6, Fable 5.2 or `gemini-4-neon`; ignores cache writes and long-context prices | offered; `prices =`, and a cost limit checks the price before the first request | Say so before the first paid request; let a host give a price | #325 |
| Faster service | `speed: "fast"` | `service_tier`: `fast`, `ultrafast` | preview | api_args. Claude: standard price. OpenAI: `priority` priced; `fast` only when the reply says `priority` | carried; a run with a cost limit warns that its cost is a lower bound | Mark the cost as a lower bound | #325 |
| Cheaper service | legacy Priority Tier | `flex` | preview | `service_tier =` on `chat_openai()`, or api_args | carried | Nothing to do | none |
| Data residency | `inference_geo` | project setting and a regional `base_url` | not found | Claude: api_args. OpenAI: `base_url =`. Extra price not counted | carried; a `"provider/model"` subagent on the lead's provider keeps it, and on another it is an error | Carry it to subagents, or say that it's lost | #336 |
| End-user identifiers | `metadata.user_id` | `safety_identifier` | none; `user_metadata` is for webhooks | api_args | carried; a `"provider/model"` subagent on the lead's provider keeps them | As above | #336 |
| Safety settings and moderation | none | `moderation` | `safety_settings` | api_args; scores in `turn@json` | carried; as above | As above | #336 |
| Fast typed decisions | none | `/v1/decisions` | separate models | no | no; a separate endpoint | Nothing to do | none |

## Betas and previews

None needs a decision now. The last column says when to look again.

### Claude

| Feature | Marker | Look again when |
| --- | --- | --- |
| Compaction by the provider | `compact-2026-09-04` | ellmer accepts the `compaction` block (#320) |
| Context editing | `context-management-2025-06-27` | Probes show that Deputy's own trimming costs cache hits (#318) |
| Tool changes mid-conversation | `inline-tools-2026-09-15`, `mid-conversation-tool-changes-2026-07-01` | It leaves beta (#319) |
| Turn-scoped system messages | `mid-conversation-system-clear-at-2026-08-21` | ellmer supports system messages in a conversation |
| Controls for reasoning tied to history | `thinking-binding-controls-2026-08-01` | Probes find errors after Deputy's edits (#318) |
| Effort for one message | `mid-conversation-output-config-2026-07-01` | ellmer can send it; effort could then change in a conversation (#322) |
| Thinking updates and titles | `thinking-display-updates-2026-08-18`, `thinking-display-titles-2026-12-01` | They leave beta (#322) |
| Task budgets | `task-budgets-2026-03-13` | A model should see its limits (#332) |
| Fallback to another model | `server-side-fallback-2026-07-01` | The provider should switch models (#323, #324) |
| Resumable messages | `resumption-2026-10-08` | It leaves beta (#324) |
| Message threads | `message-threads-2026-08-12` | Provider-stored conversations are taken up (#341) |
| Hosted MCP and tunnels | `mcp-client-2026-11-21`, `mcp-tunnels-2026-06-22` | ellmer can read the results (#326) |
| Advisor tool | `advisor-tool-2026-03-01` | Provider tools that call another model have a rule (#326) |

### OpenAI

| Feature | Marker | Look again when |
| --- | --- | --- |
| Persistent reasoning | `reasoning.experimental.persistent` | Background responses are supported (#340) |
| Hosted subagents | `responses_multi_agent=v1` | It leaves beta and shows each subagent's tool calls (#331) |
| Discounted background windows | `background_options.completion_window` | Background responses are supported (#340) |
| Agents API | public beta | Not planned: OpenAI runs the agent |
| Transparent image backgrounds | preview | Image output is taken up (#341) |

### Gemini

| Feature | Marker | Look again when |
| --- | --- | --- |
| Provider tools beside function tools | preview | It is generally available; Deputy almost always has function tools (#326) |
| Structured output with tools | preview | One request should do both (#334) |
| Tool search | preview, v1beta | The other two providers' versions work through ellmer (#327) |
| Instructions and tools added mid-conversation | preview, v1beta | As above (#319) |
| Flex and priority service | preview | They are generally available (#325) |
| Webhooks | preview | Background responses are supported (#340) |
| YouTube links as input | preview | Files and media are taken up (#337) |
| Streamed tool arguments, video output | v1beta | They reach v1 |
| Full-duplex voice | v1beta | Live sessions are taken up (#341) |

## Left out

Separate endpoints, account features and automatic behavior aren't settings of
an agent run, so they have no row: moderation, transcription, speech, image and
embedding endpoints, managed agents, API tracing, text watermarks and data
retention programs. Bedrock, Vertex, Azure and Foundry aren't covered: their
features and beta headers differ.
