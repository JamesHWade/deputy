# Save and restore R data from an MCP Console session

`mcp_console_checkpoint()` saves chosen variables of a sandboxed R
session to `checkpoint_dir`. After a crash or restart,
`mcp_console_restore()` puts them into a new session. Create the
connections with
`mcp_console_connection(checkpoint_dir = , checkpoint_owner_id = )`.

Restoring brings back data only. It runs none of the earlier code and
calls no tools, so files already written and requests already made
aren't repeated. Permissions, hooks and tools are those of the new agent
and connection.

## Usage

``` r
mcp_console_checkpoint(connection, bindings, session = NULL, timeout = 60)

mcp_console_restore(connection, id, session = NULL, timeout = 60)
```

## Arguments

- connection:

  A connection created by
  [`mcp_console_connection()`](https://jameshwade.github.io/deputy/reference/mcp_console_connection.md)
  with `checkpoint_dir`.

- bindings:

  Names of the variables to save, from the session's global environment.

- session:

  Optional named Console session. The default is MCP Console's
  `"default"` session.

- timeout:

  Maximum seconds to wait for the session to be free. The first use of a
  session also starts it, which can take longer with
  `dependencies = "allow"`.

- id:

  The `id` from the receipt of `mcp_console_checkpoint()`.

## Value

A promise for a receipt, a list with:

- `id`: the checkpoint's ID.

- `bindings`: the saved variables.

- `not_saved`: up to 100 other variables the session had, which the
  checkpoint doesn't hold.

- `generation`: which R process of the connection they came from.

- `bytes` and `sha256`: size and checksum.

- `restored_generation`: from `mcp_console_restore()`, the R process
  that now has them.

The promise is rejected with a `deputy_r_session_checkpoint` error if
the checkpoint can't be saved, is missing or damaged, or belongs to
someone else.

## Details

Save after the calculations you want to keep, and store the receipt's
`id` with the conversation. A checkpoint can be restored only with the
same `checkpoint_owner_id` and an agent with the same `agent_id` and
`session_id`. Restore before the agent runs code: a variable that
already exists is never replaced.

Up to 256 variables and 8 MiB of ordinary R data can be saved: vectors,
lists, matrices, factors, dates and base data frames. Functions,
connections, environments and other objects are refused, and so is the
whole checkpoint. Everything else in the session is lost with it: other
variables, loaded packages, Python and SQL state, and temporary files.

If code failed or was cut off, it may have changed only some of its
variables, files or remote data. A checkpoint saves what is there. Check
the outcome of an interrupted tool call before letting the agent try
again.

Both functions wait up to `timeout` seconds for the session to be free.
If a cell is still running, or finished with output the agent hasn't
collected, they fail and save or restore nothing. Code in the sandbox
can read the checkpoint files, as it can your other files. `RSession`
can't restore these checkpoints, because its R process isn't sandboxed.

## Examples

``` r
if (FALSE) { # \dontrun{
console <- mcp_console_connection(
  agent,
  checkpoint_dir = "/path/to/private/checkpoints",
  checkpoint_owner_id = "research-team"
)
promises::then(mcp_console_checkpoint(console, "orders"), function(receipt) {
  # Save receipt$id with the conversation.
})

# Later, with a new connection for the same conversation:
mcp_console_restore(console, id)
} # }
```
