# Show the text that changed, from bodies already captured by main.R/more.R/extra.R.
OUT <- file.path(dirname(tempdir()), "history-edits")
rd <- function(sc, n) jsonlite::fromJSON(file.path(OUT, sc, sprintf("req-%02d.json", n)), simplifyVector = FALSE)
sys <- function(b) if (!is.null(b$system)) b$system[[1]]$text else b$input[[1]]$content[[1]]$text
j <- function(x) as.character(jsonlite::toJSON(x, auto_unbox = TRUE, null = "null"))
tn <- function(b) paste(vapply(b$tools, function(t) t$name, ""), collapse = ",")
for (w in c("claude", "openai")) {
  cat("=====", w, "\n")
  cat("OpenAI system item role:", if (w == "openai") rd("openai-none", 1)$input[[1]]$role else "-", " top-level instructions:", is.null(rd(paste0(w, "-none"), 1)$instructions), "\n")
  cat("compact system before:", encodeString(sys(rd(paste0(w, "-compact"), 3))), "\n  after:", encodeString(sys(rd(paste0(w, "-compact"), 4))), "\n")
  cat("skill system after:", encodeString(sys(rd(paste0(w, "-skill"), 3))), " tools:", tn(rd(paste0(w, "-skill"), 2)), "->", tn(rd(paste0(w, "-skill"), 3)), "\n")
  cat("hook system after:", encodeString(sys(rd(paste0(w, "-hook-PreToolUse"), 2))), "\n")
  a <- rd(paste0(w, "-micro"), 3); b <- rd(paste0(w, "-micro"), 4)
  res <- function(x) { l <- if (w == "claude") unlist(lapply(x$messages, `[[`, "content"), recursive = FALSE) else x$input; Filter(function(i) i$type %in% c("tool_result", "function_call_output"), l)[[1]] }
  cat("micro result before:", j(res(a)), "\n  after:", j(res(b)), "\n")
  b <- rd(paste0(w, "-wrap"), 3); l <- if (w == "claude") b$messages else b$input
  cat("wrap answer request: tools present:", !is.null(b$tools) && length(b$tools) > 0, " last item:", substr(j(l[[length(l)]]), 1, 900), "\n")
  a <- rd(paste0(w, "-wrap-big"), 2); b <- rd(paste0(w, "-wrap-big"), 3)
  cat("wrap-big first result chars: preview", nchar(j(res(a))), " full", nchar(j(res(b))), " after the run", nchar(j(res(rd(paste0(w, "-wrap-big"), 4)))), "\n")
}
