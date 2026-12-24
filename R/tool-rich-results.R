# Image formatters may open a graphics device. Summaries and text artifacts
# need a deterministic descriptor, never image display or decoded pixel data.
public_content_text <- function(value) {
  if (inherits(value, "ellmer::ContentImage")) {
    props <- S7::props(value)
    if (
      !is.null(props$url) && !grepl("^data:", props$url, ignore.case = TRUE)
    ) {
      return(paste0("[Image URL: ", props$url, "]"))
    }
    return(paste0(
      "[Inline image: ",
      props$type %||% "image",
      "; image bytes retained in the result artifact.]"
    ))
  }
  paste(format(value), collapse = "\n")
}

# Project public content without serializing class environments or display extras.
project_tool_content <- function(
  value,
  for_json = FALSE,
  formatter = public_content_text
) {
  if (inherits(value, "ellmer::Content")) {
    return(formatter(value))
  }
  if (for_json && is.atomic(value) && !is.null(names(value))) {
    value <- as.list(value)
  }
  if (is.list(value)) {
    value[] <- lapply(
      value,
      project_tool_content,
      for_json = for_json,
      formatter = formatter
    )
  }
  value
}

# Whether a tool value is ellmer's native content list (text, images, ...).
is_native_content_list <- function(value) {
  is.list(value) &&
    is.null(names(value)) &&
    length(value) > 0L &&
    all(vapply(value, inherits, logical(1), what = "ellmer::Content"))
}

# Whether ellmer sends a tool value as content rather than as text: one
# content object, or a list of them, whose names it drops.
is_native_content <- function(value) {
  inherits(value, "ellmer::Content") ||
    (is.list(value) && is_native_content_list(unname(value)))
}

# JSON text of public evidence, with Content objects projected by `formatter`.
public_json_text <- function(value, formatter = public_content_text) {
  as.character(jsonlite::toJSON(
    project_tool_content(value, for_json = TRUE, formatter = formatter),
    auto_unbox = TRUE,
    digits = NA,
    null = "null"
  ))
}

# Public text of a projected tool result value (see project_tool_content()):
# native content and unnamed character vectors join their text; other values
# are JSON.
public_tool_value_text <- function(projected, native = FALSE) {
  if (native || (is.character(projected) && is.null(names(projected)))) {
    return(paste(projected, collapse = "\n"))
  }
  public_json_text(projected)
}

# What the model can read back of a saved result: the text of its content
# objects in order, or the value with any content inside it described.
saved_content_text <- function(value) {
  projected <- project_tool_content(value)
  if (is_native_content(value)) {
    return(unlist(projected, use.names = FALSE))
  }
  projected
}

# Native evidence identities contain public properties and type tags, never the
# mutable S7 constructor and validator environments retained by R serialization.
native_content_identity <- function(value) {
  if (inherits(value, "ellmer::Content")) {
    return(list(
      type = "content",
      classes = class(value),
      properties = native_content_identity(S7::props(value))
    ))
  }
  if (is.list(value)) {
    return(list(
      type = "list",
      attributes = attributes(value),
      items = lapply(value, native_content_identity)
    ))
  }
  list(type = "value", value = value)
}

serialize_tool_result_value <- function(value, format = NULL) {
  if (identical(format, "native-content-v1")) {
    value <- native_content_identity(value)
  } else if (!is.null(format)) {
    cli_abort("Offloaded tool result has an unsupported value format")
  }
  serialize(value, NULL, version = 3)
}

# Bound model-facing native content independently of host-facing display data.
# Public property serialization avoids counting S7 class environments as payload.
rich_content_bytes <- function(content) {
  length(serialize(S7::props(content), NULL, version = 3L))
}

# What a content object counts as: an image, a PDF or another file, which
# share the image size limit, or text. A text document reaches the model as
# text, so it counts as text.
tool_content_kind <- function(content) {
  if (inherits(content, "ellmer::ContentImage")) {
    "image"
  } else if (inherits(content, "ellmer::ContentPDF")) {
    "PDF"
  } else if (
    inherits(content, "ellmer::ContentDocument") &&
      !grepl("^text/|^application/(json|xml)$", content@mime_type)
  ) {
    "file"
  } else {
    "text"
  }
}

