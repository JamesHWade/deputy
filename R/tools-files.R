# Native filesystem tools for deputy agents

# One call to a file tool returns at most this many bytes of text. It is half
# the size at which the default ContextPolicy saves a result to disk, so the
# model reads on in the file itself, not in a saved copy of it.
file_tool_max_bytes <- 32L * 1024L
read_file_max_lines <- 2000L
read_file_max_line_chars <- 2000L
listing_max_entries <- 500L
grep_max_line_chars <- 500L

# How many of `lines` fit in one result, joined by newlines.
fitting_lines <- function(lines, max_bytes = file_tool_max_bytes) {
  sum(cumsum(nchar(lines, type = "bytes") + 1) <= max_bytes)
}

# Lines as UTF-8. A line that isn't valid UTF-8 is read as Latin-1, in which
# every byte is a character: invalid text can't be sent to a provider.
utf8_lines <- function(lines) {
  invalid <- !validUTF8(lines)
  lines[invalid] <- iconv(lines[invalid], "latin1", "UTF-8")
  Encoding(lines) <- "UTF-8"
  lines
}

# A NUL byte near the start marks a file as not text, as git and grep decide.
is_binary_file <- function(path) {
  any(readBin(path, "raw", n = 8000L) == as.raw(0L))
}

# A whole number of at least 1 from the model, or `default` when it sent none.
tool_count <- function(value, argument, default, max) {
  value <- validate_positive_int(value %||% default, argument, FALSE)
  as.integer(min(value, max))
}

# Up to `count` lines from line `start`, and how many lines the file has. The
# file is read in blocks, so a long one never sits in memory whole.
read_line_range <- function(path, start, count) {
  connection <- file(path, open = "rt")
  on.exit(close(connection), add = TRUE)
  block <- 10000L
  skipped <- 0L
  while (skipped < start - 1L) {
    n <- min(block, start - 1L - skipped)
    read <- length(readLines(connection, n = n, warn = FALSE))
    if (read == 0L) {
      break
    }
    skipped <- skipped + read
  }
  lines <- readLines(connection, n = count, warn = FALSE)
  total <- skipped + length(lines)
  repeat {
    read <- length(readLines(connection, n = block, warn = FALSE))
    if (read == 0L) {
      break
    }
    total <- total + read
  }
  list(lines = lines, total = total)
}

# Numbered lines of a text file, as `<number><tab><line>`, then a note in
# brackets when there is more to say: where to read on, or that the text had
# to be converted.
read_text_file <- function(path, start_line = NULL, max_lines = NULL) {
  start <- validate_positive_int(start_line %||% 1L, "start_line", FALSE)
  count <- tool_count(
    max_lines,
    "max_lines",
    read_file_max_lines,
    max = read_file_max_lines
  )
  if (is_binary_file(path)) {
    cli_abort("This is not a text file: it contains NUL bytes.")
  }
  range <- read_line_range(path, start, count)
  total <- range$total
  if (total == 0L) {
    return("[The file is empty.]")
  }
  if (start > total) {
    cli_abort(
      "{.arg start_line} is {start}, but the file has {total} line{?s}."
    )
  }

  latin1 <- !all(validUTF8(range$lines))
  lines <- utf8_lines(range$lines)
  if (start == 1L) {
    lines[[1L]] <- sub("^\ufeff", "", lines[[1L]])
  }
  chars <- nchar(lines, type = "chars")
  long <- chars > read_file_max_line_chars
  lines[long] <- sprintf(
    "%s [... %s more characters in this line]",
    substr(lines[long], 1L, read_file_max_line_chars),
    chars[long] - read_file_max_line_chars
  )
  lines <- paste0(start + seq_along(lines) - 1L, "\t", lines)
  lines <- lines[seq_len(fitting_lines(lines))]

  end <- start + length(lines) - 1L
  notes <- c(
    if (end < total) {
      sprintf(
        "[Lines %d-%d of %d. To read on, set start_line to %d.]",
        start,
        end,
        total,
        end + 1L
      )
    } else if (start > 1L) {
      sprintf("[Lines %d-%d of %d, the end of the file.]", start, end, total)
    },
    if (latin1) {
      paste(
        "[The file is not UTF-8 and is shown as Latin-1.",
        "The edit tools can't match its accented characters.]"
      )
    }
  )
  paste(c(lines, notes), collapse = "\n")
}

