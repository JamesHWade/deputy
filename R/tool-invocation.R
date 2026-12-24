# Governed host invocation from code running in a persistent R session or an
# MCP Console cell. The `r_session_` names predate the second caller.

r_session_tool_argument_max_bytes <- 1024^2

r_session_tool_dispatch_abort <- function(
  message,
  ...,
  .envir = parent.frame()
) {
  abort_deputy(
    message,
    class = c("r_session_tool_dispatch", "tool"),
    ...,
    .envir = .envir
  )
}

# What encloses the nested calls: the tool that runs the code, how to name it
# in messages, and whether a tool object belongs to `agent`'s own runtime.
r_session_tool_parent <- function() {
  list(
    tool = "run_r_code",
    label = "R execution",
    owned = function(agent, source) {
      owner <- attr(source, "deputy_r_session_owner", exact = TRUE)
      !is.null(owner) && identical(owner$agent, agent)
    }
  )
}

r_session_tool_abandoned_condition <- function(
  reason,
  label = "R execution"
) {
  rlang::catch_cnd(
    r_session_tool_dispatch_abort(
      paste0(
        "The enclosing {label} ended before the nested tool result ",
        "arrived (reason: {reason})."
      ),
      reason = reason
    ),
    "error"
  )
}

# Deputy is the only producer of nested R session tool contexts. Counting the
# dynamic extents in which it has pushed one lets ordinary tool requests skip
# ellmer::tool_context(), which signals an error outside tool invocations.
r_session_nested_contexts <- new.env(parent = emptyenv())
r_session_nested_contexts$depth <- 0L

with_r_session_tool_context <- function(context, code) {
  r_session_nested_contexts$depth <- r_session_nested_contexts$depth + 1L
  on.exit(
    {
      r_session_nested_contexts$depth <- r_session_nested_contexts$depth - 1L
    },
    add = TRUE
  )
  ellmer::with_tool_context(context, code)
}

r_session_tool_context <- function() {
  if (r_session_nested_contexts$depth < 1L) {
    return(NULL)
  }
  context <- tryCatch(
    ellmer::tool_context(),
    error = function(error) NULL
  )
  if (
    !is.list(context) ||
      !isTRUE(context$deputy_r_session_nested)
  ) {
    return(NULL)
  }

  parent_tool_call_id <- context$parent_tool_call_id
  if (!is_nonempty_string(parent_tool_call_id)) {
    return(NULL)
  }

  list(
    parent_tool_call_id = parent_tool_call_id,
    execution_id = if (is_nonempty_string(context$r_session_execution_id)) {
      context$r_session_execution_id
    } else {
      NULL
    },
    generation = if (is_nonempty_string(context$r_session_generation)) {
      context$r_session_generation
    } else {
      NULL
    }
  )
}

r_session_tool_record_context <- function(record) {
  fields <- list(
    called_through = record$called_through,
    parent_tool_call_id = record$parent_tool_call_id,
    r_session_execution_id = record$r_session_execution_id,
    r_session_generation = record$r_session_generation
  )
  fields[!vapply(fields, is.null, logical(1))]
}

r_session_tool_agent_event <- function(private, type, record, ...) {
  do.call(
    private$agent_event,
    c(
      list(type = type),
      list(...),
      r_session_tool_record_context(record)
    )
  )
}

r_session_tool_notify_observers <- function(private, phase, payload) {
  callbacks <- private[[paste0(".tool_", phase, "_observers")]]
  if (!length(callbacks)) {
    return(promises::promise_resolve(invisible(NULL)))
  }
  r_session_tool_notify_async(callbacks, payload)
}

r_session_tool_notify_async <- function(callbacks, payload) {
  idx <- 1L
  n <- length(callbacks)
  step <- function() {
    while (idx <= n) {
      cb <- callbacks[[idx]]
      idx <<- idx + 1L
      res <- tryCatch(
        cb(payload),
        error = function(error) promises::promise_reject(error)
      )
      if (promises::is.promising(res)) {
        return(promises::then(res, function(ignored) step()))
      }
    }
    promises::promise_resolve(invisible(NULL))
  }
  step()
}

r_session_tool_notify <- function(private, message, record, ...) {
  do.call(
    private$notify,
    c(
      list(message = message),
      list(...),
      r_session_tool_record_context(record)
    )
  )
}

