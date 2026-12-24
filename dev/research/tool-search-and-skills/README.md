# Loading tools and skills only when needed

> **About this note.** Written by an AI research agent (Claude) for [How do tool search and on-demand skills work elsewhere?](https://github.com/JamesHWade/deputy/issues/315), part of [the map of deputy's behavior against current models](https://github.com/JamesHWade/deputy/issues/312). It lives on a throwaway branch that is never merged. No live model was called. Check the linked source before relying on a claim.
>
> The scripts run offline. From the root of a deputy checkout: `RR=dev/research/tool-search-and-skills/scripts Rscript dev/research/tool-search-and-skills/scripts/<name>.R`.

Research for JamesHWade/deputy#315. It feeds the decisions in #327 (tool search) and #328 (skills on request). Dated 2026-12-23.

**How to read this**

- **[T]** means I ran it offline today: installed CRAN ellmer 0.5.2, or deputy at `a8a7cbed`, with mocked or local scripted responses. No provider was called.
- **[I]** marks my inference. Everything else is a cited source.
- `ellmer:` paths are under `R/` in https://github.com/tidyverse/ellmer/tree/v0.5.2. `deputy:` paths are under `R/` at `a8a7cbed`. `src:` paths are in shallow clones of the public repositories named beside them, made today.
- The check scripts are `scripts/check1.R`, `check2.R` and `check3.R`.

## 1. What matters most

### For #327, tool search

1. **Provider search can't be used through released ellmer.** `tool()` has no way to mark a tool deferred ([ellmer#1128](https://github.com/tidyverse/ellmer/issues/1128), open). The search blocks that Claude, OpenAI and Gemini return stop the turn with an error [T].
2. **A deputy-run lookup tool needs no provider support and works today, in one of two forms.** Bind ran on Claude and a Chat Completions provider, dispatch on Claude [T]. Nothing in them is provider-specific [I].
   - **Bind:** a search tool registers what it finds. The new tools reach the next request.
   - **Dispatch:** the tool list never changes. The search result carries the schemas, and the model runs a tool through `call_tool(name, arguments)`.
3. **Bind changes the `tools` array mid-conversation, and that has a price.** It breaks the prompt cache. On newer Claude models it can also cause a 400, and on GPT-6.2 and later it makes the API drop reasoning. Dispatch avoids all three, but the provider no longer checks the arguments against the tool's schema.
4. **A simple dispatch tool bypasses deputy's permissions.** With a policy that denies `get_weather`, the callback saw only `call_tool`, and `get_weather` ran [T]. Dispatch has to send the inner call through deputy's governed path. One already exists for R sessions, with limits (section 6).
5. **Trusted tools refuse to run through a simple dispatch tool** [T]. They must be the tool named in the model's own request.
6. **The size of the problem depends on MCP.** Anthropic suggests search from 10 tools or 10,000 tokens of definitions. All 13 tools in `tools_preset("full")` come to 6,276 characters of Claude JSON [T], or roughly 1,600 tokens at 4 characters per token [I].

### For #328, skills on request

1. **All six runtimes I read start the same way.** The model sees a list of names and descriptions, then one tool call or file read loads the full text.
2. **All six put the loaded text in the conversation, not in the original system prompt.** It arrives as a tool result or an appended message, so the cached prefix survives. Deputy's `$load_skill()` rewrites the system prompt, which changes the prefix when it runs mid-conversation [T].
3. **Runtimes split on whether a skill can bring tools.** Claude Code, Codex, the OpenAI Agents SDK and btw don't register new function tools from a skill. PydanticAI and Deep Agents do, but the host declares those tools up front and they stay hidden until the skill loads.
4. **Anthropic and OpenAI give the same security advice:** treat a skill like installed or privileged code, and use only trusted ones. ADR-0014 keeps source loading explicit. That could still hold if the host still loads the files and the model only picks from a fixed list [I].
5. **Tool search and skills can share a mechanism for the tools part only.** Instructions need no change to the `tools` array. Tools do, or they need dispatch [I].

## 2. Tool search by provider

| | Claude | OpenAI | Gemini |
|---|---|---|---|
| Status | Stable | Available, no preview label seen | Preview |
| API | Messages | Responses only | Interactions `v1beta` only |
| Models | All current models | `gpt-5.4` and later | Six listed, from Gemini 3.6 Flash to Gemini 4 |
| Provider runs search | Yes, regex or BM25 | Yes | Yes |
| Client can run search | Yes, any custom tool | Yes, `execution: "client"` | Yes, `execution: "client"` |
| Client may return undeclared tools | No | Yes | Yes |
| Extra price | None; loaded definitions are input tokens | None found | None; each search is billed as input |

### Claude

Source unless noted: [tool search tool](https://platform.claude.com/docs/en/agents-and-tools/tool-use/tool-search-tool).

**Request.** Add a search tool and mark others deferred. Every full definition is still sent on every request.

```json
{"tools": [
  {"type": "tool_search_tool_bm25_20251119", "name": "tool_search_tool_bm25"},
  {"name": "get_weather", "description": "...", "input_schema": {}, "defer_loading": true}
]}
```

The other variant is `tool_search_tool_regex_20251119`. At least one tool must not be deferred, or the API returns a 400.

**Response.** Three blocks arrive in one assistant turn:

```json
{"type": "server_tool_use", "id": "srvtoolu_1", "name": "tool_search_tool_bm25", "input": {"query": "weather"}}
{"type": "tool_search_tool_result", "tool_use_id": "srvtoolu_1",
 "content": {"type": "tool_search_tool_search_result",
             "tool_references": [{"type": "tool_reference", "tool_name": "get_weather"}]}}
{"type": "tool_use", "id": "toolu_1", "name": "get_weather", "input": {}}
```

- Send these blocks back unchanged. Never answer a `srvtoolu_` ID.
- Search failures come back with status 200, as a `tool_search_tool_result_error`.
- The API expands references across the history, so a loaded tool stays loaded.

**Client-run version.** An ordinary custom tool returns references in its result:

```json
{"type": "tool_result", "tool_use_id": "toolu_1",
 "content": [{"type": "tool_reference", "tool_name": "get_weather"}]}
```

Each named tool must also be in the top-level `tools`, or the API returns a 400.

**Limits.** 10,000 deferred tools per request. Searches return 5 tools by default, and the model can ask for up to 10,000. Regex patterns are capped at 200 characters and BM25 queries at 500. On `bedrock-runtime` it works through InvokeModel, not Converse.

**Interactions**

- **Prompt cache:** deferred tools stay out of the prefix and load inline, so the cache holds. A deferred tool can't carry `cache_control` (400). Changing any normal tool definition invalidates the whole cache ([caching with tools](https://platform.claude.com/docs/en/agents-and-tools/tool-use/tool-use-with-prompt-caching)).
- **Preserved thinking:** on models that have it, adding, removing or rewording a normal tool mid-conversation makes earlier thinking invalid and can return a 400. A deferred tool is outside that check until something refers to it. Turning `defer_loading` on or off counts as a change ([change tools or instructions](https://platform.claude.com/docs/en/build-with-claude/preserved-thinking/change-tools-or-instructions)).
- **Strict schemas:** compatible. On Claude 5.5 and earlier the grammar covers the full tool list, so loading a tool doesn't recompile it. Those models also cap strict tools at 20 per request ([limits](https://platform.claude.com/docs/en/build-with-claude/structured-outputs/earlier-models)).
- **Forced tool choice:** `any` and `tool` return a 400 on Fable 5.1 and 5.2, Opus 5.5 and 5.6, and Sonnet 5.5 and 5.6 ([define tools](https://platform.claude.com/docs/en/agents-and-tools/tool-use/define-tools)). You can't force a search there.
- **MCP:** the beta MCP connector takes `defer_loading` for a whole server or per tool ([MCP connector](https://platform.claude.com/docs/en/agents-and-tools/mcp-connector)).
- **Structured output:** the structured outputs page doesn't mention tool search.

**Another way to add tools.** A mid-conversation system message can carry `tool_addition` and `tool_removal` blocks. It needs a beta header: `mid-conversation-tool-changes-2026-07-01` or `inline-tools-2026-09-15` ([mid-conversation system messages](https://platform.claude.com/docs/en/build-with-claude/mid-conversation-system-messages)).

### OpenAI

Source unless noted: [tool search guide](https://developers.openai.com/api/docs/guides/tools-tool-search).

**Request.**

```json
{"tools": [
  {"type": "tool_search"},
  {"type": "namespace", "name": "crm", "description": "Customer records",
   "tools": [{"type": "function", "name": "get_customer", "defer_loading": true, "parameters": {}}]}
]}
```

Functions, namespaces and MCP servers can all be deferred. OpenAI recommends namespaces or MCP servers, with fewer than 10 functions in each.

**Response, provider-run.** `tool_search_call` (`execution: "server"`, `call_id: null`), then `tool_search_output` with the full definitions in `tools`, then `function_call`.

**Response, client-run.** Declare the search with your own schema:

```json
{"type": "tool_search", "execution": "client", "description": "...", "parameters": {}}
```

The model emits a `tool_search_call` with a `call_id` and stops. Reply with an input item:

```json
{"type": "tool_search_output", "execution": "client", "call_id": "call_1", "status": "completed",
 "tools": [{"type": "function", "name": "get_customer", "defer_loading": true, "parameters": {}}]}
```

The returned tools need not be in the original request. OpenAI says to "validate the returned schemas carefully and only expose trusted tool definitions." To unload a tool, remove it from that item, which breaks the cache from there.

**Interactions**

- **Prompt cache:** loaded tools go at the end of the context, so the cache holds in both modes.
- **Changing `tools` instead:** this changes the prefix. Newer models then drop later reasoning items and report it in `input_transformations` ([keep the prefix unchanged](https://developers.openai.com/api/docs/guides/keep-prefix-unchanged)). OpenAI's replacement is an `additional_tools` input item.
- **Tool choice:** it "still applies to the tools that are currently callable in the turn" ([function calling](https://developers.openai.com/api/docs/guides/function-calling)). `allowed_tools` narrows the set without changing `tools`.
- **Strict:** the guide's loaded functions carry `strict` like any others.
- **Structured output:** the guide doesn't mention it.

### Gemini

Source: [tool retrieval](https://aistudio.google.com/docs/tool-retrieval).

**Request, provider-run.** `{"type": "tool_search"}` plus `defer_loading: true` on functions or an MCP server. The model always sees each deferred tool's name and a short description.

**Response.** Three steps: `tool_search_call` with a `signature`, `tool_search_result` with the definitions and a `signature`, then `function_call`. If you replay history yourself, return the first two unchanged. A missing call or signature gives a 400. A missing result silently drops the schemas.

**Client-run.** `{"type": "tool_search", "execution": "client", "name": "...", "description": "...", "parameters": {}}`. The model emits a `function_call`. Answer with a `function_result` whose `result` is a list of function declarations. They need not be in `tools`.

**Limits.** One mode per request. `defer_loading` is for the provider-run mode only. Loaded tools can't be unloaded. Google says static loading can cost less when most tools are used on every turn, and suggests it for fewer than 20 stable tools.

**Interactions.** Schemas are appended, so implicit caching still applies. Each provider search is an extra model call billed at the input rate, reported in `total_tool_use_tokens`. The page says nothing on forced tool choice or structured output.

### What a client-run search must return

| Target | Return value |
|---|---|
| Claude, native | `tool_result` containing `tool_reference` blocks; full definitions stay in `tools` as deferred |
| OpenAI, native | `tool_search_output` item with full definitions |
| Gemini, native | `function_result` with a list of function declarations |
| Any model, bind | Any text; the found tools must be in `tools` on the next request |
| Any model, dispatch | Name, description and JSON schema of each match, as text |

## 3. Skills on request

### The published format

Source: [Agent Skills specification](https://agentskills.io/specification).

- A skill is a directory with a `SKILL.md`: YAML front matter, then Markdown.
- `name` (up to 64 characters, matching the directory) and `description` (up to 1,024) are required.
- `license`, `compatibility`, `metadata` and `allowed-tools` are optional. `allowed-tools` is experimental and lists pre-approved tools. **The format has no field that defines new tools.**
- Loading has three steps: name and description at startup (about 100 tokens each), the body when activated (under 5,000 tokens advised), other files as needed.

The [client guide](https://agentskills.io/client-implementation/adding-skills-support) adds:

- Put the list in the system prompt or in the loading tool's description.
- Limit the tool's `name` argument to an enum of known skills. Don't register the tool when there are none.
- Hide filtered-out skills completely.
- Protect loaded text from compaction, and skip repeat loads.
- Gate project-level skills on a trust check, since a cloned repository may be untrusted.

### Provider-hosted skills

| | Claude API | OpenAI API | Gemini API |
|---|---|---|---|
| How | `container.skills` plus code execution | Shell tool `environment.skills` | No page found |
| List goes in | System prompt | User prompt context | |
| Text loads by | Reading files in the container | Reading `SKILL.md` by path | |
| Limits | 20 skills per request, 30 MB upload | 50 MB zip | |

- **Claude:** changing the skill list breaks the cache. Skills are shared across a workspace. Anthropic says to use only trusted sources and "treat like installing software" ([guide](https://platform.claude.com/docs/en/build-with-claude/skills-guide), [overview](https://platform.claude.com/docs/en/agents-and-tools/agent-skills/overview)).
- **OpenAI:** "Skill instructions are user prompt input (not system prompt input)." Treat skills "as privileged code and instructions," and prevent end users from picking arbitrary ones ([guide](https://developers.openai.com/api/docs/guides/tools-skills)).
- Both need the provider's or a local shell. Neither brings function tools.

### How runtimes do it

| Runtime | List shown in | Loaded by | Text lands in | Can it bring tools? |
|---|---|---|---|---|
| Claude Code, Agent SDK | Context, capped at 1% of the window | `Skill` tool, or user `/name` | One message that stays | No |
| Codex | Developer message, capped at 2% | Model reads it, or user `$name` | User-role message for named skills | Can declare MCP servers it depends on |
| OpenAI Agents SDK | Agent instructions | Model opens the file, after optional `load_skill` | Tool result | No |
| PydanticAI | Agent instructions | `load_capability(id)` | System message after the result | Yes, with settings, hooks and MCP |
| Deep Agents | System prompt | `read_file`, or host "pin" | Tool result, or appended user message | Yes, from a host-supplied list |
| btw (R) | System prompt | `btw_tool_skill(name)`, or `/name` | Tool result | No |

**Claude Code and the Agent SDK** ([skills](https://code.claude.com/docs/en/skills), [SDK](https://code.claude.com/docs/en/agent-sdk/skills))

- `disable-model-invocation: true` makes a skill user-only.
- After compaction it keeps the first 5,000 tokens of each skill, up to 25,000 in total.
- `allowed-tools` pre-approves tools; it doesn't restrict them. Permission rules can name a skill, as in `Skill(name)`.
- An SDK allowlist hides other skills, but their files stay readable.

**Codex** ([docs](https://learn.chatgpt.com/docs/build-skills); `src:codex/codex-rs/ext/skills/src/render.rs:22-33`, `fragments.rs:47,92`)

- `allow_implicit_invocation: false` makes a skill user-only.

**OpenAI Agents SDK** (`src:openai-agents-python/src/agents/sandbox/capabilities/skills.py:33-126,301-324,1013-1058`)

- Its prompt tells the model not to carry a skill across turns unless it is mentioned again (`:60`).

**PydanticAI** (`src:pydantic-ai/docs/capabilities/on-demand.md:46-104,192-236`)

- The tool result only confirms the load.
- Its tools appear on the next request, and MCP servers connect only then. Before that, calling one is an unknown-tool error.
- Instructions carry the operator's authority, so it says never to return content you don't control.
- Loaded state lives in message history, so a resumed conversation keeps it.
- Loading instructions alone keeps the cache. Loading tools keeps it only where the provider can add tools natively.
- Its separate `Skills` add-on for `SKILL.md` files delivers instructions only and doesn't run scripts (`docs/harness/skills.md`).

**Deep Agents** (`src:deepagents/libs/deepagents/deepagents/middleware/skills.py:883-1045,1399-1521`)

- `metadata.include_tools` names tools the host supplied. They appear once the skill has been read, and calling one earlier fails as unknown.

**btw** (`src:btw/R/tool-skills.R:60-210,842-880`)

- It also finds skills in the `inst/skills/` of attached packages.
- It parses `allowed-tools`; I found no code that enforces it.

## 4. Tool search without a provider feature

| Runtime | On models without the feature |
|---|---|
| Claude Code, Agent SDK | Loads everything up front |
| Codex | Doesn't defer (`src:codex/codex-rs/core/src/tools/spec_plan.rs:1224`) |
| OpenAI Agents SDK | No fallback (`src:openai-agents-python/docs/tools.md:69-131`) |
| PydanticAI | Local keyword search tool, then bind |
| LangChain | Local BM25 search, then bind or dispatch |
| btw | No tool search |

- **Claude Code** runs its own search and uses the API's `tool_reference`. It is on by default, loads up to 5 tools, and can be set to start at 10% of context. Loaded tools are lost at compaction and searched for again ([docs](https://code.claude.com/docs/en/agent-sdk/tool-search)).
- **Codex** also runs its own search, with BM25 and a default of 8 results (`src:codex/codex-rs/tools/src/tool_discovery.rs:6`), through OpenAI's client mode (`core/src/tools/handlers/tool_search_spec.rs:93-108`).
- **PydanticAI** warns that its fallback misses the cache on each discovery. Every tool must still be declared up front (`src:pydantic-ai/docs/tools-advanced.md:908-1093`). It says Gemini has no native search, which Google's preview page contradicts.
- **LangChain** (beta) documents both forms (`src:langchain/libs/langchain_v1/langchain/agents/middleware/tool_search.py:370-480,621-632,933`). In dispatch it checks arguments against the schema itself and records the call under the real tool's name, so approvals and limits still apply. It warns: "Hiding a tool is not access control" (`:430`).

### Published numbers

| Source | Finding |
|---|---|
| [Anthropic, advanced tool use](https://www.anthropic.com/engineering/advanced-tool-use) | 58 tools used about 55K tokens. Search cut total context from about 72K to 8.7K. Accuracy on MCP evaluations rose from 49% to 74% (Opus 4) and 79.5% to 88.1% (Opus 4.5). |
| [Anthropic, cost guide](https://platform.claude.com/docs/en/about-claude/models/optimizing-for-cost-and-intelligence#defer-unused-tool-definitions) | Sonnet 5, going from 7 to 502 tools: $0.55 to $1.02 loaded, about $0.55 deferred. Accuracy stayed in the same range, 15 to 18 of 20. |
| Claude tool search page | Selection "degrades once you exceed 30-50 available tools." |
| [Claude Code docs](https://code.claude.com/docs/en/agent-sdk/tool-search) | 50 tools use 10K to 20K tokens. |
| [RAG-MCP](https://arxiv.org/abs/2505.03275) (abstract only) | Retrieval cut prompt tokens by over 50% and raised selection accuracy from 13.62% to 43.13%. |
| [LiveMCPBench](https://arxiv.org/abs/2508.01780) (abstract only) | 527 tools on 70 servers. Retrieval errors caused nearly half of all failures. |

**These pull in different directions.** The older results show large accuracy gains. Anthropic's newer Sonnet 5 test shows a cost gain and no accuracy change, and no run in it called a deferred tool or the search tool. LiveMCPBench shows that search itself can be the weak point. I found no published numbers from LangChain, PydanticAI or OpenAI.

## 5. What ellmer 0.5.2 can and can't do

### Can't, with public functions

| Gap | Evidence |
|---|---|
| Mark a tool deferred | `ToolDef` has five properties (`ellmer:tools-def.R:217-227`). The Claude JSON is fixed to name, description and schema (`provider-claude.R:944-954`). |
| Read Claude's search result | "Unknown content type" error, `provider-claude.R:527` [T] |
| Read OpenAI's `tool_search_call`, either mode | Error, `provider-openai.R:375` [T] |
| Read Gemini's `tool_search_call` | Error, `provider-google-interactions.R:450` [T]. ellmer does already call `v1beta/interactions` [T]. |
| Add deferred tools with `api_args$tools` | Ignored once any tool is registered [T] (`utils.R:157`). |
| Declare Gemini's client search | Built-in tools send only their type; the settings are dropped (`provider-google-interactions.R:210-216`) [T] |
| Use tools with structured output | All tools are removed when `type` is set (`chat.R:1029,1051`) |

**One Claude piece does work.** A tool that returns `ContentToolResult(value = list(list(type = "tool_reference", tool_name = "get_weather")))` puts real `tool_reference` blocks on the wire [T]. ellmer sends a result's value as is (`content.R:386-392`, `provider-claude.R:930-942`), and deputy's wrapper passes it through [T]. What's missing is `defer_loading` on the named tool.

**A workaround I tried fails.** I edited the object from `claude_tool_web_search()` into a deferred definition. The request was right, but ellmer errored when the model called it, because a request can only hold a `ToolDef` (`content.R:284`) [T].

So support for `defer_loading` in `tool()` might be enough for a client-run search on Claude [I]. OpenAI, Gemini and Claude's own search also need new response types.

### Can: a client-run search

Tools changed during a run reach the next request. ellmer reads `private$tools` for each request (`chat.R:1051,1305`) and matches the model's calls after each response (`chat.R:1695`, `chat-tools.R:7-28`).

| Check | Result [T] |
|---|---|
| `register_tool()` inside a tool, `$chat()` | In request 2; the model's call to it ran |
| Same, `$chat_async()` with concurrent tools | Same |
| Same, `chat_openai_compatible()` | Same |
| `set_tools()` in `on_request_start()` | Applies to the request about to be sent (`chat.R:797-803`) |
| Search and the found tool requested in one response | The found tool fails with "Unknown tool" |
| Added tools after the run | Stay registered, survive `set_turns(list())`, and copy to clones |
| `call_tool` dispatch | `tools` was identical in all three requests |

**Bind:**

```r
chat$register_tool(tool(
  function(query) {
    found <- search_catalog(query)      # plain R, such as keyword scoring
    chat$register_tools(found)
    paste("Loaded:", toString(names(found)))
  },
  "Find tools by keyword. Call a loaded tool in your next step.",
  arguments = list(query = type_string("Keywords")),
  name = "tool_search"
))
```

**Dispatch:**

```r
call_tool <- tool(
  function(name, arguments) {
    t <- catalog[[name]]
    if (is.null(t)) tool_reject("Unknown tool")
    do.call(t, jsonlite::parse_json(arguments))
  },
  "Run a tool that tool_search returned.",
  arguments = list(name = type_string("Tool name"),
                   arguments = type_string("JSON object of arguments")),
  name = "call_tool"
)
```

**What to know about dispatch**

- `arguments` has to be a JSON string. `chat_openai()` rejects open-ended objects [T] (`provider-openai-compatible.R:603`).
- ellmer's conversion of arguments to R types doesn't run for the inner tool. The dispatcher must check them itself.
- The conversation records the call as `call_tool`, not the real tool [T].

**What to know about bind**

- ellmer puts Claude's cache markers on the system prompt and the last message (`provider-claude.R:225,788`). Tools come first in the prefix, so a new tool misses both [I].
- ellmer drops Claude thinking blocks whose text is empty (`provider-claude.R:965`). This is the default on recent models, and it probably hides the preserved-thinking 400 today [I]. When the text wasn't empty, the signed block was replayed after the tool list changed [T]. That is the case that could return a 400.

### Can: a skill tool

| Check | Result [T] |
|---|---|
| Tool returns the skill text | Text is in the tool result; the system prompt is unchanged |
| Tool calls `set_system_prompt()` | The next request has the new prompt |

`type_enum()` can limit the `name` argument to known skills.

## 6. What deputy requires of any design

These are facts about the current code, not recommendations.

### Registration

- A batch is checked in full before anything is published. Duplicate names always fail, and an existing name needs `replace = TRUE` (`deputy:R/tool-registration.R:65-126`; ADR-0007).
- `Agent$register_tools()` can be called during a run. The new tool reached the next request, and the permission callback saw and could deny its call [T] (`R/agent.R:1618-1629`).
- A retained agent's tools can't be changed through its public methods while its owner holds it (`R/owned-conversations.R:869-895`).
- Provider built-in tools other than web search and fetch are refused (`R/agent-tool-execution.R:50-67`) [T]. Provider tool search would need a new rule here.
- **Deputy already changes `tools` mid-conversation in two places.** It adds the result reader the first time a result is offloaded (`R/agent-tool-execution.R:434-443`). It removes all tools for a limit wrap-up answer (`R/limit-wrap-up.R:564`).

### Permissions on each call

- Each request goes through `handle_tool_request()`: usage limits, then `permissions_check()`, then `PreToolUse` hooks (`R/agent-tool-callbacks.R:6-183,324`).
- Annotations come from the tool registered under the requested name (`R/agent-tool-callbacks.R:656-663`). For a dispatch tool, those are the dispatcher's own.
- Allowlists and denylists match on the requested name (`R/permission-evaluation.R:88-125`).
- Read-only mode denies any tool that isn't a known read or on the allowlist (`R/permission-evaluation.R:639-644`). A search or skill tool would need one or the other, or a private marker like the ones for delegation tools (`:75-86`).
- The callback can deny or suspend a call but never widen the policy (ADR-0031).
- Every request counts against the tool-call limit, so a search costs one call and usually one more model request (`R/agent-tool-callbacks.R:32-34`).

### A governed path for inner calls exists

`r_session_tool_dispatcher()` runs registered tools from inside `run_r_code` with permissions, hooks and records under the real name (`R/tool-invocation.R:216-606`). Its limits:

- The calling tool must be a registered code tool (`:240-261`).
- Inner tools must use `convert = FALSE` (`:283-287`).
- It refuses code execution and delegation tools (`R/r-session-tools.R:42-49`).
- It doesn't support durable approvals (`R/tool-invocation.R:353-358`).
- It stores large results but never calls the step that publishes a trusted result (`R/tool-invocation.R:446`; compare `R/agent-tool-execution.R:292-303`). Reused as is, it wouldn't deliver one [I].

### Trusted results

- The complete registry is checked on every change, including a tool added mid-run [T] (`R/trusted-results.R:325-376`, `R/agent-tool-execution.R:257-289`; ADR-0030).
- An unannotated or open-world tool is rejected unless exempt. MCP and provider tools can't be exempt (`R/trusted-results.R:442-476`).
- A trusted tool must be registered here, or given to the policy as the tool object (`:346-353`).
- A trusted tool runs only as the tool of the model's active request (`:488-505`). Through a simple dispatcher it errored, and `on_result` was never called [T].
- So a catalog that is checked only when a tool is found would move the failure from setup to mid-run [I].

### MCP

- `McpConnection` fixes its lists of tools, resources and prompts at construction, and fails if the server lacks one (`R/mcp-connection.R:50-65,157-162`).
- Each call checks the list again (`:288-289,482-488`).
- Its tools belong to one agent, session and run context (`R/mcp-worker.R:288-299`).
- Discovery grants no authority (`CLAUDE.md`, Architecture). A search could rank only allowed tools without changing this [I].
- `$capability_tools()` already uses the same pattern as a skill tool: one tool, an enum of allowed items, text returned on request (`R/mcp-connection.R:346-390`).

### Skills

- ADR-0014: "The source-loading boundary remains explicit." An agent definition file never loads a skill on its own.
- `skill_load()` runs the skill's R files (`R/skills.R:185-250`, `source()` at `:211`). `skills_list()` returns names and paths, not descriptions (`:316-381`).
- `$load_skill()` registers the tools, then appends the text to the system prompt (`:550-561`). Called from a tool mid-run, it changed both in the next request [T].
- `$set_system_prompt()` adds loaded skill text back (`R/agent.R:1451-1466`). Text returned as a tool result has no such protection, so compaction could summarize it away [I].
- `Skill` already has a `description` (`R/skill.R:157`), which a list for the model would need. It can be `NULL`.
- Subagent definitions load their skills when the subagent is built (`R/agents-multi-helpers.R:364-366`).
- A trusted tool can't come from a skill directory in a subagent (`R/trusted-results.R:422-428`).

### Durable approvals

- An approval saves a fingerprint of every registered tool. On resume, a tool that wasn't in that set is rejected (`R/agent-approval.R:89-90,140-167`), so a tool found after resuming would be refused [I]. The pending tool must also be registered on the resuming agent (`:452-456`), so a host would have to restore a tool that was found by search [I].

## 7. What I could not confirm

- **Nothing was run against a live provider.** Request shapes come from docs, and the ellmer results from mocked responses.
- Whether adding a tool mid-conversation through ellmer really returns a 400 on Claude models with preserved thinking.
- What Claude does with a `tool_reference` to a tool that isn't deferred.
- How well models use `call_tool` compared with a real tool. I found no published comparison.
- How tool search works with structured output on any of the three providers, or with forced tool choice on Gemini. The pages don't say.
- Whether OpenAI charges for searches. The guide and pricing page mention no charge.
- Whether Gemini hosts skills for its model API. The page I tried returned a 404.
- The accuracy numbers above on current models. Most come from Opus 4, Opus 4.5 and Sonnet 5. I read only the abstracts of the two papers.
- When ellmer will support this. [#1128](https://github.com/tidyverse/ellmer/issues/1128) is open. The only related pull request I found is [#991](https://github.com/tidyverse/ellmer/pull/991), for provider-hosted MCP servers.
