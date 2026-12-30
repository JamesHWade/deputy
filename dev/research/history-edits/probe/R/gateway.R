# The one process that holds the keys and talks to the providers.
#
# deputy, ellmer and the hand-built requests all send to this local server. It
# passes each request on with its body unchanged, and:
#   - swaps the placeholder key for the real one, and scrubs replies on the way
#     back, so no other process ever holds a key;
#   - refuses a request that could take the total past the limit;
#   - keeps every request and reply, which is the evidence the rules read;
#   - answers a request from an earlier recording when a probe asks for it, so
#     deputy can repeat a recorded conversation without paying for it again;
#   - can stop at a request and only keep its body, so a hand-built request can
#     start from exactly what deputy would have sent.
#
# Addresses are /<token>/<lane>/<provider>/..., where a lane is one
# conversation. The token keeps other programs on this machine out.

UPSTREAM <- c(
  anthropic = "https://api.anthropic.com/v1/messages",
  openai = "https://api.openai.com/v1/responses",
  gemini = "https://generativelanguage.googleapis.com/v1beta/interactions"
)
# Requests the providers turned away before doing any work. ellmer retries the
# same ones.
BUSY <- c(429, 503, 529)

start_ledger <- function(max_usd) {
  list2env(
    list(
      max = max_usd,
      spent = 0,
      held = 0,
      calls = 0,
      refused = 0,
      guess = 0,
      bound = 0
    )
  )
}
hold <- function(ledger, amount) {
  if (ledger$spent + ledger$held + amount > ledger$max) {
    ledger$refused <- ledger$refused + 1
    return(FALSE)
  }
  ledger$held <- ledger$held + amount
  TRUE
}
settle <- function(ledger, held, cost) {
  ledger$held <- max(0, ledger$held - held)
  ledger$spent <- ledger$spent + cost
}