# The text of a PDF's selected pages, each under a line naming the page.
read_pdf_file <- function(path, pages = NULL) {
  text <- read_pdf_text_pages(path)
  total <- length(text)
  selected <- parse_pdf_page_selector(pages, total)
  blocks <- sprintf(
    "--- page %d of %d ---\n%s",
    selected,
    total,
    text[selected]
  )
  shown <- fitting_lines(blocks)
  if (shown == length(blocks)) {
    return(paste(blocks, collapse = "\n"))
  }
  if (shown == 0L) {
    # One page over the limit: half the bytes always holds this many
    # characters of ordinary text.
    shown <- 1L
    blocks[[1L]] <- paste0(
      substr(blocks[[1L]], 1L, file_tool_max_bytes %/% 2L),
      "\n[The rest of this page was left out.]"
    )
  }
  paste(
    c(
      blocks[seq_len(shown)],
      if (shown < length(blocks)) {
        sprintf(
          "[Stopped before page %d. To read on, ask for pages from there.]",
          selected[[shown + 1L]]
        )
      }
    ),
    collapse = "\n"
  )
}

# A heading, as many entries as one result holds, and a note when some were
# left out.
listing_text <- function(heading, label, entries, format = identity, narrow) {
  total <- length(entries)
  lines <- format(utils::head(entries, listing_max_entries))
  lines <- lines[seq_len(fitting_lines(lines))]
  cut <- total - length(lines)
  paste(
    c(
      heading,
      paste0(
        label,
        ": ",
        total,
        if (cut > 0L) sprintf(" (first %d shown)", length(lines))
      ),
      "",
      lines,
      if (cut > 0L) sprintf("[%d more not shown. %s]", cut, narrow)
    ),
    collapse = "\n"
  )
}

# A matching line cut to a window around the match, so a minified file can't
# fill the result.
grep_line <- function(line, pattern, ignore_case) {
  chars <- nchar(line, type = "chars")
  if (chars <= grep_max_line_chars) {
    return(line)
  }
  at <- regexpr(pattern, line, ignore.case = ignore_case, perl = TRUE)
  from <- max(1L, min(at - 100L, chars - grep_max_line_chars + 1L))
  to <- from + grep_max_line_chars - 1L
  paste0(
    if (from > 1L) "[...] ",
    substr(line, from, to),
    if (to < chars) " [...]"
  )
}

# Edit tools replace exact text in a file's bytes and leave every other byte,
# line ending and the final newline unchanged. Matching uses a view in which
# each CRLF reads as LF, as readLines() and read_file present lines, and each
# match is mapped back to the original bytes. Bytes are compared directly, so
# files in any encoding keep their content.
replace_fixed_bytes <- function(
  bytes,
  old_text,
  new_text,
  replace_all = FALSE
) {
  if (!nzchar(old_text)) {
    cli_abort("{.arg old_text} must not be empty.")
  }
  lf <- as.raw(10L)
  cr <- as.raw(13L)
  n <- length(bytes)
  # CR bytes that begin a CRLF pair are hidden from the matching view.
  pair_cr <- bytes == cr & c(bytes[-1L] == lf, FALSE)
  keep <- which(!pair_cr)
  view <- rawToChar(bytes[keep])
  pattern <- charToRaw(lf_newlines(old_text))
  starts <- gregexpr(rawToChar(pattern), view, fixed = TRUE, useBytes = TRUE)[[
    1L
  ]]
  if (identical(starts[[1L]], -1L)) {
    cli_abort(c(
      "{.arg old_text} was not found in the file.",
      "i" = if (grepl("^\\s*[0-9]+\t", old_text)) {
        "Leave out the line numbers that read_file adds."
      }
    ))
  }
  if (!isTRUE(replace_all) && length(starts) > 1L) {
    cli_abort(c(
      "{.arg old_text} matched {length(starts)} locations.",
      "i" = "Set {.code replace_all = TRUE} to replace all of them."
    ))
  }
  if (!isTRUE(replace_all)) {
    starts <- starts[1L]
  }

  newlines <- which(bytes == lf)
  ends_crlf <- function(i) i > 1L & pair_cr[pmax(i - 1L, 1L)]
  pieces <- list()
  cursor <- 1L
  for (s in starts) {
    from <- keep[[s]]
    to <- keep[[s + length(pattern) - 1L]]
    if (bytes[[from]] == lf && from > 1L && pair_cr[[from - 1L]]) {
      from <- from - 1L
    }
    # New lines take the ending of the line being edited.
    following <- newlines[newlines >= from][1L]
    crlf <- if (is.na(following)) {
      length(newlines) > 0L && all(ends_crlf(newlines))
    } else {
      ends_crlf(following)
    }
    replacement <- lf_newlines(new_text)
    if (crlf) {
      replacement <- gsub("\n", "\r\n", replacement, fixed = TRUE)
    }
    if (from > cursor) {
      pieces[[length(pieces) + 1L]] <- bytes[cursor:(from - 1L)]
    }
    pieces[[length(pieces) + 1L]] <- charToRaw(replacement)
    cursor <- to + 1L
  }
  if (cursor <= n) {
    pieces[[length(pieces) + 1L]] <- bytes[cursor:n]
  }
  list(bytes = do.call(c, pieces), replacements = length(starts))
}

