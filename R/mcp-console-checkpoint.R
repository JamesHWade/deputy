# Checkpoints of R data in a sandboxed MCP Console session.
#
# Deputy runs its own code in the Console session over the control socket, so
# neither the model nor MCP Console's recording sees it. The data travels in
# files: the worker writes its private temporary directory, which the host can
# read, and reads the host's checkpoint, as it can other host files. Only a
# sandboxed worker decodes the data; the host treats it as bytes. Storage,
# owner and integrity checks are those of `RSession` checkpoints.

mcp_console_checkpoint_runtime <- "mcp-console"

#' Save and restore R data from an MCP Console session
#'
#' @description
#' `mcp_console_checkpoint()` saves chosen variables of a sandboxed R session
#' to `checkpoint_dir`. After a crash or restart, `mcp_console_restore()` puts
#' them into a new session. Create the connections with
#' `mcp_console_connection(checkpoint_dir = , checkpoint_owner_id = )`.
#'
#' Restoring brings back data only. It runs none of the earlier code and calls
#' no tools, so files already written and requests already made aren't repeated.
#' Permissions, hooks and tools are those of the new agent and connection.
#'
#' @details
#' Save after the calculations you want to keep, and store the receipt's `id`
#' with the conversation. A checkpoint can be restored only with the same
#' `checkpoint_owner_id` and an agent with the same `agent_id` and
#' `session_id`. Restore before the agent runs code: a variable that already
#' exists is never replaced.
#'
#' Up to 256 variables and 8 MiB of ordinary R data can be saved: vectors,
#' lists, matrices, factors, dates and base data frames. Functions,
#' connections, environments and other objects are refused, and so is the whole
#' checkpoint. Everything else in the session is lost with it: other variables,
#' loaded packages, Python and SQL state, and temporary files.
#'
#' If code failed or was cut off, it may have changed only some of its
#' variables, files or remote data. A checkpoint saves what is there. Check the
#' outcome of an interrupted tool call before letting the agent try again.
#'
#' Both functions wait up to `timeout` seconds for the session to be free. If a
#' cell is still running, or finished with output the agent hasn't collected,
#' they fail and save or restore nothing. Code in the sandbox can read the
#' checkpoint files, as it can your other files. `RSession` can't restore
#' these checkpoints, because its R process isn't sandboxed.
#'
#' @param connection A connection created by [mcp_console_connection()] with
#'   `checkpoint_dir`.
#' @param bindings Names of the variables to save, from the session's global
#'   environment.
#' @param id The `id` from the receipt of `mcp_console_checkpoint()`.
#' @param session Optional named Console session. The default is MCP Console's
#'   `"default"` session.
#' @param timeout Maximum seconds to wait for the session to be free. The first
#'   use of a session also starts it, which can take longer with
#'   `dependencies = "allow"`.
#' @return A promise for a receipt, a list with:
#'   * `id`: the checkpoint's ID.
#'   * `bindings`: the saved variables.
#'   * `not_saved`: up to 100 other variables the session had, which the
#'     checkpoint doesn't hold.
#'   * `generation`: which R process of the connection they came from.
#'   * `bytes` and `sha256`: size and checksum.
#'   * `restored_generation`: from `mcp_console_restore()`, the R process that
#'     now has them.
#'
#'   The promise is rejected with a `deputy_r_session_checkpoint` error if the
#'   checkpoint can't be saved, is missing or damaged, or belongs to someone
#'   else.
#' @export
#' @examples
#' \dontrun{
#' console <- mcp_console_connection(
#'   agent,
#'   checkpoint_dir = "/path/to/private/checkpoints",
#'   checkpoint_owner_id = "research-team"
#' )
#' promises::then(mcp_console_checkpoint(console, "orders"), function(receipt) {
#'   # Save receipt$id with the conversation.
#' })
#'
#' # Later, with a new connection for the same conversation:
#' mcp_console_restore(console, id)
#' }
mcp_console_checkpoint <- function(
  connection,
  bindings,
  session = NULL,
  timeout = 60
) {
  adapter <- mcp_console_checkpoint_adapter(connection, session, timeout)
  bindings <- r_session_checkpoint_bindings(bindings)
  mcp_console_checkpoint_run(
    adapter,
    list(operation = "capture", bindings = bindings),
    session,
    timeout,
    function(reply, generation) {
      captured <- mcp_console_checkpoint_collect(reply$path)
      r_session_checkpoint_write(
        adapter$checkpoints,
        adapter$owner,
        bindings,
        captured$payload,
        generation,
        runtime = mcp_console_checkpoint_runtime,
        not_saved = captured$not_saved
      )
    }
  )
}

