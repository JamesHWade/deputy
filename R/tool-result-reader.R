# Offloaded tool-result references, previews, and bounded chunk reader -------

#' Find a tool result saved outside the model context
#'
#' When a [ContextPolicy] moves a large tool result out of the model context,
#' the result recorded in the conversation holds a preview and a reference in
#' place of what the tool returned: in place of its value, of its error, or,
#' for a result made of content objects, as the last of them. Use this
#' function on the contents of `agent$get_turns()` to find those results, and
#' `agent$restore_tool_result()` to put back what the tool returned, for
#' example to check an answer against the full results its tools returned.
#'
#' @param x An ellmer [ContentToolResult][ellmer::ContentToolResult], or the
#'   text of one.
#' @return The `deputy://tool-result/...` reference, a string, or `NULL` when
#'   `x` is not a result saved outside the context.
#' @seealso [ContextPolicy()]
#' @export
#' @examples
#' tool_result_reference(ellmer::ContentToolResult("A short result"))
tool_result_reference <- function(x) {
  if (inherits(x, "ellmer::ContentToolResult")) {
    return(tool_result_reference_slot(x)$reference)
  }
  tool_result_reference_in_text(x)
}

tool_result_reference_in_text <- function(value) {
  if (
    !is.character(value) ||
      length(value) != 1L ||
      is.na(value) ||
      !startsWith(value, "[Tool result offloaded by Deputy]\n")
  ) {
    return(NULL)
  }
  # Its own reference is on the line under the marker. The preview may show
  # others, such as those of a subagent's outcome.
  header <- strsplit(substr(value, 1L, 1024L), "\n", fixed = TRUE)[[1L]][2L]
  if (is.na(header) || !startsWith(header, "reference: ")) {
    return(NULL)
  }
  references <- compaction_tool_result_references(header)
  if (length(references) == 1L) references
}

# Where an offloaded result keeps its reference, as bound_rich_tool_result()
# and the runtime offload write it: in place of the value, in place of the
# error, or as the last of a list of contents.
tool_result_reference_slot <- function(content) {
  reference <- tool_result_reference_in_text(content@error)
  if (!is.null(reference)) {
    return(list(reference = reference, slot = "error"))
  }
  value <- content@value
  reference <- tool_result_reference_in_text(value)
  if (!is.null(reference)) {
    return(list(reference = reference, slot = "value"))
  }
  if (is.list(value) && !is.object(value) && length(value)) {
    last <- value[[length(value)]]
    if (inherits(last, "ellmer::ContentText")) {
      reference <- tool_result_reference_in_text(last@text)
      if (!is.null(reference)) {
        return(list(reference = reference, slot = "contents"))
      }
    }
  }
  list(reference = NULL, slot = NULL)
}

# What the tool returned, from a saved result. Results saved before #329 hold a
# list of content objects inside a list with `kind` and `content`.
saved_tool_value <- function(envelope) {
  value <- envelope$value
  if (
    identical(names(value), c("kind", "content")) &&
      identical(value[["kind"]], "deputy_native_content")
  ) {
    return(value[["content"]])
  }
  value
}

# `content` with what its tool returned put back, read with `resolve`, or
# `content` unchanged when it holds no reference or the result can't be read.
# Errors are saved inside an envelope of their own (bound_rich_tool_result()).
restore_tool_result_content <- function(
  content,
  resolve,
  call = rlang::caller_env()
) {
  if (!inherits(content, "ellmer::ContentToolResult")) {
    cli_abort(
      "{.arg content} must be an ellmer {.cls ContentToolResult}.",
      call = call
    )
  }
  found <- tool_result_reference_slot(content)
  if (is.null(found$reference)) {
    return(content)
  }
  read <- tryCatch(
    list(value = resolve(found$reference)),
    error = function(error) NULL
  )
  if (is.null(read)) {
    return(content)
  }
  stored <- read$value
  if (identical(found$slot, "error")) {
    if (
      !is.list(stored) ||
        !is.character(stored$error) ||
        length(stored$error) != 1L
    ) {
      return(content)
    }
    content@error <- stored$error
  } else if (identical(found$slot, "contents")) {
    if (!is_native_content(stored)) {
      return(content)
    }
    content@value <- stored
  } else {
    content@value <- stored
  }
  content
}

tool_result_reference_text <- function(record) {
  paste(
    "[Tool result offloaded by Deputy]",
    paste0("reference: ", record$uri),
    paste0("bytes: ", record$bytes),
    paste0("sha256: ", record$sha256),
    paste0("preview:\n", record$preview),
    paste0(
      "Call deputy_read_tool_result(reference, offset) for bounded chunks; ",
      "the host can recover the R value with Agent$resolve_tool_result()."
    ),
    sep = "\n"
  )
}