lf_newlines <- function(text) {
  gsub("\r\n", "\n", enc2utf8(text), fixed = TRUE)
}

# Check multi-edit operations: a non-empty list of edits, each with
# `old_text`, `new_text` and an optional `replace_all`.
parse_multi_edits <- function(edits) {
  if (!is.list(edits) || length(edits) == 0 || !is.null(names(edits))) {
    cli_abort("{.arg edits} must be a non-empty array of edits.")
  }

  lapply(seq_along(edits), function(i) {
    edit <- edits[[i]]
    if (!is.list(edit) || is.null(names(edit))) {
      cli_abort("Edit {i} must be an object.")
    }
    unknown <- setdiff(names(edit), c("old_text", "new_text", "replace_all"))
    if (length(unknown) > 0) {
      cli_abort("Edit {i} has unknown fields: {.val {unknown}}.")
    }
    old_text <- edit[["old_text"]]
    new_text <- edit[["new_text"]]
    replace_all <- edit[["replace_all"]] %||% FALSE
    if (!is_nonempty_string(old_text) || !rlang::is_string(new_text)) {
      cli_abort(
        "Edit {i} must have string {.arg old_text} and {.arg new_text}."
      )
    }
    if (!rlang::is_bool(replace_all)) {
      cli_abort("Edit {i}'s {.arg replace_all} must be true or false.")
    }

    list(old_text = old_text, new_text = new_text, replace_all = replace_all)
  })
}

# Convert a glob pattern to a regex with basic ** support. "**/" matches any
# number of directories, including none, so "**/*.R" finds "a.R".
glob_pattern_to_regex <- function(pattern) {
  directories <- "<<DEPUTY_GLOBSTAR_SLASH>>"
  anything <- "<<DEPUTY_GLOBSTAR>>"
  regex <- gsub("(?<![^/])\\*\\*/", directories, pattern, perl = TRUE)
  regex <- gsub("\\*\\*", anything, regex)
  regex <- gsub("([][{}()+^$.|\\\\])", "\\\\\\1", regex, perl = TRUE)
  regex <- gsub("\\*", "[^/]*", regex)
  regex <- gsub("\\?", "[^/]", regex)
  regex <- gsub(directories, "(?:.*/)?", regex, fixed = TRUE)
  regex <- gsub(anything, ".*", regex, fixed = TRUE)
  paste0("^", regex, "$")
}

# List files relative to a base directory using a glob-style filter. A
# repository's `.git` holds nothing a search is for, and can hold credentials,
# so it is left out unless the pattern or the directory names it.
glob_relative_paths <- function(path = ".", pattern = "*", recursive = TRUE) {
  if (!dir.exists(path)) {
    cli_abort("Directory not found: {.path {path}}.")
  }

  base <- normalizePath(path, mustWork = TRUE)
  paths <- list.files(
    base,
    recursive = recursive,
    full.names = TRUE,
    include.dirs = TRUE,
    all.files = TRUE,
    no.. = TRUE
  )

  if (length(paths) == 0) {
    return(character())
  }

  rel <- substring(paths, nchar(base) + 2L)
  rel <- rel[nzchar(rel)]
  git <- "(^|/)\\.git(/|$)"
  if (!grepl(git, pattern)) {
    rel <- rel[!grepl(git, rel)]
  }

  regex <- glob_pattern_to_regex(pattern)
  matches <- grepl(regex, rel, perl = TRUE)

  # In recursive mode, bare patterns like "*.R" should match nested basenames.
  if (isTRUE(recursive) && !grepl("/", pattern, fixed = TRUE)) {
    matches <- matches | grepl(regex, basename(rel), perl = TRUE)
  }

  sort(rel[matches])
}