#' @rdname mcp_console_checkpoint
#' @export
mcp_console_restore <- function(
  connection,
  id,
  session = NULL,
  timeout = 60
) {
  adapter <- mcp_console_checkpoint_adapter(connection, session, timeout)
  artifact <- r_session_checkpoint_read(
    adapter$checkpoints,
    adapter$owner,
    id,
    runtime = mcp_console_checkpoint_runtime
  )
  mcp_console_checkpoint_run(
    adapter,
    list(
      operation = "restore",
      bindings = artifact$receipt$bindings,
      path = artifact$path,
      offset = artifact$offset,
      bytes = artifact$receipt$bytes
    ),
    session,
    timeout,
    function(reply, generation) {
      c(artifact$receipt, list(restored_generation = generation))
    }
  )
}

mcp_console_checkpoint_adapter <- function(connection, session, timeout) {
  adapter <- if (inherits(connection, "McpConnection")) {
    attr(connection, "deputy_mcp_adapter", exact = TRUE)
  }
  if (is.null(adapter$checkpoints)) {
    r_session_checkpoint_abort(
      "Use a connection created by {.fn mcp_console_connection} with {.arg checkpoint_dir}."
    )
  }
  if (!is.null(session) && !is_nonempty_string(session)) {
    r_session_checkpoint_abort(
      "{.arg session} must be a single non-empty string or NULL."
    )
  }
  if (
    !is.numeric(timeout) ||
      length(timeout) != 1L ||
      !is.finite(timeout) ||
      timeout <= 0 ||
      timeout > 86400
  ) {
    r_session_checkpoint_abort(
      "{.arg timeout} must be a number of seconds from 0 to 86400."
    )
  }
  # Refuses a closed connection, or an Agent whose session has changed.
  connection$tools()
  if (isTRUE(adapter$state$checkpointing)) {
    r_session_checkpoint_abort(
      "Another checkpoint of this connection is being saved or restored."
    )
  }
  adapter
}

# Run one operation in the session and hand its reply to `finish`.
mcp_console_checkpoint_run <- function(
  adapter,
  request,
  session,
  timeout,
  finish
) {
  marker <- new_deputy_id("checkpoint_")
  adapter$state$checkpointing <- TRUE
  evaluated <- adapter$bridge$evaluate(
    mcp_console_checkpoint_code(request, marker),
    session %||% "default",
    timeout
  )
  done <- promises::then(evaluated, function(replies) {
    # Check the worker's reply here: a restore doesn't otherwise look at it.
    reply <- mcp_console_checkpoint_reply(replies[[1L]], marker)
    generation <- mcp_console_worker_number(
      replies[[2L]],
      session %||% "default"
    )
    finish(reply, generation)
  })
  done <- promises::catch(done, function(error) {
    if (inherits(error, "deputy_r_session_checkpoint")) {
      rlang::cnd_signal(error)
    }
    r_session_checkpoint_abort(
      "The MCP Console checkpoint could not be {if (request$operation == 'capture') 'saved' else 'restored'}.",
      error
    )
  })
  promises::finally(done, function() {
    adapter$state$checkpointing <- FALSE
  })
}

mcp_console_worker_number <- function(result, session) {
  for (entry in result$sessions) {
    if (identical(entry$name, session) && is.numeric(entry$worker_id)) {
      return(max(1L, as.integer(entry$worker_id)))
    }
  }
  r_session_checkpoint_abort("MCP Console did not identify its R process.")
}

# Code for the sandboxed worker. It runs in its own environment on top of base
# R, so variables the model defined can't replace the functions it uses and it
# leaves none behind.
mcp_console_checkpoint_code <- function(request, marker) {
  body <- rlang::expr({
    program <- !!mcp_console_checkpoint_program
    program(
      request = !!request,
      marker = !!marker,
      worker = !!r_session_checkpoint_worker,
      validate = !!r_session_checkpoint_validate_data,
      max_bytes = !!r_session_checkpoint_max_bytes
    )
  })
  body <- mcp_console_inline_functions(body)
  paste(
    c(
      "invisible(base::eval(base::quote(",
      deparse(body, width.cutoff = 120L),
      "), base::new.env(parent = base::baseenv())))"
    ),
    collapse = "\n"
  )
}

# Replace function objects by the calls that create them, without their
# environments or source references.
mcp_console_inline_functions <- function(x) {
  if (is.function(x)) {
    return(call("function", formals(x), body(utils::removeSource(x))))
  }
  if (is.call(x)) {
    for (i in seq_along(x)) {
      if (is.function(x[[i]]) || is.call(x[[i]])) {
        x[[i]] <- mcp_console_inline_functions(x[[i]])
      }
    }
  }
  x
}