# A failed call's message, as bound_rich_tool_result() saves it.
is_tool_error_evidence <- function(value) {
  is.list(value) &&
    identical(names(value), "error") &&
    is.character(value$error)
}

# The beginning and the end of a long text, with a note between them giving
# the offset to read on from. The whole preview is at most `max_chars`, so a
# text that is longer is never taken for one shown in full.
tool_result_character_preview <- function(value, max_chars) {
  value[is.na(value)] <- "NA"
  chars <- nchar(value, type = "chars")
  total <- sum(chars) + max(0L, length(value) - 1L)
  if (total <= max_chars) {
    return(paste(value, collapse = "\n"))
  }
  # Room for the note.
  edge <- max(1L, (max_chars - 100L) %/% 2L)
  # Only the elements the preview can show are cut and joined.
  first <- substr(utils::head(value, edge), 1L, edge)
  last <- utils::tail(value, edge)
  last_chars <- utils::tail(chars, edge)
  last <- substr(last, last_chars - edge + 1L, last_chars)
  first <- paste(first, collapse = "\n")
  last <- paste(last, collapse = "\n")
  last_chars <- nchar(last, type = "chars")
  paste0(
    substr(first, 1L, edge),
    sprintf(
      "\n[... %.0f characters left out here, from offset %d ...]\n",
      total - 2 * edge,
      edge
    ),
    substr(last, last_chars - edge + 1L, last_chars)
  )
}

tool_result_preview <- function(value, max_chars = 4000L) {
  if (is_tool_error_evidence(value)) {
    value <- value$error
  }
  if (is.character(value)) {
    return(tool_result_character_preview(value, max_chars))
  }

  text <- paste(
    utils::capture.output(utils::str(
      value,
      max.level = 2L,
      vec.len = 8L,
      list.len = 8L,
      nchar.max = 80L,
      give.attr = FALSE,
      strict.width = "cut",
      width = 80L
    )),
    collapse = "\n"
  )
  if (nchar(text, type = "chars") <= max_chars) {
    return(text)
  }
  paste0(substr(text, 1L, max_chars), "\n[preview truncated]")
}

# What the reader says when a well-formed reference matches nothing saved:
# the model learns where references come from instead of guessing again.
tool_result_not_found <- function(parent) {
  cli_abort(
    c(
      "No saved tool result matches that reference.",
      "i" = paste0(
        "Use a {.code deputy://tool-result/...} reference exactly as a tool ",
        "result gave it."
      )
    ),
    parent = parent,
    class = "deputy_tool_result_not_found"
  )
}

read_tool_result_chunk <- function(
  reference,
  offset,
  max_chars,
  policy,
  session_id
) {
  offset <- validate_nonnegative_int(offset, "offset")
  max_chars <- validate_positive_int(max_chars, "max_chars")
  if (max_chars > 16384L) {
    cli_abort("{.arg max_chars} must not exceed 16384")
  }

  artifact <- tryCatch(
    read_tool_result_manifest(reference, policy, session_id),
    deputy_tool_result_not_found = function(error) {
      tool_result_not_found(error)
    }
  )
  manifest <- artifact$manifest
  text_path <- artifact$text_path
  total_chars <- manifest$text_chars
  if (offset > total_chars) {
    cli_abort("{.arg offset} exceeds the result length of {total_chars}")
  }
  connection <- file(text_path, open = "rb")
  on.exit(close(connection), add = TRUE)
  remaining <- offset
  while (remaining > 0) {
    skipped <- readChar(
      connection,
      nchars = min(65536, remaining),
      useBytes = FALSE
    )
    skipped_chars <- if (length(skipped) == 0L) {
      0L
    } else {
      nchar(skipped, type = "chars")
    }
    if (skipped_chars == 0L) {
      break
    }
    remaining <- remaining - skipped_chars
  }
  chunk <- if (offset == total_chars) {
    ""
  } else {
    value <- readChar(connection, nchars = max_chars, useBytes = FALSE)
    if (length(value) == 0L) "" else value
  }
  next_offset <- offset + nchar(chunk, type = "chars")
  paste(
    paste0("reference: ", tool_result_uri(manifest$id, manifest$text_sha256)),
    paste0("offset: ", offset),
    paste0("next_offset: ", next_offset),
    paste0("total_chars: ", total_chars),
    paste0("complete: ", next_offset >= total_chars),
    "content:",
    chunk,
    sep = "\n"
  )
}

# Whether a call to one of `tools` can leave `agent`'s model a reference to a
# saved result. Deputy sees the results of function tools only, not those of
# the provider's own. The policy that saves one is the agent's, or that of an
# agent it sends tasks to, whose report can cite what it saved.
saves_tool_results <- function(agent, tools) {
  own <- function(agent, tools) {
    tools[["deputy_read_tool_result"]] <- NULL
    provided <- vapply(tools, inherits, logical(1), "ellmer::ToolBuiltIn")
    !all(provided) && policy_saves_tool_results(agent$context_policy)
  }
  private <- agent$.__enclos_env__$private
  retained <- lapply(private$owned_conversations, function(entry) entry$agent)
  routed <- do.call(
    c,
    lapply(unname(tools), function(tool) {
      attr(tool, "deputy_graph_route_tree", exact = TRUE)$agents
    })
  )
  own(agent, tools) ||
    any(vapply(
      c(retained, routed),
      function(agent) own(agent, agent$get_tools()),
      logical(1)
    ))
}

