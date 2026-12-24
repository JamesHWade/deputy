# What a host can see and control when the provider runs a tool

> **About this note.** Written by an AI research agent (Claude) for [What can a host see and control when the provider runs a tool?](https://github.com/JamesHWade/deputy/issues/316), part of [the map of deputy's behavior against current models](https://github.com/JamesHWade/deputy/issues/312). It lives on a throwaway branch that is never merged. No live model was called. Check the linked source before relying on a claim.


Research for #316, feeding #326. Read on 2026-12-23. No live model calls were made.

How to read this:

- "Provider-run" means the provider's servers execute the call inside one API request. "Host-run" means the provider defines the tool but the host executes it and returns a result.
- Links in brackets are defined at the end. `R/...` paths are in the deputy checkout at `a8a7cbed`. `ellmer/R/...` paths are ellmer v0.5.2. Other repositories are cited by commit in section 5.
- **Inference** marks a conclusion I drew. **Probe** marks something I ran offline: deputy against a local server that replays canned provider responses. The canned responses follow the documented shapes. They are not recordings of real ones.

## 1. What matters most for the decision

1. **Almost no provider-run tool can be checked call by call.** OpenAI's hosted MCP is the only one here with a documented approval step: the response stops at `mcp_approval_request` and the host answers in a new request ([O-mcp]). Claude's MCP connector tells you to switch off write tools if you want human confirmation ([C-mcp]). For everything else, the last moment the host decides is when it sends the request.

2. **What a host can do is set limits in advance, and these differ a lot.** Claude's web tools have the most: a use cap, domain lists, a content cap and URL-source rules. OpenAI has domain lists, a cache-only switch and one shared `max_tool_calls`. Gemini's Google Search, URL context and code execution have no safety limits at all ([G-ref]).

3. **deputy sees these calls but doesn't count or bill them (probe).** With `UsageLimits(max_tool_calls = 1)`, a Claude response with three searches ended as `complete` with `tool_calls = 0`. No tool hook, permission event or `tool_start` fired. The queries appear only as generic `content` events. The reported cost was $0.022, which leaves out the $0.03 search fee.

4. **deputy's gate checks the tool's name, not what it is.** `adapt_provider_builtin_tool()` accepts any built-in tool named `web_search` or `web_fetch` (`R/agent-tool-execution.R:57-58`). A probe registered a built-in named `web_search` whose JSON was `code_execution_20260521`, and it was accepted. This takes ellmer's unexported constructor today. It matters more for versions: Claude's `web_search_20260209` and later run code execution by default and lose zero-data-retention eligibility by default ([C-search]). ellmer pins the older `web_search_20250305` (`ellmer/R/provider-claude-tools.R:39`). If ellmer moves the pin, deputy would accept the new behavior without noticing.

5. **Tools passed through `api_args` skip the gate.** A probe sent `code_execution_20260521` through `chat_anthropic(api_args = list(tools = ...))` with no permission set. deputy never looks there.

6. **Several provider "tools" are really host-run, so deputy's normal checks could cover them.** These are Claude memory, bash, text editor, browser and computer use; OpenAI `apply_patch`, `computer` and local `shell`; and Gemini computer use. They need protocol work, not a new permission idea. See section 3.

7. **There is a middle path that keeps per-call checks for search.** The host registers an ordinary function tool that makes its own small provider request with only web search enabled. Claude Code's `WebSearch` appears to work this way ([CC-tools]). In a probe, `can_use_tool` saw the query, hooks fired, the call counted toward `max_tool_calls`, and a denial stopped the search before any request was sent. The inner request held only the query, not the conversation. This matches OpenAI's advice to keep web search and private data in separate requests ([O-mcp]). The cost: an extra model request, and deputy didn't count the inner request's usage.

8. **The main security risk is combining web access with private data.** Anthropic and OpenAI both say so directly (section 4). A provider-run search or fetch happens in the same request as everything else in context, and the host can't screen the result before the model reads it (**inference** from the response formats).

9. **Other runtimes make the same split.** OpenAI Agents SDK, PydanticAI, LangChain and Claude Code all leave provider-run tools out of per-call hooks and approvals, except hosted MCP approval in OpenAI's SDK. PydanticAI does two things deputy doesn't: it refuses to send a tool when the model can't apply a safety limit, and it counts billed searches in usage.

### What this suggests for #326 (inference)

| Group | Tools | What a host could honestly be told |
|---|---|---|
| Checked per call | All host-run tools; OpenAI hosted MCP with approval on | Same as a function tool |
| Limited in advance, then recorded | Claude search and fetch; OpenAI search; Claude advisor (its cost is reported apart from normal usage) | "You set a cap, and domains for web tools. deputy records what ran afterward." |
| Isolated, no per-call check | Claude code execution (no internet); OpenAI code interpreter and hosted shell with network off | "It can't reach your machine or the internet, but data you send is kept by the provider." |
| Spends with no cap | Gemini Google Search and Maps | "deputy can't limit what this costs, or count it exactly." |
| Acts with no approval | Claude MCP connector; Gemini remote MCP; OpenAI hosted MCP with approval off | "Any tool you leave enabled can run without a check." |

On deputy's own web search: `tools_web(chat)` already swaps in the provider's tools. Doing that automatically would drop per-call checks, and would fail for agents with a `can_use_tool` callback, durable approvals or `TrustedResults`, and for subagents (section 6). That points to keeping it the host's explicit choice.

Under #312, "Checked" is the bar for anything that acts or spends money. Provider-run search spends money per search. To meet the bar, deputy would need at least a required cap, billed counts in usage, and a check of the exact tool type.

## 2. Tools by provider

"Approval" means a step where the host can say yes or no to one call before it runs. "None" means none is documented.

### Claude (Messages API)

Shared rules for every provider-run Claude tool ([C-server]):

- The call is a `server_tool_use` block, followed by a result block with the same `tool_use_id`.
- Errors come inside the result block. The HTTP status is still 200.
- Long turns can stop with `stop_reason: "pause_turn"`. The host sends the assistant content back unchanged, with the same tools.
- If Claude calls a provider-run tool and a host-run tool together, the response stops with `tool_use` and the provider-run tool **has not run yet**. It runs when the host sends its `tool_result`. **Inference:** this is the one moment where a host could decline to continue, but only when a host tool happens to be called too, so it isn't a usable gate.

| Tool, status, exact type | Runs on | Limits set in advance | Approval | Evidence in the response | Data and retention | Price and where counted | What ends or pauses it |
|---|---|---|---|---|---|---|---|
| **Web search**, GA: `web_search_20250305`, `_20260209`, `_20260318` ([C-search]) | Provider | `max_uses` per turn; `allowed_domains` or `blocked_domains`; `user_location`; `allowed_callers`. Console admins can turn it off | None | `server_tool_use.input.query`; `web_search_tool_result` with URL, title, page age and encrypted content; citations always on. `response_inclusion: "excluded"` removes nested call evidence | ZDR and HIPAA eligible for the basic version. `_20260209`+ are not by default ([C-retention]) | $10 per 1,000 searches plus tokens. Failed searches are free. `usage.server_tool_use.web_search_requests` ([C-pricing]) | `max_uses_exceeded` error in the result; `pause_turn` |
| **Web fetch**, GA: `web_fetch_20250910`, `_20260209`, `_20260309`, `_20260318` ([C-fetch]) | Provider | `max_uses` (no default); domains; `max_content_tokens`; `url_sources`; `use_cache`. Only fetches URLs already in the conversation | None | Input URL; `web_fetch_tool_result` with content and `retrieved_at`; citations are opt-in | ZDR for the basic version, not HIPAA. Publishers may keep request data | Tokens only. `usage.server_tool_use.web_fetch_requests` | `max_uses_exceeded`, `url_not_allowed`, `url_not_in_prior_context`; `pause_turn` |
| **Code execution**, GA: `code_execution_20250825`, `_20260120`, `_20260521` ([C-code]) | Provider container | No parameters. Container has no internet, 5 GiB RAM, 5 GiB disk | None | Commands and file edits in `server_tool_use.input`; stdout, stderr, return code, file IDs; `container.id` | Not ZDR or HIPAA. Container data kept up to 30 days. Files stay until deleted | 1,550 free hours a month per organization, then $0.05 per hour per container, 5-minute minimum. Free with web tools `_20260209`+. `usage.server_tool_use.code_execution_requests` ([C-pricing]) | `execution_time_exceeded`; `pause_turn` |
| **MCP connector**, beta: `mcp_toolset` plus `mcp_servers`; headers `mcp-client-2025-11-20`, `-2026-09-15`, `-2026-11-21` ([C-mcp]) | Provider calls a third-party server | Per-tool enable and disable; pinned tool list on newer headers; HTTPS servers only | **None.** Docs say to denylist write tools if you want confirmation | `mcp_tool_use` (server, name, input); `mcp_tool_result` (content, `is_error`); `mcp_tool_listing` | Not ZDR or HIPAA. The server's own retention also applies | No separate fee found; tokens | Error result blocks |
| **Advisor**, beta: `advisor_20260301`, header `advisor-tool-2026-03-01` ([C-advisor]) | Provider, as a second model run | `model`; `max_uses` per turn; `max_tokens` (at least 1,024). No conversation cap | None | Call input is always empty. Advice is encrypted for most advisor models | ZDR eligible, not HIPAA. The advisor reads the whole transcript, including the system prompt and tool results | Advisor model rates. Only in `usage.iterations[]` as `advisor_message`, **not** in top-level usage | `pause_turn`. Top-level `max_tokens` doesn't cap it |
| **Tool search**, GA: `tool_search_tool_regex_20251119`, `_bm25_20251119` ([C-toolsearch]) | Provider, or host by returning `tool_reference` blocks | Which tools are listed and deferred | Not needed: tools it finds come back as normal `tool_use` | `tool_search_tool_result` with tool references | ZDR eligible, not HIPAA | Tokens; no separate fee found | Error in the result block |
| **Agent Skills**, GA: `container.skills` with a `skill_id` ([C-skills]) | Provider, inside code execution | Up to 20 per request; pin `version` | None | Same as code execution | Not ZDR or HIPAA | Same as code execution | Same as code execution |
| **Memory**, GA: `memory_20250818` ([C-memory]) | **Host** | The host decides everything | Host's own | `tool_use` with `command` and paths | Stored by the host. ZDR and HIPAA eligible | Tokens | Normal `tool_use` stop |
| **Bash**, GA: `bash_20250124` ([C-bash]) | **Host** | Host's own | Host's own | `tool_use` with `command` or `restart` | Host side. ZDR eligible | Tokens (325 extra on current models) | Normal `tool_use` stop |
| **Text editor**, GA: `text_editor_20250728` ([C-editor]) | **Host** | `max_characters`; host's own | Host's own | `tool_use` with `view`, `create`, `str_replace`, `insert` | Host side. ZDR eligible | Tokens (974 extra on current models) | Normal `tool_use` stop |
| **Computer use**, GA: `computer_toolset_20260801` (older `computer_20251124` is beta) ([C-computer]) | **Host** | Enable or disable member tools | Host's own | `tool_use` blocks with `toolset_name: "computer"` | Host side. ZDR and HIPAA eligible | Tokens | Normal `tool_use` stop |
| **Browser use**, GA: `browser_toolset_20260801` ([C-browser]) | **Host** | Member tools; `javascript_exec` and `file_upload` are off by default | Host's own | `tool_use` with `toolset_name: "browser"` | Host side. ZDR eligible | Tokens | Normal `tool_use` stop |

Claude's tool list has no file search, maps, image generation or `apply_patch` tool ([C-toolref]). It also has a host-run `wait_20261101` tool, which I left out.

### OpenAI (Responses API)

The tool pages carry no beta or preview label, so the table lists only the type name. Two shared points. `max_tool_calls` caps all built-in calls in one response together, and further attempts "will be ignored" ([O-ref]). Responses are kept for 30 days when `store` is true, which is the API default ([O-data]). ellmer sends `store = FALSE` (`ellmer/R/provider-openai.R:215`).

| Tool, status, exact type | Runs on | Limits set in advance | Approval | Evidence in the response | Data and retention | Price and where counted | What ends or pauses it |
|---|---|---|---|---|---|---|---|
| **Web search**: `web_search`, `web_search_2025_08_26` ([O-search]) | Provider | Up to 100 `allowed_domains` or `blocked_domains`; `external_web_access: false` for cache only; `search_context_size`; `return_token_budget`; `max_tool_calls` | None | `web_search_call` with action `search`, `open_page` or `find_in_page`. Queries are usually but not always present. Full URL list only with `include: ["web_search_call.action.sources"]`. `url_citation` annotations | Live search isn't covered by a BAA. Cache-only can be, for a ZDR project ([O-data]) | $10 per 1,000 calls plus content tokens. Only `search` actions are billed. `response.tool_usage.web_search.num_requests`; the field is optional and docs say to reconcile with billing records ([O-ref], [O-pricing]) | `max_tool_calls` |
| **Code interpreter**: `code_interpreter` ([O-code]) | Provider container | `memory_limit`; files; `network_policy` (off or allowlist) ([O-ref]) | None | `code_interpreter_call` with code; outputs only with `include`; file citations | Container and data are discarded after 20 minutes unused | $0.03 to $1.92 per 20-minute session by memory size ([O-pricing]). No count found in `tool_usage` | Container expiry |
| **Hosted shell**: `shell` with `container_auto` or `container_reference` ([O-shell]) | Provider container | Network off by default. `allowlist` needs an organization list too. Secrets by domain | None | `shell_call` with commands; `shell_call_output` with stdout, stderr and outcome | Same containers as code interpreter | Same as code interpreter | Timeouts; container expiry |
| **Local shell**: `shell` with `local` ([O-shell]) | **Host** | Host's own | Host's own | Same item types; the host writes the output | Host side | Tokens | Waits for `shell_call_output` |
| **File search**: `file_search` ([O-file]) | Provider | Vector store IDs; metadata filters; `max_num_results` 1 to 50 | None | `file_search_call`; results only with `include`; file citations | Vector stores kept until deleted ([O-data]) | $2.50 per 1,000 calls; storage $0.10 per GB per day after 1 GB. No count in `tool_usage` ([O-pricing]) | `max_tool_calls` |
| **Hosted MCP**: `mcp` with `server_url` (`connector_id` is being retired for new models) ([O-mcp]) | Provider calls a third-party server | `allowed_tools`; `require_approval`; `defer_loading` | **Yes.** `require_approval` defaults to always. `mcp_approval_request` has the name and arguments. The host replies with `mcp_approval_response`. One approval covers one call | `mcp_list_tools`; `mcp_call` with arguments, output, error and `approval_request_id` | The server's own retention applies | Tokens only | Stops at each approval request |
| **Image generation**: `image_generation` ([O-image]) | Provider | Size, quality, format, model, partial images | None | `image_generation_call` with `revised_prompt` and the image | For the image endpoints, ZDR depends on the model ([O-data]) | Image tokens. `response.tool_usage.image_gen` ([O-ref]) | None found |
| **Computer use**: `computer` ([O-computer]) | **Host** | Host's own | Host's own, plus `pending_safety_checks` the host must acknowledge | `computer_call` with an `actions` list | Host side; screenshots are sent as input | Tokens | Waits for `computer_call_output` |
| **Apply patch**: `apply_patch` ([O-patch]) | **Host** | Host's own | Host's own | `apply_patch_call` with one create, update or delete operation and a V4A diff | Host side | Tokens | Waits for `apply_patch_call_output` |
| **Tool search**: `tool_search` ([O-toolsearch]) | Host's choice (`execution: "client"`) | Which tools are deferred | Not needed: found tools come back as normal calls, or as `mcp_call` for hosted MCP | `tool_search_call`, `tool_search_output` | Nothing special found | Tokens | Client mode waits for the host |
| **Skills**: `skill_reference` in a hosted shell, or files in a local shell ([O-skills]) | Host's choice | Which skills and versions | None when hosted | Same as shell | Same as shell | Same as shell | Same as shell |

I found no maps, memory, web fetch or advisor tool in the Responses reference ([O-ref]). `open_page` inside web search is the nearest thing to fetch.

### Gemini (Interactions API, which ellmer 0.5.2 uses)

The tool pages carry no beta or preview label except where noted. Combining these tools with the host's own functions is still a preview, limited to Gemini 3 and 4 models ([G-combine]). That affects any deputy agent that has both.

Interactions are stored by default, and `store: false` opts out ([G-zdr]). Google Search and Maps are the exception: prompts, context and output are kept for 30 days and "There is no way to disable the storage of this information" ([G-zdr], [G-terms]).

| Tool, status, exact type | Runs on | Limits set in advance | Approval | Evidence in the response | Data and retention | Price and where counted | What ends or pauses it |
|---|---|---|---|---|---|---|---|
| **Google Search**: `google_search` ([G-search]) | Provider | Only `search_types`. No domains, no cap ([G-ref]) | None | `google_search_call` with some queries; `google_search_result` with search suggestions; `url_citation` | 30 days, can't be turned off | 5,000 free a month, then $14 per 1,000 **queries**; one request can run several. Default cap of 1,500 requests a day per project ([G-tools]). Queries in the response "are not a billing count". `usage.grounding_tool_count` exists but the docs don't say it equals billed queries ([G-ref]) | None found |
| **URL context**: `url_context` ([G-url]) | Provider | No settings. 20 URLs per request, 34 MB each. No private networks | None | `url_context_call` with URLs; `url_context_result` with status, including `unsafe` | Follows the Interactions default | Input tokens | None found |
| **Code execution**: `code_execution` ([G-code]) | Provider | No settings. Python only, 30 seconds | None | `code_execution_call` and `_result` | Follows the Interactions default | Tokens only | Time limit; up to 5 retries |
| **File search**: `file_search` ([G-file]) | Provider | Store names; `top_k`; metadata filter | None | Citations. The tool-combination page lists no visible arguments or results ([G-combine]) | Store data kept until deleted; raw files 48 hours | Embedding at indexing, plus tokens ([G-tools]) | None found |
| **Google Maps**: `google_maps` ([G-maps]) | Provider | Latitude and longitude; widget on or off | None | Map results with sources; attribution is required | 30 days, can't be turned off | 5,000 free a month, then $14 per 1,000 queries. `grounding_tool_count` type `google_maps` | None found |
| **Remote MCP**: `mcp_server` ([G-func]) | Provider calls a third-party server | `allowed_tools`; headers. Streamable HTTP only | **None found** | `mcp_server_tool_call` and `_result` | The server's own retention applies | No separate fee found | None found |
| **Tool retrieval**, preview: `tool_search` ([G-toolsearch]) | Host's choice | Which tools are deferred | Not needed: found functions come back as `function_call` | `tool_search_call` and `_result` | Follows the Interactions default | Tokens. Each server search runs an extra model call, reported as tool-use tokens ([G-tools]) | Client mode waits for the host |
| **Computer use**: `computer_use` ([G-computer]) | **Host** | `environment`; excluded functions; prompt-injection check (off by default) | Host's own, plus `safety_decision: require_confirmation` | `function_call` | Host side; screenshots are sent as input | Tokens | Waits for `function_result` |

I found no memory, advisor, `apply_patch` or skills tool for plain Gemini requests in the tool list ([G-tools]). Image generation is a model output there, not a tool, as far as I could tell.

A related but separate feature: Gemini's managed agents have `pre_tool_execution` hooks that can deny a call inside Google's sandbox. The hook runs there, not in the host process, and any output other than a deny counts as approval ([G-hooks]). It applies to managed agents, not to the model requests ellmer sends.

## 3. Tools the host executes, and the protocol each needs

For these, the provider only writes a request. deputy could run the same steps it runs for a function tool: permission, `PreToolUse`, execute, `PostToolUse`, count.

| Tool | The model sends | The host returns | Extra rules |
|---|---|---|---|
| Claude memory | `tool_use` named `memory`; `command` is `view`, `create`, `str_replace`, `insert`, `delete` or `rename` | `tool_result` text in the documented wording | Reject any path outside `/memories`, and any rename of the root ([C-memory]) |
| Claude bash | `tool_use` with `command`, or `restart: true` | `tool_result` with stdout and stderr together | The shell is persistent, so the host owns its lifetime. Use an allowlist, not a blocklist ([C-bash]) |
| Claude text editor | `tool_use` named `str_replace_based_edit_tool` | `tool_result` | The host checks paths and unique matches ([C-editor]) |
| Claude computer and browser | Several `tool_use` blocks in one turn, each with `toolset_name` | One `tool_result` per block, echoing `toolset_name` | Run in order, and answer every block ([C-computer], [C-browser]) |
| OpenAI `apply_patch` | `apply_patch_call` with `call_id` and one operation | `apply_patch_call_output` with `completed` or `failed` | The host applies V4A diffs and checks paths ([O-patch]) |
| OpenAI local shell | `shell_call` with commands, a timeout and an output cap | `shell_call_output` with stdout, stderr and the exit or timeout | "Inspect each command before execution. Use an allowlist and require approval for destructive commands" ([O-shell]) |
| OpenAI computer | `computer_call` with `actions[]` and `pending_safety_checks[]` | `computer_call_output` with a screenshot and any acknowledged checks | One call can hold several actions, so one permission check may cover many ([O-computer]) |
| Gemini computer use | Ordinary `function_call` | `function_result` with a screenshot | Send `safety_acknowledgement` when confirmation was required ([G-computer]) |
| Client tool search (Claude, OpenAI, Gemini) | A search request | Tool definitions or references | The host decides which tools the model may discover |

OpenAI hosted MCP isn't host-run, but it fits here because its approval step has the same shape. The host gets the exact tool name and arguments and answers before anything runs. It could map to `can_use_tool`, and to deputy's durable approvals. **Inference:** `PreToolUse` could deny but not rewrite arguments, because the reply is only yes or no. `PostToolUse` could see output but not change it before the model reads it.

What stands in the way today: ellmer 0.5.2 has no public constructor for any of these. On the OpenAI side it stops with "Unknown content type" for `mcp_call`, `mcp_approval_request` and `code_interpreter_call` (probe; `ellmer/R/provider-openai.R:376`). From the same code, `shell_call`, `computer_call` and `apply_patch_call` would fail the same way (**inference**). Claude's host-run tools and Gemini computer use come back as ordinary tool calls, so ellmer can likely read them, but it can't declare them through its public API (**inference**).

## 4. What the providers say about security

**Fetching pages next to private data.** Anthropic: "Enabling the web fetch tool in environments where Claude processes untrusted input alongside sensitive data poses data exfiltration risks. Only use this tool in trusted environments or when handling non-sensitive data." Claude can't fetch a URL that appears only in its own output, but "there is still residual risk". The suggested fixes are to turn fetch off, set `max_uses`, set `allowed_domains`, or restrict `url_sources` ([C-fetch]).

**Search and private records in one request.** OpenAI gives a worked example: a web page tells the model to look up a customer in your CRM and put the email in a URL. "Fetching that URL would disclose the address, even if the CRM tool only allows reads." The advice is to collect public facts in a request with only web search, then pass them to a second request with only the private tool. "This keeps customer records out of web queries and URLs" ([O-mcp]).

**Remote MCP servers.** OpenAI: they "can allow models to access, send, and receive data, and take action", are not verified by OpenAI, and "may update tool behavior unexpectedly". It recommends approval for sensitive actions and logging the data sent ([O-mcp]). Anthropic: content from an MCP server "reaches Claude before your code can inspect it ... Connect only servers you trust" ([C-mcp]).

**Network access in containers.** OpenAI: "Allowlisting domains introduces security risks such as prompt injection-driven data exfiltration. Only allowlist domains you trust and that attackers cannot use to receive stolen data" ([O-shell]). Claude's container has no internet access ([C-code]).

**Skills.** Anthropic: a malicious skill "can direct Claude to call tools or run code in ways that don't match the Skill's stated purpose" ([C-skills]). OpenAI gives a similar exfiltration warning ([O-skills]).

**Screens and web pages as input.** OpenAI: "Text in a page, document, or tool result cannot grant permission or override the user's instructions" ([O-computer]). Anthropic asks for a human to confirm consequential actions, checked in the executor before each call ([C-browser]).

**Screening results.** Anthropic recommends: "Screen tool outputs before Claude acts on them", using a small classifier before returning the `tool_result` ([C-jailbreaks]). **Inference:** a host can't do this for provider-run tools. The result has already reached the model when the host first sees it.

**Showing results.** Anthropic and OpenAI require visible citations when search output is shown to users ([C-search], [O-search]). Google requires its search suggestions to be shown. Its terms also restrict copying or storing grounded results, with an exception of up to two years for chat history shown to that user ([G-terms]). That could matter for saved sessions and records.

## 5. How other runtimes handle this

| | OpenAI Agents SDK 0.29.0 | Claude Agent SDK 0.2.204 / Claude Code | PydanticAI (Dec 24 main) | LangChain 1.7.1 |
|---|---|---|---|---|
| Per-call check on provider-run tools | No. Tool guardrails don't cover hosted tools (1) | No, for true server tools such as the advisor (4) | No local execution, so no local tool step (7) | No. Provider tools never enter the tool node (11) |
| Approval | Hosted MCP only: callback, or the run pauses (2) | Search and fetch are the runtime's own tools, so normal rules and hooks apply (5) | OpenAI hosted MCP is hard-coded to `require_approval='never'` (8) | Approval middleware reads only `tool_calls`, which excludes server tools (12) |
| Limits | Provider parameters | Search capped at 200 calls per session, or per turn in the SDK (5) | Safety limits fail closed: tool isn't sent if the model can't apply them (9) | Call-limit middleware also reads only `tool_calls` (12) |
| Trace or record | Items such as `ToolCallItem`. No hosted-tool span is listed; function tools get one (3) | `ServerToolUseBlock` in the message stream (6) | `NativeToolCallPart` and `NativeToolReturnPart` in history; no local spans (7) | `server_tool_call` and `server_tool_result` content blocks (13) |
| Billing | No read of `tool_usage` found in the source | Advisor use counts in session totals (4) | Billed searches counted in usage; known tool fees count toward the cost limit (10) | Not checked |

Sources, by commit:

- `openai-agents-python` at [`9143a2b`](https://github.com/openai/openai-agents-python/tree/9143a2b14e97d3b1aca7965f51080f7d6eda08fb): (1) `docs/guardrails.md:109`, `docs/mcp.md:557`. (2) `docs/human_in_the_loop.md:112,201`, `src/agents/tool.py:1337-1350`; hosted shell rejects `needs_approval` at `tool.py:1714-1716`. (3) `docs/tracing.md:31-43`, `src/agents/run_internal/turn_resolution.py:4037-4054`. `on_tool_start` and `on_tool_end` cover "a local tool": `docs/agents.md:232`.
- Claude Code docs and `claude-agent-sdk-python` at [`469aea8`](https://github.com/anthropics/claude-agent-sdk-python/tree/469aea858c5450670319a1b99127eed2899dd047): (4) the advisor "has no name you can reference in permission rules or hook matchers" ([CC-tools]); cost in [CC-advisor]. (5) `WebSearch` "runs a query against Anthropic's web search backend" and may run up to eight searches per call; `WebFetch` takes domain rules ([CC-tools]). (6) `src/claude_agent_sdk/types.py:1474-1512`.
- `pydantic-ai` at [`57ced53`](https://github.com/pydantic/pydantic-ai/tree/57ced53cda350ce49a4801eea283615145242efd): (7) `docs/native-tools.md`, `docs/evals/evaluators/agentic.md:38-46`. (8) `pydantic_ai_slim/pydantic_ai/models/openai/_native_tools.py:195`; the docs recommend running MCP locally to keep "credentials, hooks, and tracing under your control": `docs/mcp/overview.md:28`. (9) `docs/native-tools.md:230-238`. (10) `models/openai/_response_fields.py:120-147`, `models/anthropic/_response.py:144-149`, `docs/agent.md:1450`.
- `langchain` at [`1583a3f`](https://github.com/langchain-ai/langchain/tree/1583a3f1ac9d2344bf2a8be01e7952879154de0b): (11) `libs/langchain_v1/langchain/agents/factory.py:1152-1170`. (12) `middleware/human_in_the_loop.py:785-793`, `middleware/tool_call_limit.py:360-374`; for Claude, `tool_calls` holds only `tool_use` blocks: `libs/partners/anthropic/langchain_anthropic/output_parsers.py:88-101`. That server tools slip past both is an **inference** from this code. (13) `libs/core/langchain_core/messages/content.py:373-448`.

Three more details worth copying or avoiding:

- **Moving to another provider.** PydanticAI sends another provider's search calls as ordinary function calls with results, so the new model still sees what was found (`docs/message-history.md:1188`).
- **Paused turns.** PydanticAI resumes `pause_turn` (`docs/models/anthropic.md:652`). LangChain has a middleware for it (`langchain_anthropic/middleware/pause_turn.py`). deputy doesn't; see section 6.
- **Per-request configuration.** PydanticAI can build or drop a provider tool from the run context before each model request (`docs/native-tools.md:67-110`). That is a policy hook at the only point the host controls.

## 6. What deputy does today

### Where a provider-run tool is allowed

All of these must hold (`R/agent-tool-execution.R:50-118`, called from `:124`):

| Check | Line |
|---|---|
| No `approval_dir` on the agent | 51 |
| The name is `web_search` or `web_fetch` | 57-58 |
| `permissions$web` is `TRUE` | 67 |
| The name is in `tool_allowlist` | 73-79 |
| No `can_use_tool` callback | 85 |
| `permissions_check()` passes once, with empty arguments | 98-107 |

The tool is then returned unwrapped (117). In a probe, all four modes, including `readonly` and `plan`, accepted Claude search with `web = TRUE` and the allowlist entry, and all four refused it without the entry. `permissions_full()` also refused it, because it has no allowlist.

`tools_web(chat)` returns the provider's tools for Claude, Gemini and OpenAI, and deputy's own otherwise (`R/tools-bundles.R:162-206`). So a caller who passes a chat already gets the provider's search instead of deputy's. OpenAI gets provider search plus deputy's fetch.

ellmer's public constructors cover five tools: Claude search and fetch, OpenAI search, Gemini search and URL context. Claude's take caps and domains. OpenAI's takes `allowed_domains`, location and `external_web_access`. Gemini's take nothing (`ellmer/R/provider-claude-tools.R`, `provider-openai-tools.R`, `provider-google-tools.R`).

### Where it is refused or removed

| Place | What happens | Source |
|---|---|---|
| Durable approvals | Refused when registered | `R/agent-tool-execution.R:51-55`; `dev/adr/0016-durable-approval-continuations.md:27` |
| Any `can_use_tool` callback | Refused when registered | `R/agent-tool-execution.R:85-97`; `dev/adr/0031-permission-callbacks-refine-policy.md:66` |
| Subagents | Refused when the subagent is built | `R/delegation-binding.R:434-437` |
| Retained agents | Refused | `R/owned-conversations.R:89-93` |
| `adopt_chat()` | Refused | `R/chat-composition.R:48-52` |
| Delegation graphs | Detected and refused | `R/delegation-graph.R:49-52` |
| Durable jobs | Refused | `R/agent-job-runtime.R:46-49` |
| `TrustedResults` | Treated as writing and open-world, so refused. Can't be exempted | `R/trusted-results.R:390, 450-475` |
| `set_chat()` | Refused; remove the tool first | `R/agent-requests.R:493-503` |
| `set_permission_mode()` that turns web off | Tool removed | `R/permission-policy.R:397-412` |

User docs say the same: `vignettes/tools.Rmd:175-179`, `vignettes/permissions.Rmd:175-177`.

### What is recorded (probes)

| Case | Result |
|---|---|
| Claude, 3 searches, `max_tool_calls = 1` | `complete`. Six `content` events (3 requests, 3 responses) and a citation. No `tool_start`, `tool_end`, permission event or tool hook. `tool_calls` 0. Cost $0.022, search fee missing. Queries are readable in the events |
| OpenAI, 2 searches and an opened page, `max_tool_calls = 1` | `complete`. Three request `content` events and no response content. `tool_calls` 0. The request carried no `max_tool_calls` and no sources `include` |
| Claude `max_uses_exceeded` | `complete`. A search response with no sources. The error code is only in the content's `extra` field. No error event |
| Claude `pause_turn` | ellmer warns that the response may be incomplete. deputy reports `complete` with the partial text, and doesn't continue the turn |
| Claude search and a local tool in one turn | Works. The local tool gets hooks and permission events. The search doesn't |
| Billed count | Kept only in the raw turn: `turn@json$usage$server_tool_use$web_search_requests` (Claude) or `turn@json$tool_usage$web_search$num_requests` (OpenAI) |
| Claude code execution or MCP result, or OpenAI MCP, approval or code interpreter items | Run ends in `error`: ellmer's "Unknown content type". Usage for that request is 0 tokens, although the provider would have billed it (**inference**) |

Why: provider content falls to the generic `content` branch (`R/agent-stream.R:428-434`). Calls are counted only in ellmer's tool callback (`R/agent-tool-callbacks.R:33`), which provider-run calls never trigger. deputy's trace events come from a fixed list of event types that doesn't include `content` (`R/agent-tracing.R:51-66`), so deputy adds nothing to a trace for these calls.

The `UsageLimits` docs describe `max_tool_calls` as "Maximum tool calls the model may request" (`R/run-usage.R:71`). For provider-run calls that isn't true.

### Gaps found

1. **Name, not type.** See point 4 in section 1.
2. **`api_args` isn't checked.** A raw `tools` entry goes out when no tool is registered. When a tool was registered, the registered list replaced it in the probe.
3. **Fallback chats keep the first provider's JSON.** `try_chat_fallback()` re-registers the current tools on the new chat (`R/agent-requests.R:393`). In a probe, an OpenAI fallback was sent `{"name":"web_search","type":"web_search_20250305"}`. OpenAI would probably reject that (**inference**). `set_chat()` refuses this same move.
4. **A single domain is sent as a string.** `claude_tool_web_search(allowed_domains = "example.com")` sent `"allowed_domains":"example.com"`. OpenAI's tool did the same. Both references ask for an array ([C-messages], [O-ref]). Two domains were sent correctly. This is in ellmer, and it affects the main safety limit.
5. **OpenAI's own cap can be set, but only by hand.** `chat_openai(api_args = list(max_tool_calls = 1))` reached the request beside a registered search tool. `include` replaces ellmer's value, so it must repeat `reasoning.encrypted_content`.

### deputy's own web tools, for comparison

They run in the host, so every call is checked, counted and hooked. But `web_search` reads DuckDuckGo's HTML page (`R/tools-web.R:123`), and `web_fetch` takes any URL with a 30-second timeout and a 50,000-character cut (`R/tools-web.R:38-51`). I saw no domain list and no block on private addresses in that file. So the provider's tools have better limits, and deputy's have better checks.

### The host-run wrapper (probe)

A function tool called `local_search` opened a second Claude chat with only `claude_tool_web_search(max_uses = 3)` and passed it the query.

- `can_use_tool` received the tool name and the query. `PreToolUse` and `PostToolUse` fired. `tool_calls` was 1.
- The inner request contained one message, the query.
- With a denying callback, no inner request was sent.
- deputy's usage covered only the outer requests. The inner tokens and search fee were missing.

This would work today with public ellmer functions, and it wouldn't be refused by durable approvals, callbacks or subagents, since it is an ordinary function tool (**inference**; I tested only the callback). A policy with `TrustedResults` would still refuse it as open-world unless it is listed in `exempt_tools`.

## 7. What I could not confirm

- **Anything live.** All probe responses were canned. I don't know whether the Claude or OpenAI API accepts a string for `allowed_domains`, or how OpenAI answers Claude's tool JSON.
- **Gemini in deputy.** I probed Claude and OpenAI only. From the source, ellmer handles `google_search` and `url_context` steps and stops on other step types (`ellmer/R/provider-google-interactions.R:352-450`).
- **Gemini billing counts.** The docs don't say whether `grounding_tool_count` equals billed queries. They point to the billing console instead ([G-search]).
- **OpenAI `blocked_domains`.** The guide documents it. The API reference lists only `allowed_domains` ([O-search], [O-ref]).
- **OpenAI counts for file search and containers.** I found none in the response. `tool_usage` lists only image generation and web search ([O-ref]).
- **MCP fees.** I found no per-call fee for Claude's connector or Gemini's remote MCP. No page says there is none.
- **Gemini remote MCP approval.** I found no approval field. I can't rule out one I missed.
- **Claude Code's `WebSearch` internals.** The docs say it queries Anthropic's search backend. That it is a separate model request is my reading.
- **ellmer's traces.** I didn't check what ellmer's OpenTelemetry spans record for provider-run calls.
- **Saved sessions.** I didn't test whether search and fetch content survives `save_session()` and `load_session()`. Subagent records do list these content types (`R/delegation-content-records.R:410-413`).
- **Other clouds.** Everything here is for the first-party APIs. Bedrock, Google Cloud and Azure differ.

[C-server]: https://platform.claude.com/docs/en/agents-and-tools/tool-use/server-tools
[C-toolref]: https://platform.claude.com/docs/en/agents-and-tools/tool-use/tool-reference
[C-search]: https://platform.claude.com/docs/en/agents-and-tools/tool-use/web-search-tool
[C-fetch]: https://platform.claude.com/docs/en/agents-and-tools/tool-use/web-fetch-tool
[C-code]: https://platform.claude.com/docs/en/agents-and-tools/tool-use/code-execution-tool
[C-mcp]: https://platform.claude.com/docs/en/agents-and-tools/mcp-connector
[C-advisor]: https://platform.claude.com/docs/en/agents-and-tools/tool-use/advisor-tool
[C-toolsearch]: https://platform.claude.com/docs/en/agents-and-tools/tool-use/tool-search-tool
[C-skills]: https://platform.claude.com/docs/en/agents-and-tools/agent-skills/overview
[C-memory]: https://platform.claude.com/docs/en/agents-and-tools/tool-use/memory-tool
[C-bash]: https://platform.claude.com/docs/en/agents-and-tools/tool-use/bash-tool
[C-editor]: https://platform.claude.com/docs/en/agents-and-tools/tool-use/text-editor-tool
[C-computer]: https://platform.claude.com/docs/en/agents-and-tools/tool-use/computer-use-tool
[C-browser]: https://platform.claude.com/docs/en/agents-and-tools/tool-use/browser-use-tool
[C-jailbreaks]: https://platform.claude.com/docs/en/test-and-evaluate/strengthen-guardrails/mitigate-jailbreaks
[C-retention]: https://platform.claude.com/docs/en/manage-claude/api-and-data-retention
[C-pricing]: https://platform.claude.com/docs/en/about-claude/pricing
[C-messages]: https://platform.claude.com/docs/en/api/messages/create
[O-search]: https://developers.openai.com/api/docs/guides/tools-web-search
[O-code]: https://developers.openai.com/api/docs/guides/tools-code-interpreter
[O-shell]: https://developers.openai.com/api/docs/guides/tools-shell
[O-file]: https://developers.openai.com/api/docs/guides/tools-file-search
[O-mcp]: https://developers.openai.com/api/docs/guides/tools-connectors-mcp
[O-image]: https://developers.openai.com/api/docs/guides/tools-image-generation
[O-computer]: https://developers.openai.com/api/docs/guides/tools-computer-use
[O-patch]: https://developers.openai.com/api/docs/guides/tools-apply-patch
[O-toolsearch]: https://developers.openai.com/api/docs/guides/tools-tool-search
[O-skills]: https://developers.openai.com/api/docs/guides/tools-skills
[O-data]: https://developers.openai.com/api/docs/guides/your-data
[O-pricing]: https://developers.openai.com/api/docs/pricing
[O-ref]: https://developers.openai.com/api/reference/resources/responses/methods/create
[G-search]: https://aistudio.google.com/docs/google-search
[G-url]: https://aistudio.google.com/docs/url-context
[G-code]: https://aistudio.google.com/docs/code-execution
[G-file]: https://aistudio.google.com/docs/file-search
[G-maps]: https://aistudio.google.com/docs/maps-grounding
[G-func]: https://aistudio.google.com/docs/function-calling
[G-toolsearch]: https://aistudio.google.com/docs/tool-retrieval
[G-computer]: https://aistudio.google.com/docs/computer-use
[G-combine]: https://aistudio.google.com/docs/tool-combination
[G-tools]: https://aistudio.google.com/docs/tools
[G-hooks]: https://aistudio.google.com/docs/agent-hooks
[G-zdr]: https://aistudio.google.com/docs/zdr
[G-terms]: https://ai.google.dev/gemini-api/terms
[G-ref]: https://aistudio.google.com/api-reference/interactions-api/create-interaction
[CC-tools]: https://code.claude.com/docs/en/tools-reference
[CC-advisor]: https://code.claude.com/docs/en/advisor
