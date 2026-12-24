# Offline wire capture. A local server plays Claude (/v1/messages) and OpenAI
# (/v1/responses). It records each request body, signs each reasoning block it
# produces, and says which returned blocks would still match what came before
# them. The matching rule is the documented one, not the provider's code.
suppressMessages(pkgload::load_all(".", quiet = TRUE))
OUT <- file.path(dirname(tempdir()), "history-edits")
dir.create(OUT, showWarnings = FALSE)
Sys.setenv(ANTHROPIC_API_KEY = "fake", OPENAI_API_KEY = "fake")
options(cli.default_handler = function(...) NULL)

serve <- function(port, out) {
  `%||%` <- function(x, y) if (is.null(x)) y else x
  js <- function(x) as.character(jsonlite::toJSON(x, auto_unbox = TRUE, null = "null", digits = NA))
  counts <- new.env()
  ev <- function(name, x) paste0("event: ", name, "\ndata: ", js(x), "\n\n")
  empty <- structure(list(), names = character())
  handler <- function(req) {
    raw <- rawToChar(req$rook.input$read())
    path <- strsplit(sub("^/", "", req$PATH_INFO), "/")[[1]]
    sc <- path[[1]]
    if (grepl("count_tokens$|input_tokens$", req$PATH_INFO)) {
      return(list(status = 200L, headers = list("Content-Type" = "application/json"), body = sprintf('{"object":"response.input_tokens","input_tokens":%d}', as.integer(nchar(raw) / 4))))
    }
    n <- (counts[[sc]] %||% 0L) + 1L
    counts[[sc]] <- n
    dir.create(file.path(out, sc), showWarnings = FALSE, recursive = TRUE)
    writeLines(raw, file.path(out, sc, sprintf("req-%02d.json", n)))
    writeLines(req$HTTP_ANTHROPIC_BETA %||% "", file.path(out, sc, sprintf("req-%02d.beta", n)))
    body <- jsonlite::fromJSON(raw, simplifyVector = FALSE)
    steps <- jsonlite::fromJSON(file.path(out, paste0(sc, ".script.json")), simplifyVector = FALSE)
    step <- if (n <= length(steps)) steps[[n]] else list(text = paste("answer", n))
    structured <- !is.null(body$output_config$format) || !is.null(body$text$format)
    if (structured) step <- list(text = '{"answer":"yes"}')
    think <- if (isTRUE(step$blank)) "" else paste("thinking", n)
    if (grepl("messages$", req$PATH_INFO)) {
      blocks <- if (isTRUE(step$nothink)) list() else
        list(list(type = "thinking", thinking = think, signature = paste0("SIG-", n)))
      if (!is.null(step$tool)) {
        blocks <- c(blocks, list(list(type = "tool_use", id = paste0("toolu_", n), name = step$tool, input = if (length(step$input)) step$input else empty)))
      } else blocks <- c(blocks, list(list(type = "text", text = step$text)))
      stop <- if (is.null(step$tool)) "end_turn" else "tool_use"
      usage <- list(input_tokens = as.integer(nchar(raw) / 4), output_tokens = 20L)
      if (!isTRUE(body$stream)) {
        return(list(status = 200L, headers = list("Content-Type" = "application/json"),
          body = js(list(id = paste0("m", n), type = "message", role = "assistant", model = body$model, content = blocks, stop_reason = stop, usage = usage))))
      }
      txt <- ev("message_start", list(type = "message_start", message = list(id = paste0("m", n), type = "message", role = "assistant", model = body$model, content = list(), stop_reason = NULL, usage = usage)))
      for (i in seq_along(blocks)) {
        b <- blocks[[i]]; ix <- i - 1L
        d <- function(delta) ev("content_block_delta", list(type = "content_block_delta", index = ix, delta = delta))
        if (b$type == "thinking") {
          txt <- paste0(txt, ev("content_block_start", list(type = "content_block_start", index = ix, content_block = list(type = "thinking", thinking = "", signature = ""))),
            if (nzchar(b$thinking)) d(list(type = "thinking_delta", thinking = b$thinking)), d(list(type = "signature_delta", signature = b$signature)))
        } else if (b$type == "text") {
          txt <- paste0(txt, ev("content_block_start", list(type = "content_block_start", index = ix, content_block = list(type = "text", text = ""))), d(list(type = "text_delta", text = b$text)))
        } else {
          txt <- paste0(txt, ev("content_block_start", list(type = "content_block_start", index = ix, content_block = list(type = "tool_use", id = b$id, name = b$name, input = empty))), d(list(type = "input_json_delta", partial_json = js(b$input))))
        }
        txt <- paste0(txt, ev("content_block_stop", list(type = "content_block_stop", index = ix)))
      }
      txt <- paste0(txt, ev("message_delta", list(type = "message_delta", delta = list(stop_reason = stop, stop_sequence = NULL), usage = list(output_tokens = 20L))), ev("message_stop", list(type = "message_stop")))
      return(list(status = 200L, headers = list("Content-Type" = "text/event-stream"), body = txt))
    }
    items <- if (isTRUE(step$nothink)) list() else
      list(list(type = "reasoning", id = paste0("rs_", n), summary = list(list(type = "summary_text", text = think)), encrypted_content = paste0("SIG-", n)))
    if (!is.null(step$tool)) {
      items <- c(items, list(list(type = "function_call", id = paste0("fc_", n), call_id = paste0("call_", n), name = step$tool, arguments = js(if (length(step$input)) step$input else empty), status = "completed")))
    } else items <- c(items, list(list(type = "message", id = paste0("msg_", n), role = "assistant", status = "completed", content = list(list(type = "output_text", text = step$text, annotations = list())))))
    resp <- list(id = paste0("resp_", n), object = "response", status = "completed", model = body$model, output = items,
      usage = list(input_tokens = as.integer(nchar(raw) / 4), input_tokens_details = list(cached_tokens = 0L), output_tokens = 20L, total_tokens = 120L))
    if (!isTRUE(body$stream)) return(list(status = 200L, headers = list("Content-Type" = "application/json"), body = js(resp)))
    list(status = 200L, headers = list("Content-Type" = "text/event-stream"),
      body = paste0(if (is.null(step$tool)) ev("response.output_text.delta", list(type = "response.output_text.delta", delta = step$text)), ev("response.completed", list(type = "response.completed", response = resp))))
  }
  srv <- httpuv::startServer("127.0.0.1", port, list(call = function(req) tryCatch(handler(req), error = function(e) list(status = 500L, headers = list("Content-Type" = "text/plain"), body = conditionMessage(e)))))
  on.exit(srv$stop())
  repeat httpuv::service(100)
}
environment(serve) <- globalenv()
PORT <- httpuv::randomPort()
server <- callr::r_bg(serve, list(port = PORT, out = OUT), supervise = TRUE)
Sys.sleep(1.5)

