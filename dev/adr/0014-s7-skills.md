# Use S7 values for declarative Skill configuration

Decision date: 2026-09-06. Baseline: `b0064cb`.
Issue: [#127](https://github.com/JamesHWade/deputy/issues/127), a bounded slice of
[#119](https://github.com/JamesHWade/deputy/issues/119).
Builds on [ADR-0009](0009-s7-value-contracts.md) and
[ADR-0013](0013-s7-agent-definitions.md).

## Decision and interface

Skill is a Deputy-owned S7 value with seven read-only stored properties: name,
version, description, prompt, tools, requires, and path. `Skill(...)` is the
explicit class constructor. The R6 `$new()` constructor and instance methods
are removed without a facade. `skill_check_requirements(skill, current_provider)`
is a standalone public function, and ordinary `print(skill)` preserves stdout
and invisible return.

`Skill()` retains the former constructor's `"0.0.0"` version default.
`skill_create()` deliberately retains its `"1.0.0"` default and delegates to the
same S7 constructor. `skill_load()` constructs the same class from directory or
Markdown metadata. There is no parallel legacy value API.

Names and version strings are non-empty scalar strings and remain as supplied;
Skill names do not adopt AgentDefinition routing normalization. Optional text
properties permit NULL and empty strings. Tools remain a list of executable
objects. Requirements are a uniquely named list of declarative data; known
package/provider entries contain strings, NULL, or empty sequences. Additional
declarative metadata remains intact and is not evaluated. Construction rejects
executable and reference objects in requirements.

Read properties with `$`, `@`, or `S7::prop()`. `S7::props()` gives an ordinary
property record for constructing a revised value. A caller cannot rename or
change a loaded Skill through an Agent getter or an AgentDefinition snapshot.
The common frozen-property mechanism also covers initially NULL fields and
bulk property replacement. Agent and LeadAgent retain their mutable registries
and runtime identity.

## Executable composition and loading

The value contract and requirements checker live in `R/skill.R`. Explicit
Skill file discovery, metadata parsing, and tool loading stay in `R/skills.R`.
Neither the constructor nor the requirements checker sources files, installs
packages, connects services, or executes tools.

Skill composes original ellmer ToolDef objects. Constructing or revising a
Skill does not clone closures, clients, services, or caller-owned environments.
Freezing configuration does not freeze executable tool state. Agent loading
still applies its existing tool-registration checks, conflicts policy, prompt
composition, and provider/package warnings. The Agent's permissions remain the
authority ceiling for actual execution.

The requirements checker preserves known provider aliases and case-insensitive
exact matching for other ellmer providers. NULL current provider skips provider
validation. Empty and NULL required-provider sequences allow any provider.
Missing package and mismatch reports retain the existing fields and semantics.

`skill_load()` preserves YAML/Markdown precedence, defaults, direct Markdown
loading, and tool sourcing. The source-loading boundary remains explicit and
separate from AgentDefinition YAML, whose symbolic registries never execute or
load a Skill implicitly.

## Serialization and verification

RDS preserves Skill class dispatch, frozen properties, and serializable object
graphs when Deputy is loaded in the receiving process. This is not a transport
contract for live services, connections, or credentials. AgentDefinition YAML
version 1 resolves Skill values through the receiving host's explicit registry;
replacement implementations are selected by symbolic registry keys. Legacy R6
or S3 lookalikes are rejected by Agent and registry boundaries rather than being
silently migrated.

Tests cover constructor validation and defaults, frozen nested configuration,
revised values, original executable identity, Agent getters and clones,
requirements aliases and mismatch reports, sourced tool state, and metadata
precedence. Fresh-process tests verify RDS dispatch/frozen fields and YAML
reattachment to a different host-supplied Skill. R CMD check runs these against
the installed package. Runnable reference and vignette examples, full package
gates, and final-head CI results are recorded in the PR. ADR-0015 completes the remaining hook and permission-result value families
tracked in #119.

## Amendment: skills the model loads on request

Amended 2026-12-23. Issue: [#328](https://github.com/JamesHWade/deputy/issues/328).

`$load_skill()` puts a skill's whole text in the system prompt and is a host
action. `skills_on_request(skills)` adds a second path: the host offers loaded
skills, and the model decides when to read one.

- **The source-loading boundary is unchanged.** The host loads every skill, and
  sources its R files, before the model sees anything. The model picks from an
  enumeration of offered names. A call returns text already in memory and never
  reads a file or runs code.
- **A function that returns tools, not an Agent method.** The same value then
  works in `Agent$new()`, `$register_tools()`, `AgentDefinition(tools = )`, the
  YAML tool registry, resource factories and a plain ellmer Chat, with no new
  definition field or file version. The cost is that the provider requirement
  can only be checked when an Agent registers the tool.
- **The prefix is stable.** The skills' own tools are registered with the
  loader, and the text is a tool result, so neither the system prompt nor the
  tool list changes when a skill is loaded.
- **Loaded state is derived.** A repeat load answers briefly only if the exact
  text is still a tool result in the model's context. Compaction, restored
  sessions, clones and replaced turns therefore need no bookkeeping. `$skills()`
  keeps its meaning, skills in the system prompt; `load_skill` calls in events
  and turns show what the model loaded.
- **Admission is by private marker.** Readonly mode admits the tool because it
  returns only host-chosen text. Denylists, allowlists, `can_use_tool` and hooks
  still apply. A different tool named `load_skill` gets no grant.
- **The text is never offloaded.** The host chose it, as it does with
  `$load_skill()`, so `max_tool_result_bytes` does not cut it.
- **Other files in a skill's folder are named, not opened.** The list is taken
  when the host offers the skill. Reading one takes Deputy's `read_file` under
  the agent's permissions; without it the result says so and omits the path.

A name and description are required to offer a skill, and names must be unique.
`AgentDefinition(skills = )` still loads into the subagent's prompt when it is
built.