# Runs in the sandboxed worker with only base R in scope.
mcp_console_checkpoint_program <- function(
  request,
  marker,
  worker,
  validate,
  max_bytes
) {
  hex <- function(text) paste(charToRaw(enc2utf8(text)), collapse = "")
  reply <- function(status, text) {
    cat("\n", marker, " ", status, " ", hex(text), "\n", sep = "")
  }
  tryCatch(
    {
      payload <- NULL
      if (identical(request$operation, "restore")) {
        input <- file(request$path, "rb")
        on.exit(close(input), add = TRUE)
        readBin(input, "raw", request$offset)
        payload <- readBin(input, "raw", request$bytes)
        if (length(payload) != request$bytes) {
          stop("The checkpoint file is incomplete.", call. = FALSE)
        }
      }
      result <- worker(
        request$operation,
        request$bindings,
        payload,
        validate,
        max_bytes
      )
      if (!is.null(result$error)) {
        stop(result$error, call. = FALSE)
      }
      path <- ""
      if (identical(request$operation, "capture")) {
        others <- setdiff(ls(globalenv()), request$bindings)
        others <- others[seq_len(min(length(others), 100L))]
        path <- file.path(
          normalizePath(tempdir(), mustWork = TRUE),
          "deputy-checkpoint"
        )
        output <- file(path, "wb")
        on.exit(close(output), add = TRUE)
        names <- paste(vapply(others, hex, ""), collapse = " ")
        writeBin(c(charToRaw(names), as.raw(10L), result$payload), output)
        flush(output)
      }
      reply("ok", path)
    },
    error = function(error) {
      reply("error", substr(conditionMessage(error), 1L, 500L))
    }
  )
}

mcp_console_unhex <- function(text) {
  start <- seq.int(1L, by = 2L, length.out = nchar(text) %/% 2L)
  if (!length(start)) {
    return("")
  }
  digits <- strtoi(substring(text, start, start + 1L), 16L)
  if (anyNA(digits) || any(digits == 0L)) {
    return(NA_character_)
  }
  value <- rawToChar(as.raw(digits))
  Encoding(value) <- "UTF-8"
  if (validUTF8(value)) value else NA_character_
}

mcp_console_checkpoint_reply <- function(result, marker) {
  text <- vapply(
    Filter(function(part) identical(part$type, "text"), result$content),
    function(part) part$text,
    character(1)
  )
  lines <- unlist(strsplit(paste(text, collapse = "\n"), "\r?\n"))
  pattern <- paste0("^", marker, " (ok|error) ((?:[0-9a-f]{2})*)$")
  found <- grep(pattern, lines, value = TRUE, perl = TRUE)
  if (length(found) != 1L) {
    detail <- result$execution_error$evalue
    r_session_checkpoint_abort(c(
      "MCP Console did not finish the checkpoint operation.",
      "x" = if (is_nonempty_string(detail)) "{detail}"
    ))
  }
  value <- mcp_console_unhex(sub(pattern, "\\2", found, perl = TRUE))
  if (startsWith(found, paste(marker, "error"))) {
    r_session_checkpoint_abort("R session checkpoint failed: {value}")
  }
  list(path = value)
}

# Read what the worker wrote. Its reply is untrusted, so the host reads only a
# regular file in a Console sandbox's own storage that holds R data. Otherwise
# sandboxed code could have the host copy a file the sandbox can't read.
mcp_console_checkpoint_collect <- function(path) {
  invalid <- function(parent = NULL) {
    r_session_checkpoint_abort(
      "MCP Console did not return valid checkpoint data.",
      parent
    )
  }
  if (
    !is_nonempty_string(path) ||
      !grepl("/sandbox-[A-Za-z0-9_]+/data/", path) ||
      !identical(basename(path), "deputy-checkpoint") ||
      !utils::file_test("-f", path) ||
      nzchar(read_symlink_target(path)) ||
      !identical(normalizePath(path, mustWork = FALSE), path)
  ) {
    invalid()
  }
  bytes <- tryCatch(
    suppressWarnings(read_file_raw_bounded(
      path,
      r_session_checkpoint_max_bytes + r_session_checkpoint_header_bytes
    )),
    error = invalid
  )
  newline <- match(as.raw(10L), bytes)
  if (is.na(newline)) {
    invalid()
  }
  payload <- bytes[-seq_len(newline)]
  # The start of every binary R serialization, format version 2.
  magic <- as.raw(c(0x58, 0x0a, 0, 0, 0, 2))
  if (!identical(utils::head(payload, length(magic)), magic)) {
    invalid()
  }
  names <- bytes[seq_len(newline - 1L)]
  names <- if (
    length(names) && all(names %in% charToRaw("0123456789abcdef "))
  ) {
    strsplit(rawToChar(names), " ", fixed = TRUE)[[1L]]
  }
  list(
    payload = payload,
    not_saved = vapply(
      names,
      mcp_console_unhex,
      character(1),
      USE.NAMES = FALSE
    )
  )
}
