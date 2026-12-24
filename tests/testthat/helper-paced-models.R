# Real ellmer chats whose model requests take time without holding R.
#
# The runtime fixture server (helper-runtime-http.R) sends a reply whole, and
# curl holds R until a reply's first byte, so a slow fixture reply stops every
# timer while it waits. A live provider streams: once its headers are in, R
# is free while the model works, and a host's timers run. These chats get
# that by standing in for ellmer's streaming transport: each request is
# answered by its model's script after `delay` seconds of event-loop time,
# checking the stream controller as ellmer's own transport does between
# reads, so a stopped request ends at once.
#
# `scripts` is a named list of functions `function(body, n)` returning
# `list(delay = , reply = )`, `reply` a streamed fixture reply such as
# runtime_reply(); `body` is the request's JSON body and `n` the model's
# request count. paced_chat(name) is a chat for the script `name`. The
# returned log has one row per request: the model, its count, whether it asked
# for the answer a wrap-up leaves, and when it started and ended, in seconds
# since the helper was made.
local_paced_models <- function(scripts, .local_envir = parent.frame()) {
  log <- new.env(parent = emptyenv())
  log$origin <- run_clock()
  log$requests <- list()
  log$requests_of <- function(model) {
    Filter(function(request) identical(request$model, model), log$requests)
  }
  testthat::local_mocked_bindings(
    chat_perform_async_stream = coro::async_generator(function(
      provider,
      req,
      controller = NULL,
      otel_span = NULL,
      ...
    ) {
      model <- sub("^[a-z]+://[^/]+/([^/]+)/.*$", "\\1", req$url)
      body <- req$body$data
      n <- length(log$requests_of(model)) + 1L
      step <- scripts[[model]](body, n)
      index <- length(log$requests) + 1L
      log$requests[[index]] <- list(
        model = model,
        n = n,
        answer = asks_for_answer(body),
        started = run_clock() - log$origin,
        ended = NA_real_,
        cancelled = FALSE
      )
      due <- run_clock() + step$delay
      while (run_clock() < due && !isTRUE(controller$cancelled)) {
        await(promises::promise(function(resolve, reject) {
          later::later(function() resolve(NULL), 0.02)
        }))
      }
      log$requests[[index]]$ended <- run_clock() - log$origin
      log$requests[[index]]$cancelled <- isTRUE(controller$cancelled)
      if (!isTRUE(controller$cancelled)) {
        for (chunk in paced_reply_chunks(step$reply)) {
          yield(chunk)
        }
      }
    }),
    .package = "ellmer",
    .env = .local_envir
  )
  log
}

# Whether a request carries the instruction to answer now, as a wrap-up's does.
asks_for_answer <- function(body) {
  grepl(
    "Answer now with what you have gathered",
    jsonlite::toJSON(body$messages, auto_unbox = TRUE),
    fixed = TRUE
  )
}

paced_chat <- function(name) {
  ellmer::chat_openai_compatible(
    base_url = paste0("http://paced.invalid/", name),
    credentials = function() "fixture",
    model = "gpt-4o-mini",
    echo = "none"
  )
}

# A streamed fixture reply's events, parsed as ellmer's stream_parse() does.
paced_reply_chunks <- function(reply) {
  events <- strsplit(reply$body, "\n\n", fixed = TRUE)[[1]]
  events <- sub("^data: ", "", events)
  events <- events[nzchar(events) & events != "[DONE]"]
  lapply(events, jsonlite::parse_json)
}