# The image or PDF in a content block written the way a provider's API takes
# it, which ellmer passes on unchanged inside a ContentToolResult: Claude
# (`source`), OpenAI (`input_image`, `input_file`) or Gemini (`data`). NULL for
# any other block, including one that gives only a URL or a file ID.
provider_block_media <- function(block) {
  if (!is.list(block) || !is_nonempty_string(block[["type"]])) {
    return(NULL)
  }
  source <- if (is.list(block[["source"]])) block[["source"]] else block
  data <- switch(
    block[["type"]],
    image = ,
    document = source[["data"]],
    input_image = block[["image_url"]],
    input_file = block[["file_data"]]
  )
  if (!is_nonempty_string(data)) {
    return(NULL)
  }
  mime_type <- source[["media_type"]] %||% source[["mime_type"]]
  if (startsWith(data, "data:")) {
    mime_type <- sub("^data:([^;,]*).*", "\\1", substr(data, 1L, 200L))
    data <- substring(data, regexpr(",", data, fixed = TRUE) + 1L)
  }
  if (!is_nonempty_string(mime_type)) {
    return(NULL)
  }
  if (startsWith(mime_type, "image/")) {
    list(kind = "image", data = data)
  } else if (identical(mime_type, "application/pdf")) {
    list(kind = "PDF", data = data)
  }
}

# What each block of a list of provider blocks counts as, or NULL when none of
# them is an image or a PDF.
provider_block_kinds <- function(value) {
  if (!is.list(value) || is.object(value) || !is.null(names(value))) {
    return(NULL)
  }
  kinds <- vapply(
    value,
    function(block) provider_block_media(block)$kind %||% "text",
    character(1)
  )
  if (all(kinds == "text")) NULL else kinds
}

# Which items of a tool result stay in the model context, in order. Text has
# its own size limit; images, PDFs and other files share theirs, and images
# also have a number.
kept_tool_contents <- function(kinds, bytes, policy) {
  within <- function(used, limit) is.null(limit) || used <= limit
  keep <- logical(length(kinds))
  text_bytes <- 0
  image_bytes <- 0
  images <- 0L
  for (index in seq_along(kinds)) {
    if (identical(kinds[[index]], "text")) {
      used <- text_bytes + bytes[[index]]
      keep[[index]] <- within(used, policy$max_tool_result_bytes)
      if (keep[[index]]) {
        text_bytes <- used
      }
      next
    }
    used <- image_bytes + bytes[[index]]
    count <- images + identical(kinds[[index]], "image")
    keep[[index]] <- within(used, policy$max_tool_result_image_bytes) &&
      (count == images || within(count, policy$max_tool_result_images))
    if (keep[[index]]) {
      image_bytes <- used
      images <- count
    }
  }
  keep
}

# The note that stands in for consecutive items left out of the model context.
# The model can read the text back but not the rest, so it is told what the
# limits are instead of where to look.
omitted_content_note <- function(kinds, policy) {
  counted <- vapply(
    unique(kinds),
    function(kind) {
      count <- sum(kinds == kind)
      name <- if (identical(kind, "text")) "text item" else kind
      paste0(count, " ", name, if (count != 1L) "s")
    },
    character(1)
  )
  limits <- c(
    if (!is.null(policy$max_tool_result_images)) {
      paste("images:", policy$max_tool_result_images)
    },
    if (!is.null(policy$max_tool_result_image_bytes)) {
      paste(
        "total size of images and files:",
        format(
          structure(policy$max_tool_result_image_bytes, class = "object_size"),
          units = "auto",
          standard = "IEC"
        )
      )
    }
  )
  paste0(
    "[Left out here because this tool result is over its limits: ",
    paste(counted, collapse = ", "),
    ".",
    if ("text" %in% kinds) {
      " Read the text with the reference at the end of this result."
    },
    if (any(kinds != "text")) {
      paste0(
        " You can't view the images or files that were left out, and ",
        "deputy_read_tool_result returns only text. If you need them, get ",
        "fewer or smaller ones (limits for one result: ",
        paste(limits, collapse = "; "),
        ")."
      )
    },
    "]"
  )
}