#' Read file contents
#'
#' @description
#' A tool that reads a text file, or part of one, and returns its lines with
#' their numbers. It also reads the text of a PDF, which needs the pdftools
#' package (or the Python module pypdf through reticulate).
#'
#' One call returns up to 2,000 lines or 32 KB, whichever comes first. When
#' that isn't the whole file, a note at the end says how many lines the file
#' has and which line to read on from. Lines over 2,000 characters are cut.
#'
#' @format A tool definition created with `ellmer::tool()`.
#' @return One string. Each line of a text file is its number, a tab and the
#'   line. Each page of a PDF follows a line such as `--- page 3 of 12 ---`.
#'
#' @param path Path to the file to read.
#' @param start_line First line to read, counting from 1. Text files only.
#' @param max_lines Number of lines to read, at most 2,000. Text files only.
#' @param pages Optional PDF page selection, such as `"1,3-5"`. PDF files only.
#'
#' @details
#' Text that isn't valid UTF-8 is read as Latin-1, and the result says so. A
#' file with NUL bytes near its start is refused as not text.
#'
#' @examples
#' path <- tempfile(fileext = ".txt")
#' writeLines(letters, path)
#' cat(tool_read_file(path, start_line = 10, max_lines = 3))
#' unlink(path)
#'
#' @export
tool_read_file <- ellmer::tool(
  fun = function(path, start_line = NULL, max_lines = NULL, pages = NULL) {
    if (!file.exists(path)) {
      ellmer::tool_reject(paste("File not found:", path))
    }
    if (dir.exists(path)) {
      ellmer::tool_reject(paste("This is a directory, not a file:", path))
    }

    is_pdf <- tolower(tools::file_ext(path)) == "pdf"
    if (identical(pages, "")) {
      pages <- NULL
    }
    if (!is_pdf && !is.null(pages)) {
      ellmer::tool_reject(
        "The pages argument is only supported for PDF files."
      )
    }
    if (is_pdf && !(is.null(start_line) && is.null(max_lines))) {
      ellmer::tool_reject(
        "start_line and max_lines are for text files. Use pages for a PDF."
      )
    }

    tool_reject_on_error(
      if (is_pdf) {
        read_pdf_file(path, pages)
      } else {
        read_text_file(path, start_line, max_lines)
      },
      "Error reading file:"
    )
  },
  name = "read_file",
  description = paste(
    "Read a text file or the text of a PDF. Each line comes back as its",
    "number, a tab and the text. One call returns up to 2000 lines or 32",
    "KB; a note at the end says where to read on. In a long file, read only",
    "the part you need with start_line and max_lines. Can't read images,",
    "Office files or other binary files."
  ),
  arguments = list(
    path = ellmer::type_string("File to read"),
    start_line = ellmer::type_integer(
      "First line to read, counting from 1. Text files only.",
      required = FALSE
    ),
    max_lines = ellmer::type_integer(
      "Number of lines to read, at most 2000. Text files only.",
      required = FALSE
    ),
    pages = ellmer::type_string(
      "Pages to read, such as '1,3-5'. PDF files only.",
      required = FALSE
    )
  ),
  annotations = ellmer::tool_annotations(
    read_only_hint = TRUE,
    destructive_hint = FALSE
  )
)

# Write the same bytes on every system. On Windows, a text connection adds "\r"
# to each "\n". `cat(file = )` would also run a path that starts with "|".
write_text_as_sent <- function(text, path, append = FALSE) {
  con <- file(path, open = if (append) "ab" else "wb")
  on.exit(close(con), add = TRUE)
  writeLines(enc2utf8(text), con, sep = "", useBytes = TRUE)
}

#' Write content to a file
#'
#' @description
#' A tool that writes text to a file, creating the file and any missing parent
#' directories. A file that isn't appended to ends with a newline, which is
#' added if `content` has none.
#'
#' @format A tool definition created with `ellmer::tool()`.
#' @return A status message with the number of characters written.
#'
#' @param path Path to the file to write.
#' @param content Text to write.
#' @param append If `TRUE`, add to the end of the file instead of overwriting
#'   it.
#'
#' @examples
#' \dontrun{
#' agent <- Agent$new(
#'   chat = ellmer::chat("openai/gpt-6.2-sol"),
#'   tools = list(tool_write_file)
#' )
#' }
#'
#' @export
tool_write_file <- ellmer::tool(
  fun = function(path, content, append = FALSE) {
    tool_reject_on_error(
      {
        # Ensure directory exists
        dir <- dirname(path)
        if (!dir.exists(dir) && dir != ".") {
          dir.create(dir, recursive = TRUE)
        }

        # Most models end a file with a newline already.
        text <- if (append) content else paste0(sub("\n$", "", content), "\n")
        write_text_as_sent(text, path, append = append)

        paste("Successfully wrote", nchar(content), "characters to", path)
      },
      "Error writing file:"
    )
  },
  name = "write_file",
  description = paste(
    "Write text to a file, creating it and any missing directories. This",
    "replaces everything in an existing file; to change part of it, use an",
    "edit tool if you have one."
  ),
  arguments = list(
    path = ellmer::type_string("File to write"),
    content = ellmer::type_string(
      paste(
        "Full text of the file. A final newline is added if there is none,",
        "except with append."
      )
    ),
    append = ellmer::type_boolean(
      "Add content to the end of the file instead. Default false.",
      required = FALSE
    )
  ),
  annotations = ellmer::tool_annotations(
    read_only_hint = FALSE,
    destructive_hint = TRUE
  )
)