# Whether the model works from a reference to a saved result.
cites_tool_results <- function(chat) {
  length(compaction_tool_result_references(chat$get_system_prompt())) > 0L ||
    length(compaction_embedded_references(
      lapply(chat$get_turns(), function(turn) turn@contents)
    )) >
      0L
}

policy_saves_tool_results <- function(policy) {
  !is.null(policy$max_tool_result_bytes) ||
    !is.null(policy$max_tool_result_image_bytes) ||
    !is.null(policy$max_tool_result_images)
}

tool_result_reader_tool <- function(read_chunk) {
  tool <- ellmer::tool(
    fun = function(reference, offset = 0L, max_chars = 8192L) {
      read_chunk(reference, offset, max_chars)
    },
    name = "deputy_read_tool_result",
    description = paste(
      "Read a bounded chunk of a large tool result offloaded by Deputy.",
      "Use next_offset to continue until complete is true."
    ),
    arguments = list(
      reference = ellmer::type_string(
        paste(
          "The deputy://tool-result reference returned by a tool",
          "or cited by a subagent's report."
        )
      ),
      offset = ellmer::type_integer(
        "Zero-based character offset.",
        required = FALSE
      ),
      max_chars = ellmer::type_integer(
        "Maximum characters to return, up to 16384.",
        required = FALSE
      )
    ),
    annotations = ellmer::tool_annotations(
      read_only_hint = TRUE,
      destructive_hint = FALSE,
      open_world_hint = FALSE,
      idempotent_hint = TRUE
    )
  )
  attr(tool, "deputy_internal_tool") <- deputy_tool_result_reader_marker
  tool
}

parse_tool_result_reference <- function(reference) {
  if (
    !is.character(reference) ||
      length(reference) != 1L ||
      is.na(reference)
  ) {
    cli_abort("{.arg reference} must be one Deputy tool-result reference")
  }
  match <- regexec("deputy://tool-result/(result_[a-f0-9]{64})", reference)
  captured <- regmatches(reference, match)[[1]]
  if (length(captured) != 2L) {
    cli_abort("{.arg reference} is not a Deputy tool-result reference")
  }
  captured[[2]]
}

# The result id and, when the reference carries its query, the digest of the
# text it was shown with. Models copying a reference often drop the query; the
# id alone is a content address, and the reader checks the stored text against
# its manifest either way, so a bare reference names the same bytes.
parse_tool_result_text_reference <- function(reference) {
  if (
    !is.character(reference) ||
      length(reference) != 1L ||
      is.na(reference)
  ) {
    cli_abort("{.arg reference} must be one Deputy tool-result reference")
  }
  match <- regexec(
    paste0(
      "deputy://tool-result/(result_[a-f0-9]{64})(?![a-f0-9])",
      "(?:\\?text_sha256=([a-f0-9]{64})(?![a-f0-9]))?"
    ),
    reference,
    perl = TRUE
  )
  captured <- regmatches(reference, match)[[1]]
  if (length(captured) != 3L) {
    cli_abort(
      "{.arg reference} is not a chunkable Deputy tool-result reference"
    )
  }
  list(
    id = captured[[2]],
    text_sha256 = if (nzchar(captured[[3]])) captured[[3]]
  )
}

# A verified reference envelope already has bounded preview/control overhead.
# Do not wrap it in another artifact just because a tiny policy is smaller.
is_tool_result_reference_text <- function(value, policy, session_id) {
  if (
    !is.character(value) ||
      length(value) != 1L ||
      is.na(value) ||
      !is.null(names(value)) ||
      nchar(value, "bytes") > 32768L
  ) {
    return(FALSE)
  }
  reference <- tool_result_reference_in_text(value)
  if (is.null(reference)) {
    return(FALSE)
  }
  envelope <- tryCatch(
    read_tool_result_envelope(reference, policy, session_id),
    error = function(e) NULL
  )
  if (is.null(envelope)) {
    return(FALSE)
  }
  evidence <- if (identical(envelope$text_format, "public-content-v1")) {
    saved_content_text(envelope$value)
  } else {
    envelope$value
  }
  identical(
    value,
    tool_result_reference_text(list(
      uri = tool_result_uri(envelope$id, envelope$text_sha256),
      bytes = envelope$bytes,
      sha256 = envelope$sha256,
      preview = tool_result_preview(evidence)
    ))
  )
}