r_session_tool_validate_arguments <- function(arguments) {
  if (!is.list(arguments) || is.object(arguments)) {
    r_session_tool_dispatch_abort(
      "Nested tool arguments must be a plain named list."
    )
  }
  approval_validate_inputs(arguments)
  r_session_tool_check_size(
    arguments,
    max_bytes = r_session_tool_argument_max_bytes,
    oversize_message = c(
      "Nested tool arguments exceed the 1 MiB transfer bound.",
      "i" = "Pass a bounded JSON record and keep large values in a host-owned artifact."
    ),
    abort_fn = r_session_tool_dispatch_abort
  )
  arguments
}

r_session_tool_validate_result_size <- function(value) {
  r_session_tool_check_size(
    value,
    max_bytes = r_session_tool_max_result_bytes,
    oversize_message = c(
      "Nested tool result exceeds the 8 MiB transfer bound.",
      "i" = "Return a bounded value or use Deputy's existing result offload path."
    ),
    abort_fn = r_session_tool_dispatch_abort
  )
  invisible(value)
}

r_session_tool_parent_record <- function(
  private,
  parent_tool_call_id,
  parent = r_session_tool_parent()
) {
  records <- private$tool_call_records
  matches <- Filter(
    function(record) {
      identical(record$tool_call_id, parent_tool_call_id) &&
        isTRUE(record$request_seen) &&
        isTRUE(record$execution_started) &&
        !isTRUE(record$end_seen)
    },
    records
  )
  if (
    length(matches) != 1L || !identical(matches[[1L]]$tool_name, parent$tool)
  ) {
    r_session_tool_dispatch_abort(
      "Nested tools require the active registered {parent$tool} call."
    )
  }
  matches[[1L]]
}

