# Execute bash commands

A tool that runs a shell command and returns its output. The model can
run any command your user account can, and nothing is sandboxed. The
default permissions deny this tool; allow it with `bash = TRUE` in
[`Permissions()`](https://jameshwade.github.io/deputy/reference/Permissions.md).

A command is stopped after 30 seconds, or after the time the model asks
for, up to 10 minutes. Set your own limits with
[`tools_code()`](https://jameshwade.github.io/deputy/reference/tools_code.md).
Your R session waits while the command runs.

The command doesn't inherit your environment variables. It gets the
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
tool_run_bash(command, timeout_seconds = NULL)
```

## Format

A tool definition created with
[`ellmer::tool()`](https://ellmer.tidyverse.org/reference/tool.html).

## Arguments

- command:

  The shell command to run.

- timeout_seconds:

  Seconds before the command is stopped.

## Value

The command's output as one string, with standard error after a
`[stderr]` line. When the command exits with a non-zero status or is
stopped, an
[ellmer::ContentToolResult](https://ellmer.tidyverse.org/reference/Content.html)
whose `error` says so and holds the output so far; the model sees a
failed tool call.

In an agent, a long result is saved as its
[ContextPolicy](https://jameshwade.github.io/deputy/reference/ContextPolicy.md)
says, and the model sees the beginning, the end and a reference to the
rest. Otherwise the middle of an output over 32 KB is left out.

## Examples

``` r
if (FALSE) { # \dontrun{
agent <- Agent$new(
  chat = ellmer::chat("openai/gpt-6.2-sol"),
  tools = list(tool_run_bash),
  permissions = Permissions(bash = TRUE)
)
} # }
```
