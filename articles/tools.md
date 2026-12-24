# Tools

A tool is an R function the model can ask to call. Deputy ships tools
for files, data, the web and code, and any R function becomes a tool
once you describe it with
[`ellmer::tool()`](https://ellmer.tidyverse.org/reference/tool.html).
Registering a tool only makes it available: the agent’s
[permissions](https://jameshwade.github.io/deputy/articles/permissions.md)
decide whether each call runs.

## Built-in tools

| Tool | What it does | Effects |
|----|----|----|
| `tool_read_file` | Read a text file or part of one, or pages of a PDF | read-only |
| `tool_read_markdown` | Convert a PDF, Word, PowerPoint or HTML file to Markdown (needs the Python `markitdown` module) | read-only |
| `tool_list_files` | List a directory | read-only |
| `tool_glob_files` | Find files by glob pattern | read-only |
| `tool_grep_files` | Search file contents | read-only |
| `tool_read_csv` | Read a CSV file and summarise it | read-only |
| `tool_write_file` | Write or append to a file | destructive |
| `tool_edit_file` | Replace text in a file | destructive |
| `tool_multi_edit` | Make several replacements in one file | destructive |
| `tool_run_r_code` | Run R code in a new R process | destructive, open world |
| `tool_run_bash` | Run a shell command | destructive, open world |
| `tool_web_fetch` | Fetch a web page as text | read-only, open world |
| `tool_web_search` | Search the web with DuckDuckGo | read-only, open world |
| `tool_ask_user` | Ask the person running the agent a question | read-only |

`run_r_code` and `run_bash` are trusted-code tools: the code runs with
your user account’s access to files and the network. The default
permissions deny both. [Running R
code](https://jameshwade.github.io/deputy/articles/code-execution.md)
covers when to enable them, how long a call may run, and how to sandbox
model-written code instead.

The file tools limit what one call returns and tell the model how to get
the rest. `read_file` returns up to 2,000 numbered lines or 32 KB, and
the model can ask for any part of the file:

``` r

library(deputy)

path <- tempfile(fileext = ".txt")
writeLines(paste("Row", 1:5000), path)
cat(tool_read_file(path, start_line = 2400, max_lines = 3))
#> 2400 Row 2400
#> 2401 Row 2401
#> 2402 Row 2402
#> [Lines 2400-2402 of 5000. To read on, set start_line to 2403.]
```

Listings stop after 500 entries and `grep_files` after 100 matches,
unless the model asks for more matches. Both say so.

## Bundles and presets

Bundles group related tools:

``` r

library(deputy)

tools_file() # read_file, read_markdown, write_file, list_files
tools_data() # read_csv, read_file, read_markdown
tools_code() # run_r_code, run_bash
tools_web() # web_fetch, web_search
tools_all() # every built-in tool except ask_user
```

Combine them with [`c()`](https://rdrr.io/r/base/c.html):

``` r

agent <- Agent$new(
  chat = ellmer::chat("openai/gpt-6.2-sol"),
  tools = c(tools_file(), tools_web()),
  permissions = Permissions(web = TRUE)
)
```

Presets are named combinations for common jobs:

| Preset | Tools |
|----|----|
| `tools_preset("minimal")` | `read_file`, `read_markdown`, `list_files` |
| `tools_preset("standard")` | `minimal` plus `write_file` |
| `tools_preset("data")` | `minimal` plus `read_csv` and `run_r_code` |
| `tools_preset("dev")` | `standard` plus `run_r_code` and `run_bash` |
| `tools_preset("full")` | [`tools_all()`](https://jameshwade.github.io/deputy/reference/tools_all.md) |

The `data` and `dev` presets include trusted-code tools, so they only do
something useful with permissions that allow code (`r_code = TRUE`,
`bash = TRUE`).

## Turn an R function into a tool

A tool needs a function, a name, a description the model reads, and the
types of its arguments. This one wraps
[`toupper()`](https://rdrr.io/r/base/chartr.html):

``` r

library(deputy)

uppercase <- ellmer::tool(
  base::toupper,
  name = "uppercase",
  description = "Convert text to upper case.",
  arguments = list(x = ellmer::type_string()),
  annotations = ellmer::tool_annotations(
    read_only_hint = TRUE,
    destructive_hint = FALSE,
    open_world_hint = FALSE,
    idempotent_hint = TRUE
  )
)
uppercase("hello")
#> [1] "HELLO"
```

Pass it to the agent like any other tool:

``` r

agent <- Agent$new(
  chat = ellmer::chat("openai/gpt-6.2-sol"),
  tools = list(uppercase)
)
agent$run_sync("Use the uppercase tool to shout 'hello'.")$response
```

The annotations tell Deputy what the function does. Permissions are
decided from them:

| Annotation | `TRUE` means |
|----|----|
| `read_only_hint` | the tool changes nothing |
| `destructive_hint` | the tool may delete or overwrite data |
| `open_world_hint` | the tool reaches outside the machine, for example the network |
| `idempotent_hint` | calling it twice has the same effect as calling it once |
| `polling_hint` | the model is meant to call it again until its result changes |

Deputy takes annotations at their word; it doesn’t inspect the function
to check them. When you leave one out, Deputy assumes the risky answer:
the tool might destroy data, might reach the network, and isn’t safe to
retry. A tool that might reach the network then needs a policy with
`web = TRUE`, and one that might destroy data needs a policy that allows
file writes or shell commands. So declare the first four. `polling_hint`
has no part in permissions; see [Repeated tool
calls](https://jameshwade.github.io/deputy/articles/permissions.html#repeated-tool-calls).
In `"readonly"` mode a custom tool must also be listed in the policy’s
`tool_allowlist`.

## Add, replace and inspect tools

Add tools to an existing agent with `$register_tool()` or
`$register_tools()`. Registering a name that already exists is an error
unless you pass `replace = TRUE`. `$set_tools()` replaces all tools at
once. Deputy checks the whole batch before changing anything, so one bad
tool leaves the agent’s tools as they were.

``` r

agent$register_tool(tool_list_files)
agent$register_tool(uppercase, replace = TRUE)
```

[`tool_metadata()`](https://jameshwade.github.io/deputy/reference/tool_metadata.md)
shows where a tool came from, which annotations it declares and which
defaults Deputy will assume, without running it:

``` r

tool_metadata(uppercase)
#> $name
#> [1] "uppercase"
#> 
#> $source
#> $source$type
#> [1] "package"
#> 
#> $source$package
#> [1] "base"
#> 
#> 
#> $annotations
#> $annotations$read_only_hint
#> [1] TRUE
#> 
#> $annotations$open_world_hint
#> [1] FALSE
#> 
#> $annotations$idempotent_hint
#> [1] TRUE
#> 
#> $annotations$destructive_hint
#> [1] FALSE
#> 
#> 
#> $missing_annotations
#> character(0)
#> 
#> $effective_annotations
#> $effective_annotations$read_only_hint
#> [1] TRUE
#> 
#> $effective_annotations$destructive_hint
#> [1] FALSE
#> 
#> $effective_annotations$idempotent_hint
#> [1] TRUE
#> 
#> $effective_annotations$open_world_hint
#> [1] FALSE
```

## Many tools

The model reads every registered tool’s description and arguments on
every request. A few dozen tools can cost thousands of tokens each time,
and the model picks the right one less often.
[`tools_on_request()`](https://jameshwade.github.io/deputy/reference/tools_on_request.md)
keeps them out of the list until the model looks for them:

``` r

agent <- Agent$new(
  chat = ellmer::chat("anthropic/claude-sonnet-5-5"),
  tools = c(
    tools_file(), # needed in most conversations
    tools_on_request(c(crm_tools, tools_mcp(servers = "github")))
  )
)
```

The model gets two tools in place of the list. `search_tools` finds
tools by the words in their names and descriptions and returns their
arguments. `call_tool` calls one by name. Nothing is added to the tool
list along the way, so the provider’s prompt cache stays valid.

``` r

on_request <- tools_on_request(list(uppercase, tool_read_csv, tool_glob_files))
cat(jsonlite::prettify(on_request$search_tools("read a table")))
#> {
#>     "tools": [
#>         {
#>             "name": "read_csv",
#>             "description": "Summarize a CSV file: its row and column counts, column types and first rows. Use it to see what the data looks like before working with it. It doesn't return all the rows, and counts them only up to n_max.",
#>             "arguments": {
#>                 "type": "object",
#>                 "properties": {
#>                     "path": {
#>                         "type": "string",
#>                         "description": "CSV file to read"
#>                     },
#>                     "n_max": {
#>                         "type": "integer",
#>                         "description": "Most rows to read. Default 1000."
#>                     },
#>                     "show_head": {
#>                         "type": "integer",
#>                         "description": "Rows to show. Default 10."
#>                     }
#>                 },
#>                 "required": [
#>                     "path"
#>                 ],
#>                 "additionalProperties": false
#>             }
#>         }
#>     ],
#>     "matches": 1,
#>     "next_step": "Call one with call_tool(name, arguments). Its arguments must follow its schema."
#> }
```

A call through `call_tool` is a call to the tool it names. Permissions,
hooks, limits, tool cards and events all use that tool’s name, arguments
and annotations, so rules you already have keep working:

- `tool_denylist = "refund_order"` stops `refund_order` whether it is
  registered or looked up. The model can still find a denied tool, but
  not call it.
- In read-only mode, looked-up tools need the same `tool_allowlist`
  entries as registered ones. `search_tools` needs none.
- Events and hook contexts have `called_through = "call_tool"` when a
  call came this way. `$get_context_turns()` shows the `call_tool`
  request the model made.

Deputy checks the arguments before the tool runs. If one is missing or
has the wrong type, the model is told which and can try again.

Looking a tool up isn’t free: a search counts as a tool call and usually
takes one more model request, and a model that doesn’t search may miss a
tool it needs. So:

- With fewer than about 20 tools, register them all. Google suggests
  this for a stable set of fewer than 20, and OpenAI suggests showing
  the model fewer than 20 at the start of a turn.
- With more than 30 to 50, look most of them up. Anthropic reports that
  Claude chooses less accurately beyond that, and suggests search once
  definitions pass 10,000 tokens.
- Register the tools used in most conversations, whatever the total, and
  any tool the model must not overlook.

An agent can have one set of tools on request, so give them all to one
call. Subagents and retained agents can each have their own. Tools that
delegate to other agents,
[`tools_interactive()`](https://jameshwade.github.io/deputy/reference/tools_interactive.md),
a provider’s built-in tools and [trusted
results](https://jameshwade.github.io/deputy/articles/trusted-mini-agents.md)
tools have to be registered directly.

## Web tools

[`tools_web()`](https://jameshwade.github.io/deputy/reference/tools_web.md)
returns Deputy’s own `web_fetch` and `web_search`, which work with any
provider. Pass it your chat to use the provider’s built-in web tools
instead, where there are any (Anthropic, Google, and OpenAI search):

``` r

chat <- ellmer::chat("anthropic/claude-sonnet-5-5")
agent <- Agent$new(
  chat = chat,
  tools = tools_web(chat),
  permissions = Permissions(
    web = TRUE,
    tool_allowlist = c("web_search", "web_fetch")
  )
)
```

Provider tools run on the provider’s servers, so Deputy can’t check each
call. It checks them once, when they’re registered: the policy must
allow web access and list them in `tool_allowlist`. A policy with a
`can_use_tool` callback can’t use them at all, because the callback
would never see their arguments. Use
`tools_web(chat, use_native = FALSE)` when you need per-call checks.

Deputy learns of each search or fetch from the response, after it ran.
It counts the call toward `max_tool_calls` and records a
`"provider_tool_call"` event with the query or URL, but a `PreToolUse`
hook never sees it and can’t stop it:

``` r

result <- agent$run_sync("What changed in the latest R release?")
searches <- Filter(
  function(event) event$type == "provider_tool_call",
  result$events
)
```

To cap searches before they run, set the limit on the tool, for example
`ellmer::claude_tool_web_search(max_uses = 3)`.

Search and fetch are the only provider tools an agent accepts. It
refuses code execution, file search, remote MCP servers and other tools
that act on the provider’s side, whatever they’re named. It also refuses
a chat that asks for such tools itself, through `api_args` or
[`ellmer::params()`](https://ellmer.tidyverse.org/reference/params.html):
those would be sent with every request, whatever the agent’s policy
says.

## Skills

A skill packages instructions, tools and the packages they need, so you
can give the same abilities to several agents. Create one in code:

``` r

concise <- skill_create(
  "concise",
  description = "Answer briefly.",
  prompt = "Answer in one short paragraph.",
  requires = list(packages = "base")
)
skill_check_requirements(concise)$ok
#> [1] TRUE
```

There are two ways to give a skill to an agent:

- `agent$load_skill()` puts its text in the system prompt of every
  request. Use it for a skill that applies to every task.
- [`skills_on_request()`](https://jameshwade.github.io/deputy/reference/skills_on_request.md)
  tells the model only the skill’s name and description, and the model
  loads the text when a task needs it. Use it when an agent has several
  skills and a task needs one or two.

### Skills that always apply

`agent$load_skill(concise)` appends the prompt to the agent’s system
prompt and registers the skill’s tools under the agent’s current
permissions. Call it before the first run: later it changes the system
prompt and the tools, so the provider can’t reuse its prompt cache and
the model can lose its earlier reasoning.

Missing packages produce a warning, and a tool name that clashes with an
existing tool is an error unless you pass `allow_conflicts = TRUE`.
`agent$skills()` lists what’s loaded. While a skill is loaded,
`agent$set_system_prompt()` keeps its prompt after the new prompt.

A successful call to `$initialize()` on an existing agent starts a new
configuration and clears the loaded-skill list. The supplied Chat’s
tools remain ordinary configuration, and its prompt is used unless you
pass `system_prompt`; Deputy does not reload skills from the old
registry. Load any needed skills after initializing. Use a fresh Chat if
you also want to discard tools that were already on the supplied Chat.

### Skills the model loads when it needs them

[`skills_on_request()`](https://jameshwade.github.io/deputy/reference/skills_on_request.md)
returns tools to register: one called `load_skill`, and the skills’ own
tools. Each skill needs a description, because the model chooses by it.

``` r

review <- skill_create(
  "code-review",
  description = "Review R code for correctness and style.",
  prompt = "List bugs first, then style, one line each."
)
tools <- skills_on_request(list(concise, review))
names(tools)
#> [1] "load_skill"
```

``` r

agent <- Agent$new(ellmer::chat("openai/gpt-6.2-sol"), tools = tools)
result <- agent$run_sync("Review this function: function(x) mean(x)")

# Which skills did the model load?
result_tool_calls(result)
```

The text arrives as a tool result, so the system prompt and the tools
stay the same for the whole conversation. Loading takes one tool call
and usually one more model request, so this pays off when the skills are
long or there are many of them. With one or two short skills,
`agent$load_skill()` is simpler and costs about the same.

After compaction the model can load a skill again. `load_skill` works in
every permission mode, and the skills’ own tools are checked like any
others. For a subagent, add the tools to `tools` in
[`agent_definition()`](https://jameshwade.github.io/deputy/reference/agent_definition.md);
its `skills` argument always puts the text in the subagent’s prompt.

### Skill directories

Skills can also live in a directory with a `SKILL.md` prompt and a
`SKILL.yaml` that lists tools and requirements. Deputy ships two:
`data_analysis`, with exploratory analysis tools, and `debate`, a prompt
for weighing opposing arguments.

``` r

agent$load_skill(system.file("skills", "data_analysis", package = "deputy"))
```

Both ways accept paths.
[`skills_list()`](https://jameshwade.github.io/deputy/reference/skills_list.md)
lists the skills in a directory, so
`skills_on_request(skills_list("skills")$path)` offers all of them. If
an offered skill’s folder has other files, the model is told their names
when it loads the skill. It can open them only if the agent has
`tool_read_file` and permission to read files.

Treat a skill like code you install. Loading a skill directory runs the
R files its tools are defined in, and the model follows the skill’s
text, so use only skills you trust.

## More tools

- [Trusted
  mini-agents](https://jameshwade.github.io/deputy/articles/trusted-mini-agents.md):
  [`tools_commons()`](https://jameshwade.github.io/deputy/reference/tools_commons.md)
  wraps the public search and measure methods of a
  [`commons::commons()`](https://posit-dev.github.io/commons/r/reference/commons.html)
  object (Commons 0.2.0 or later) for sharing across a lead agent and
  specialists.
- [Running R
  code](https://jameshwade.github.io/deputy/articles/code-execution.md):
  trusted R execution, persistent R sessions, and sandboxed R, Python
  and SQL execution through MCP Console.
- [MCP servers](https://jameshwade.github.io/deputy/articles/mcp.md):
  tools, resources and prompts from Model Context Protocol servers.
- [Human input and
  approvals](https://jameshwade.github.io/deputy/articles/approvals.md):
  [`tools_interactive()`](https://jameshwade.github.io/deputy/reference/tools_interactive.md)
  lets the model ask a person questions.
