# Get the tool calls from a result

Web searches and page fetches that the provider ran itself aren't
included. They are the `"provider_tool_call"` events in `result$events`.

## Usage

``` r
result_tool_calls(result)
```

## Arguments

- result:

  An
  [AgentResult](https://jameshwade.github.io/deputy/reference/AgentResult.md).

## Value

A list of `"tool_start"` events.
