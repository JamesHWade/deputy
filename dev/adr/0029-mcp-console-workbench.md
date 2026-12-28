# Adapt MCP Console as a sandbox-first workbench

`mcp_console_connection()` connects one Agent to one
[MCP Console](https://github.com/posit-dev/mcp-console) server through the
existing `McpConnection` machinery. MCP Console keeps R, Python and DuckDB SQL
state in one sandboxed worker for a conversation. This ADR records the trust
boundary of that adapter (#190, updated for 0.4.0 in #267).

## Context

MCP Console grew out of mcp-repl, which ADR-0005 made Deputy's OS-sandbox seam.
It offers one MCP tool, `send`, over stdio. It is a development preview:
version 0.0.4 is on PyPI, the R package is GitHub-only, and only macOS and
Linux are supported. Its ellmer adapter, `mcp.console::console_tool()`,
blocks the R session during a call, relies on garbage collection for
shutdown, installs the latest release through uv when none is on `PATH`, and
verifies no sandbox. It does not meet Deputy's ownership, lifecycle or
fail-closed requirements, and it is not on CRAN (ADR-0004).

## Decision

- The seam is an MCP connection through mcptools, like
  `mcp_repl_connection()`. Deputy takes no dependency on the upstream R
  package or Python distribution. The host installs a qualified executable
  and names it explicitly (`command` or `DEPUTY_MCP_CONSOLE_BIN`).
- **Qualified versions.** Deputy runs `command --version` before launch and
  accepts only an explicit list, currently `0.0.4`. mcptools does not expose
  `serverInfo`, so the executable's report is the version gate. The `send`
  schema must use only the qualified fields.
- **Sandbox first.** Deputy builds `serve` itself and admits only
  `--writable-root` and the overrides `extends=:workspace`,
  `extends=:read-only` and `sandbox.network=restricted`. `--no-sandbox`,
  filesystem kinds, proxies, targets and other overrides are refused. A
  `.agents/console/config.yaml` in the launch directory is trusted launcher
  input that can widen the sandbox (unrestricted or external filesystems,
  proxies, SSH or container targets), so Deputy refuses to start when it
  exists unless the host passes `project_config = TRUE`. After launch Deputy
  reads the security sentence that the server derives from its effective
  policy and appends to the `send` description. Only the native sandbox with
  restricted networking is accepted: the default policy or the `:workspace`
  or `:read-only` profiles. Anything else, including unknown prose, closes the
  connection. Version 0.0.4 exposes no structured sandbox state, so this
  sentence is the only runtime evidence. There is no unsandboxed mode.
- **Governance.** `send` is code execution with shell-class capability. It
  goes through the Agent's permissions, hooks, limits and events. Standard
  mode requires `bash = TRUE`; because the server supplies no annotations,
  the conservative MCP defaults also require `web = TRUE`. `readonly` and
  `plan` modes deny `send` whatever annotations a server supplies.
- **Dependency preparation runs outside the sandbox** with the server's
  permissions and may download and build packages. It is its own policy
  class. `dependencies = "deny"` (the default) refuses a server that offers
  it: MCP Console 0.0.4 also resolves packages automatically, outside the
  sandbox, when code calls `library()` or imports a missing module, and the
  client cannot turn that off. With `dependencies = "allow"`, calls that
  declare `requirements` also need the Agent's `install_packages` grant.
  Automatic resolution remains part of the host's connection-level decision.
- **Response window.** mcptools 1.0.2/1.0.3 wait about 4 seconds for a stdio
  reply (#196). Deputy forwards `timeout_ms` capped at 2500 ms, so long cells
  return `[running; poll with an empty send]` and a later empty `send`
  collects the output. Restart, explicit dependency preparation, and standard
  input sent to a stopped worker have no upstream deadline. Restart is a host
  control (`mcp_console_control()`); the model-facing `send` refuses it. A
  restart or preparation that outlasts the window closes the connection with
  a typed error; the server session is lost, and the host creates a new
  connection.
- **Lifecycle.** Interrupt and restart map to `send(control = ...)`. Close
  first closes the server's input, MCP Console's shutdown signal, then stops
  the process. Cancel, Agent interruption during a call, and a desynchronized
  reply stop it directly. The private sandbox runner owns descendant cleanup
  and retires its worker when it sees its parent exit; descendants that escape
  it are outside Deputy's control.
- **Recordings.** MCP Console writes unredacted transcripts, source, stdin,
  requirements, outputs and plots under `.agents/console/sessions/<run-id>/`
  in its working directory, with no retention quota. Version 0.0.4 has no
  setting for this location. Deputy launches the server in the Agent's working
  directory, reports the recording path in `status()$execution`, and leaves
  retention to the host.
- **Output.** Text and plots arrive as ellmer text and inline image content
  through mcptools' converter; Deputy's rich-result bounds apply to them.

## Composition was blocked upstream until December 2026

#187 asked whether MCP Console offers a supported channel for code in the
sandboxed worker to request a host-governed tool call and receive data. Up to
0.4.0 it does not. The worker and relay protocols are private and unversioned,
`send(stdin = ...)` is untyped and has no request identity, and the only
socket allowance is a macOS network setting, not a contract. Upstream added
one after 0.4.0; see "Tools for Console cells" below.

## Consequences

- Hosts get a persistent three-language workbench without Deputy running
  model code outside an OS sandbox.
- Most installations offer dependency preparation, so hosts must decide
  `dependencies = "allow"` explicitly. A bare runtime avoids it but has no
  Python unless an older reticulate is installed.
- The adapter depends on upstream prose for sandbox verification and on
  mcptools internals; a new MCP Console or mcptools release needs
  requalification.

## Upgrade to posit-dev/mcp-console 0.4.0 and removal of mcp-repl (#267)

Upstream consolidated `posit-dev/mcp-repl` and `t-kalinowski/mcp-console` into
`posit-dev/mcp-console` and shipped `v0.4.0` on 2026-11-22. Deputy removed the
superseded pre-CRAN `mcp_repl_connection()`, `mcp_repl_control()`, and
`tools_mcp_repl()` functions and updated `mcp_console_connection()` to qualify
`0.4.0`:

- **Version and schema.** `mcp_console_qualified_versions` is now `"0.4.0"`.
  `send` adds optional `note` and `session` fields; `mcp_console_control()`
  accepts an optional `session` argument while keeping `restart` host-only.
- **Launch isolation and overrides.** Deputy refuses launch when
  `.agents/console/config.yaml` exists without `project_config = TRUE` and
  passes `--no-project-config` by default. Allowed `-c` overrides match 0.4.0's
  config schema (`sandbox.profile=workspace|read_only`,
  `sandbox.network=restricted|false`, `r.resolution=disabled|fixed|explicit`,
  `python.resolution=fixed|explicit`,
  `tool.parameters.requirements.enabled=false`, and positive `sessions.max`);
  `--no-sandbox`, `sandbox.profile=inherit_codex`, `sandbox.tempdir`,
  `sandbox.filesystem*`, `resolver.*`, proxies, targets, and
  `tool.description` (which could forge the verified sandbox summary) are
  refused.
- **Sandbox verification.** `mcp_console_sandbox_profile()` parses 0.4.0's
  `Evaluated code can read host files subject to configured restrictions and cannot directly access the network. Writable locations: ...; subject to more specific read/deny rules.`
  sentence and closes the connection on any widened or unrecognized prose.
- **Dependencies and recordings.** In 0.4.0, dependency preparation runs in a
  separate `resolver.sandbox` (still with registry network access and cache
  writes). With `dependencies = "deny"` (the default), Deputy rejects
  conflicting resolution overrides, appends trailing non-preparing overrides
  (`-c r.resolution=disabled -c r.packages=[] -c languages=[r] -c tool.parameters.requirements.enabled=false`)
  so automatic R resolution and managed Python/SQL preparation cannot run even
  if a config file enables them, and fails closed if `requirements`, `python`,
  or `sql` remain exposed. Hosts opt into the full R/Python/SQL workbench and
  resolver sandbox with `dependencies = "allow"`. Recordings use
  `.agents/console/sessions/` only when `.agents/console` already exists in the
  workspace, otherwise `$MCP_CONSOLE_HOME/sessions/` or
  `~/.agents/console/sessions/`.

## Tools for Console cells (#187)

posit-dev/mcp-console#265 lets the program that starts the server offer tools
over `serve --control-socket PATH`. Python cells call `tools.name(...)`, and R
cells call `py$tools$name(...)` through reticulate, so one contract serves both
languages. `mcp_console_connection(tools = )` applies ADR-0028 to it.

- **Upstream's head, not a pinned build.** The feature is experimental,
  unversioned and in no release. Any development build after 0.4.0 is accepted
  (`mcp_console_is_development()`); the first version pinned one commit, and the
  maintainer dropped that on 2026-12-28. ADR-0004 asks for a released
  dependency, so this is an opt-in exception: connections without `tools` still
  target 0.4.0. A change upstream can break the feature without a change here.
  The checks at connection time (arguments of `send`, sandbox profile) apply to
  every build and close the connection when they fail.
- **The socket is the host's.** Deputy creates a directory with mode 0700 and
  passes the path itself; hosts can't supply `--control-socket`. Sandboxed code
  can see the path but gets `EPERM` when it connects. A live test checks this
  on macOS and Linux.
  Other processes of the same account can connect, as they can to any of the
  account's sockets. Close removes the socket and its directory.
- **Same dispatcher.** `r_session_tool_dispatcher()` serves both callers, so
  permissions, hooks, limits, checkpoints, registered-tool identity, events and
  parent correlation are those of ADR-0028. Admission is also shared:
  `convert = FALSE`, no code execution or delegation tools, no durable
  approvals. `send` itself is refused. A clone that shares the connection runs
  its cells under its own tools, policy, hooks and records.
- **Calls need an active `send`.** Console runs cells between polls, but a
  nested call needs a governed parent. Calls that arrive between two `send`s
  wait for the next one, and `send` settles only after the calls it started
  have finished, so each is recorded inside its parent. A cell the host runs
  directly gets `unavailable`: it does not borrow the agent's authority.
- **Tools are offered before every cell.** Console withdraws them without
  notice when a worker is replaced. `tool_exists` means they are still there.
  If they can't be offered, the cell still runs and its result says why.
- **Cancellation.** `tool_cancel`, interruption, a closed socket and a closed
  connection settle each outstanding call once, and a late result is dropped.
  An effect that already happened is not undone.
- **Data.** Results are plain JSON of at most 1 MiB with 17 significant digits,
  so doubles survive exactly. Values that aren't plain data are errors in the
  cell. Upstream's journal records tool names and call IDs, not arguments or
  results; the cell source and its output are recorded as before.

Both live suites passed against `0.4.0+dev.g30ca544da5b2` on 2026-12-28, on
macOS and on Ubuntu 24.04 (arm64, in a container). The same day all three passed
on macOS against upstream's head, `0.4.0+dev.gc805c4319ab4`. They cover data reused across calls, denied
calls, blocked files and network, separate conversations, crash, restart,
cancellation, reconnection, and a changed tool or policy. No release has the
feature yet. The maintainer accepted depending on a development build on
2026-12-28, so `tools` doesn't wait for one.

Durable approval inside a cell and rerunning an interrupted cell stay out of
scope.

## Checkpoints of sandboxed data (#188)

`mcp_console_checkpoint()` and `mcp_console_restore()` give a sandboxed session
the explicit checkpoints of `RSession`, with its store, owner scope, integrity
check and plain-data rule.

- **Private evaluations.** Deputy's code runs over the control socket
  (`evaluate`, `record: false`), on a socket connection of its own. The model
  and the recording don't see it, the 4 second MCP window doesn't apply, and
  Console refuses it while a cell runs or has output waiting. It runs above base
  R, so variables the model defined can't replace the functions it calls. This
  needs a development build.
- **Bytes travel in files.** Control replies hold about 8 KiB. The worker writes
  its private temporary directory, which the host can read, and reads the host's
  checkpoint file, as it can other host files.
- **The host never decodes sandbox data.** The manifest (version 2) names the
  runtime, and the trusted `RSession` refuses these checkpoints, because
  `unserialize()` there would carry sandbox-made objects over the boundary.
- **The worker's path is untrusted.** The host reads only a regular file in a
  Console sandbox's storage that starts as R data, so sandboxed code can't have
  it copy a file that the sandbox's deny rules hide. It never deletes that file.
- **Data only.** Restoring runs no earlier code, tool call or grant. A nested
  call cut off by a crash stays recorded as ended without a result. The receipt
  names up to 100 variables that were not saved.

## References

- posit-dev/mcp-console `docs/INTEGRATOR_CONTROL.md` at `30ca544d`
- MCP Console v0.4.0: `README.md`, `docs/API.md`, `docs/CLI.md`,
  `docs/CONFIGURATION.md`, `docs/PACKAGE_CONFIGURATION.md`,
  `docs/RECORDING_REFERENCE.md`, `docs/SANDBOX_CONFIGURATION.md`,
  `docs/SEND_OPERATIONS.md`, `src/server/presentation.rs`
- ADR-0004, ADR-0005, ADR-0028; issues #187, #190, #196, #267
