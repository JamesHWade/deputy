# Describe tools only when the model asks

Every registered tool's description and arguments are sent with every
model request. With dozens of tools, that costs money on each request
and makes it harder for the model to choose. `tools_on_request()`
replaces a list of tools with two:

## Usage

``` r
tools_on_request(tools, max_results = 5)
```

## Arguments

- tools:

  A list of tools: your own, a package's, or an MCP server's, such as
  `connection$tools()` or
  [`tools_mcp()`](https://jameshwade.github.io/deputy/reference/tools_mcp.md)
  returns.

- max_results:

  The most tools one search describes. The names of further matches are
  listed without their arguments.

## Value

A named list of two ellmer tools, `search_tools` and `call_tool`, for an
agent's `tools`, `$register_tools()`, or an
[`agent_definition()`](https://jameshwade.github.io/deputy/reference/agent_definition.md)'s
`tools`. `call_tool` works only in an
[Agent](https://jameshwade.github.io/deputy/reference/Agent.md).

## Details

- `search_tools(query)` finds tools by the words in their names and
  descriptions, and returns the best matches with their arguments.

- `call_tool(name, arguments)` calls one of them.

The two tools stay the same for the whole conversation, whatever the
model looks up, so the provider's prompt cache keeps working.

**Calls are checked as the real tool.** A call through `call_tool` is a
call to the tool it names. Permissions, `can_use_tool`, hooks,
`tool_allowlist`, `tool_denylist`, usage limits, tool cards, events and
`$get_turns()` all see that tool's own name, arguments and annotations.
Events and hook contexts also have `called_through = "call_tool"`.
Searching gives the model no access: a denied tool can be found, but not
called.

**Arguments** arrive as JSON text, because no provider can check them
against a tool it hasn't been shown. Deputy checks them before anything
runs and tells the model what to fix. The tool then gets the same R
values as if it had been registered directly.

**Counting.** A call through `call_tool` counts once toward
`max_tool_calls`. So does a search. A search usually takes one more
model request too.

**Search** puts tools whose exact name is in the query first. Then a
word in a tool's name counts for more than one in its description, and a
rare word for more than a common one. No model is called.

Give all the tools to one call: an agent can have only one
`search_tools` and one `call_tool`. Some tools have to be registered
directly instead: tools that run on the provider's servers, tools that
delegate to other agents
([`delegation_tool()`](https://jameshwade.github.io/deputy/reference/delegation_tool.md),
[`background_tools()`](https://jameshwade.github.io/deputy/reference/background_tools.md)),
[`tools_interactive()`](https://jameshwade.github.io/deputy/reference/tools_interactive.md),
and tools named in
[`TrustedResults()`](https://jameshwade.github.io/deputy/reference/TrustedResults.md).

## When to use it

Leave tools the model needs in most conversations registered directly,
and put the long tail here. With fewer than about 20 tools, or when most
of them are used every time, register them all: the search costs more
than it saves.

## See also

[McpConnection](https://jameshwade.github.io/deputy/reference/McpConnection.md),
[`tools_preset()`](https://jameshwade.github.io/deputy/reference/tools_preset.md),
[Permissions](https://jameshwade.github.io/deputy/reference/Permissions.md)

## Examples

``` r
lookup <- function(id) paste("Order", id, "has shipped.")
tools <- list(
  ellmer::tool(
    lookup,
    name = "order_status",
    description = "Look up the delivery status of an order.",
    arguments = list(id = ellmer::type_string("Order number"))
  ),
  ellmer::tool(
    function(id) paste("Refunded", id),
    name = "refund_order",
    description = "Refund an order.",
    arguments = list(id = ellmer::type_string("Order number"))
  )
)
on_request <- tools_on_request(tools)
cat(on_request$search_tools("delivery status"))
#> {"tools":[{"name":"order_status","description":"Look up the delivery status of an order.","arguments":{"type":"object","properties":{"id":{"type":"string","description":"Order number"}},"required":["id"],"additionalProperties":false}}],"matches":1,"next_step":"Call one with call_tool(name, arguments). Its arguments must follow its schema."}

if (FALSE) { # \dontrun{
agent <- Agent$new(
  chat = ellmer::chat("anthropic/claude-sonnet-5-5"),
  tools = c(list(tool_read_file), on_request)
)
agent$run_sync("Has order 1042 shipped?")
} # }
```
