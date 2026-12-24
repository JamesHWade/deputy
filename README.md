
<!-- README.md is generated from README.Rmd. Please edit that file -->

# deputy <a href="https://jameshwade.github.io/deputy/"><img src="man/figures/logo.png" align="right" height="138" alt="deputy website" /></a>

<!-- badges: start -->

[![R-CMD-check](https://github.com/JamesHWade/deputy/actions/workflows/R-CMD-check.yaml/badge.svg)](https://github.com/JamesHWade/deputy/actions/workflows/R-CMD-check.yaml)
[![pkgdown](https://github.com/JamesHWade/deputy/actions/workflows/pkgdown.yaml/badge.svg)](https://github.com/JamesHWade/deputy/actions/workflows/pkgdown.yaml)
[![Lifecycle:
experimental](https://img.shields.io/badge/lifecycle-experimental-orange.svg)](https://lifecycle.r-lib.org/articles/stages.html#experimental)
[![Codecov test
coverage](https://codecov.io/gh/JamesHWade/deputy/graph/badge.svg)](https://app.codecov.io/gh/JamesHWade/deputy)
<!-- badges: end -->

[ellmer](https://ellmer.tidyverse.org/) lets a language model call your
R functions as tools. Deputy turns that loop into an agent you can leave
running: it checks each tool call against a permission policy before it
runs, stops the run at the limits you set, and hands back a record of
everything that happened.

## Installation

Deputy is not on CRAN yet. Install the development version from GitHub:

``` r
# install.packages("pak")
pak::pak("JamesHWade/deputy")
```

## Example

Run this from the root of an R package. It uses OpenAI, so set
`OPENAI_API_KEY` first, or use any other [ellmer
chat](https://ellmer.tidyverse.org/reference/index.html).

``` r
library(deputy)

agent <- Agent$new(
  chat = ellmer::chat("openai/gpt-6.2-sol"),
  tools = tools_preset("minimal"),
  permissions = permissions_readonly(),
  usage_limits = UsageLimits(max_requests = 6, max_tool_calls = 8)
)

result <- agent$run_sync(
  "Read DESCRIPTION and list R/. What does this package do? Cite the files you used."
)
result$response
```

The agent can list directories and read any file your R session can
read. It can’t write files or run code, and after six model requests or
eight tool calls, whichever comes first, it makes one last request to
answer with what it has. The result tells you how the run went:

``` r
result$stop_reason        # "complete", or the limit that stopped the run
result$usage              # requests, tool calls, tokens and cost
result_tool_calls(result) # each tool call the model made, with its arguments
```

[Get
started](https://jameshwade.github.io/deputy/articles/getting-started.html)
walks through this example, then gives an agent permission to write a
file and shows how to undo what it wrote.

## What Deputy adds to ellmer

- [Tools](https://jameshwade.github.io/deputy/articles/tools.html) for
  reading, searching and editing files, reading data, fetching web pages
  and running code. Any R function wrapped with `ellmer::tool()` works
  too.
- [Permissions and
  limits](https://jameshwade.github.io/deputy/articles/permissions.html):
  presets from read-only to full access, writes confined to one
  directory, and callbacks that decide individual calls. Cap requests,
  tool calls, tokens or cost per run. You can narrow an agent’s
  permissions later, never widen them.
- [Hooks](https://jameshwade.github.io/deputy/articles/hooks.html) that
  run your R code before and after tool calls, to log, block or ask a
  person.
- [Approvals](https://jameshwade.github.io/deputy/articles/approvals.html)
  that pause a run before a tool executes and resume it once someone
  decides, even from a new R session.
- File checkpoints that undo changes made by Deputy’s write and edit
  tools.
- [Structured
  output](https://jameshwade.github.io/deputy/articles/structured-output.html):
  finish a task with tools, then extract a typed R value from the
  conversation.
- [Compaction and saved
  conversations](https://jameshwade.github.io/deputy/articles/conversations.html)
  for conversations that outgrow the model’s context window.
- [Shiny](https://jameshwade.github.io/deputy/articles/example-shiny-chat.html):
  an agent works anywhere shinychat expects an ellmer chat, and its
  subagents’ tool calls appear in the same conversation and are saved
  with it.
- [Subagents](https://jameshwade.github.io/deputy/articles/multi-agent.html)
  with their own prompts, tools, permissions and budgets, and
  [background
  tasks](https://jameshwade.github.io/deputy/articles/background-tasks.html)
  that let a lead keep working while its specialists run.
- [Sandboxed code
  execution](https://jameshwade.github.io/deputy/articles/code-execution.html)
  through MCP Console, and tools from any [MCP
  server](https://jameshwade.github.io/deputy/articles/mcp.html).
- [Trusted
  results](https://jameshwade.github.io/deputy/articles/trusted-mini-agents.html):
  guarantee that the results you show a user come from a designated
  tool, never from model text.
- Fallback chats for provider outages, OpenTelemetry tracing, and
  [background
  jobs](https://jameshwade.github.io/deputy/articles/background-jobs.html)
  that survive the R session that queued them.

## Run it from a terminal

Deputy includes a command-line app built with
[Rapp](https://github.com/r-lib/Rapp). Run it once with
[ir](https://github.com/r-lib/ir)’s `rx`, or install a launcher:

``` bash
uv tool install r-lib-ir
rx --from github::JamesHWade/deputy deputy --help
rx --from github::JamesHWade/deputy deputy --tools minimal \
  "Summarize the R files in this project"

ir tool install github::JamesHWade/deputy
deputy --tools minimal
```

The app uses OpenAI’s `gpt-6.2-sol` unless you pass `--model`, or
`--provider` to switch provider (for example `--provider anthropic`). If
you set `--max-cost` with a model newer than ellmer’s bundled price table
(on ellmer 0.5.2 that includes `gpt-6.2-sol`), run
`ellmer::models_update_prices()` first. Without a price, the app stops
before it sends anything.

## Status

Deputy is experimental, and its API still changes. Please report bugs
and ideas in [GitHub
Issues](https://github.com/JamesHWade/deputy/issues).

## License

MIT © James Wade
