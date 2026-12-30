# CLAUDE.md

This file provides guidance for AI assistants working with the deputy codebase.

## Project Overview

**deputy** is a provider-agnostic R runtime for building agentic workflows on
the [ellmer](https://ellmer.tidyverse.org/) LLM framework. Its native `Agent`
and `LeadAgent` APIs are the only supported runtime surface.

Key capabilities:
- Multi-step AI reasoning with tool use
- Fine-grained permission system with tool annotations
- Hook-based lifecycle event interception
- Human-in-the-loop via `tool_ask_user`
- Multi-agent delegation (LeadAgent)
- Explicit session persistence through `Agent$save_session()` and
  `Agent$load_session()`
- Streaming output support

## Directory Structure

```
deputy/
├── R/                      # Source code (R6 classes and functions)
│   ├── agent.R             # Public Agent API and runtime wiring
│   ├── agent-context.R     # Context estimation and compaction orchestration
│   ├── compaction-context.R # Where a compaction cuts, and the message that holds its summary
│   ├── compaction-request.R # How the model is asked for a summary, and what counts as one
│   ├── compaction-evidence.R # Compaction reference scanning, bounds and catalogs
│   ├── conversation-state.R # Selected conversation reconstruction and transitions
│   ├── agent-session.R     # Session payload construction and restoration
│   ├── agent-tool-callbacks.R # Permission/hook callbacks and tool content extraction
│   ├── agent-tool-execution.R # Tool adaptation, execution, trusted delivery and offloading
│   ├── agent-tool-records.R # Tool call records and delegation correlation
│   ├── agent-tracing.R     # OpenTelemetry governance trace adapter
│   ├── agent-stream.R      # Shared governed stream generators and adapters
│   ├── agent-approval.R     # Durable pending-tool suspension and governed resume
│   ├── agent-job.R          # Host-scheduled durable job public entry points
│   ├── agent-job-record.R   # AgentJob S7 snapshot, evidence bounds and transitions
│   ├── agent-job-store.R    # Job store validation, control records and authorization
│   ├── agent-job-worker.R   # Job worker binding, checkpointing, cleanup and settlement
│   ├── agent-job-runtime.R  # Job manifests, graph snapshots and checkpoints
│   ├── approval-record.R    # S7 approval inspection and portable control records
│   ├── approval-store.R     # Locked immutable approval revisions
│   ├── attached-files.R    # Files a host attached: labels, the list after compaction, upload access
│   ├── approval-review.R    # Shiny module for reviewing a pending tool call
│   ├── agent-requests.R    # Public ellmer callbacks, explicit fallback and refused ellmer batch functions
│   ├── agents-multi.R      # LeadAgent for multi-agent orchestration
│   ├── agents-multi-helpers.R # LeadAgent internal prompt, child setup and policy helpers
│   ├── owned-conversations.R # Retained specialist handles, leases and release
│   ├── background-tasks.R  # Model-started tasks on retained agents, their hand-back and run-end join
│   ├── chat-composition.R  # adopt_chat() and delegation_tool() composition
│   ├── delegation-graph.R  # Atomic host-curated graph setup and release
│   ├── delegation-tree-budget.R # Graph lifetime budgets and structural admission
│   ├── delegation-tree-runtime.R # Recursive ancestry, hooks and subtree cancellation
│   ├── delegation-input.R # Immutable briefs and scoped source preparation
│   ├── delegation-manifest.R # Initial receipts and context inspection
│   ├── context-fork.R       # Authorized host-selected native history snapshots
│   ├── delegation-binding.R # Host governance and child resource ownership
│   ├── request-settings.R  # Lead chat settings a provider/model subagent keeps or is refused over
│   ├── delegation-content-records.R # Portable content record/replay, duration and sizing
│   ├── delegation-inspection.R # Compact outcomes, authorized history and disclosure
│   ├── delegation-lifecycle.R # Shared live records and child settlement
│   ├── delegation-observation.R # Bounded child events and independent cursors
│   ├── delegation-activity.R # Descendant tool cards in the lead's shown conversation
│   ├── delegation-activity-stream.R # Activity presenter lifecycle and stream merging
│   ├── parallel-delegate.R # Bounded stateless responder batches
│   ├── subagent-chat.R    # Optional authorized child activity and transcript UI
│   ├── subagent-chat-content.R # Shiny-independent Markdown and nested content sanitization
│   ├── subagent-display.R # Inert HTML for tool displays shown by the Shiny adapter
│   ├── subagent-history.R # Subagent records saved with a shinychat conversation
│   ├── subagent-history-codec.R # Typed JSON codec for portable subagent history records
│   ├── tool-display-evidence.R # Approved, bounded tool display/provenance projection
│   ├── agent-run-state.R   # Shared run initialization, settlement, end hooks and teardown
│   ├── compaction-run.R    # Governed asynchronous summary attempts and recovery
│   ├── context-policy.R    # S7 ContextPolicy and DeputyCompaction values
│   ├── context-estimation.R # Token estimates around unpaired tool results
│   ├── run-context.R       # Immutable run-context validation and merging
│   ├── structured-run.R    # Structured requests and finite corrections
│   ├── agent-definition.R # S7 AgentDefinition values and routing normalization
│   ├── agent-definition-files.R # Portable YAML AgentDefinitions
│   ├── agent-result.R      # AgentResult and AgentEvent objects
│   ├── run-ending.R        # RunEnding values, stop-reason mapping, finish reasons and refusals
│   ├── run-usage.R         # Run accounting, usage enforcement and fail-closed limits
│   ├── model-prices.R      # Host prices, the price check before a request, charges ellmer leaves out
│   ├── provider-usage.R    # Provider/ellmer token-table accounting and fallbacks
│   ├── provider-tools.R    # Provider-run tools: accepted types, Chat field check, call records
│   ├── limit-wrap-up.R     # Answer request at a limit (the default) and cut-off answer handling
│   ├── wrap-up-results.R   # Offloaded results given in full to the wrap-up answer request
│   ├── wrap-up-bound.R     # Bounded wait for calls already running when a run wraps up
│   ├── wrap-up-handback.R  # What a run stopped before it answered hands back
│   ├── run-instruction.R   # ContentRunInstruction: user messages Deputy writes itself
│   ├── hook-context.R      # Tool hooks' additional_context, sent after the round's results
│   ├── stall-detection.R   # Repeated tool results: the note to the model, then the stop
│   ├── permissions.R       # S7 permission configuration and public evaluation
│   ├── permission-evaluation.R # Internal tool gating and capability evaluation
│   ├── permission-policy.R # Permission modes, capability intersections and path policy
│   ├── hooks.R             # HookRegistry for lifecycle events
│   ├── hook-presets.R      # Built-in hook presets (logging, bash, file writes)
│   ├── hook-validation.R   # HookMatcher configuration validation
│   ├── callback-result.R   # S7 hook and permission decisions
│   ├── trusted-results.R   # TrustedResults policy and no-bypass registry check
│   ├── trusted-results-routes.R # TrustedResults across retained specialists and routes
│   ├── turn-notes.R        # Host notes beside the turns, and shared overlay helpers
│   ├── tool-input-review.R # Typed per-field tables for input review
│   ├── skill.R             # S7 Skill values and requirement inspection
│   ├── skills.R            # Explicit Skill file and tool loading
│   ├── skills-on-request.R # Offered skills and the model's load_skill tool
│   ├── tools-files.R       # Native filesystem tools
│   ├── file-checkpoints.R  # File checkpoint journal operations
│   ├── file-checkpoint-paths.R # Checkpoint path and byte operations
│   ├── file-checkpoint-validation.R # Checkpoint state validation
│   ├── tools-documents.R   # Document conversion
│   ├── tools-web.R         # web_fetch and web_search tools
│   ├── r-session.R        # Conversation-scoped trusted R worker owner
│   ├── r-session-worker.R # Ordered evaluate output and plot capture
│   ├── r-session-tools.R  # Bounded data bridge to selected host tools
│   ├── r-session-artifacts.R # Owner-scoped durable R display artifacts
│   ├── r-session-checkpoint.R # Portable R data checkpoints and restore
│   ├── r-session-rich-renderer.R # Interactive table and plot HTML rendering
│   ├── tool-invocation.R  # Governed nested tool calls from R sessions and Console cells
│   ├── r-session-result.R # Native ellmer content and portable display evidence
│   ├── tool-rich-results.R # Independent native text and image context bounds
│   ├── tool-runtime.R      # Runtime tool wrapping, ownership checks and path resolution
│   ├── tool-result-store.R # Offloaded tool-result storage, manifests and validation
│   ├── tool-result-reader.R # Offloaded tool-result references, previews and chunk reader
│   ├── tool-request-validation.R # Provider tool request validation
│   ├── tool-argument-schema.R # Tool argument JSON Schema, checks and conversion
│   ├── tools-execution.R   # Trusted one-shot R and shell tools
│   ├── subprocess-env.R    # Allow-listed environment for model-code subprocesses
│   ├── tools-bundles.R     # Tool presets (minimal, standard, dev, data, full)
│   ├── tools-on-request.R  # Tools the model looks up: search_tools and call_tool
│   ├── tools-commons.R     # Opt-in Commons 0.2.0 public search/measure adapter
│   ├── tools-interactive.R # tool_ask_user for human-in-the-loop
│   ├── tools-mcp.R         # MCP tool discovery through mcptools
│   ├── mcp-connection.R    # Host-owned MCP connection and immutable admission lists
│   ├── mcp-worker.R        # Qualified mcptools worker boundary and owner validation
│   ├── mcp-console.R       # Sandboxed MCP Console workbench connection
│   ├── mcp-console-tools.R # Agent tools for Console cells over its control socket
│   ├── mcp-console-checkpoint.R # R data checkpoints of sandboxed Console sessions
│   ├── tool-registration.R # Batch validation and annotation defaults
│   ├── tool-metadata.R     # Origin and annotation coverage inspection
│   ├── mcp-metadata.R      # Qualified mcptools descriptor bridge
│   ├── cli.R               # Runtime for the deputy command-line app
│   ├── errors.R            # Custom error hierarchy
│   ├── ids.R               # Runtime correlation identifiers
│   ├── value-properties.R  # Read-only S7 property and `$` registration helpers
│   ├── paths.R             # Path normalization, symlink checks, bounded reads and atomic writes
│   ├── deputy-package.R    # Package documentation and imports
│   └── utils.R             # Internal utilities
├── tests/testthat/         # Unit tests (testthat edition 3)
├── inst/skills/            # Built-in skills with YAML metadata
├── inst/examples/          # Runnable recipes, standalone scripts, and Shiny app
├── exec/deputy.R           # Terminal CLI using Rapp (OpenAI / gpt-6.2-sol default)
├── vignettes/              # User documentation (R Markdown)
├── man/                    # Auto-generated roxygen2 docs
├── dev/agents/             # Agent skill configuration (issue tracker, labels, domain)
├── dev/adr/                # Architecture decision records
├── CONTEXT.md              # Domain glossary - use these terms in issues and docs
├── .claude/                # Claude Code environment setup
└── .github/workflows/      # CI/CD pipelines
```

> `docs/` is the generated pkgdown site and is gitignored. Hand-written docs for
> humans go in `vignettes/`; docs for agents go in `dev/`.

## Development Setup

### Remote (Claude Code Web)

The repository includes a SessionStart hook (`.claude/setup-r.sh`) that automatically installs R and Air when working in Claude Code web environments.

### Local

```bash
# Install dependencies
Rscript -e "devtools::install_deps(dependencies = TRUE)"

# Install the dependency set used by CI, including development Remotes.
Rscript -e "pak::pak()"

# Load package for development
Rscript -e "devtools::load_all()"
```

The scripts in `inst/examples/standalone/` are executed by
`tests/testthat/test-standalone-examples.R` using deterministic provider responses.
Keep examples independent and use the public Agent APIs.
`09-debate.R` composes stateless fan-out with the bundled prompt-only
`inst/skills/debate/` skill and a separately budgeted moderator. It requires
both heads to complete before synthesis; skill loading alone starts no work.

`inst/examples/history-recovery/` is an external paired evaluation with
caller-owned synthetic history. It compares identical compacted contexts with
and without bounded source retrieval. Run deterministic producer tests with
`devtools::test(filter = "history-recovery-example|compaction-evidence")`.
The directory's README documents explicit paid-run opt-in and observed budgets.
Its `original`, `changed-constraint` and `resolved-methods` scenarios cover retained
and superseded host eligibility rules plus resolved pending work with the same
paired-continuation protocol. Preparation executes one isolated host export and
propagates its verified artifact receipt into both continuations.
Live results are required before drawing model-quality conclusions (#112).
The budget-aware follow-up can compare summary-only, baseline history and
budget-aware history against one prepared context. The latter reserves two of
eight model requests for a final answer with tools removed; it does not increase
the six-call history allowance or byte ceilings. Reports distinguish completion,
payload-bearing retrieval, failed phases and latency for incomplete runs. The
predeclared protocol is `dev/evaluations/history-recovery/budget-aware-protocol.md`.
History recovery proceeds with caller-owned records under ADR-0003. A shinychat
adapter for work outside a Shiny session is not planned (#66).

The deterministic trusted mini-agent recipe in `inst/examples/trusted-mini-agent/`
uses a child to propose typed analysis inputs and a standalone host-owned Agent
for durable approval and the designated computation. Run
`devtools::test(filter = "^trusted-mini-agent$")`; launch its `app.R` with Shiny.
Model commentary cannot write its authoritative host receipt. The recipe is separate from curated-chat composition (ADR-0024) and the
recursive graph runtime (ADR-0025).

`inst/examples/background-tasks/` is the deterministic background-tasks script
(ADR-0038): `run.R` sources `fixture.R` (a callr/httpuv OpenAI-compatible
server scripted per model name, replies indexed by the request's assistant
turns, task IDs read back from tool results), `workflow.R` (a lead with a
retained analyst and reviewer) and `report.R` (the host's view). Order is
fixed by gating the specialists' tools on lead-side hooks, never by holding a
streaming response (ellmer's `req_perform_connection()` blocks R until
headers arrive) or by sleeps. Run
`devtools::test(filter = "background-tasks-example")`.

`inst/examples/commons-subagents/` is the end-to-end Commons workflow for #238
and #270: one model-free `commons::commons()` object (Commons >= 0.2.0) wrapped
once with `tools_commons()` (`commons_search` and `commons_measure`) and shared
across graph members (sales and ops from the root, an auditor under sales)
under strict `TrustedResults(measure = tools$commons_measure)`, with activity
cards, saved subagent records, saved receipt links and a Shiny app. No private
tool extraction or metadata mutation; public Commons methods return R values
rather than native SQL/bindings/`commons_tag`, so Deputy records bounded
displays and receipts without fabricating query metadata while preserving
existing saved records. `fixture.R` is a callr/httpuv
OpenAI-compatible server keyed by model name (`commons-<role>`) with scripted
replies, an unsupported-question path, a scripted ops failure and a slow ops
path for cancellation (five short search steps: ellmer 0.5.0 opens a stream
with httr2's `req_perform_connection()`, which blocks R until response headers
arrive, so a reply delayed whole would freeze the app and the cancel click with
it). Run `devtools::test(filter = "commons-subagents-example")`; it covers
concurrency, the grandchild, repeated names, unsupported questions, partial
failure, cancellation, reopened conversations with identical receipt links and
displays and zero re-execution, failed delivery and refused Commons
configurations. `dev/browser/commons-subagents.js` drives the running app in
Chromium with Playwright (see `dev/browser/README.md`); it found the
app's `on_result` reading a reactiveVal outside a reactive context, which the
fixture's scripted replies hid from the R tests.

## Common Commands

### Testing

```bash
# Run all tests
Rscript -e "devtools::test()"

# Run specific test file
Rscript -e "testthat::test_file('tests/testthat/test-agent.R')"

# Run tests with filter
Rscript -e "devtools::test(filter = 'permissions')"
```

### Code Quality

```bash
# Check package (runs R CMD check)
Rscript -e "devtools::check()"

# Format code with Air
air format R/

# Generate documentation
Rscript -e "devtools::document()"

# Validate and build the pkgdown site
Rscript -e "pkgdown::check_pkgdown()"
Rscript -e "pkgdown::build_site()"
```

### Building

```bash
# Build package
Rscript -e "devtools::build()"

# Install locally
Rscript -e "devtools::install()"
```

### Versioning

deputy stays on `0.0.0.9xxx` until it is ready for CRAN.

- **Do not bump the major or minor version.** Not to `0.1.0`, not to mark a
  milestone, not to signal that a batch of work is done. A release number
  means "submitted to CRAN" and nothing else.
- **Do not add a release heading to `NEWS.md`.** New entries go under
  `# deputy (development version)`. A `# deputy 0.1.0` heading reads as a
  release announcement.
- Milestones carry direction; the version carries release state.

### Upstream dependencies

deputy's primary compatibility target is the released dependency set available
from CRAN; see `dev/adr/0004-track-upstream-development-versions.md`. Test
upstream development versions in focused compatibility work before raising a
minimum version or adopting an unreleased API.

The package temporarily follows the GitHub development branches of coro
(#192) and httr2 (#200). coro avoids recompiling its state machine on each
generator instance. httr2 and its upstream curl dependency let Deputy's
asynchronous streams stay responsive while waiting for the body after the
response headers arrive. Requests can still block while waiting for headers.
Use the corresponding CRAN releases once they include the fixes and both
dependencies have been qualified.

## Code Conventions

### Style

- **Formatter**: Air (configuration in `air.toml`)
- **Documentation**: roxygen2 with markdown support
- **Classes**: Use S7 for value contracts and R6 for mutable runtime owners.
  `HookMatcher(...)`, `AgentEvent(...)`, `AgentResult(...)`, `Permissions(...)`,
  `AgentUsage(...)`, `UsageLimits(...)`, `ContextPolicy(...)`,
  `DeputyCompaction(...)`, `AgentDefinition(...)`, and `Skill(...)` are read-only
  S7 values.
  `agent_definition()` is the same S7 constructor as `AgentDefinition()`. Use
  `hook_matches()`, `permissions_check()`, `skill_check_requirements()`, and
  `result_*()` inspection functions.
  `$` reads on events, results, policies, usage, and limits are property
  conveniences; there are no R6 constructor or method facades for these values.
  Hook and permission result constructors also return read-only S7 values;
  use their concrete S7 classes or the abstract HookResult/PermissionResult
  families for membership checks. Do not introduce new S3 value classes. ADR-0009 records validation, read-only storage, and composition
  with ellmer classes. ADR-0010 records result inspection, policy evaluation,
  and the AgentResult/Permissions migration. ADR-0011 records accounting,
  budget construction, and persistence for usage and limits; use `S7::props()`
  for plain property records and construct new values when accounting changes.
  ADR-0012 records ContextPolicy template isolation, compaction evidence, and
  reporting projections. Nested summary Chats and provider conditions retain
  reference semantics; policy construction and Agent getters clone templates.
  ADR-0013 records definition routing, executable-object composition, and
  version-1 YAML serialization through explicit host registries. ADR-0014
  records frozen Skill configuration, standalone requirement checks, and
  explicit source loading. Tools nested in Skills retain caller-owned state.
  `skills_on_request()` offers loaded skills through one `load_skill` tool
  (amended ADR-0014): the host still loads every file, and the text arrives as
  a tool result, never in the system prompt. Which skills are loaded is read
  from the model's context, not stored. A private marker, not the name, admits
  the tool in readonly mode and exempts its result from offloading.
  ADR-0015 records callback result validation, S7 family membership, and
  lifecycle interpretation. Nested tool-output payloads retain their identity.
  ADR-0036 records run endings (`RunEnding` values on `AgentResult`), hooks
  that answer with a promise and where each event waits, `Stop` sending a run
  on, and why `Stop` and `SessionEnd` fire from the run's body. A hook that
  returns a plain value must stay synchronous: use `hook_then()` and
  `hook_unawaited()`, and never `coro::await()` a plain value.
- **Printing**: Format summaries with `cli::cli_format_method()` and write the
  resulting lines with `cli::cat_line()` so printing remains on stdout. Pass
  user strings as interpolated values, never as cli templates, and return the
  object invisibly.
- **Errors**: Signal with the `abort_*()` constructors in `R/errors.R` (e.g. `abort_permission_denied()`), never bare `stop()`
- **Messages**: All user-facing output goes through cli — `cli_abort()`, `cli_warn()`, `cli_inform()`, never `stop()`/`warning()`/`message()`.
  cli runs what stands between braces in a message as R code, so text from a
  model, tool, file, provider or error is always a value
  (`"x" = "{conditionMessage(e)}"`), or goes through `cli_escape()` when the
  message is built elsewhere. `test-cli-messages.R` checks every message in the
  package for this.

### R6 Class Pattern

```r
ClassName <- R6::R6Class(
  "ClassName",
  public = list(
    field = NULL,

    initialize = function(param) {
      # Validation
      # Assignment
      invisible(self)
    },

    method = function() {
      # Implementation
    }
  ),
  private = list(
    helper = function() {
      # Private helper
    }
  )
)
```

### Tool Creation Pattern

```r
#' Tool description
#' @export
tool_name <- ellmer::tool(
  fun = function(param) {
    # Implementation
  },
  name = "tool_name",
  description = "What this tool does",
  arguments = list(
    param = ellmer::type_string("Parameter description")
  ),
  annotations = ellmer::tool_annotations(
    read_only_hint = TRUE,      # Doesn't modify state
    destructive_hint = FALSE,   # Not destructive
    open_world_hint = FALSE,    # No external systems
    idempotent_hint = TRUE      # Safe to retry
  )
)
```

### Error Handling

```r
# Signalling: abort_*() constructors signal directly, so don't wrap in stop()
abort_permission_denied(
  "Write operations not allowed in {.val readonly} mode",
  tool_name = "write_file",
  permission_mode = "readonly"
)

# Catching: classes are prefixed with deputy_ and inherit from deputy_error
tryCatch(
  agent$run_sync(task),
  deputy_permission_denied = function(e) {
    cli::cli_alert_danger("Permission denied: {conditionMessage(e)}")
  },
  deputy_error = function(e) {
    cli::cli_alert_danger("Deputy error: {conditionMessage(e)}")
  }
)
```

Available constructors: `abort_deputy()`, `abort_permission_denied()`, `abort_tool_execution()`,
`abort_budget_exceeded()`, `abort_request_limit()`, `abort_cost_unavailable()`,
`abort_session_load()`, `abort_session_save()`. Test membership with
`is_deputy_error(x, class)`.

Argument validation still uses `cli_abort()` directly in many places, so those errors
do not inherit from `deputy_error` and a `deputy_error = ` handler does not catch them.
Use an `error = ` handler when a host needs to catch both.

### Testing Pattern

```r
test_that("descriptive test name", {
  # Setup - use mocks from helper-mocks.R
  mock_chat <- create_mock_chat()
  agent <- Agent$new(chat = mock_chat)

  # Exercise
  result <- agent$run_sync("task")

  # Verify

  expect_s7_class(result, AgentResult)
  expect_equal(result$stop_reason, "complete")
})
```

### Writing user documentation

README, vignettes, roxygen and example READMEs are for R users. Say what a
function does and when to use it, then the caveats a user needs (security,
cost, lost state), then stop. Keep internal design out of them: no ADR or issue
references, no test files, no "previously" (that belongs in NEWS.md), and none
of the internal vocabulary used in this file and `dev/` ("governed",
"host-owned", "authority ceiling", "fail closed", "admission", "settlement",
"canonical", "qualified"). Use the `CONTEXT.md` terms, such as "subagent".
Examples use `ellmer::chat("openai/gpt-6.2-sol")`,
`ellmer::chat("anthropic/claude-sonnet-5-5")` (or `claude-opus-5-5`), and
`ellmer::chat("google_gemini/gemini-4-neon")`. The pkgdown navbar menu is built
from the `articles:` sections in `_pkgdown.yml`, so a new article only needs to
be listed there.

The site's look is `template:` in `_pkgdown.yml` (light colours) and
`pkgdown/extra.scss` (dark colours, layout, and `@font-face` rules for the
IBM Plex files in `pkgdown/assets/fonts/`). Define colours as `--deputy-*`
variables there rather than literals in rules, so both themes stay in step.

## Architecture

`McpConnection` is the temporary client integration, qualified for an explicit
list of mcptools releases (`mcptools_qualified_versions`: 1.0.2, 1.0.3), for
independent host-owned connections and resource/prompt access. Its isolated R
process owns only the mcptools registry, not an interpreter or transport
implementation.
Admission lists and Agent/session/run-context ownership are fixed. Discovery
does not authorize access. Read `dev/mcp-client-contract.md` before changing the
bridge or making lifecycle claims. #99 remains the public-API replacement work.
The worker verifies every stdio reply's JSON-RPC id and fails closed with
`deputy_mcp_desynchronized` when mcptools drops a slow reply (#196);
`mcp_console_connection()` caps `timeout_ms` at 2500 ms to stay inside that
window. Set `DEPUTY_MCP_CONSOLE_BIN` to a `posit-dev/mcp-console` 0.4.0 or
development executable to run the real lifecycle test. Agent interruption
closes active owned MCP connections; `mcp_console_control()` reports the actual
interrupt/restart result.

### Core Flow

1. **Agent** wraps an ellmer Chat object
2. User calls `agent$run(task)` (streaming) or `agent$run_sync(task)` (blocking)
3. Agent sends task to LLM via ellmer
4. LLM may request tool calls
5. **Permissions** check tool annotations and policy
6. **HookRegistry** fires PreToolUse/PostToolUse events
7. Tool executes and returns result
8. Loop continues until LLM stops or limits reached

Hosts may call `LeadAgent$parallel_delegate()` or its async counterpart with a
named task vector selecting registered definitions. Tier-1 responders have no
tools, skills, or MCP servers and make at most one request each. A batch uses
the same lifecycle, accounting, and result assembly as ordinary runs, retains
partial outcomes, and leaves the lead conversation intact. It owns the lead's
active-run slot. See `dev/adr/0008-stateless-fanout.md` for wave allocations,
observed-limit semantics, and the boundary with future background agents.

Tests use httpuv (Suggests) in a separate local R process for a real ellmer
streaming fixture; no external API or credentials are required.

Once a conversation has started, Deputy only adds to its end (ADR-0039):
current models tie reasoning to the exact system prompt, tools and turns before
it. Never change those from inside a run; put what Deputy has to say in a
`ContentRunInstruction` at the end. A tool hook's `additional_context` waits in
`.hook_context` and goes after the round's results: `request_start_async()`
ends ellmer's stream before the request and `governed_run_stream()` goes on in
a new one. `install_tools()` is the only way to set an Agent's tools: it adds
`deputy_read_tool_result` last when the tools and policy, a retained agent or
the conversation call for it, so no tool call adds it. A wrap-up's answer
request keeps the tools: `handle_tool_request()` refuses its calls first of
all, and only a third request (`limit_wrap_up_ask()`) goes without them. Large
results are filled in only in the turn not yet sent; the others follow as
`"full_results"` instructions. Test such paths with `local_wire_model()` and
`expect_only_grows()`
(`tests/testthat/helper-wire-history.R`), which compare whole request bodies in
the Claude, OpenAI Responses and Gemini formats. Compaction, structured extraction and
host-made changes are the exceptions.

Automatic compaction runs after SessionStart/UserPromptSubmit and between tool
rounds at ellmer's request-start boundary. It leaves the system prompt and tools
alone (ADR-0040): the context becomes one user message, with the summary as a
`ContentRunInstruction` of kind `"compaction_summary"` and the user's latest
request from the removed turns, then the most recent rounds from a cut that
`compaction_cuts()` allows. Text that Deputy writes for the model must be a
`ContentRunInstruction`, or it is taken for that request. Signed Claude thinking
leaves the kept turns and stays in `get_turns()`. Files attached to removed
messages are listed in that message (`removed_file_lines()`). An uploaded file is
only readable with the same provider class, base URL and credentials
(`shares_uploads()`); a fallback or `set_chat()` to another account puts a note
in its place, also in the turns compaction set aside, and `fork_agent()` keeps
only files that are in the parent's own conversation (`fork_uploads_kept()`,
`R/attached-files.R`). The summary request goes on with
the conversation, with stand-in tools that refuse, and falls back to the turns
quoted as text (`compaction_steps()`, `compaction_next_step()`). Text excerpts
and their public reference scan omit thinking (`compaction_public_text()`).
Summary streams share the run's budget and cancellation controller. Summary
fallback Chats never select the task provider or inherit executable tools and
callbacks. Installing a compacted window preserves prior usage and completed
tool effects. Manual `compact()` remains synchronous. When the provider cannot
count tokens, `ContextPolicy(estimator = "auto")` estimates locally from the
latest reported usage plus characters (`R/context-estimation.R`); kept-turn
subsets and usage reported before a compaction use characters only. Evaluation cases and the
future history-retrieval comparison are described in `dev/compaction-evaluation.md`.
`fallback_chats` keep reasoning only when the provider API, address and
credentials match (`shares_reasoning()`, `portable_turns()`). A change of account
alone leaves web tools in place. When the API changes, Deputy substitutes the
new provider's plain web tools. Deputy warns about tools with settings or no
equivalent and lists them in the `"fallback"` event's `tools_left_out`
(`fallback_tools()`).
`Agent$get_turns()` and `turns()` expose the complete selected conversation;
`get_context_turns()` exposes the compacted model input. `get_turns()` returns
tool errors as plain conditions (message; base, `ellmer_tool_reject` and
`shiny.custom.error` classes only): shinychat's file store
writes turns with `serializeJSON()` and drops any it can't read back, which
Shiny's `deep.stack.trace` calls caused (`portable_tool_errors()`). Accepted compaction
retains removed turns as a portable in-memory prefix, without executable tool
references. `set_turns()` replaces both views and clears the installed summary.
`set_system_prompt()` doesn't touch it.
Snapshot schema 3 preserves the prefix and context separately. Hosts still own
durable storage and branch identity; native shinychat history can use its normal
Chat protocol without disabling compaction. See ADR-0017. Context/usage logic
must inspect the wrapped Chat or `get_context_turns()`, not `get_turns()`.
Compaction projects ellmer Content objects to public evidence before offloading,
and bounds potential rendered expansion as well as serialized size. Generated
summaries preserve up to eight direct recovery references; larger sets use one
durable catalog, flattened across compactions and retained by session save/load.
Public error diagnostics and tool-request arguments use the same bounds.
Superseded internal catalogs are reclaimed after accepted replacement unless a
live Agent in the current R process sharing the session directory still references
them; saved sessions keep their snapshots and source artifacts remain.
Aborted compactions remove their provisional evidence artifacts, preserving
artifacts claimed by another compaction or returned to a tool caller.
Caller-supplied summaries retain control over their content.

### Child host binding

`DelegationPolicy` supplies explicit child resource ownership and human-input
routing. Tool governance hooks forward from the live lead registry; other observers
are opt-in. Children recheck current lead restrictions at tool execution.
Owned factories return `DelegationResources` through public Agent/RSession/MCP
interfaces; cleanup runs after settlement and preparation failure. Definition MCP
selections require owned factories. Shared closures and workspaces are not isolated.
Delegated durable approval/continuation is rejected until #152/#42 supports it.
See ADR-0019 and `R/delegation-binding.R`. `DelegationPolicy(chat = )` builds
every subagent's Chat (parallel responders included); the result is treated
like a clone and refused if it is the lead's or owned by a live Agent.
`AgentDefinition(params = )` holds standard `ellmer::params()`; clone-form
definitions with params need that factory. Manifests (schema 2) record
`provider` and `params` (ADR-0037). Without that factory, a `provider/model`
definition on the lead's provider reuses the lead's `Provider` and its
`account_request_fields`; on another provider it is refused when the lead has a
residency field or a non-public endpoint (`R/request-settings.R`). Settings left
out are reported by name, never by value.

### Child inspection

`DelegationOutcome` keeps bounded model replies separate from retained child
history. `DelegationDisclosure` authorizes the host requester before lookup and
redacts views before delivery. `inspect_subagents()`, `read_subagent_result()`
and `export_subagents()` preserve provenance without granting authority or
verifying model claims. Settled records remain authoritative during stop hooks.
`delegation_history()` replays allowlisted public ellmer records as read-only
history, never active execution. See ADR-0020 and `R/delegation-inspection.R`.
Tool results keep a versioned `deputy_display` projection beside their ellmer
props: shinychat display fields and Commons' `commons_tag`, `sql` and
`bindings` (version 2, written only when a query is present), bounded, with
omissions named; replay validates it before rebuilding `extra` (ADR-0032,
`R/tool-display-evidence.R`). The Shiny adapter rebuilds display HTML inert in
`R/subagent-display.R`; core records keep the tool's own HTML.

### Child observation

`DelegationObservation` bounds one per-lead event ring. `observe_subagents()`
returns independent `DelegationSubscription` cursors; runtime remains the sole
consumer of each child stream. Every snapshot/poll reauthorizes and redacts;
evicted or omitted events produce explicit gaps recovered from retained history.
`interrupt_subagent()` is a separate trusted-host control. Detaching a reader
never cancels work. See ADR-0021 and `R/delegation-observation.R`.

### Descendant activity in the shared chat

`subagent_chat_activity(chat, lead, requester)` shows descendant tool calls in
the lead's own shinychat conversation (ADR-0033, `R/delegation-activity.R`).
Each call is an inert request/result pair marked `extra$deputy_activity`,
appended to the lead's assistant turn holding the depth-one delegation call.
`get_turns()` merges them; the wrapped Chat, `get_context_turns()`, usage and
providers never see them, and `set_turns()`, `add_turn()` and context forks
strip them (before a fork's size bound). IDs are `deputy_activity_<key>_<n>`
with an opaque per-delegation key, never provider IDs; labels and lineage come from the
redacted view, and a view over `max_bytes` shows one note card. `stream_async()` merges
cards only while a presenter is enabled, reading records through disclosure
on the consumer side; it never runs tools. Tool-call correlation no longer
lets a finished call claim a later call that reuses its provider ID.

`Agent$add_note(turn, content)` keeps host notes in a second overlay,
`.note_overlay`, beside the activity overlay and with the same entry shape
(`R/turn-notes.R`). Deputy can't recognize a host's notes by marker, so the
Agent's `notes` function (`Agent$new(notes = )`) does: `set_turns()` and
`add_turn()` split recognized contents out with `note_split()`, `add_note()`
refuses content the function doesn't recognize, and a function that errors
recognizes nothing. Notes merge after activity in `get_turns()` and
`last_turn()`; `get_turns(activity = FALSE, notes = FALSE)` is the model's
side of the selected conversation (a lead's view of a child uses it). Session
payloads list notes in `notes`, so loading needs no function; `set_chat()`
remaps them with `activity_remap()`, and re-initializing with another Chat
drops them. Context forks copy the turns a host gives them, so hosts pass
`get_turns(notes = FALSE)`.

`subagent_chat_history(chat, lead, requester)` saves each conversation's
settled subagent records with it through `chat$history$on_save()` and restores
them read-only in `on_restore()` (ADR-0034, `R/subagent-history.R`).
A subagent or retained agent's run takes its trace conversation from the
run that delegated it (`.inherited_conversation_id`, set per task and
cleared by settlement and clones) unless the host set its own.
`Agent$conversation_id`, set by shinychat before each reply, is stamped on
delegation records as `host_conversation_id` (dropped from the compact
model-facing outcome). Records are one JSON string in a typed codec that never
unserializes, gzipped and base64-encoded since version 3 (`max_bytes` counts
the JSON; decompression stops at twice that). Restore checks envelope, scope
(`delegation_scope` plus `chat_conversation_id`), settled status and every
transcript, and creates no records or agents.
`subagent_chat_server(conversation = )` follows the open conversation.

Subagent records are saved only in the history `shinychat::chat_server()`
keeps, so `subagent_chat_history()` requires `chat` (#303): shinychat after
0.5.1 removes `chat_enable_history()`, and a host with its own turn loop has no
shinychat history. `subagent_chat_activity(lead = , requester = )` still works
without `chat` for such a host and only checks the lead is an Agent.
`Agent$set_turns(list())` clears `conversation_id`: shinychat's new chat (and
deleting the open conversation) only empties the client, never calling
`on_restore`. shinychat after 0.5.1 saves each exchange separately, with a full
copy of the subagent records when they changed. Tests that drive a chat with
history use `chat_submit()`, `history_submit()`, `history_edit()`,
`history_select()` and `history_saved_values()`
(`tests/testthat/helper-subagent-history.R`), which work with both formats;
`session$setInputs(chat_user_input = )` submits nothing after 0.5.1.

### Optional child chat panel

`subagent_chat_ui()` / `subagent_chat_server()` compose read-only activity and
selected-child history beside a host lead chat. Public shinychat APIs preserve
tool pairing and typed attachments. Commonmark/xml2/htmltools render inert
assistant Markdown while native plain text/code paths remain unchanged.
Selection, replay and close never execute or resume work. Every poll refreshes
disclosure, and host cancellation has separate authorization. See ADR-0022 and
`inst/examples/subagent-chats/` for the deterministic local fixture.

### Permission Modes

- `"standard"` - Check tools against configured capabilities
- `"plan"` - Allow constrained reads and a dedicated approval prompt
- `"readonly"` - Allow known reads within configured capabilities
- `"full"` - Allow all capabilities (dangerous)

Permissions configured at construction are an immutable authority ceiling.
`Agent$set_permission_mode()` may keep or narrow a policy but cannot widen it;
delegated agents are bounded by the same rule and by their lead's restrictions.

`can_use_tool` runs in every mode, after gating and mode/capability checks,
and only for calls those allow: it can deny or suspend, never widen.
PermissionRequest hooks are the explicit override for denied calls. Readonly
and plan modes admit an agent's own delegation tools (a LeadAgent's
`delegate_to_agent`, `delegation_tool()` and graph routes) because every child
tool call is rechecked against the caller's current policy, and in a graph
every ancestor's. Each is identified by a private marker, not its name. See
ADR-0031.

ellmer's `parallel_chat*()` and `batch_chat*()` take a Chat's provider, turns
and tools and run their own loop. `Agent$get_provider()` refuses when one of
them was given that Agent (`refuse_ellmer_batch_helper()`, matched on ellmer's
exported functions and their `chat` argument). The backstop doesn't depend on
the caller: `handle_tool_request()` records each request it allows, and a
wrapped tool that is answering a model's request (`ellmer::tool_context()`)
must claim one (`claim_allowed_request()`) or it doesn't run. A tool host code
calls itself has no such request and runs as an ordinary function.

### Provider-run tools

`R/provider-tools.R` decides which tools may run on the provider's side.
`check_provider_tool()` accepts a `ToolBuiltIn` by its JSON type, not its name
(web search and fetch only; newer Claude types need `allowed_callers` to be
`"direct"`). `validate_chat()` refuses a Chat whose `api_args` or `params()`
carry `tools`, `mcp_servers`, `container` or another field in
`provider_action_fields`, so call it wherever an Agent takes a Chat. Calls are
known only from the response: `record_provider_tool_calls()` counts request
contents toward `max_tool_calls` in `current_provider_tool_calls`, kept apart
from `current_tool_calls` because no result callback follows, and records
`provider_tool_call` events. Traces export the tool name, never the query or
URL. See ADR-0031 and ADR-0011.

### AgentDefinition Routing

`agent_definition()` canonicalizes names to lowercase routing keys. A
`LeadAgent` keeps definitions in a private, uniquely keyed registry;
`sub_agent_defs` is a read-only snapshot, and new definitions must go through
`register_sub_agent()` so the registry and lead prompt stay synchronized.

`agent_definition_read()`, `agent_definition_write()`, and `agent_definitions()`
provide versioned Deputy YAML files, conventionally in `.deputy/agents/`.
Tools and skills resolve through explicit host registries; file loading never
sources R code, loads skills, or connects services. See ADR-0006 and the
Subagents article (`vignettes/multi-agent.Rmd`) for the format and authoring
examples.

### Durable approvals

`PermissionResultPending(reason)` from `can_use_tool` suspends a complete
assistant tool-request turn before the pending tool executes. Configure an
existing private `approval_dir` and register resumable tools with `convert =
FALSE`; do not flip conversion on an existing tool because that changes argument
semantics. Deputy uses ellmer's public content recording/replay and the existing
session payload. Tool functions, callbacks, and Chat clients are rebound by the
host. Source function body/formals, schema, conversion, and metadata fingerprints
must match; closure state remains caller-owned.

`approval_read(path)` returns a read-only `ApprovalContinuation` without loading
a Chat. `agent$resume_approval(path, "approve"|"deny", tool_input = ...,
usage_limits = ...)` locks and consumes only pending records. It retains prior
usage and effect journals, applies saved and current permission ceilings, and
requires the permission callback again. Explicit usage escalation stays within
the original and current Agent limits. Budget suspension applies at tool
boundaries; a model-request limit without a pending tool retains normal stop
behavior. Execution is sequential while durable approvals are enabled.

The host associates approval ID/path with its owner, conversation and selected
branch using canonical run_context fields. Saved correlation is checked, never
used as authorization. Session/delegation/Agent identity and workspace must
match. Delegated job scheduling and host conversation adapters remain separate.
OS locks and immutable revision commits prevent concurrent consumption and
replay after process interruption; they do not promise exactly-once effects or
power-loss durability. Indeterminate records require host reconciliation and
cannot resume. See ADR-0016 and the approvals article
(`vignettes/approvals.Rmd`) for ownership and limits. File storage uses the
`filelock` package.

### Host-scheduled durable jobs

`job_create()` persists an admitted task and its source/definition revisions;
`job_run()` reauthorizes and rebinds host resources before using the ordinary
governed Agent kernel. `job_read()` exposes a read-only `AgentJob`, and
`job_cancel()` records cooperative cancellation independently of the execution
lock. `R/agent-job.R` reuses the approval revision store for job transitions;
`R/agent-job-runtime.R` preserves effect evidence and cumulative graph budgets.
Queued graphs and standalone pending approvals can recover across processes.
Interrupted executions become indeterminate and retain their allocations rather
than retrying uncertain effects. The host owns scheduling, resource factories
and conversation storage; graph approvals remain unsupported. See ADR-0027.

### Retained specialist conversations

`Agent$retain_agent()` transfers execution ownership of a standalone specialist.
`continue_agent()` / `continue_agent_async()` keep its history with explicit
cumulative budgets and one active lease; `cancel_agent()` and `release_agent()`
are trusted host controls. `queue = TRUE` (and every `delegation_tool()`
call) goes through `continue_conversation_queued()`: a busy entry keeps
`waiters`, settlement wakes the oldest with `later`, release fails them all,
and a woken task is admitted afresh. Graph routes don't queue, since
members can route to each other. The shared child inspection and observation methods
now live on Agent and are inherited by LeadAgent. `R/owned-conversations.R` owns
handle admission and cleanup; it uses the existing delegation lifecycle and run
kernel. See ADR-0024 for lifetime, resource, approval and recursion boundaries.

`adopt_chat()` copies a curated ellmer Chat through the qualified callback-isolation
boundary and explicitly selects retained/fresh history. `delegation_tool()` binds
one handle and allocation to its owning Agent; models supply only a task brief.
`inst/examples/curated-chats/` demonstrates composition and separately inspectable
follow-ups with a deterministic local Shiny app. There is no second run engine.

`Agent$retain_agent_graph()` atomically retains a flat root-owned graph of
standalone Agents and installs host-declared routes. `R/delegation-graph.R` owns
setup/release, `R/delegation-tree-budget.R` owns cumulative graph accounting, and
`R/delegation-tree-runtime.R` owns ancestry, ancestor governance and subtree
cancellation. Every descendant uses the ordinary run kernel and root lifecycle
registry. Depth/count/concurrency and UsageLimits apply until explicit graph
release; parents waiting on children occupy concurrency slots. See ADR-0025.
`inst/examples/recursive-agents/` supplies the deterministic three-level browser
fixture; test it with `devtools::test(filter = "recursive|delegation-graph|delegation-tree")`.
Host-scheduled durable recovery uses the job APIs described above and ADR-0027.

### Background tasks

`background_tools(owner, agents, usage_limits)` returns five composition tools
(`task_start`, `task_status`, `task_wait`, `task_follow_up`, `task_cancel`)
for the owner's model (ADR-0038, `R/background-tasks.R`). A task is an
ordinary retained continuation through `continue_conversation_queued()`; the
only new behaviour is that the tool call returns before the delegation
settles. There is no second run engine, scheduler or store: the file keeps the
owner's private task registry (`.background`), decides when each tool call
resolves, and says what becomes of the tasks when the owner's pass ends.

- When the owner's model answers with tasks it hasn't seen the end of,
  `background_hand_back()` waits for them (`background_await()`, which records
  the `background_wait` event and notification) and starts another pass with
  every result in one `"background_tasks"` instruction (#331). Failed and
  rejected tasks count; ones the model cancelled (`task$dropped`) don't. An
  interrupt, wrap-up or limit ends the wait. Reservations don't:
  `background_next_status()` ignores them, because a waiting owner makes no
  request. A structured run with one request left puts the results in its
  extraction request. A new pass needs a task not yet handed back, so
  `max_tasks` bounds them.
- Tasks belong to the owner run that started them. When it wraps up, at a limit
  (the default) or on request, `background_wrap_up_join()` first asks running
  tasks to wrap up, and the answer request carries every result. When it goes
  no further, `background_join()` cancels queued tasks, interrupts running ones
  and waits for settlement before `Stop` and `SessionEnd`, so no lease or
  reservation outlives the run. Task IDs are locators in the current run's
  registry and carry no authority; settled rows stay readable through
  `Agent$background_tasks()` until the next run.
- One lease per retained agent: starts and follow-ups for a busy agent wait in
  the existing queue. `task_wait` is one tool call resolved on settlement (no
  model request while waiting) and returns every settled, uncollected task in
  settlement order.
- Accounting: a task's allocation is reserved in full before `task_start`
  returns, and the owner's own limit checks subtract unsettled reservations
  (`background_limit_status()`), so requests and tool calls are exact across
  owner plus tasks, but for up to two requests of a task that wraps up while
  its model goes on asking for tools. `background_admission()` refuses a start that would leave
  the owner nothing in a limited dimension. Token and cost limits stay
  observed, one response of overshoot per concurrent producer.
- Governance is unchanged and checked per subagent tool call: the agent's
  permissions, the owner's current permissions and forwarded tool hooks. The
  tools carry the composition marker, so they run only as the owner's governed
  tool call and are admitted in readonly and plan modes.
- Refused: an owner in or owning a delegation graph, a retained agent as
  owner, and an owner with `TrustedResults`. `AgentDefinition` subagents stay
  blocking. Nothing is durable; host-scheduled jobs are ADR-0027.

Host inspection uses the existing `list_subagents()`, `inspect_subagents()`,
`observe_subagents()` and `read_subagent_result()` keyed by the task's
delegation ID. User article: `vignettes/background-tasks.Rmd`.

### Host-selected context forks

`ContextFork()` records a bounded, host-selected snapshot of native ellmer turns
with owner, conversation, branch, revision and fork-point provenance. The host
explicitly chooses retained transcript or current model context and supplies
current authorization; Deputy does not create or select host branches.
`fork_agent()` initializes an independent retained specialist and reauthorizes
the source on every continuation. Copied history is inert: private provider
data, tool bindings and incomplete tool rounds cannot restore execution or
authority. Current parent and child governance still apply through the existing
retained-conversation lifecycle. See ADR-0026 and `R/context-fork.R`.

### Trusted results

`Agent$new(trusted_results = TrustedResults(type = "tool"))` designates the
single local tool producing each result type (ADR-0030). Every tool
publication checks the complete registry: code execution and delegation are
always rejected, and other tools must be read-only and closed-world or listed
in `exempt_tools`. The runtime wrapper captures the verbatim value before
offloading and hooks, records a `trusted_result` event and calls `on_result`
before the model sees output. A LeadAgent policy covers the delegation tree:
children inherit it, definitions are checked when registered and when built,
designated names must be the same tool across the tree, and child results are
forwarded to the lead. `context$tool_arguments` and `tool_input_review()`
support typed input review; `approval_review_ui()`/`_server()` is the Shiny
review module. `inst/examples/trusted-results/` is the three-area app.

`TrustedResults(type = tool)` names an explicit producer (`producers`); events
carry its `tool_fingerprint`. An owner with a policy admits retained agents in
`retain_conversation()` (`trusted_admit_conversation()`): explicit producers
required, the agent's registry checked as a tree member against the combined
policy (own types added, exemptions intersected, receipt if either; producers
also checked against the root's other retained agents), which is installed
until release. `release_agent()` removes the owner's routes to the handle. `check_trusted_registry(admit_route = )` accepts only
Deputy routes owned by the registering agent to handles its policy root
retained under the policy (graph members reach the root through a weak
`.trusted_root`). Delivery forwards straight to the root once; continuation
rechecks the installed policy and `execute_tool()` the pinned producer. A
member's route runs its target under the caller's combined policy for that
call (`trusted_routed_policy()`). See
ADR-0035 and `tests/testthat/test-trusted-results-routes.R`.

### Human Input

Concurrent and hosted Agents bind their own handler with
`tools_interactive(callback, context)`. The context carries stable routing
values and may be resolved lazily. Hosts that cannot block return a promise
for the answers, or `AskUserDeferred()` so the model ends its turn and the
answers arrive as the next user message; delegated children reject deferral.
`set_ask_user_callback()` is only a legacy
process-wide fallback for single-Agent scripts; do not use it for Shiny or
other concurrent hosts.

`ask_user` declares `questions` as a typed array with `convert = FALSE`; a
string (JSON text, a path or a URL) is rejected, never parsed or read.
`validate_questions()` rejects bad questions with `tool_reject()` and
normalizes them before any handler runs. Handlers return a named list keyed
by exact question text, each value a character vector; `ask_user_answers()`
splits it into `selected` labels and at most one `other_text`, and a bad
shape is a handler error. Answered results are JSON (`ask_user_json()`:
`selected` always an array, `other_text` null), the same for the delegated
`human_input` tool; deferred results are unchanged (#218).

### Conversation R workers

`RSession$new(agent)` owns a lazy persistent trusted callr worker; register
`$tools()` for governed `run_r_code` calls and close the owner at conversation
disposal. It is bound to Agent/session identity, cwd and fixed run context.
Cancellation discards live variables; saved turns preserve code, output and
plots, not resumable R state. Native image/text bounds preserve display extras.
Native artifact digests use content types and public properties, excluding
mutable S7 class environments; legacy value digests remain supported.
The worker and the one-shot `run_r_code`/`run_bash` tools start from an
allow-listed environment (`R/subprocess-env.R`, #224; hygiene, not isolation:
same-account code can still read `/proc/<pid>/environ`): host variables
outside the base set are unset and `.Renviron` isn't reread unless named in
`env`; `env = "inherit"` opts out. `RSession$new(libpath = )` sets the
worker's library order, default the host's `.libPaths()` at each start.
See `dev/conversation-r-runtime.md` for host lifecycle and recovery contracts.
`evaluate`, `grDevices` and `htmltools` support capture and escaped displays;
shinychat remains optional. This is not an OS security sandbox.

`RSession$new(agent, tools = c("fetch_measurements"))` opts into worker calls
to selected registered tools through `tools$fetch_measurements(...)`. Selected
tools use `convert = FALSE` and validate their raw arguments. The bridge does
not transfer host closures; trusted account/environment access still applies.
The bridge requires the exact active governed
R execution; direct `$run()` does not borrow its authority. Nested calls reuse
Agent permissions, hooks, limits and tool evidence, with enclosing tool-call
correlation. Nested durable approvals and recursive execution are unsupported.
See ADR-0028; sandbox integration and explicit durable recovery remain separate
backlog stages.

### Tool Presets

- `tools_preset("minimal")` - read_file, read_markdown, list_files
- `tools_preset("standard")` - + write_file; no code execution
- `tools_preset("dev")` - + trusted run_r_code and run_bash
- `tools_preset("data")` - read_file, read_markdown, list_files, read_csv, run_r_code
- `tools_preset("full")` - all built-in tools

Built-in tools bound their own output, and a result that was cut says what is
missing and how to continue. The limits are constants at the top of
`R/tools-files.R` and `R/tools-execution.R`. A command that ran and failed or
was stopped returns `ContentToolResult(error = <string>)`, which is offloaded
like any long result; `tool_reject()` tells the model that nothing ran.

Registration uses ellmer tool definitions for local functions, package exports,
and service tools. Names must be unique; `register_tool(..., replace = TRUE)`
and `register_tools(..., replace = TRUE)` explicitly replace existing names.
The complete batch is validated before changing the Chat's tools, including
constructor and `set_tools()` paths. Missing custom-tool annotations remain
absent on the source but use conservative permission defaults (ADR-0007).
`tool_metadata()` exposes origin and missing annotations after wrapping or
delegation. MCP uses qualified mcptools releases (1.0.2, 1.0.3; an exact list,
not a minimum) for transport/schema/invocation and a narrow read-only descriptor
bridge because those releases drop annotations. Exact
server selection happens before connection. Reconnecting invalidates old
tool handles. MCP names never acquire native file or approval-tool privileges;
nor do host, skill or package tools. Only tools marked by `mark_native_tool()`
(Deputy's own) get native-name grants; name restrictions apply to all (#216).
`mcp_console_connection()` adapts `posit-dev/mcp-console` 0.4.0 through the
same `McpConnection`: an explicit, version-checked executable, sandbox-widening
arguments (including `tool.description`) and unreviewed project config refused
with `--no-project-config`, `send` governed as shell-class execution,
dependency preparation (in Console's separate resolver sandbox) opt-in, and
restart as a host control with optional `session` targeting (ADR-0029).
`mcp_console_connection(tools = )` lets Console cells call selected registered
tools over Console's experimental control socket (`R/mcp-console-tools.R`).
No release has the feature, so it needs a development build; any one after 0.4.0
is accepted (`mcp_console_is_development()`), not a pinned commit. The wire
format is unversioned: run the live tests against upstream's head.
`ConsoleToolBridge` answers calls through the same
dispatcher as `RSession`, only while the agent runs `send`, and offers the
tools again before every cell, because Console withdraws them silently when it
replaces a worker. The live tests in `test-mcp-console-tools.R` run when
`DEPUTY_MCP_CONSOLE_BIN` names such a build; `DEPUTY_TEST_PYTHON` picks the
Python for the R-only one.
`mcp_console_checkpoint()` / `mcp_console_restore()`
(`R/mcp-console-checkpoint.R`, ADR-0029) save R data of a sandboxed session in
the `RSession` checkpoint store through private evaluations on the same socket
(`ConsoleToolBridge$evaluate()`). Only a sandboxed worker may decode that data:
the host treats it as bytes, `RSession` refuses it, and the path a worker
reports is checked before the host reads it.
Inherited child Chats retain provider configuration but clear parent tools;
the AgentDefinition supplies the child's executable registry.

### Tools on request

`tools_on_request(tools)` returns `search_tools` and `call_tool` for a list of
tools the model isn't shown (ADR-0041, `R/tools-on-request.R`). The tool list
never changes, so prompt caches stay valid. There is no nested call: Deputy
reads a `call_tool` request as a request for the tool it names.

- `on_request_view()` does the reading, at the top of `handle_tool_request()`,
  `handle_tool_result()` and `extract_tool_request_data()`. From there one
  request is one record under the real name, arguments, annotations and native
  marker, with `called_through = "call_tool"` in the record, events and hook
  context. A call it can't read (unknown name, not JSON) stays `call_tool` and
  is rejected by `on_request_problem()` before any policy or hook sees it.
- Execution: `adapt_on_request_call()` wraps `call_tool`; it finds the checked
  record, converts the arguments with `typed_arguments()` (ellmer's own
  converter is internal, so its rules are repeated in
  `R/tool-argument-schema.R`) and runs the tool through the ordinary
  `adapt_tool()`.
- What a host sees is viewed (`on_request_view_content()`,
  `on_request_view_turns()`): streams, observers, `get_turns()`, `last_turn()`,
  results. What the model sees is raw: the wrapped Chat, `get_context_turns()`,
  saved sessions. `set_turns()` and `add_turn()` restore `call_tool`, marked by
  `extra$deputy_on_request`.
- Code that looks a tool up by a request's name uses `callable_tools(tools)`,
  not `get_tools()` alone. `check_on_request_tools()` runs beside
  `check_trusted_tools()` wherever the complete registry changes.

### Hook Events

- `PreToolUse` / `PostToolUse` - Before/after tool execution
- `Stop` - When agent finishes
- `SessionStart` / `SessionEnd` - Session lifecycle
- `PreCompact` - Before conversation compaction
- `SubagentStop` - When delegated agent finishes
- `UserPromptSubmit` - When user submits input (CLI)

## Key Files for Understanding

| File | Purpose |
|------|---------|
| `R/agent.R` | Main Agent class with run/run_sync/run_async/chat/stream |
| `R/permissions.R` | Permission system and tool annotations |
| `R/hooks.R` | HookRegistry and event system |
| `R/tools-files.R`, `R/tools-documents.R`, `R/tools-execution.R` | Built-in tools by capability |
| `exec/deputy.R` | CLI application using Rapp |
| `tests/testthat/helper-mocks.R` | Mock objects for testing |

## Dependencies

**Core** (in Imports):
- `ellmer` (>= 0.5.2) - LLM abstraction layer
- `S7` - Public type and content property access
- `R6` - Object-oriented programming
- `cli` - CLI formatting
- `rlang` - Language utilities
- `coro` - Coroutines for streaming
- `digest` - Hashing
- `jsonlite` - Runtime JSON serialization, including atomic tool evidence
- `promises` (>= 1.5.0) and `later` - `run_async()`, `chat_async()` and polling of
  R session, MCP and job workers without blocking the host
- `processx` - MCP Console dependency preparation
- `ps` (>= 1.8.0) - Stopping code processes with what they started
  (`kill_process_tree()`, `R/utils.R`)
- `filelock` - Locks for approval and job revision stores
- `Rapp` (>= 0.4.0) - CLI framework
- `callr` - Fault isolation and timeouts for explicitly trusted R code
- `evaluate` - Ordered R output, conditions, and graphics capture
- `grDevices` - Graphics devices and static plot capture
- `htmltools` - Escaped HTML for portable host display evidence
- `httr2` (>= 1.3.0.9000) - HTTP requests and non-blocking streaming support
- `stats`, `tools`, `utils` - Base R helpers

**Optional external tools**:
- `mcp-console` (optional, through mcptools) - OS-sandboxed R, Python and SQL
  workbench; `mcp_console_connection()` verifies version 0.4.0 and an active
  native restricted-network sandbox before exposing `send`

**Development** (in Suggests):
- `testthat` (>= 3.2.2) - Testing
- `knitr` - Vignettes

**Shiny Integration** (in Suggests):
- `shiny` - Shiny framework
- `shinychat` - Chat UI component
- `commonmark` and `xml2` - optional child chat Markdown rendering and inert HTML projection

## Agent skills

### Issue tracker

Issues live in GitHub Issues on `JamesHWade/deputy`, managed with the `gh` CLI. See `dev/agents/issue-tracker.md`.

### Triage labels

The five canonical triage roles use their default label strings. See `dev/agents/triage-labels.md`.

### Domain docs

Single-context: `CONTEXT.md` at the root, ADRs in `dev/adr/`. See `dev/agents/domain.md`.

## Issue Tracking

Issues live in GitHub Issues. Use the `gh` CLI.

```bash
# Finding work
gh issue list --state open                       # All open issues
gh issue list --state open --label ready-for-agent
gh issue view <number> --comments                # Detailed view

# Working on issues
gh issue edit <number> --add-assignee @me        # Claim work
gh issue close <number> --comment "Fixed in #<pr>"

# Creating issues (always include a body with context)
gh issue create --title "Fix bug" --body "Details here" --label bug
```

Use a heredoc for multi-line bodies:

```bash
gh issue create --title "..." --body "$(cat <<'BODY'
## Problem
...

## Proposed fix
...
BODY
)"
```

### Tracking Work

Use GitHub Issues for work that must persist across sessions, has dependencies,
or needs a handoff. Transient personal notes do not replace the issue record.

## Feature Branch + PR Workflow

> **⚠️ All changes must go through Pull Requests.** Never commit directly to main. Create a feature branch, make your changes, and open a PR for review.

### Before Creating a PR

**IMPORTANT**: Review and update CLAUDE.md if your changes affect:
- New directories or files that should be documented
- New code conventions or patterns
- New commands or workflows
- Changes to architecture or dependencies

### 1. Find Work and Create Feature Branch

**⚠️ IMPORTANT: Create the feature branch BEFORE claiming the issue or writing any code.**

```bash
gh issue list --state open            # Find available work
gh issue view <number>                # Review issue details

# CREATE BRANCH FIRST - before any code changes!
git checkout -b feature/<short-description>
# or: git checkout -b fix/<short-description>

gh issue edit <number> --add-assignee @me   # Now claim the work
```

### 2. Run Quality Gates

```bash
# Format ALL code with air (R/ and tests/)
air format R/ tests/testthat/

# Lint with jarl
jarl check R/

# Run tests
Rscript -e "devtools::test()"

# Run R CMD check
Rscript -e "devtools::check()"

# Build pkgdown site
Rscript -e "devtools::document(); pkgdown::build_site(preview = FALSE)"
```

### 3. Create PR

```bash
git add .
git commit -m "feat: description (#<issue-number>)"   # Reference the issue!
git push -u origin HEAD
gh pr create --title "..." --body "Closes #<issue-number>"
```

Putting `Closes #<n>` in the PR body lets GitHub close the issue automatically when the PR merges. Don't close the issue by hand.

### 4. Human Reviews and Merges PR

Agents create PRs but **do not merge them**. Humans review and merge PRs to main.

### 5. After PR Merged (Cleanup)

```bash
git checkout main
git pull
git branch -d feature/<short-description>
```

Or use:
```r
usethis::pr_finish()
```

## Session Completion Protocol

**CRITICAL**: Before ending a session, complete ALL steps. Work is NOT complete until `git push` succeeds.

```bash
# 1. Verify you're on a feature branch (NOT main!)
git branch --show-current  # Should NOT be 'main'

# 2. File issues for remaining work
gh issue create --title "Follow-up task" --body "..."

# 3. Run quality gates (if code changed)
air format R/ tests/testthat/
jarl check R/
Rscript -e "devtools::check()"

# 4. Commit referencing the issue
git add .
git commit -m "feat: description (#<issue-number>)"
git push -u origin HEAD

# 5. Create PR (if not already created)
gh pr create --title "..." --body "Closes #<issue-number>"

# 6. Verify
git status  # Should show "up to date with origin"
```

### Critical Rules

- **NEVER commit directly to main** - always use feature branches
- Work is NOT complete until `git push` succeeds
- NEVER stop before pushing—that leaves work stranded locally
- NEVER say "ready to push when you are"—YOU must push
- If push fails, resolve and retry until it succeeds
- Always reference the issue number in commit messages and PR bodies

## Parallel Sessions & Worktrees

This project supports parallel work via git worktrees.

```bash
# From main repo, create worktree for a feature
git worktree add ../deputy-feature-x -b feature/feature-x
cd ../deputy-feature-x
```

### Cleanup After PR Merged

```bash
git worktree remove ../deputy-feature-x
git worktree prune
```

## CI/CD

GitHub Actions workflows in `.github/workflows/`:
- `R-CMD-check.yaml` - Complete Linux package check on PRs; after merge (or manual
  dispatch), also Windows/macOS package checks and executable installation checks
- `test-coverage.yaml` - Full-suite coverage to codecov after merge or manual dispatch
- `pkgdown.yaml` - Documentation site
- `format-suggest.yaml` - Code formatting suggestions
- `claude.yml` / `claude-code-review.yml` - Claude integration

Tests use testthat's standard file parallelism (`Config/testthat/parallel: true`)
inside ordinary R CMD check, with four workers per CI job. The standard
`Config/testthat/start-first` field schedules measured slow files first. Set setup-r's
`Ncpus: 4` input as well as `TESTTHAT_CPUS=4`: the R option takes priority over
the environment variable, and setup-r otherwise defaults it to one. There is no
custom test runner, sharding, or changed-file filtering. Every package check
runs the complete installed-package suite, including standalone examples.

Coverage remains full-suite, including process tests; it runs after merge so
instrumentation does not delay PR feedback. A newer commit cancels obsolete PR
validation runs; main-branch validations are retained. For local debugging, set
`TESTTHAT_PARALLEL=false` to run tests sequentially. See `dev/ci-performance.md`
for measured timings and the remaining gap to the two-minute target.
Send any function a child R process runs through `child_function()`
(`R/utils.R`), which drops its source references: under covr a nested one made
the child load the instrumented deputy, over ten seconds that also wrote to its
stderr. A test whose child loads deputy on purpose allows extra time with
`child_load_allowance()` (`tests/testthat/helper-processes.R`).

`claude-code-review.yml` follows Anthropic's documented setup: the official
`anthropics/claude-code-action@v1` runs the `code-review` plugin with
`/code-review:code-review --comment`. The plugin posts only high-confidence
findings (inline and as a summary) and skips closed, draft and already-reviewed
PRs. There is no custom verifier or outcome protocol; the job fails only when the
action itself fails. It runs for same-repository, non-draft PRs. Fork PRs never
receive reviewer credentials and need maintainer review; keep this workflow on
`pull_request` and never check out fork code with secrets. The mention-triggered
`claude.yml` workflow is separate. To review a later commit on an
already-reviewed PR, comment `@claude review` or run `/code-review` locally.

Read `dev/model-facing-text.md` before writing or changing any text Deputy
sends to a model: tool descriptions, instructions during a run and refusals.

See `dev/runtime-modules.md` for internal module boundaries and the documented
size exception for the public Agent facade.

`dev/model-features.md` lists what current models offer, what ellmer lets a host
use, and Deputy's level for each feature (offered, checked, carried, broken or
no) with its ticket. Update the row in the pull request that changes it. Users
read `vignettes/model-settings.Rmd`; `tests/testthat/test-model-settings.R` runs
that article's own code chunks against local servers that stream in each
provider's format, so change the article and its test together.

`dev/subagent-context-research.md` records the 2026-09-17 source review of btw,
Trusted Mini-Agents, and recent delegation guidance, with the implementation
backlog in #148. Its proposed contracts are not implemented runtime guarantees.

`dev/subagent-chat-exposure.md` records the ellmer/shinychat upstream research
and the separate child inspection and event-routing work. Lifecycle records do
not themselves implement nested streaming or durable child conversations.

`DelegationInput` and `DelegationManifest` separate task instructions, scoped
evidence, and immutable preparation receipts from working context and retained
transcripts (ADR-0018). Source snapshots are host-owned text records, not live
retrieval or authority. Policy fingerprints omit executable configuration.
