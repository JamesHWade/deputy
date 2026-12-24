# Check whether a run completed

Check whether a run completed

## Usage

``` r
result_is_success(result)
```

## Arguments

- result:

  An
  [AgentResult](https://jameshwade.github.io/deputy/reference/AgentResult.md).

## Value

`TRUE` if the model finished its answer: the stop reason is `"complete"`
and the provider didn't refuse the answer or cut it short. It doesn't
check what the answer says. The result's `ending` says why a run wasn't
completed.
