# Agent tools for MCP Console cells.
#
# MCP Console's control socket lets the program that started the server offer
# tools to Python in the sandboxed worker, and to R through reticulate. The
# server holds the socket; sandboxed code can't connect to it. Deputy answers
# each call through the dispatcher that serves the trusted R session, and only
# while the owning Agent is running `send`. Calls made between two `send`s stay
# queued until the next one. The wire format is upstream's
# `docs/INTEGRATOR_CONTROL.md`, which is unversioned: only the builds in
# `mcp_console_tool_versions` are used.

# Bytes in one control frame, including its newline.
mcp_console_max_frame_bytes <- 1024L * 1024L
mcp_console_max_tool_error_bytes <- 4096L
# Seconds to wait for MCP Console to confirm the tools before a cell runs.
mcp_console_registration_timeout <- 5
# macOS allows 104 bytes for a socket path, including the terminating NUL.
mcp_console_max_socket_path <- 103L

mcp_console_tool_abort <- function(message, ..., .envir = parent.frame()) {
  abort_deputy(
    message,
    class = c("mcp_console_tool", "mcp_console"),
    ...,
    .envir = .envir
  )
}

# A private directory whose socket path fits the platform's limit.
mcp_console_socket_dir <- function(roots = c(tempdir(), "/tmp")) {
  for (root in unique(roots)) {
    directory <- tempfile("dc-", tmpdir = root)
    path <- file.path(directory, "s")
    if (
      nchar(path, type = "bytes") <= mcp_console_max_socket_path &&
        dir.create(directory, showWarnings = FALSE, mode = "0700")
    ) {
      return(directory)
    }
  }
  mcp_console_tool_abort(
    "Could not create a private directory for MCP Console's control socket."
  )
}

mcp_console_tool_definitions <- function(agent, tool_names) {
  if (
    !is.character(tool_names) ||
      anyNA(tool_names) ||
      anyDuplicated(tool_names) ||
      !all(grepl("^[A-Za-z][A-Za-z0-9_]{0,127}$", tool_names))
  ) {
    mcp_console_tool_abort(c(
      "{.arg tools} must contain unique tool names.",
      "i" = "Use letters, digits and underscores, so that Python can call them."
    ))
  }
  selected <- r_session_tool_admit(
    registered = agent$get_tools(),
    tool_names = tool_names,
    abort_fn = function(message, ...) {
      mcp_console_tool_abort(message, .envir = list2env(list(...)))
    },
    missing_message = c(
      "Tool {.val {name}} is not registered on this Agent.",
      "i" = "Register it before you create the MCP Console connection."
    ),
    convert_message = c(
      "Tool {.val {name}} must use {.code convert = FALSE}.",
      "i" = "MCP Console sends plain JSON arguments; the tool checks them itself."
    ),
    disallowed_message = "MCP Console cells can't call the code execution or delegation tool {.val {name}}.",
    require_exact_name = TRUE
  )
  definitions <- lapply(selected, function(entry) {
    source <- entry$source
    execution <- tool_metadata(source)$source$execution
    if (identical(execution$backend, "mcp-console")) {
      mcp_console_tool_abort(
        "MCP Console cells can't call {.fn send}, which runs more code."
      )
    }
    arguments <- source@arguments@properties
    described <- vapply(
      names(arguments),
      function(name) {
        paste0(name, ": ", arguments[[name]]@description %||% "")
      },
      character(1)
    )
    list(
      name = source@name,
      signature = paste0(
        source@name,
        "(",
        paste(names(arguments), collapse = ", "),
        ")"
      ),
      description = paste(
        c(source@description, described),
        collapse = "\n"
      ),
      summary = paste(source@description, collapse = " ")
    )
  })
  bytes <- sum(nchar(unlist(definitions), type = "bytes"))
  if (bytes > r_session_tool_max_schema_bytes) {
    mcp_console_tool_abort(
      "The descriptions of {.arg tools} exceed 32 KiB in total."
    )
  }
  definitions
}