script <- function(sc, steps) {
  unlink(file.path(OUT, sc), recursive = TRUE)
  writeLines(as.character(jsonlite::toJSON(steps, auto_unbox = TRUE)), file.path(OUT, paste0(sc, ".script.json")))
}
tl <- function(name, ...) list(tool = name, input = list(...))
tx <- function(text = "ok") list(text = text)
chat_for <- function(which, sc, system_prompt = "Base prompt.", ...) {
  base <- sprintf("http://127.0.0.1:%d/%s/v1", PORT, sc)
  if (which == "claude") {
    ellmer::chat_anthropic(model = "claude-opus-5-6", base_url = base, echo = "none", system_prompt = system_prompt, ...)
  } else {
    ellmer::chat_openai(model = "gpt-6.2-sol", base_url = base, echo = "none", system_prompt = system_prompt, ...)
  }
}
strip <- function(x) { if (is.list(x)) { x$cache_control <- NULL; lapply(x, strip) } else x }
canon <- function(x) as.character(jsonlite::toJSON(x, auto_unbox = TRUE, null = "null"))

# Split one request into system, tools and an ordered list of history items,
# with the reasoning blocks named by their signature.
parts <- function(body) {
  body <- strip(body)
  if (!is.null(body$messages)) {
    items <- list()
    for (m in body$messages) for (b in m$content) items <- c(items, list(list(role = m$role, block = b)))
    sig <- vapply(items, function(i) if (identical(i$block$type, "thinking")) i$block$signature else NA_character_, "")
    list(system = canon(body$system), tools = canon(body$tools), format = canon(body$output_config$format), items = vapply(items, canon, ""), sig = sig)
  } else {
    sys <- Filter(function(i) identical(i$role, "system") || identical(i$role, "developer"), body$input)
    items <- Filter(function(i) !(identical(i$role, "system") || identical(i$role, "developer")), body$input)
    sig <- vapply(items, function(i) if (identical(i$type, "reasoning")) i$encrypted_content else NA_character_, "")
    list(system = canon(sys), tools = canon(body$tools), format = canon(body$text$format), items = vapply(items, canon, ""), sig = sig)
  }
}
toolnames <- function(body) vapply(body$tools %||% list(), function(t) t$name %||% t$type, "")
reqs <- function(sc) lapply(sort(list.files(file.path(OUT, sc), "json$", full.names = TRUE)), jsonlite::fromJSON, simplifyVector = FALSE)

# For every reasoning block sent in request k: SIG-n was produced in reply to
# request n, so its recorded prefix is request n as sent.
report <- function(sc) {
  rs <- reqs(sc); ps <- lapply(rs, parts)
  cat("\n##", sc, "\n")
  for (k in seq_along(rs)) {
    p <- ps[[k]]
    cat(sprintf("req %d: tools=[%s] format=%s items=%d\n", k, paste(toolnames(rs[[k]]), collapse = ","), if (p$format %in% c("{}", "null", "[]")) "no" else "yes", length(p$items)))
    prev <- NA
    for (i in which(!is.na(p$sig))) {
      n <- as.integer(sub("SIG-", "", p$sig[[i]]))
      o <- ps[[n]]
      before <- p$items[seq_len(i - 1L)][is.na(p$sig[seq_len(i - 1L)])]
      orig <- o$items[is.na(o$sig)]
      why <- c(if (!identical(p$system, o$system)) "system", if (!identical(p$tools, o$tools)) "tools",
        if (!identical(p$format, o$format)) "format(param)", if (!identical(before, orig)) "history")
      # Unbroken run: previous reasoning block sent must be the previous one
      # that existed when this block was produced.
      osig <- o$sig[!is.na(o$sig)]
      oprev <- if (length(osig)) utils::tail(osig, 1) else NA
      if (!is.na(prev) && !identical(prev, oprev)) why <- c(why, "gap")
      cat(sprintf("   %s from req %d: %s\n", p$sig[[i]], n, if (length(why)) paste("MISMATCH:", paste(why, collapse = "+")) else "ok"))
      prev <- p$sig[[i]]
    }
    if (all(is.na(p$sig)) && k > 1) cat("   (no reasoning sent)\n")
  }
  invisible(rs)
}
safely <- function(label, expr) tryCatch(expr, error = function(e) cat("\n##", label, "ERROR:", conditionMessage(e), "\n"))
echo_tool <- function(name = "look", value = "small result") ellmer::tool(function(q = "a") value, name = name, description = paste("Tool", name), arguments = list(q = ellmer::type_string("q", required = FALSE)), annotations = ellmer::tool_annotations(read_only_hint = TRUE, destructive_hint = FALSE, open_world_hint = FALSE))
