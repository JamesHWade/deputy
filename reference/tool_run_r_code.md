# Execute R code

A tool that runs model-written R code and returns its printed output and
value. Each call starts a fresh R process, so nothing carries over
between calls; for a persistent session, use
[RSession](https://jameshwade.github.io/deputy/reference/RSession.md).

A call is stopped after 30 seconds, or after the time the model asks
for, up to 10 minutes. Set your own limits with
[`tools_code()`](https://jameshwade.github.io/deputy/reference/tools_code.md).
Your R session waits while the code runs.

The code runs with your user account's access to files and the network.
The separate process protects your R session from crashes; it is not a
sandbox. The default permissions deny this tool; allow it with
`r_code = TRUE` in
[`Permissions()`](https://jameshwade.github.io/deputy/reference/Permissions.md).
For an OS sandbox, use
[`mcp_console_connection()`](https://jameshwade.github.io/deputy/reference/mcp_console_connection.md).

The process doesn't inherit your environment variables, and R there
doesn't read `.Renviron`; a project `.Rprofile` still runs. It gets the
variables that locate programs, libraries, locales and temporary files.
To pass others, use
[`tools_code()`](https://jameshwade.github.io/deputy/reference/tools_code.md)
with `env`. This keeps keys out of what the code is given, not out of
its reach: code running as your user account can still read your R
session's starting environment through the operating system, and any
file your account can read, `.Renviron` included. To keep keys from the
code, run it under an account that can't read them, or in a sandbox.

## Usage

``` r
tool_run_r_code(code, timeout_seconds = NULL)
```

## Format

A tool definition created with
[`ellmer::tool()`](https://ellmer.tidyverse.org/reference/tool.html).

## Arguments

- code:

  R code to run.

- timeout_seconds:

  Seconds before the code is stopped.

## Value

One string: what the code printed, with its messages and warnings, then
the printed value of its last expression. When the code was stopped or
its R process crashed, an
[ellmer::ContentToolResult](https://ellmer.tidyverse.org/reference/Content.html)
whose `error` says so and holds the output so far.

In an agent, a long result is saved as its
[ContextPolicy](https://jameshwade.github.io/deputy/reference/ContextPolicy.md)
says, and the model sees the beginning, the end and a reference to the
rest. Otherwise the middle of an output over 32 KB is left out.

## Examples

``` r
if (FALSE) { # \dontrun{
agent <- Agent$new(
  chat = ellmer::chat("openai/gpt-6.2-sol"),
  tools = list(tool_run_r_code),
  permissions = Permissions(r_code = TRUE)
)
} # }
```
