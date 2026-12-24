# Let the model load skills when it needs them

Creates a `load_skill` tool that offers skills to the model. Each
request carries only the skills' names and descriptions. When a task
matches one, the model calls the tool and gets that skill's full text as
the result.

Use this when an agent has several skills and a task needs only some of
them. When a skill applies to every task, use `agent$load_skill()`,
which puts its text in the system prompt.

## Usage

``` r
skills_on_request(skills)
```

## Arguments

- skills:

  A list of
  [Skill](https://jameshwade.github.io/deputy/reference/Skill.md)
  objects, paths to skill directories or Markdown files, or a mix. Paths
  are loaded with
  [`skill_load()`](https://jameshwade.github.io/deputy/reference/skill_load.md),
  which runs the R files a skill's tools come from. Treat a skill like
  code you install: offer only skills whose text, tools and files you
  trust.

## Value

A named list of ellmer tools to register: `load_skill`, then the skills'
own tools. An empty list if `skills` is empty.

## Details

Every skill needs a `description`, which is all the model has to choose
by, so say what the skill does and when to use it. A skill also needs a
prompt and a name that no other offered skill has. You get a warning if
a skill needs packages that aren't installed or, when you register the
tools, a different provider.

Offer all of an agent's skills in one call, before its first run. The
skills' own tools are registered then too, so the system prompt and the
tool list stay the same when the model loads a skill. That keeps the
provider's prompt cache and the model's earlier reasoning valid.

`load_skill` works in every permission mode, including `"readonly"` and
`"plan"`, because it only returns text you chose. If the permissions
have a `tool_allowlist`, add `"load_skill"` to it. Loading a skill
doesn't change what the agent may do: its tools are checked like any
others, and `allowed-tools` in a published skill grants nothing. Each
load counts as one tool call and usually takes one more model request.

The model always gets a skill's whole text, even if it's longer than the
`max_tool_result_bytes` of the agent's
[ContextPolicy](https://jameshwade.github.io/deputy/reference/ContextPolicy.md).
Loading a skill that's still in the conversation returns a short
reminder instead. Once compaction has removed the text, the model can
load it again. To keep it through `agent$microcompact()`, pass
`keep_tools = "load_skill"`.

If a skill's folder has other files, the text the model gets ends with
their names, as they were when you offered the skill. The model can open
them only if the agent has Deputy's `read_file` tool and permission to
use it.

To see which skills the model loaded, look for calls to `load_skill` in
[`result_tool_calls()`](https://jameshwade.github.io/deputy/reference/result_tool_calls.md),
or in the `tool_start` events of a stream; the argument `name` says
which. `agent$skills()` lists only skills loaded with
`agent$load_skill()`.

For subagents, add the tools to `tools` in
[`agent_definition()`](https://jameshwade.github.io/deputy/reference/agent_definition.md).

## See also

[`skill_load()`](https://jameshwade.github.io/deputy/reference/skill_load.md),
[Skill](https://jameshwade.github.io/deputy/reference/Skill.md),
[Agent](https://jameshwade.github.io/deputy/reference/Agent.md)

## Examples

``` r
skills <- list(
  Skill(
    "code-review",
    description = "Review R code for correctness and style.",
    prompt = "List bugs first, then style, one line each."
  ),
  Skill(
    "release-notes",
    description = "Write release notes from a list of changes.",
    prompt = "Group changes by what users will notice."
  )
)
tools <- skills_on_request(skills)
names(tools)
#> [1] "load_skill"

if (FALSE) { # \dontrun{
agent <- Agent$new(
  ellmer::chat("anthropic/claude-sonnet-5-5"),
  tools = tools
)
agent$run_sync("Review this function: function(x) mean(x)")

# Every skill in a directory
skills_on_request(skills_list("skills")$path)
} # }
```