#' Edit file contents by replacing text
#'
#' @description
#' A tool that replaces exact text in an existing file. Unless `replace_all` is
#' `TRUE`, `old_text` must appear exactly once. Line endings and the rest of
#' the file are left as they were.
#'
#' @format A tool definition created with `ellmer::tool()`.
#' @return A status message with the number of replacements.
#'
#' @param path Path to the file to edit.
#' @param old_text Text to replace.
#' @param new_text Replacement text.
#' @param replace_all If `TRUE`, replace every occurrence of `old_text`.
#'
#' @examples
#' path <- tempfile(fileext = ".txt")
#' writeLines("alpha", path)
#' tool_edit_file(path, "alpha", "beta")
#' unlink(path)
#'
#' @export
tool_edit_file <- ellmer::tool(
  fun = function(path, old_text, new_text, replace_all = FALSE) {
    if (!file.exists(path)) {
      ellmer::tool_reject(paste("File not found:", path))
    }

    tool_reject_on_error(
      {
        updated <- replace_fixed_bytes(
          readBin(path, "raw", n = file.size(path)),
          old_text = old_text,
          new_text = new_text,
          replace_all = replace_all
        )
        writeBin(updated$bytes, path)

        paste(
          "Successfully edited",
          path,
          sprintf(
            "(%s replacement%s)",
            updated$replacements,
            if (updated$replacements == 1L) "" else "s"
          )
        )
      },
      "Error editing file:"
    )
  },
  name = "edit_file",
  description = paste(
    "Replace text in an existing file and leave the rest as it is. Fails if",
    "old_text isn't in the file, or is there more than once without",
    "replace_all; include neighboring lines to make it unique."
  ),
  arguments = list(
    path = ellmer::type_string("File to edit"),
    old_text = ellmer::type_string(
      paste(
        "Text to replace, exactly as in the file, with its indentation and",
        "without the line numbers that read_file adds"
      )
    ),
    new_text = ellmer::type_string("Replacement text"),
    replace_all = ellmer::type_boolean(
      "Replace every occurrence of old_text. Default false.",
      required = FALSE
    )
  ),
  annotations = ellmer::tool_annotations(
    read_only_hint = FALSE,
    destructive_hint = TRUE
  )
)

#' Apply multiple text edits to a file
#'
#' @description
#' A tool that applies several exact-text replacements to one file, in order.
#' Each edit follows the rules of [tool_edit_file]. If any edit fails, the file
#' is left unchanged.
#'
#' @format A tool definition created with `ellmer::tool()`.
#' @return A status message with the number of edits and replacements.
#'
#' @param path Path to the file to edit.
#' @param edits A list of edits. Each edit is a list with `old_text`,
#'   `new_text` and, optionally, `replace_all`.
#'
#' @examples
#' path <- tempfile(fileext = ".txt")
#' writeLines(c("alpha", "beta"), path)
#' tool_multi_edit(
#'   path,
#'   list(list(old_text = "alpha", new_text = "gamma"))
#' )
#' unlink(path)
#'
#' @export
tool_multi_edit <- ellmer::tool(
  fun = function(path, edits) {
    if (!file.exists(path)) {
      ellmer::tool_reject(paste("File not found:", path))
    }

    tool_reject_on_error(
      {
        operations <- parse_multi_edits(edits)
        bytes <- readBin(path, "raw", n = file.size(path))
        total_replacements <- 0L

        for (edit in operations) {
          result <- replace_fixed_bytes(
            bytes,
            old_text = edit$old_text,
            new_text = edit$new_text,
            replace_all = edit$replace_all
          )
          bytes <- result$bytes
          total_replacements <- total_replacements + result$replacements
        }

        writeBin(bytes, path)

        paste(
          "Successfully applied",
          length(operations),
          "edit(s) to",
          path,
          sprintf(
            "(%s total replacement%s)",
            total_replacements,
            if (total_replacements == 1L) "" else "s"
          )
        )
      },
      "Error applying edits:"
    )
  },
  name = "multi_edit",
  description = paste(
    "Make several replacements in one file, in order; each sees the result",
    "of those before it. If one fails, the file is left unchanged. Prefer",
    "this to several single edits of one file."
  ),
  arguments = list(
    path = ellmer::type_string("File to edit"),
    edits = ellmer::type_array(
      ellmer::type_object(
        old_text = ellmer::type_string(
          "Exact text to replace, without read_file's line numbers"
        ),
        new_text = ellmer::type_string("Replacement text"),
        replace_all = ellmer::type_boolean(
          "Replace every occurrence. Otherwise old_text must appear once.",
          required = FALSE
        )
      ),
      "Edits to apply, in order"
    )
  ),
  convert = FALSE,
  annotations = ellmer::tool_annotations(
    read_only_hint = FALSE,
    destructive_hint = TRUE
  )
)