gateway <- function(token, keys, upstream, max_usd, dry_run = FALSE, wait = 5) {
  scrub <- key_scrubber(keys)
  ledger <- start_ledger(max_usd)
  lanes <- new.env()

  answer <- function(status, body, type = "application/json") {
    list(
      status = as.integer(status),
      headers = list("Content-Type" = type),
      body = body
    )
  }
  problem <- function(status, type, message) {
    answer(
      status,
      to_json(list(
        type = "error",
        error = list(type = type, code = type, message = message)
      ))
    )
  }

  send <- function(provider, body, headers, streamed) {
    request <- httr2::request(upstream[[provider]])
    if (provider == "gemini" && streamed) {
      request <- httr2::req_url_query(request, alt = "sse")
    }
    request <- httr2::req_headers(request, !!!headers)
    key <- keys[[provider]]
    request <- switch(
      provider,
      anthropic = httr2::req_headers_redacted(request, `x-api-key` = key),
      openai = httr2::req_headers_redacted(
        request,
        Authorization = paste("Bearer", key)
      ),
      gemini = httr2::req_headers_redacted(request, `x-goog-api-key` = key)
    )
    request <- httr2::req_body_raw(request, body, type = "application/json")
    request <- httr2::req_error(request, is_error = function(resp) FALSE)
    request <- httr2::req_timeout(request, 300)
    # A redirect would carry the key to another address.
    request <- httr2::req_options(request, followlocation = FALSE)
    attempt <- function(n) {
      promises::then(httr2::req_perform_promise(request), function(resp) {
        if (n < 3 && httr2::resp_status(resp) %in% BUSY) {
          pause <- suppressWarnings(as.numeric(httr2::resp_header(
            resp,
            "retry-after",
            ""
          )))
          pause <- if (is.na(pause)) wait * n else min(pause, 6 * wait)
          return(promises::then(
            promises::promise(function(resolve, reject) {
              later::later(function() resolve(TRUE), pause)
            }),
            function(value) attempt(n + 1)
          ))
        }
        resp
      })
    }
    attempt(1)
  }

  model_call <- function(req, lane_name, provider) {
    lane <- lanes[[lane_name]]
    if (is.null(lane) || lane$provider != provider) {
      return(problem(404, "harness", "This conversation wasn't registered."))
    }
    raw <- req$rook.input$read()
    text <- rawToChar(raw)
    Encoding(text) <- "UTF-8"
    body <- from_json(text)
    n <- length(lane$exchanges) + 1
    exchange <- list(
      lane = lane_name,
      n = n,
      live = FALSE,
      provider = provider,
      body = body,
      cost = 0
    )
    keep <- function(reply) {
      exchange$reply <<- reply
      lane <- lanes[[lane_name]]
      lane$exchanges[[n]] <- exchange
      assign(lane_name, lane, envir = lanes)
    }
    stopped <- function(type, message, status = 409) {
      keep(list(
        status = 0,
        ok = FALSE,
        error = list(type = type, code = "", message = message)
      ))
      problem(status, type, message)
    }

    if (n <= length(lane$replay)) {
      from <- lane$replay[[n]]
      source <- lanes[[from$lane]]$exchanges[[from$n]]
      if (!same_history(provider, body, source$body)) {
        return(stopped(
          "harness_diverged",
          "deputy didn't repeat the recorded request."
        ))
      }
      keep(source$reply)
      return(answer(source$raw$status, source$raw$body, source$raw$type))
    }

    if (isTRUE(lane$capture) && n == length(lane$replay) + 1) {
      return(stopped(
        "harness_captured",
        "Kept the request without sending it."
      ))
    }

    if (
      is.null(PRICES[[body$model]]) ||
        is.null(output_cap(body)) ||
        length(raw) > MAX_BODY_BYTES
    ) {
      return(stopped(
        "harness_unpriced",
        "The harness can't bound the cost of this request."
      ))
    }
    bound <- cost_bound(body, length(raw))
    if (!hold(ledger, bound)) {
      return(stopped(
        "harness_limit",
        "This call could pass the cost limit.",
        402
      ))
    }
    exchange$live <- TRUE
    ledger$calls <- ledger$calls + 1
    ledger$bound <- ledger$bound + bound
    ledger$guess <- ledger$guess +
      cost_guess(body, length(raw), length(history(provider, body)$marks))
    headers <- Filter(
      nzchar,
      list(
        `anthropic-version` = req$HTTP_ANTHROPIC_VERSION %||% "",
        `anthropic-beta` = req$HTTP_ANTHROPIC_BETA %||% "",
        `x-probe` = if (dry_run) lane$probe else "",
        `x-lane` = if (dry_run) lane_name else ""
      )
    )
    # A request with no reply, or an error, reports no usage. No provider says
    # whether those are billed, so the ledger counts the input of a refused
    # request, and everything for one that was cut off.
    refused <- cost_bound(body, length(raw)) -
      output_cap(body) * PRICES[[body$model]][["output"]] / 1e6
    promises::then(
      send(provider, raw, headers, isTRUE(body$stream)),
      function(resp) {
        type <- httr2::resp_content_type(resp)
        if (is.na(type)) {
          type <- "application/json"
        }
        out <- if (httr2::resp_has_body(resp)) {
          rawToChar(httr2::resp_body_raw(resp))
        } else {
          ""
        }
        Encoding(out) <- "UTF-8"
        out <- scrub(out)
        reply <- read_reply(provider, httr2::resp_status(resp), out)
        if (!reply$ok) {
          reply$error$message <- tidy_message(reply$error$message, scrub)
        }
        cost <- if (reply$ok) {
          cost_reported(body$model, reply$usage)
        } else if (reply$status == 200) {
          bound
        } else {
          refused
        }
        settle(ledger, bound, cost)
        exchange$cost <<- cost
        exchange$raw <<- list(
          status = httr2::resp_status(resp),
          body = out,
          type = type
        )
        keep(reply)
        answer(httr2::resp_status(resp), out, type)
      },
      function(error) {
        settle(ledger, bound, bound)
        exchange$cost <<- bound
        stopped("no_reply", tidy_message(conditionMessage(error), scrub), 502)
      }
    )
  }

  control <- function(req, what, lane_name) {
    give <- function(x) {
      answer(200, serialize(x, NULL), "application/octet-stream")
    }
    if (what == "open") {
      spec <- unserialize(req$rook.input$read())
      assign(lane_name, c(spec, list(exchanges = list())), envir = lanes)
      give(TRUE)
    } else if (what == "exchanges") {
      give(lapply(lanes[[lane_name]]$exchanges, function(x) {
        x[names(x) != "raw"]
      }))
    } else {
      give(as.list(ledger))
    }
  }

  list(
    ledger = ledger,
    call = function(req) {
      path <- strsplit(sub("^/+", "", req$PATH_INFO), "/+")[[1]]
      if (length(path) < 3 || !identical(path[[1]], token)) {
        return(problem(404, "harness", "Not found."))
      }
      tryCatch(
        if (path[[2]] == "control") {
          control(req, path[[3]], if (length(path) > 3) path[[4]])
        } else if (
          grepl("(count_tokens|input_tokens|countTokens)$", req$PATH_INFO)
        ) {
          # Counting tokens isn't what the probes test. Answer it here.
          size <- as.integer(length(req$rook.input$read()) / 4)
          answer(200, to_json(list(input_tokens = size, totalTokens = size)))
        } else if (
          grepl("/(messages|responses|interactions)$", req$PATH_INFO)
        ) {
          model_call(req, path[[2]], path[[3]])
        } else {
          problem(404, "harness", "The harness doesn't use this address.")
        },
        error = function(e) {
          problem(500, "harness", tidy_message(conditionMessage(e), scrub))
        }
      )
    }
  )
}

# Runs in its own process. Reads the keys itself, so no other process sees them.
gateway_process <- function(
  code,
  port,
  token,
  key_files,
  upstream,
  max_usd,
  dry_run
) {
  for (file in list.files(code, "[.]R$", full.names = TRUE)) {
    source(file)
  }
  forget_keys()
  for (provider in names(key_files)) {
    do.call(
      Sys.setenv,
      stats::setNames(
        list(read_key(key_files[[provider]])),
        KEY_VARS[[provider]]
      )
    )
  }
  keys <- lapply(KEY_VARS[names(key_files)], Sys.getenv)
  server <- httpuv::startServer(
    "127.0.0.1",
    port,
    list(
      call = gateway(
        token,
        keys,
        upstream,
        max_usd,
        dry_run,
        wait = if (dry_run) 0.1 else 5
      )$call
    )
  )
  on.exit(server$stop())
  repeat {
    later::run_now(1)
  }
}