r_session_tool_dispatcher <- function(
  agent,
  tool_names,
  parent_tool_call_id,
  run_id,
  parent = r_session_tool_parent()
) {
  if (!inherits(agent, "Agent")) {
    r_session_tool_dispatch_abort("{.arg agent} must be an Agent.")
  }
  private <- agent$.__enclos_env__$private
  if (
    !is_nonempty_string(run_id) ||
      !is_nonempty_string(parent_tool_call_id)
  ) {
    r_session_tool_dispatch_abort(
      "Nested tool dispatch requires non-empty run_id and parent_tool_call_id."
    )
  }
  if (
    !isTRUE(private$run_active) ||
      !identical(private$current_run_id, run_id)
  ) {
    r_session_tool_dispatch_abort(
      "Nested tools require their owning Agent's active governed run."
    )
  }

  parent_record <- r_session_tool_parent_record(
    private,
    parent_tool_call_id,
    parent = parent
  )

  context <- tryCatch(ellmer::tool_context(), error = function(error) NULL)
  request <- if (is.list(context)) context$request else NULL
  expected_id <- parent_record$provider_tool_call_id %||% parent_tool_call_id
  if (
    is.null(request) ||
      !inherits(request, "ellmer::ContentToolRequest") ||
      !identical(request@id, expected_id) ||
      !identical(request@name, parent$tool)
  ) {
    r_session_tool_dispatch_abort(
      "Nested tools must be requested from an active registered {parent$tool} call."
    )
  }
  if (!isTRUE(parent$owned(agent, runtime_source_tool(request@tool)))) {
    r_session_tool_dispatch_abort(
      "The active {parent$tool} call does not belong to this Agent."
    )
  }
  r_session_tool_parent_record(private, parent_tool_call_id, parent)

  if (
    !is.character(tool_names) ||
      length(tool_names) == 0L ||
      anyNA(tool_names) ||
      !all(nzchar(tool_names)) ||
      anyDuplicated(tool_names)
  ) {
    r_session_tool_dispatch_abort(
      "{.arg tool_names} must contain unique non-empty tool names."
    )
  }

  registered <- private$.chat$get_tools()
  selected <- r_session_tool_admit(
    registered = registered,
    tool_names = tool_names,
    abort_fn = function(message, ...) {
      env <- list2env(list(...), parent = parent.frame())
      r_session_tool_dispatch_abort(message, .envir = env)
    },
    missing_message = "Nested tool {.val {name}} is not registered as a function tool.",
    convert_message = c(
      "Nested tool {.val {name}} must use {.code convert = FALSE}.",
      "i" = "The worker sends bounded raw JSON arguments; the tool validates its own domain inputs."
    ),
    disallowed_message = "Nested tool dispatch cannot invoke recursive execution or composition tools.",
    require_exact_name = TRUE
  )

  state <- new.env(parent = emptyenv())
  state$active <- list()
  state$abandoned <- list()

  current <- function() {
    if (
      !isTRUE(private$run_active) ||
        !identical(private$current_run_id, run_id) ||
        isTRUE(private$should_stop)
    ) {
      r_session_tool_dispatch_abort(
        "The owning governed run is no longer accepting nested tool calls."
      )
    }
    r_session_tool_parent_record(private, parent_tool_call_id, parent)
    invisible(NULL)
  }

  selected_current <- function(name) {
    registered_now <- private$.chat$get_tools()[[name]]
    source_now <- runtime_source_tool(registered_now)
    if (!identical(source_now, selected[[name]]$source)) {
      r_session_tool_dispatch_abort(
        "The selected nested tool was replaced after dispatcher admission."
      )
    }
    invisible(NULL)
  }

  invoke <- function(
    name,
    arguments,
    execution_id = NULL,
    generation = NULL,
    request_id = new_deputy_id("r_tool_")
  ) {
    current()
    if (!is_nonempty_string(name) || !name %in% names(selected)) {
      r_session_tool_dispatch_abort(
        "Nested code requested an unknown or unselected tool {.val {name}}."
      )
    }
    if (
      !is.null(execution_id) &&
        !is_nonempty_string(execution_id)
    ) {
      r_session_tool_dispatch_abort(
        "{.arg execution_id} must be NULL or one non-empty string."
      )
    }
    if (
      !is.null(generation) &&
        !is_nonempty_string(generation)
    ) {
      r_session_tool_dispatch_abort(
        "{.arg generation} must be NULL or one non-empty string."
      )
    }
    arguments <- r_session_tool_validate_arguments(arguments)

    selected_current(name)
    if (!is.null(private$.approval_dir)) {
      r_session_tool_dispatch_abort("{nested_approval_refusal}")
    }

    request <- ellmer::ContentToolRequest(
      id = request_id,
      name = name,
      arguments = arguments,
      tool = selected[[name]]$source,
      extra = list(
        deputy_r_session = list(
          parent_tool_call_id = parent_tool_call_id,
          execution_id = execution_id,
          generation = generation
        )
      )
    )
    tool_context <- structure(
      list(
        request = request,
        turns = private$.chat$get_turns(),
        deputy_r_session_nested = TRUE,
        parent_tool_call_id = parent_tool_call_id,
        r_session_execution_id = execution_id,
        r_session_generation = generation
      ),
      class = "ellmer_tool_context"
    )
    state$active[[request_id]] <- list(
      execution_id = execution_id,
      generation = generation,
      request = request
    )
    pending <- FALSE
    on.exit(
      {
        if (!pending) state$active[[request_id]] <- NULL
      },
      add = TRUE
    )

    # The enclosing R execution may end (timeout, cancellation, worker exit)
    # while this request is still pending. Governance then records the
    # abandonment; the late result must neither execute nor settle again.
    live <- function() {
      abandoned <- state$abandoned[[request_id]]
      if (!is.null(abandoned)) {
        stop(abandoned)
      }
      if (is.null(state$active[[request_id]])) {
        r_session_tool_dispatch_abort(
          "A nested tool request was settled before it completed."
        )
      }
      current()
    }

    settle <- function(value = NULL, error = NULL) {
      active <- state$active[[request_id]]
      if (is.null(active)) {
        abandoned <- state$abandoned[[request_id]]
        if (!is.null(abandoned)) {
          stop(abandoned)
        }
        r_session_tool_dispatch_abort(
          "A nested tool result arrived after its request was settled."
        )
      }
      if (
        !isTRUE(private$run_active) ||
          !identical(private$current_run_id, run_id)
      ) {
        state$active[[request_id]] <- NULL
        r_session_tool_dispatch_abort(
          "A nested tool result arrived after its owning run stopped."
        )
      }
      on.exit(
        {
          state$active[[request_id]] <- NULL
        },
        add = TRUE
      )
      r_session_tool_parent_record(private, parent_tool_call_id, parent)

      if (is.null(error)) {
        result_value <- tryCatch(
          {
            approval_portable(value, allow_classed = TRUE)
            r_session_tool_validate_result_size(value)
            private$offload_tool_result(name, value, request_id)
          },
          error = identity
        )
        if (inherits(result_value, "condition")) {
          error <- result_value
        } else {
          value <- result_value
        }
      }

      content <- if (is.null(error)) {
        ellmer::ContentToolResult(value = value, request = request)
      } else {
        ellmer::ContentToolResult(error = error, request = request)
      }
      observed <- private$handle_tool_result(content)
      if (!is.null(error)) {
        stop(error)
      }
      observed
    }

    pending <- TRUE
    r_session_tool_dispatch_async(
      private = private,
      live = live,
      settle = settle,
      selected = selected,
      selected_current = selected_current,
      name = name,
      request = request,
      request_id = request_id,
      arguments = arguments,
      tool_context = tool_context,
      run_id = run_id
    )
  }

  # Settle every request still in flight when the enclosing R execution
  # leaves the active slot. Each pending call is recorded as a tool error
  # under its original request identity while the parent run_r_code record
  # is still open, so counters stay balanced and a tool_end event is emitted.
  # A result arriving later is dropped by settle(). `ids` limits this to the
  # requests whose callers gave up while the enclosing code kept running.
  abandon <- function(reason = "ended", ids = names(state$active)) {
    reason <- if (is_nonempty_string(reason)) reason else "ended"
    ids <- intersect(ids, names(state$active))
    for (request_id in ids) {
      active <- state$active[[request_id]]
      state$active[[request_id]] <- NULL
      condition <- r_session_tool_abandoned_condition(reason, parent$label)
      state$abandoned[[request_id]] <- condition
      if (
        !isTRUE(private$run_active) ||
          !identical(private$current_run_id, run_id) ||
          !inherits(active$request, "ellmer::ContentToolRequest")
      ) {
        next
      }
      tryCatch(
        private$handle_tool_result(
          ellmer::ContentToolResult(
            error = condition,
            request = active$request
          )
        ),
        error = function(error) NULL
      )
    }
    invisible(ids)
  }

  attr(invoke, "deputy_r_session_tool_dispatcher") <- TRUE
  attr(invoke, "deputy_r_session_abandon") <- abandon
  attr(invoke, "deputy_r_session_tool_names") <- tool_names
  attr(invoke, "deputy_r_session_parent_tool_call_id") <- parent_tool_call_id
  attr(invoke, "deputy_r_session_run_id") <- run_id
  invoke
}