#' List files in a directory
#'
#' @description
#' A tool that lists the files and directories in a directory, with sizes.
#' It shows up to 500 entries and says how many it left out.
#'
#' @format A tool definition created with `ellmer::tool()`.
#' @return A text listing of names and sizes in bytes.
#'
#' @param path Directory to list. Defaults to the working directory.
#' @param pattern Optional regular expression to filter file names.
#' @param recursive If `TRUE`, include subdirectories.
#' @param full_names If `TRUE`, show full paths.
#'
#' @examples
#' \dontrun{
#' agent <- Agent$new(
#'   chat = ellmer::chat("openai/gpt-6.2-sol"),
#'   tools = list(tool_list_files)
#' )
#' }
#'
#' @export
tool_list_files <- ellmer::tool(
  fun = function(
    path = ".",
    pattern = NULL,
    recursive = FALSE,
    full_names = FALSE
  ) {
    if (!dir.exists(path)) {
      ellmer::tool_reject(paste("Directory not found:", path))
    }

    tool_reject_on_error(
      {
        files <- list.files(
          path = path,
          pattern = pattern,
          recursive = recursive,
          full.names = full_names
        )

        if (length(files) == 0) {
          return("No files found")
        }

        listing_text(
          heading = paste("Directory:", path),
          label = "Files",
          entries = files,
          format = function(files) {
            info <- file.info(
              if (full_names) files else file.path(path, files)
            )
            sprintf(
              "%s %s %s",
              ifelse(info$isdir, "[DIR]", "     "),
              format(info$size, width = 10, justify = "right"),
              files
            )
          },
          narrow = "Set pattern, or list a subdirectory."
        )
      },
      "Error listing files:"
    )
  },
  name = "list_files",
  description = paste(
    "List a directory: each entry's size in bytes and name, with [DIR]",
    "before directories. Shows the first 500 entries and says how many were",
    "left out."
  ),
  arguments = list(
    path = ellmer::type_string(
      "Directory to list. Default is the working directory.",
      required = FALSE
    ),
    pattern = ellmer::type_string(
      "Show only names that match this regular expression, such as '[.]csv$'",
      required = FALSE
    ),
    recursive = ellmer::type_boolean(
      "List the files in all subdirectories too. Default false.",
      required = FALSE
    ),
    full_names = ellmer::type_boolean(
      "Show each path with the directory in front. Default false.",
      required = FALSE
    )
  ),
  annotations = ellmer::tool_annotations(
    read_only_hint = TRUE,
    destructive_hint = FALSE
  )
)