mcp_console_tools_description <- function(definitions) {
  if (!length(definitions)) {
    return(character())
  }
  example <- definitions[[1L]]$name
  paste0(
    "\n\nCells can call these tools. They run outside the sandbox, with the ",
    "agent's permissions and limits:\n",
    paste0(
      "- `",
      vapply(definitions, `[[`, character(1), "signature"),
      "`: ",
      vapply(definitions, `[[`, character(1), "summary"),
      collapse = "\n"
    ),
    "\nIn R, call `py$tools$",
    example,
    "(...)`. In Python, call `tools.",
    example,
    "(...)`. Pass arguments by name. Results are plain data: a data frame ",
    "arrives as named columns, and missing values as `NULL` or `None`. Keep ",
    "results in variables and print summaries. A tool call that is still ",
    "running continues while you poll."
  )
}

# JSON-ready copy of a tool's return value. Names are kept, and data frame
# columns stay arrays however many rows there are.
mcp_console_plain_value <- function(value, column = FALSE) {
  if (is.data.frame(value)) {
    columns <- lapply(as.list(value), mcp_console_plain_value, column = TRUE)
    return(structure(columns, names = names(value) %||% character()))
  }
  if (is.list(value) && !inherits(value, "POSIXlt")) {
    plain <- lapply(unclass(value), mcp_console_plain_value)
    return(if (column) I(unname(plain)) else plain)
  }
  if (inherits(value, "POSIXt")) {
    value <- format(value, "%Y-%m-%dT%H:%M:%OS3Z", tz = "UTC")
  } else if (inherits(value, c("factor", "Date", "integer64"))) {
    value <- as.character(value)
  } else {
    value <- unclass(value)
  }
  if (is.null(value) || length(dim(value)) > 1L) {
    return(value)
  }
  if (!column && !is.null(names(value))) {
    return(as.list(value))
  }
  value <- unname(value)
  if (column) I(value) else value
}

mcp_console_encode_value <- function(value) {
  if (!r_session_tool_safe_value(value)) {
    mcp_console_tool_abort(
      "The tool returned something other than plain data, which can't be sent to MCP Console."
    )
  }
  as.character(jsonlite::toJSON(
    mcp_console_plain_value(value),
    auto_unbox = TRUE,
    null = "null",
    na = "null",
    # 17 significant digits; the default of 15 changes large whole numbers.
    digits = I(17)
  ))
}

mcp_console_tool_error <- function(condition) {
  denied <- inherits(
    condition,
    c("ellmer_tool_reject", "deputy_permission_denied")
  )
  message <- cli::ansi_strip(conditionMessage(condition))
  if (nchar(message, type = "bytes") > mcp_console_max_tool_error_bytes) {
    message <- paste0(
      substr(message, 1L, mcp_console_max_tool_error_bytes %/% 4L),
      "..."
    )
  }
  list(code = if (denied) "denied" else "failed", message = message)
}

# One tool_result frame. A value that is too large for a frame, or that isn't
# plain data, becomes an error the calling code can catch.
mcp_console_tool_result_frame <- function(call_id, value = NULL, error = NULL) {
  frame <- function(field, json) {
    paste0(
      "{\"event\":\"tool_result\",\"call_id\":",
      jsonlite::toJSON(call_id, auto_unbox = TRUE),
      ",\"",
      field,
      "\":",
      json,
      "}\n"
    )
  }
  if (is.null(error)) {
    encoded <- tryCatch(mcp_console_encode_value(value), error = identity)
    if (inherits(encoded, "condition")) {
      error <- mcp_console_tool_error(encoded)
    } else {
      result <- frame("value", encoded)
      if (nchar(result, type = "bytes") <= mcp_console_max_frame_bytes) {
        return(enc2utf8(result))
      }
      error <- list(
        code = "message_too_large",
        message = "The result is larger than 1 MiB. Request less data at a time."
      )
    }
  }
  enc2utf8(frame("error", jsonlite::toJSON(error, auto_unbox = TRUE)))
}

