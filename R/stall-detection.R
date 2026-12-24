# Deterministic detection of repeated tool requests.

# The model is told first. The note goes with the third identical result and
# the ones after it, and the run stops at the fifth: by then the model has read
# the note twice. One more identical call after the first note can be a
# deliberate recheck; a second one shows that the note changed nothing.
tool_loop_note_after <- 3L
tool_loop_stop_after <- 5L

canonicalize_tool_input <- function(value) {
  if (!is.list(value) || is.data.frame(value)) {
    return(value)
  }

  result <- lapply(value, canonicalize_tool_input)
  value_names <- names(result)
  if (
    !is.null(value_names) &&
      length(value_names) > 0L &&
      all(nzchar(value_names))
  ) {
    result <- result[order(value_names)]
  }
  result
}

tool_request_signature <- function(tool_name, tool_input) {
  digest::digest(
    list(
      tool_name = tool_name,
      tool_input = canonicalize_tool_input(tool_input)
    ),
    algo = "sha256",
    serialize = TRUE
  )
}

tool_cycle_signature <- function(request_signature, tool_result, tool_error) {
  tryCatch(
    digest::digest(
      list(
        request = request_signature,
        result = canonicalize_tool_input(tool_result),
        error = if (inherits(tool_error, "condition")) {
          # Error traces and captured environments are not observable progress.
          list(
            class = class(tool_error),
            message = conditionMessage(tool_error)
          )
        } else {
          canonicalize_tool_input(tool_error)
        }
      ),
      algo = "sha256",
      serialize = TRUE
    ),
    error = function(error) NULL
  )
}

# The run of identical results so far. `request` numbers the model request the
# call came from: identical calls in one response count once, because the model
# had seen no result between them. NULL counts every call.
advance_tool_loop <- function(loop, signature, request = NULL) {
  calls <- if (is.null(signature)) {
    0L
  } else if (!identical(signature, loop$signature)) {
    1L
  } else if (!is.null(request) && identical(request, loop$request)) {
    loop$calls
  } else {
    loop$calls + 1L
  }
  list(signature = signature, calls = calls, request = request)
}

tool_loop_note <- function(calls) {
  paste0(
    "[Note from the program running this agent, not from the tool: ",
    "this call has returned the same result ",
    calls,
    " times in a row. Change your approach, or answer with what you have and ",
    "say what is missing.]"
  )
}

# What a tool returned, as ellmer will report it.
tool_result_parts <- function(value) {
  if (inherits(value, "ellmer::ContentToolResult")) {
    return(list(value = value@value, error = value@error))
  }
  list(value = value, error = NULL)
}

# `value` with `note` after what the model reads of it. Display data in a
# tool's own ContentToolResult is kept. A value with no text form is returned
# as it is, for ellmer to report.
append_tool_note <- function(value, note) {
  if (inherits(value, "ellmer::ContentToolResult")) {
    if (is.null(value@error)) {
      value@value <- append_tool_note(value@value, note)
    } else {
      value@error <- append_error_note(value@error, note)
    }
    return(value)
  }
  if (inherits(value, "ellmer::Content")) {
    value <- list(value)
  }
  if (is_native_content_list(value)) {
    # A saved result's reference is read from the last text, so the note
    # joins that text instead of following it.
    text <- which(vapply(
      value,
      inherits,
      logical(1),
      what = "ellmer::ContentText"
    ))
    if (length(text)) {
      last <- text[[length(text)]]
      value[[last]]@text <- paste(value[[last]]@text, note, sep = "\n\n")
      return(value)
    }
    return(c(value, list(ellmer::ContentText(note))))
  }
  if (is.null(value)) {
    return(note)
  }
  text <- if (is.character(value)) {
    paste(value, collapse = "\n")
  } else {
    tryCatch(
      as.character(jsonlite::toJSON(value, auto_unbox = TRUE)),
      error = function(error) NULL
    )
  }
  if (is.null(text)) value else paste(text, note, sep = "\n\n")
}

append_error_note <- function(error, note) {
  if (is.character(error)) {
    return(paste(error, note, sep = "\n\n"))
  }
  plain_condition(error, paste(conditionMessage(error), note, sep = "\n\n"))
}