#' Find files using a glob pattern
#'
#' @description
#' A tool that finds files and directories matching a glob pattern such as
#' `"*.R"` or `"R/*.R"`. `*` and `?` don't match `/`; `**` matches across
#' directories, so `"R/**/*.R"` finds files in `R` and in every directory
#' under it. It shows up to 500 paths and says how many it left out. A
#' `.git` directory is left out unless `pattern` or `path` names it.
#'
#' @format A tool definition created with `ellmer::tool()`.
#' @return A text listing of matching paths, relative to `path`.
#'
#' @param pattern Glob pattern to match.
#' @param path Directory to search. Defaults to the working directory.
#' @param recursive If `TRUE` (the default), search subdirectories.
#'
#' @examples
#' directory <- tempfile()
#' dir.create(directory)
#' writeLines("example", file.path(directory, "example.txt"))
#' tool_glob_files("*.txt", directory)
#' unlink(directory, recursive = TRUE)
#'
#' @export
tool_glob_files <- ellmer::tool(
  fun = function(pattern = "*", path = ".", recursive = TRUE) {
    tool_reject_on_error(
      {
        matches <- glob_relative_paths(
          path = path,
          pattern = pattern,
          recursive = recursive
        )

        if (length(matches) == 0) {
          return(paste("No files matched pattern", shQuote(pattern)))
        }

        listing_text(
          heading = paste("Base path:", path),
          label = "Matches",
          entries = matches,
          narrow = "Use a narrower pattern or path."
        )
      },
      "Error globbing files:"
    )
  },
  name = "glob_files",
  description = paste(
    "Find files and directories by name when you don't know where they are.",
    "Returns the first 500 paths, relative to path, and says how many were",
    "left out."
  ),
  arguments = list(
    pattern = ellmer::type_string(
      paste(
        "Glob such as '*.R' (any directory) or 'src/**/*.py'.",
        "* stops at a slash; ** does not. .git is left out unless named."
      )
    ),
    path = ellmer::type_string(
      "Directory to search. Default is the working directory.",
      required = FALSE
    ),
    recursive = ellmer::type_boolean(
      "Search subdirectories. Default true.",
      required = FALSE
    )
  ),
  annotations = ellmer::tool_annotations(
    read_only_hint = TRUE,
    destructive_hint = FALSE
  )
)

#' Search file contents with grep-like matching
#'
#' @description
#' A tool that searches the lines of one file, or of the files under a
#' directory, with a Perl-compatible regular expression. Files with NUL bytes
#' near their start are skipped as not text, and so is a `.git` directory
#' unless `path` names it.
#'
#' @format A tool definition created with `ellmer::tool()`.
#' @return Matching lines formatted as `file:line: text`, and a note when the
#'   search stopped before the last match. Lines over 500 characters are cut
#'   to the part around the match.
#'
#' @param pattern Regular expression to search for.
#' @param path File or directory to search. Defaults to the working directory.
#' @param recursive If `TRUE` (the default), search subdirectories.
#' @param ignore_case If `TRUE`, ignore case.
#' @param max_matches Maximum number of matching lines to return. Defaults to
#'   100. One call returns at most 32 KB.
#'
#' @examples
#' directory <- tempfile()
#' dir.create(directory)
#' writeLines("needle", file.path(directory, "example.txt"))
#' tool_grep_files("needle", directory)
#' unlink(directory, recursive = TRUE)
#'
#' @export
tool_grep_files <- ellmer::tool(
  fun = function(
    pattern,
    path = ".",
    recursive = TRUE,
    ignore_case = FALSE,
    max_matches = 100
  ) {
    tool_reject_on_error(
      {
        max_matches <- tool_count(max_matches, "max_matches", 100L, max = 1e6)
        if (file.exists(path) && !dir.exists(path)) {
          base <- dirname(path)
          rel_paths <- basename(path)
        } else {
          rel_paths <- glob_relative_paths(
            path = path,
            pattern = if (isTRUE(recursive)) "**" else "*",
            recursive = recursive
          )
          base <- normalizePath(path, mustWork = TRUE)
        }

        if (length(rel_paths) == 0) {
          return("No files available to search")
        }

        hits <- character()
        for (rel_path in rel_paths) {
          full_path <- file.path(base, rel_path)
          if (isTRUE(file.info(full_path)$isdir)) {
            next
          }

          lines <- tryCatch(
            if (!is_binary_file(full_path)) {
              utf8_lines(readLines(full_path, warn = FALSE))
            },
            error = function(e) NULL
          )
          matched <- grep(
            pattern,
            lines,
            ignore.case = ignore_case,
            perl = TRUE
          )
          # One more than asked for shows that there are more.
          matched <- utils::head(matched, max_matches + 1L - length(hits))
          hits <- c(
            hits,
            vapply(
              matched,
              function(i) {
                line <- grep_line(lines[[i]], pattern, ignore_case)
                sprintf("%s:%d: %s", rel_path, i, line)
              },
              character(1)
            )
          )
          if (length(hits) > max_matches) {
            break
          }
        }

        if (length(hits) == 0) {
          return(paste("No matches found for pattern", shQuote(pattern)))
        }

        shown <- min(max_matches, fitting_lines(hits))
        paste(
          c(
            paste("Pattern:", pattern),
            paste("Matches:", shown),
            "",
            hits[seq_len(shown)],
            if (shown < length(hits)) {
              paste0(
                "[Stopped after ",
                shown,
                " matches; there are more. Narrow pattern or path",
                if (shown == max_matches) ", or raise max_matches",
                ".]"
              )
            }
          ),
          collapse = "\n"
        )
      },
      "Error searching files:"
    )
  },
  name = "grep_files",
  description = paste(
    "Search the text inside files. Returns each matching line as file:line:",
    "text, with file relative to path, and says when it stopped before the",
    "last match. Use it to find where something is defined or used, then",
    "read around that line. Skips binary files and .git."
  ),
  arguments = list(
    pattern = ellmer::type_string("Perl-compatible regular expression"),
    path = ellmer::type_string(
      "File or directory to search. Default is the working directory.",
      required = FALSE
    ),
    recursive = ellmer::type_boolean(
      "Search subdirectories. Default true.",
      required = FALSE
    ),
    ignore_case = ellmer::type_boolean(
      "Ignore case. Default false.",
      required = FALSE
    ),
    max_matches = ellmer::type_integer(
      "Most matching lines to return. Default 100.",
      required = FALSE
    )
  ),
  annotations = ellmer::tool_annotations(
    read_only_hint = TRUE,
    destructive_hint = FALSE
  )
)

