KEY_VARS <- c(
  anthropic = "ANTHROPIC_API_KEY",
  openai = "OPENAI_API_KEY",
  gemini = "GEMINI_API_KEY"
)

# Every process starts here. R may have loaded keys from .Renviron; the harness
# uses only the key files it was given.
forget_keys <- function() {
  Sys.unsetenv(c(
    KEY_VARS,
    "GOOGLE_API_KEY",
    "ANTHROPIC_AUTH_TOKEN",
    "ANTHROPIC_BASE_URL",
    "OPENAI_BASE_URL"
  ))
}

# The first line that isn't blank, as `key` or `NAME=key`. Errors name the file
# and never its contents.
read_key <- function(path) {
  lines <- tryCatch(
    suppressWarnings(readLines(path, warn = FALSE)),
    error = function(e) stop("Can't read the key file ", path, call. = FALSE)
  )
  key <- trimws(lines)
  key <- key[nzchar(key)][1]
  key <- gsub("^[\"']|[\"']$", "", sub("^(export +)?[A-Z_]+ *= *", "", key))
  if (is.na(key) || nchar(key) < 16 || grepl("[^!-~]", key)) {
    stop(
      "The key file ",
      path,
      " doesn't hold a key on its first line",
      call. = FALSE
    )
  }
  key
}

# Returns a function that removes the keys from text: the whole key, and any
# eight characters in a row from it.
key_scrubber <- function(keys) {
  pieces <- unique(unlist(lapply(unname(keys), function(key) {
    starts <- seq_len(max(1, nchar(key) - 7))
    c(key, substring(key, starts, starts + 7))
  })))
  function(text) {
    for (piece in pieces) {
      text <- gsub(piece, "[key]", text, fixed = TRUE, useBytes = TRUE)
    }
    Encoding(text) <- "UTF-8"
    text
  }
}

# For text that is saved or printed. Also removes what looks like a key, which
# covers a key the provider has partly masked, and account identifiers.
tidy_message <- function(text, scrub = identity, width = 300) {
  text <- scrub(paste(text, collapse = " "))
  text <- gsub("[^[:space:]()\"',;]*\\*{3,}[^[:space:]()\"',;]*", "[key]", text)
  text <- gsub("(sk-|AIza|AQ\\.)[-A-Za-z0-9_*.\u2026]{4,}", "[key]", text)
  text <- gsub(
    "\\b(org|proj|user|req|wrkspc)[-_][A-Za-z0-9]{6,}",
    "[\\1 id]",
    text
  )
  text <- gsub("projects?/[A-Za-z0-9-]+", "[project]", text)
  text <- gsub("[[:alnum:]._%+-]+@[[:alnum:].-]+\\.[a-z]{2,}", "[email]", text)
  text <- trimws(gsub("[[:space:]]+", " ", text))
  if (nchar(text) > width) paste0(substr(text, 1, width - 3), "...") else text
}