r_session_tool_dispatch_async <- coro::async(function(
  private,
  live,
  settle,
  selected,
  selected_current,
  name,
  request,
  request_id,
  arguments,
  tool_context,
  run_id
) {
  value <- tryCatch(
    {
      live()
      admitted <- with_r_session_tool_context(
        tool_context,
        private$handle_tool_request(request)
      )
      # A hook may answer with a promise. A denial or a stop rejects it,
      # as a plain denial throws.
      if (promises::is.promising(admitted)) {
        coro::await(admitted)
      }
      coro::await(r_session_tool_notify_observers(
        private,
        "request",
        request
      ))
      live()
      selected_current(name)
      execution <- private$begin_tool_execution(name, request_id)
      if (!is_nonempty_string(execution)) {
        r_session_tool_dispatch_abort(
          "Nested tool execution could not be admitted."
        )
      }
      resolved <- arguments
      if (
        !identical(
          tool_metadata(selected[[name]]$source)$source$type,
          "mcp"
        )
      ) {
        resolved <- private$resolve_tool_arguments(name, arguments)
      }
      coro::await(with_r_session_tool_context(
        tool_context,
        private$execute_tool(selected[[name]]$source, resolved, execution)
      ))
    },
    error = identity
  )
  if (inherits(value, "condition")) {
    result <- tryCatch(settle(error = value), error = identity)
  } else {
    result <- tryCatch(settle(value = value), error = identity)
  }
  # Governance has already recorded the outcome. User observers receive
  # the same request identity without adding synthetic model turns.
  if (isTRUE(private$run_active) && identical(private$current_run_id, run_id)) {
    if (inherits(result, "condition")) {
      content <- ellmer::ContentToolResult(
        error = result,
        request = request
      )
    } else {
      content <- ellmer::ContentToolResult(
        value = result,
        request = request
      )
    }
    coro::await(r_session_tool_notify_observers(private, "result", content))
  }
  if (inherits(result, "condition")) {
    stop(result)
  }
  result
})