#' Read a CSV file
#'
#' @description
#' A tool that reads a CSV file and summarises it: row and column counts,
#' column types and the first few rows.
#'
#' @format A tool definition created with `ellmer::tool()`.
#' @return The summary as one string.
#'
#' @param path Path to the CSV file.
#' @param n_max Maximum number of rows to read. Defaults to 1000.
#' @param show_head Number of rows to show. Defaults to 10.
#'
#' @examples
#' \dontrun{
#' agent <- Agent$new(
#'   chat = ellmer::chat("openai/gpt-6.2-sol"),
#'   tools = list(tool_read_csv)
#' )
#' }
#'
#' @export
tool_read_csv <- ellmer::tool(
  fun = function(path, n_max = 1000, show_head = 10) {
    if (!file.exists(path)) {
      ellmer::tool_reject(paste("File not found:", path))
    }

    tool_reject_on_error(
      {
        # Use readr if available, otherwise base R
        if (rlang::is_installed("readr")) {
          df <- readr::read_csv(path, n_max = n_max, show_col_types = FALSE)
        } else {
          df <- utils::read.csv(path, nrows = n_max, stringsAsFactors = FALSE)
        }

        first <- utils::head(df, show_head)
        # A tibble of more than 20 rows prints only 10 unless told otherwise.
        shown <- utils::capture.output(
          if (inherits(first, "tbl_df")) print(first, n = Inf) else print(first)
        )

        # Build summary
        summary_lines <- c(
          paste("File:", path),
          paste(
            "Rows:",
            nrow(df),
            if (n_max < Inf && nrow(df) == n_max) "(limited)" else ""
          ),
          paste("Columns:", ncol(df)),
          "",
          "Column types:",
          if (ncol(df) > 0L) {
            paste(
              " ",
              names(df),
              ":",
              vapply(df, function(x) class(x)[1L], character(1))
            )
          },
          "",
          paste("First", min(show_head, nrow(df)), "rows:"),
          shown
        )

        paste(summary_lines, collapse = "\n")
      },
      "Error reading CSV:"
    )
  },
  name = "read_csv",
  description = paste(
    "Summarize a CSV file: its row and column counts, column types and",
    "first rows. Use it to see what the data looks like before working with",
    "it. It doesn't return all the rows, and counts them only up to n_max."
  ),
  arguments = list(
    path = ellmer::type_string("CSV file to read"),
    n_max = ellmer::type_integer(
      "Most rows to read. Default 1000.",
      required = FALSE
    ),
    show_head = ellmer::type_integer(
      "Rows to show. Default 10.",
      required = FALSE
    )
  ),
  annotations = ellmer::tool_annotations(
    read_only_hint = TRUE,
    destructive_hint = FALSE
  )
)

# Deputy's own tools; see mark_native_tool().
tool_read_file <- mark_native_tool(tool_read_file)
tool_write_file <- mark_native_tool(tool_write_file)
tool_edit_file <- mark_native_tool(tool_edit_file)
tool_multi_edit <- mark_native_tool(tool_multi_edit)
tool_list_files <- mark_native_tool(tool_list_files)
tool_glob_files <- mark_native_tool(tool_glob_files)
tool_grep_files <- mark_native_tool(tool_grep_files)
tool_read_csv <- mark_native_tool(tool_read_csv)
