# Connect an agent to a sandboxed MCP Console session

Starts an [MCP Console](https://github.com/posit-dev/mcp-console) server
for one agent and connects to it. MCP Console runs R, Python and DuckDB
SQL in an OS sandbox and keeps their state for the conversation, with
optional named `session`s and recording `note`s. Each connection starts
its own server. Register `connection$tools()` on the agent so that the
`send` tool goes through its permissions, hooks and limits.

## Usage

``` r
mcp_console_connection(
  agent,
  command = Sys.getenv("DEPUTY_MCP_CONSOLE_BIN"),
  args = character(),
  env = NULL,
  dependencies = c("deny", "allow"),
  tools = character(),
  project_config = FALSE,
  timeout = 60,
  startup_timeout = 60,
  checkpoint_dir = NULL,
  checkpoint_owner_id = NULL
)
```

## Arguments

- agent:

  The agent that owns the connection. Its working directory becomes the
  Console workspace, where the server starts, the sandbox's workspace is
  rooted, and MCP Console checks for project configuration.

- command:

  Path to an `mcp-console` executable, version 0.4.0 or a later
  development build (`tools` needs one; see Details). Defaults to the
  `DEPUTY_MCP_CONSOLE_BIN` environment variable. Deputy doesn't install
  the executable or search for it.

- args:

  Extra arguments for `mcp-console serve`. Only `--writable-root PATH`
  and sandbox-preserving `-c` overrides (`sandbox.profile=workspace`,
  `sandbox.profile=read_only`, `sandbox.network=restricted` / `false`,
  `r.resolution=disabled` / `fixed` / `explicit`,
  `python.resolution=fixed` / `explicit`,
  `tool.parameters.requirements.enabled=false`, and positive integer
  `sessions.max`) are accepted. Anything else, including `--no-sandbox`
  and `tool.description`, is an error.

- env:

  Optional named character vector of environment variables for the
  server. The server inherits only a few variables (such as `HOME`,
  `PATH` and the `R_LIBS` family), so set others here, for example
  `UV_CACHE_DIR`, `XDG_CACHE_HOME`, or `MCP_CONSOLE_HOME`. Without them,
  dependency installs and fallback recordings write under `HOME`.

- dependencies:

  `"deny"` (the default) or `"allow"`. MCP Console can prepare packages
  that code needs using its separate resolver sandbox (which downloads
  packages from registries and writes caches). With `"deny"`, Deputy
  enforces non-preparing settings on launch (`r.resolution=disabled`,
  `r.packages=[]`, `languages=[r]`, and
  `tool.parameters.requirements.enabled=false`), verifies that
  `requirements`, `python`, and `sql` are not exposed, and refuses any
  `requirements` call. Pass `"allow"` to use the full R, Python and SQL
  workbench with managed dependency preparation. See Details.

- tools:

  Names of tools registered on `agent` that code in Console can call.
  They run in your R session, outside the sandbox. Needs a build of MCP
  Console that supports it. See "Calling the agent's tools" below.

- project_config:

  Set to `TRUE` to start even though the workspace contains
  `.agents/console/config.yaml`. That file can widen the sandbox, so by
  default the connection refuses to start when it exists and passes
  `--no-project-config` to `mcp-console serve`. Review the file before
  you opt in.

- timeout:

  Maximum seconds for one MCP request.

- startup_timeout:

  Maximum seconds for the client and server to start.

- checkpoint_dir:

  An existing private directory where
  [`mcp_console_checkpoint()`](https://jameshwade.github.io/deputy/reference/mcp_console_checkpoint.md)
  saves data, or `NULL` to turn checkpoints off. Keep only Deputy's
  checkpoints in it, outside the agent's working directory. Needs the
  same build of MCP Console as `tools`. Deleting old checkpoints is up
  to you.

- checkpoint_owner_id:

  A stable name for whoever owns the conversation, such as a user or
  team ID. Required with `checkpoint_dir`.

## Value

A
[McpConnection](https://jameshwade.github.io/deputy/reference/McpConnection.md).
Call its `$close()` method when the conversation ends.

## Details

### Supported versions

Requires MCP Console 0.4.0 or a later development build, and mcptools
1.0.2 or 1.0.3. `tools` and checkpoints need a development build. The
connection checks the version with `command --version` before starting
the server. After starting, it checks the arguments of `send` and the
sandbox description MCP Console adds to it, and closes the connection
unless the server uses its native sandbox with restricted networking
(`read_only` or `workspace` profile with private temporary storage).

### Permissions

`send` runs code, so it is treated like a shell tool: in `"standard"`
mode the agent's permissions need `bash = TRUE`. The server declares no
tool annotations, so the cautious defaults also require `web = TRUE`.
`"readonly"` and `"plan"` modes always deny `send`. A call that declares
`requirements` also needs `install_packages = TRUE` and a connection
created with `dependencies = "allow"`.

By default in MCP Console 0.4.0, `requirements` is exposed, R resolves
missing packages automatically on
[`library()`](https://rdrr.io/r/base/library.html) / `::`, and managed
Python and DuckDB prepare runtimes and extensions in Console's separate
resolver sandbox. With `dependencies = "deny"` (the default), Deputy
passes trailing `-c` overrides (`r.resolution=disabled`,
`r.packages=[]`, `languages=[r]`,
`tool.parameters.requirements.enabled=false`) so neither automatic
resolution nor managed Python/SQL preparation can run, and closes the
connection if `requirements`, `python`, or `sql` remain exposed. Pass
`dependencies = "allow"` to enable the full R, Python and SQL workbench;
automatic resolution then remains part of the host's connection-level
decision and cannot be checked call by call.

### Long-running calls

mcptools waits about 4 seconds for a reply, so each `send` waits at most
2.5 seconds: `timeout_ms` is capped at 2500, also when omitted. Longer
work keeps running: the call returns
`[running; poll with an empty send]`, and a later `send` with no code
collects the output. The tool description tells the model this. Installs
requested with `requirements`, restarts, and input sent to a stopped
worker have no time limit in MCP Console. If one takes longer than the
reply window, the connection closes with a `deputy_mcp_desynchronized`
error and the session is lost. That is why only you can restart a
session, with
[`mcp_console_control()`](https://jameshwade.github.io/deputy/reference/mcp_console_control.md);
the model's `send` refuses it.

### Calling the agent's tools

With `tools`, code in the sandbox can fetch data through tools you
choose, without getting their credentials or network access. R code
calls `py$tools$fetch_orders(region = "north")` and Python code calls
`tools.fetch_orders(region="north")`. Each call goes through the agent's
permissions, hooks and limits like any other tool call, and a refused or
failed call is an error the code can catch. A tool that is listed here
can do in your R session whatever it was written to do, so list only the
ones sandboxed code needs.

Register the tools on the agent before creating the connection. They
must use `convert = FALSE` and check their own arguments, and they can't
pause for a durable approval. Tools that run code or delegate to
subagents are refused.

Arguments must be passed by name. Results are sent as JSON, up to 1 MiB:
a data frame arrives as named columns, dates and factors as text, and
missing or infinite numbers as `NULL` (`None` in Python).

Calls run only while the agent is running `send`. If a cell is still
working when `send` returns, its next tool call waits for the model to
poll.

R reaches the tools through reticulate, so it needs Python. With
`dependencies = "deny"`, name an existing one, for example
`env = c(RETICULATE_PYTHON = "/path/to/python")`, and have reticulate
installed in the R library.

This feature isn't in a released MCP Console yet. Install the
development version with
`uv tool install git+https://github.com/posit-dev/mcp-console`. It works
on macOS and Linux only. The development version can change at any time,
so an update can stop this feature from working.

### Closing and recordings

`$close()` asks MCP Console to shut down cleanly, then stops the
process. `$cancel()`, interrupting the agent during a call, and a lost
reply stop the server without asking; MCP Console's sandbox runner then
stops its worker. Processes that escape the runner are outside Deputy's
control.

MCP Console records every call, note, result and plot, without
redaction, under `.agents/console/sessions/<run-id>/` when
`.agents/console` already exists in the workspace, or otherwise under
`$MCP_CONSOLE_HOME/sessions/` (`~/.agents/console/sessions/` by
default). The directory is reported in `$status()$execution$recordings`;
deleting old recordings is up to you.

## Examples

``` r
if (FALSE) { # \dontrun{
agent <- Agent$new(
  chat = ellmer::chat("openai/gpt-6.2-sol"),
  permissions = Permissions(bash = TRUE, web = TRUE)
)
console <- mcp_console_connection(
  agent,
  command = "/path/to/mcp-console",
  dependencies = "allow"
)
agent$register_tools(console$tools())
# In a Shiny app: session$onSessionEnded(function() console$close())
console$close()
} # }
```
