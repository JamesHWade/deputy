# Get all built-in tools

Returns every built-in tool except `ask_user`, which you can add with
[`tools_interactive()`](https://jameshwade.github.io/deputy/reference/tools_interactive.md).
That includes `run_r_code` and `run_bash`, which run with your user
account's access and are not sandboxed. The default permissions deny
them and the web tools;
[`permissions_full()`](https://jameshwade.github.io/deputy/reference/permissions_full.md)
allows everything.

## Usage

``` r
tools_all(env = NULL, timeout = min(30, max_timeout), max_timeout = 600)
```

## Arguments

- env:

  The names of other environment variables the code may read, such as
  `c("HTTPS_PROXY", "NO_PROXY")` behind a proxy. Proxy settings match in
  either case, so `"HTTPS_PROXY"` passes `https_proxy` too. `"inherit"`
  passes your whole environment, including every key it holds.

- timeout:

  Seconds before a call is stopped when the model doesn't say.

- max_timeout:

  The most seconds the model can ask for. Your R session waits while a
  call runs, so choose a low limit in a Shiny app, or use
  [RSession](https://jameshwade.github.io/deputy/reference/RSession.md),
  which doesn't block.

## Value

A list of tools.

## Examples

``` r
if (FALSE) { # \dontrun{
# Allow every tool
agent <- Agent$new(
  chat = ellmer::chat("openai/gpt-6.2-sol"),
  tools = tools_all(),
  permissions = permissions_full()
)
} # }
```