# A wrapped string or error is sent as plain text, not JSON-escaped like
# compaction evidence. Count each element separately so shared strings still
# count toward the limit.
text_bytes_exceed_limit <- function(text, limit) {
  if (is.null(limit)) {
    return(FALSE)
  }
  total <- max(0, length(text) - 1)
  for (index in seq_along(text)) {
    piece <- text[[index]]
    total <- total + if (is.na(piece)) 4 else nchar(piece, type = "bytes")
    if (total > limit) {
      return(TRUE)
    }
  }
  FALSE
}

# A provider's own blocks can't be mixed with Deputy's notes, so they stay
# or go together. Returns NULL when provider blocks fit as-is.
bound_rich_tool_result_force <- function(payload, error, evidence, policy) {
  blocks <- if (is.null(error)) provider_block_kinds(payload)
  if (!is.null(blocks)) {
    bytes <- vapply(
      payload,
      function(block) length(serialize(block, NULL, version = 3L)),
      numeric(1)
    )
    if (all(kept_tool_contents(blocks, bytes, policy))) {
      return(NULL)
    }
    return(TRUE)
  }
  limit <- policy$max_tool_result_bytes
  if (is.character(evidence)) {
    return(text_bytes_exceed_limit(evidence, limit))
  }
  if (is_tool_error_evidence(evidence) && is.character(evidence$error)) {
    return(text_bytes_exceed_limit(evidence$error, limit))
  }
  compaction_evidence_exceeds_limit(evidence, limit)
}

# Bounds a result that carries ellmer content, however the tool returned it:
# a content object, a list of them, or either inside a ContentToolResult.
# Returns NULL when nothing is moved out of the model context, or the result
# to use, in the shape the tool returned it, and the saved record.
bound_rich_tool_result <- function(
  value,
  tool_name,
  policy,
  session_id,
  agent_id
) {
  wrapped <- inherits(value, "ellmer::ContentToolResult")
  if (!wrapped && !is_native_content(value)) {
    return(NULL)
  }
  payload <- if (wrapped) value@value else value
  error <- if (wrapped) value@error
  if (is.null(error) && is_native_content(payload)) {
    items <- if (is.list(payload)) unname(payload) else list(payload)
    kinds <- vapply(items, tool_content_kind, character(1))
    keep <- kept_tool_contents(
      kinds,
      vapply(items, rich_content_bytes, numeric(1)),
      policy
    )
    if (all(keep)) {
      return(NULL)
    }
    record <- offload_tool_result(
      payload,
      tool_name,
      policy,
      session_id,
      agent_id,
      force = TRUE,
      public_content = TRUE
    )
    reference <- tool_result_reference_text(record)
    bounded <- if (!any(keep) && all(kinds == "text")) {
      # Nothing else is left to go with the text: the reference says it all.
      reference
    } else {
      groups <- cumsum(c(TRUE, diff(keep) != 0))
      parts <- lapply(split(seq_along(items), groups), function(members) {
        if (keep[[members[[1L]]]]) {
          return(items[members])
        }
        list(ellmer::ContentText(omitted_content_note(kinds[members], policy)))
      })
      c(
        unlist(parts, recursive = FALSE, use.names = FALSE),
        list(ellmer::ContentText(reference))
      )
    }
    if (wrapped) {
      value@value <- bounded
    } else {
      value <- bounded
    }
    return(list(result = value, record = record))
  }

  evidence <- if (is.null(error)) {
    project_tool_content(payload)
  } else {
    list(
      error = if (inherits(error, "condition")) {
        conditionMessage(error)
      } else {
        error
      }
    )
  }
  force <- bound_rich_tool_result_force(payload, error, evidence, policy)
  if (is.null(force)) {
    return(NULL)
  }
  record <- offload_tool_result(
    evidence,
    tool_name,
    policy,
    session_id,
    agent_id,
    force = force
  )
  if (is.null(record)) {
    return(NULL)
  }
  reference <- tool_result_reference_text(record)
  result <- ellmer::ContentToolResult(
    value = if (is.null(error)) reference,
    error = if (!is.null(error)) reference,
    extra = value@extra,
    request = value@request
  )
  list(result = result, record = record)
}
