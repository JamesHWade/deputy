# Files and images a person attached to a conversation: what they are called,
# which of them compaction took out of the model's context, and which uploaded
# ones another Chat can still open.
#
# An uploaded file is only a reference. The provider that holds it reads it
# again for every request, for whoever uses the same account, until it expires.

is_attached_file <- function(content) {
  inherits(
    content,
    c(
      "ellmer::ContentUploaded",
      "ellmer::ContentPDF",
      "ellmer::ContentDocument",
      "ellmer::ContentImage"
    )
  )
}

# What an upload says about itself that is safe to keep in a record: its file
# name and size. The rest of `extra` is the provider's own.
upload_details <- function(extra) {
  filename <- extra$filename
  size <- extra$size_bytes
  c(
    if (is_nonempty_string(filename)) list(filename = filename),
    if (is.numeric(size) && length(size) == 1L && isTRUE(size >= 0)) {
      list(size_bytes = as.numeric(size))
    }
  )
}

# One line of text for the model. File names, types and messages are data: they
# can't start a line of their own.
attached_text <- function(text, width, quote = "\"") {
  text <- gsub("[[:cntrl:][:space:]]+", " ", enc2utf8(text))
  text <- trimws(text)
  if (nchar(text) > width) {
    text <- paste0(trimws(substr(text, 1L, width - 3L)), "...")
  }
  encodeString(text, quote = quote)
}

# Such as `"report.pdf" (application/pdf)`.
attached_file_label <- function(content) {
  props <- S7::props(content)
  type <- if (inherits(content, "ellmer::ContentPDF")) {
    "application/pdf"
  } else if (inherits(content, "ellmer::ContentImageInline")) {
    props$type
  } else {
    props$mime_type
  }
  url <- if (!startsWith(props$url %||% "", "data:")) props$url
  name <- Find(
    is_nonempty_string,
    list(
      props$filename,
      upload_details(props$extra)$filename,
      url,
      props$uri
    )
  )
  image <- inherits(content, "ellmer::ContentImage")
  paste0(
    if (is.null(name)) {
      if (image) "an image" else "a file"
    } else {
      attached_text(name, 100L)
    },
    if (is_nonempty_string(type)) {
      paste0(" (", attached_text(type, 100L, quote = ""), ")")
    } else if (image && !is.null(name)) {
      " (image)"
    }
  )
}

# The same for two attachments of the same file.
attached_file_key <- function(content) {
  props <- S7::props(content)
  digest::digest(props[intersect(c("uri", "url", "data"), names(props))])
}

# The note that stands in for an upload the Chat can't open, and the label of the
# file such a note names, or NULL for any other content.
lost_upload_note <- c(
  "[Attached file: ",
  paste0(
    ". You can't open this file. If you need it, say so, so that it can be ",
    "attached again.]"
  )
)

lost_upload_label <- function(content) {
  if (!inherits(content, "ellmer::ContentText")) {
    return(NULL)
  }
  text <- content@text
  if (
    !startsWith(text, lost_upload_note[[1L]]) ||
      !endsWith(text, lost_upload_note[[2L]])
  ) {
    return(NULL)
  }
  substr(
    text,
    nchar(lost_upload_note[[1L]]) + 1L,
    nchar(text) - nchar(lost_upload_note[[2L]])
  )
}

# The files among a message's contents: a label for each, named by its key. An
# upload that a note replaced is still one of them.
attached_file_labels <- function(contents) {
  labels <- list()
  for (content in contents) {
    lost <- lost_upload_label(content)
    if (is_attached_file(content)) {
      labels[[attached_file_key(content)]] <- attached_file_label(content)
    } else if (!is.null(lost)) {
      labels[[paste0("lost:", lost)]] <- lost
    }
  }
  labels
}

# How many files a summary message names. Later ones matter more.
removed_files_listed <- 20L

# The files in `removed` that are in none of `kept`, as lines for the model.
# `kept` holds contents. A file attached twice is listed once, where it was
# attached last.
removed_file_lines <- function(removed, kept = list()) {
  keys <- names(attached_file_labels(kept))
  lines <- character()
  for (turn in rev(removed)) {
    contents <- turn_request(turn)
    text <- paste(
      unlist(lapply(contents, function(content) {
        if (
          inherits(content, "ellmer::ContentText") &&
            is.null(lost_upload_label(content))
        ) {
          content@text
        }
      })),
      collapse = " "
    )
    files <- attached_file_labels(contents)
    for (key in rev(names(files))) {
      if (key %in% keys) {
        next
      }
      keys <- c(keys, key)
      lines <- c(
        paste0(
          "- ",
          files[[key]],
          if (nzchar(trimws(text))) {
            paste0(", attached to the message ", attached_text(text, 80L))
          }
        ),
        lines
      )
    }
  }
  unlisted <- length(lines) - removed_files_listed
  if (unlisted > 0L) {
    lines <- c(
      paste0("- ", unlisted, " more from before these"),
      utils::tail(lines, removed_files_listed)
    )
  }
  lines
}

# Whether `to` can open what was uploaded through `from`: the same API at the
# same address with the same credentials. An unclear answer is no, because a
# file the provider can't find fails every later request.
shares_uploads <- function(from, to) {
  tryCatch(
    {
      from <- from$get_provider()
      to <- to$get_provider()
      identical(class(from), class(to)) &&
        identical(from@base_url, to@base_url) &&
        (identical(from@credentials, to@credentials) ||
          identical(from@credentials(), to@credentials()))
    },
    error = function(error) FALSE
  )
}

# Puts a note in place of each uploaded file, in turns or in contents, except
# those whose key is in `keep`. Files sent with the message itself work
# anywhere and stay.
replace_uploads <- function(x, keep = character()) {
  lapply(x, function(item) {
    if (inherits(item, "ellmer::Turn")) {
      item@contents <- replace_uploads(item@contents, keep)
    } else if (
      inherits(item, "ellmer::ContentUploaded") &&
        !attached_file_key(item) %in% keep
    ) {
      item <- ellmer::ContentText(
        paste(lost_upload_note, collapse = attached_file_label(item))
      )
    }
    item
  })
}

# The uploaded files in `x`, turns or contents, that can't move from the Chat
# `from` to the Chat `to`, as labels. NULL when all can.
lost_uploads <- function(x, from, to) {
  labels <- each_upload(x, attached_file_label)
  # Credentials are only asked for when there is a file to open with them.
  if (length(labels) && !shares_uploads(from, to)) labels
}

# The keys of the uploads in `turns` that `child` can open, for a fork made
# for it by `parent`. Turns don't say which account a file was uploaded with.
# A file in the parent's own conversation is one its Chat can open, because a
# move to another account replaces the rest. Any other file is taken for one
# the child can't open.
fork_uploads_kept <- function(turns, parent, child) {
  known <- intersect(
    each_upload(turns, attached_file_key),
    each_upload(parent$get_turns(), attached_file_key)
  )
  shared <- length(known) &&
    shares_uploads(agent_private(parent)$.chat, agent_private(child)$.chat)
  if (shared) known else character()
}

# `f` of each uploaded file in `x`, turns or contents, without repeats.
each_upload <- function(x, f) {
  unique(unlist(lapply(x, function(item) {
    if (inherits(item, "ellmer::Turn")) {
      each_upload(item@contents, f)
    } else if (inherits(item, "ellmer::ContentUploaded")) {
      f(item)
    }
  })))
}