mcp_console_annotate_result <- function(value, note) {
  if (is.null(note)) {
    return(value)
  }
  if (is.character(value)) {
    return(paste(c(value, note), collapse = "\n"))
  }
  if (is.list(value) && !is.object(value)) {
    return(c(value, list(ellmer::ContentText(note))))
  }
  value
}

mcp_console_has_code <- function(arguments) {
  any(vapply(
    c("r", "python", "sql"),
    function(field) !is.null(arguments[[field]]),
    logical(1)
  ))
}

# Owns the control socket of one MCP Console connection. Each Console session
# that runs code gets its own socket connection, because upstream ties a tool
# connection to one session.
ConsoleToolBridge <- R6::R6Class(
  "ConsoleToolBridge",
  cloneable = FALSE,
  public = list(
    path = NULL,

    initialize = function(agent, tool_names) {
      private$definitions <- mcp_console_tool_definitions(agent, tool_names)
      private$directory <- mcp_console_socket_dir()
      self$path <- file.path(private$directory, "s")
      invisible(self)
    },

    # Bind the bridge to the connection whose `send` calls it serves.
    attach = function(connection_id) {
      private$connection_id <- connection_id
      invisible(self)
    },

    description = function() {
      mcp_console_tools_description(private$definitions)
    },

    is_active = function() !is.null(private$active),

    # Run host code in a Console session without showing it to the model or
    # recording it. Resolves to MCP Console's result and the worker's number.
    # `timeout` limits the wait for the session to be free, then the run.
    evaluate = function(code, session, timeout) {
      private$check_open()
      job <- new.env(parent = emptyenv())
      job$requests <- list(
        list(
          op = "evaluate",
          session = session,
          language = "r",
          code = code,
          busy = "wait",
          wait_ms = as.integer(timeout * 1000),
          record = FALSE
        ),
        list(op = "sessions")
      )
      job$replies <- list()
      job$outbox <- raw()
      job$deadline <- Sys.time() + 2 * timeout
      private$evaluations <- c(private$evaluations, job)
      promises::promise(function(resolve, reject) {
        job$resolve <- resolve
        job$reject <- reject
        private$step_evaluation(job)
      })
    },

    # Run one `send`. `send` starts the MCP request and returns its promise.
    # `execution_id` is the governed tool call and `agent` the Agent running it,
    # whose tools, policy and records apply; both are NULL when the host calls
    # `send` itself.
    call = function(arguments, execution_id, send, agent = NULL) {
      private$check_open()
      if (!length(private$definitions)) {
        return(send(arguments))
      }
      if (!is.null(private$active)) {
        abort_deputy(
          "The MCP connection already has an active request.",
          class = "mcp_busy"
        )
      }
      active <- new.env(parent = emptyenv())
      active$dispatch <- if (is_nonempty_string(execution_id)) {
        private$dispatcher(agent, execution_id)
      }
      active$has_code <- mcp_console_has_code(arguments)
      active$admitting <- FALSE
      active$calls <- list()
      private$active <- active
      registered <- if (active$has_code) {
        # MCP Console itself rejects a session that isn't a name.
        private$register(
          if (is_nonempty_string(arguments$session)) {
            arguments$session
          } else {
            "default"
          }
        )
      } else {
        promises::promise_resolve(NULL)
      }
      private$schedule()
      result <- promises::then(registered, function(note) {
        private$check_open()
        active$admitting <- TRUE
        promises::then(send(arguments), function(value) {
          # The reply ends this call's turn. Tool calls it already started
          # finish first, so each is recorded inside the `send` that ran it.
          active$admitting <- FALSE
          promises::then(private$drained(active), function(ignored) {
            mcp_console_annotate_result(value, note)
          })
        })
      })
      promises::finally(result, function() private$finish(active, "ended"))
    },

    close = function(reason = "closed") {
      if (private$closed) {
        return(invisible(NULL))
      }
      private$closed <- TRUE
      for (job in private$evaluations) {
        private$settle_evaluation(
          job,
          error = rlang::catch_cnd(
            mcp_console_tool_abort("MCP connection ended: {reason}"),
            "error"
          )
        )
      }
      active <- private$active
      if (!is.null(active)) {
        reject <- active$reject
        private$finish(active, reason)
        if (is.function(reject)) {
          reject(rlang::catch_cnd(
            mcp_console_tool_abort("MCP connection ended: {reason}"),
            "error"
          ))
        }
      }
      for (channel in as.list(private$channels)) {
        private$drop_channel(channel, reason)
      }
      # A recursive unlink() leaves a socket, and so its directory, behind.
      unlink(self$path)
      unlink(private$directory, recursive = TRUE)
      invisible(NULL)
    }
  ),
  private = list(
    definitions = NULL,
    directory = NULL,
    connection_id = NULL,
    channels = list(),
    queue = list(),
    active = NULL,
    evaluations = list(),
    scheduled = FALSE,
    closed = FALSE,
    last_id = 0L,
    finalize = function() self$close("finalized"),

    check_open = function() {
      if (private$closed) {
        mcp_console_tool_abort("The MCP connection is closed.")
      }
    },

    dispatcher = function(agent, execution_id) {
      connection_id <- private$connection_id
      r_session_tool_dispatcher(
        agent,
        names(private$definitions),
        parent_tool_call_id = execution_id,
        run_id = agent_private(agent)$current_run_id,
        parent = list(
          tool = "send",
          label = "MCP Console cell",
          owned = function(agent, source) {
            is_nonempty_string(connection_id) &&
              identical(
                attr(source, "deputy_mcp_connection_id", exact = TRUE),
                connection_id
              )
          }
        )
      )
    },

    # -- Host evaluations ----------------------------------------------------

    # Each evaluation has its own socket connection, because one that offers
    # tools takes no other requests.
    step_evaluation = function(job) {
      if (is.null(job$resolve)) {
        return(invisible(NULL))
      }
      tryCatch(
        {
          if (is.null(job$connection)) {
            job$connection <- processx::conn_connect_unix_socket(self$path)
          }
          if (!isTRUE(job$waiting)) {
            request <- job$requests[[length(job$replies) + 1L]]
            json <- jsonlite::toJSON(
              c(list(id = "deputy"), request),
              auto_unbox = TRUE
            )
            job$outbox <- charToRaw(enc2utf8(paste0(json, "\n")))
            job$waiting <- TRUE
          }
          if (length(job$outbox)) {
            job$outbox <- processx::conn_write(job$connection, job$outbox)
          }
          for (line in processx::conn_read_lines(job$connection, 1L)) {
            reply <- jsonlite::parse_json(line)
            if (!is.null(reply$error)) {
              detail <- reply$error$message
              mcp_console_tool_abort(c(
                "MCP Console did not run the host's code.",
                "x" = "{detail}",
                "i" = "A cell may still be running, or have output the agent hasn't collected."
              ))
            }
            job$replies <- c(job$replies, list(reply$result))
            job$waiting <- FALSE
          }
          if (length(job$replies) == length(job$requests)) {
            return(private$settle_evaluation(job))
          }
          if (!processx::conn_is_incomplete(job$connection)) {
            mcp_console_tool_abort(
              "MCP Console stopped before the host's code finished."
            )
          }
          if (Sys.time() >= job$deadline) {
            mcp_console_tool_abort(
              "MCP Console did not finish the host's code in time."
            )
          }
          later::later(function() private$step_evaluation(job), 0.01)
        },
        error = function(error) private$settle_evaluation(job, error = error)
      )
      invisible(NULL)
    },

    settle_evaluation = function(job, error = NULL) {
      resolve <- job$resolve
      reject <- job$reject
      job$resolve <- NULL
      job$reject <- NULL
      private$evaluations <- Filter(
        function(other) !identical(other, job),
        private$evaluations
      )
      if (!is.null(job$connection)) {
        try(close(job$connection), silent = TRUE)
      }
      if (is.null(resolve)) {
        return(invisible(NULL))
      }
      if (is.null(error)) {
        resolve(job$replies)
      } else {
        reject(error)
      }
      invisible(NULL)
    },

    # -- Socket --------------------------------------------------------------

    open_channel = function(session) {
      channel <- new.env(parent = emptyenv())
      channel$session <- session
      channel$connection <- tryCatch(
        processx::conn_connect_unix_socket(self$path),
        error = function(error) {
          mcp_console_tool_abort(
            "Could not connect to MCP Console's control socket.",
            parent = error
          )
        }
      )
      channel$outbox <- raw()
      channel$commands <- list()
      channel$sent <- list()
      channel$dedicated <- FALSE
      private$channels[[session]] <- channel
      channel
    },

    drop_channel = function(channel, reason) {
      private$channels[[channel$session]] <- NULL
      try(close(channel$connection), silent = TRUE)
      private$queue <- Filter(
        function(call) !identical(call$channel, channel),
        private$queue
      )
      active <- private$active
      if (!is.null(active)) {
        for (id in names(active$calls)) {
          if (identical(active$calls[[id]]$channel, channel)) {
            private$abandon(active, id, reason)
          }
        }
      }
      private$registered(
        channel,
        private$unavailable("the control socket closed")
      )
    },

    write = function(channel, text) {
      channel$outbox <- c(channel$outbox, charToRaw(enc2utf8(text)))
      private$flush(channel)
    },

    # Sockets accept a few KiB at a time. Keep writing while MCP Console reads,
    # within a short budget that leaves the R event loop responsive.
    flush = function(channel) {
      until <- Sys.time() + 0.02
      while (length(channel$outbox)) {
        before <- length(channel$outbox)
        channel$outbox <- processx::conn_write(
          channel$connection,
          channel$outbox
        )
        if (length(channel$outbox) == before) {
          if (Sys.time() >= until) {
            break
          }
          Sys.sleep(0.0005)
        }
      }
    },

    # -- Registration --------------------------------------------------------

    # Offer the tools to a session before its cell runs. MCP Console withdraws
    # them whenever it replaces the worker and doesn't say so, so offer them
    # every time; `tool_exists` means they are still there. The promise
    # resolves to NULL, or to a note for the model if they aren't available.
    register = function(session) {
      channel <- tryCatch(
        private$channels[[session]] %||% private$open_channel(session),
        error = identity
      )
      if (inherits(channel, "condition")) {
        return(promises::promise_resolve(private$unavailable(
          cli::ansi_strip(conditionMessage(channel))
        )))
      }
      channel$commands <- c(
        if (!channel$dedicated && !identical(session, "default")) {
          list(list(op = "create", session = session))
        },
        lapply(unname(private$definitions), function(definition) {
          list(
            op = "add_tool",
            session = session,
            name = definition$name,
            description = definition$description
          )
        })
      )
      channel$sent <- list()
      channel$note <- NULL
      channel$deadline <- Sys.time() + mcp_console_registration_timeout
      promises::promise(function(resolve, reject) {
        channel$resolve <- resolve
        tryCatch(
          private$send_commands(channel),
          # The socket has closed. The cell still runs, with a note.
          error = function(error) {
            private$drop_channel(channel, "control_socket_failed")
          }
        )
      })
    },

    unavailable = function(why) {
      paste0("[agent tools unavailable: ", why, "]")
    },

    # Until the first tool is accepted, the socket takes one request at a time.
    send_commands = function(channel) {
      while (
        length(channel$commands) &&
          (channel$dedicated || !length(channel$sent)) &&
          Sys.time() >= (channel$retry_at %||% 0)
      ) {
        command <- channel$commands[[1L]]
        channel$commands <- channel$commands[-1L]
        private$last_id <- private$last_id + 1L
        id <- as.character(private$last_id)
        channel$sent[[id]] <- command
        private$write(
          channel,
          paste0(
            jsonlite::toJSON(c(list(id = id), command), auto_unbox = TRUE),
            "\n"
          )
        )
      }
    },

    receive_reply = function(channel, reply) {
      id <- reply$id
      command <- if (is_nonempty_string(id)) channel$sent[[id]]
      if (is.null(command)) {
        # A reply to an earlier registration that ran out of time.
        return(invisible(NULL))
      }
      channel$sent[[id]] <- NULL
      code <- reply$error$code
      if (is.null(code) || identical(code, "tool_exists")) {
        channel$dedicated <- channel$dedicated ||
          identical(command$op, "add_tool")
      } else if (code %in% c("worker_changed", "busy")) {
        channel$commands <- c(list(command), channel$commands)
        channel$retry_at <- Sys.time() + 0.1
      } else {
        channel$note <- channel$note %||%
          private$unavailable(paste(reply$error$message, collapse = " "))
      }
      invisible(NULL)
    },

    check_registration = function(channel) {
      if (is.null(channel$resolve)) {
        return(invisible(NULL))
      }
      private$send_commands(channel)
      if (!length(channel$commands) && !length(channel$sent)) {
        private$registered(channel, channel$note)
      } else if (Sys.time() >= channel$deadline) {
        private$registered(
          channel,
          private$unavailable("MCP Console did not confirm them in time")
        )
      }
      invisible(NULL)
    },

    registered = function(channel, note) {
      resolve <- channel$resolve
      channel$resolve <- NULL
      channel$commands <- list()
      if (is.function(resolve)) {
        resolve(note)
      }
      invisible(NULL)
    },

    # -- Calls ---------------------------------------------------------------

    schedule = function() {
      if (!private$scheduled) {
        private$scheduled <- TRUE
        private$poll()
      }
    },

    poll = function() {
      later::later(function() private$tick(), 0.01)
    },

    # Runs while a `send` is active, and after it until replies are written.
    tick = function() {
      unwritten <- any(vapply(
        private$channels,
        function(channel) length(channel$outbox) > 0L,
        logical(1)
      ))
      if (private$closed || (is.null(private$active) && !unwritten)) {
        private$scheduled <- FALSE
        return(invisible(NULL))
      }
      for (channel in unname(as.list(private$channels))) {
        tryCatch(
          {
            private$flush(channel)
            private$read(channel)
            private$check_registration(channel)
          },
          error = function(error) {
            private$drop_channel(channel, "control_socket_failed")
          }
        )
      }
      private$start_calls()
      private$poll()
      invisible(NULL)
    },

    read = function(channel) {
      lines <- processx::conn_read_lines(channel$connection)
      for (line in lines) {
        frame <- jsonlite::parse_json(line, simplifyVector = FALSE)
        if (!is.list(frame) || is.null(names(frame))) {
          mcp_console_tool_abort("MCP Console sent an invalid control frame.")
        }
        if (is.null(frame$event)) {
          private$receive_reply(channel, frame)
        } else if (identical(frame$event, "tool_call")) {
          private$receive_call(channel, frame)
        } else if (identical(frame$event, "tool_cancel")) {
          private$cancel_call(frame$call_id)
        }
      }
      if (!processx::conn_is_incomplete(channel$connection)) {
        mcp_console_tool_abort("MCP Console closed the control socket.")
      }
    },

    receive_call = function(channel, frame) {
      if (!is_nonempty_string(frame$call_id) || !is.list(frame$kwargs)) {
        mcp_console_tool_abort("MCP Console sent an invalid tool call.")
      }
      private$queue[[frame$call_id]] <- list(
        channel = channel,
        call_id = frame$call_id,
        evaluation_id = frame$evaluation_id,
        name = frame$name,
        args = frame$args,
        kwargs = frame$kwargs
      )
    },

    cancel_call = function(call_id) {
      if (!is_nonempty_string(call_id)) {
        return(invisible(NULL))
      }
      private$queue[[call_id]] <- NULL
      if (!is.null(private$active$calls[[call_id]])) {
        private$abandon(private$active, call_id, "cancelled")
      }
      invisible(NULL)
    },

    start_calls = function() {
      active <- private$active
      if (is.null(active) || !active$admitting || !length(private$queue)) {
        return(invisible(NULL))
      }
      if (is.null(active$dispatch) && !active$has_code) {
        # The host is polling or interrupting; the agent's cell can wait.
        return(invisible(NULL))
      }
      queue <- private$queue
      private$queue <- list()
      for (call in queue) {
        private$start_call(active, call)
      }
      invisible(NULL)
    },

    start_call = function(active, call) {
      reply_error <- function(code, message) {
        private$reply(call, error = list(code = code, message = message))
      }
      if (is.null(active$dispatch)) {
        return(reply_error(
          "unavailable",
          "The agent's tools can be called only while the agent runs `send`."
        ))
      }
      if (length(call$args)) {
        return(reply_error(
          "invalid_arguments",
          paste0("Pass arguments to `", call$name, "` by name.")
        ))
      }
      id <- call$call_id
      call$request_id <- new_deputy_id("console_tool_")
      active$calls[[id]] <- call
      value <- tryCatch(
        active$dispatch(
          call$name,
          call$kwargs,
          execution_id = if (is.numeric(call$evaluation_id)) {
            paste0("console_evaluation_", call$evaluation_id)
          },
          request_id = call$request_id
        ),
        error = function(error) promises::promise_reject(error)
      )
      settle <- function(...) {
        # An abandoned call was already recorded; its late result is dropped.
        if (!is.null(active$calls[[id]])) {
          active$calls[[id]] <- NULL
          private$reply(call, ...)
          private$check_drained(active)
        }
        invisible(NULL)
      }
      promises::then(
        value,
        function(result) settle(value = result),
        function(error) settle(error = mcp_console_tool_error(error))
      )
      invisible(NULL)
    },

    reply = function(call, value = NULL, error = NULL) {
      frame <- mcp_console_tool_result_frame(call$call_id, value, error)
      # A failed write surfaces when the next read finds the socket closed.
      try(private$write(call$channel, frame), silent = TRUE)
      invisible(NULL)
    },

    abandon = function(active, call_id, reason) {
      call <- active$calls[[call_id]]
      active$calls[[call_id]] <- NULL
      abandon <- attr(active$dispatch, "deputy_r_session_abandon", exact = TRUE)
      tryCatch(
        abandon(reason, ids = call$request_id),
        error = function(error) NULL
      )
      private$check_drained(active)
    },

    drained = function(active) {
      promises::promise(function(resolve, reject) {
        active$resolve <- resolve
        active$reject <- reject
        private$check_drained(active)
      })
    },

    check_drained = function(active) {
      if (!length(active$calls) && is.function(active$resolve)) {
        resolve <- active$resolve
        active$resolve <- NULL
        active$reject <- NULL
        resolve(NULL)
      }
      invisible(NULL)
    },

    # Leave the active slot. Calls remain here only when the request failed or
    # the connection ended; they are recorded as abandoned before `send` settles.
    finish = function(active, reason) {
      active$resolve <- NULL
      active$reject <- NULL
      active$admitting <- FALSE
      for (id in names(active$calls)) {
        call <- active$calls[[id]]
        private$abandon(active, id, reason)
        if (!private$closed) {
          private$reply(
            call,
            error = list(code = "cancelled", message = "`send` ended.")
          )
        }
      }
      if (identical(private$active, active)) {
        private$active <- NULL
      }
      invisible(NULL)
    }
  )
)
