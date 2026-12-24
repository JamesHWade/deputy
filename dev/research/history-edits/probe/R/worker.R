# Runs the probes for one provider, one call at a time, in its own process.
# deputy comes from the checkout and ellmer from the installed release.

HISTORY_CAP <- 4000
PROBE_CAP <- 1024
MODELS <- list(
  anthropic = "claude-opus-5-6",
  openai = "gpt-6.2-sol",
  gemini = "gemini-4-neon"
)
BINDING_BETA <- "thinking-binding-controls-2026-08-01"

SYSTEM <- "You help in a parts warehouse. Answer in one short sentence."
ASK_TOOL <- paste(
  "Work out which part number I mean: it has two digits, it is a multiple of 7,",
  "it leaves remainder 3 when divided by 5, and its digits add up to 10.",
  "Then call `lookup` once with that number and tell me the count."
)
ASK_THINK <- paste(
  "Don't use a tool for this one. I pack 41 parts in boxes of 5 and boxes of 8,",
  "every box full and no part left over. How many boxes do I need?"
)
ASK_MORE <- "And if I first set aside 9 of the 41 parts, how many boxes of 8 do the rest fill?"
SUMMARY <- "The user asked for the count of part 28. The lookup said 41 in stock."
# A 64 by 64 square of plain red.
RED <- "iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAIAAAAlC+aJAAAAT0lEQVR42u3PQQkAAAgEsAtx/ZMZxgi+hcEKLNO+FgEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQGBywKqxUDxqh7TUQAAAABJRU5ErkJggg=="

make_tool <- function(name, description, value, argument = TRUE) {
  hints <- ellmer::tool_annotations(
    read_only_hint = TRUE,
    destructive_hint = FALSE,
    open_world_hint = FALSE
  )
  if (argument) {
    ellmer::tool(
      function(part = 0) value,
      name = name,
      description = description,
      arguments = list(part = ellmer::type_integer("A part number.")),
      annotations = hints
    )
  } else {
    ellmer::tool(
      function() value,
      name = name,
      description = description,
      annotations = hints
    )
  }
}
lookup_tool <- function(value = "Part 28: 41 in stock.") {
  make_tool("lookup", "Look up how many of a part are in stock.", value)
}
reorder_tool <- function() {
  make_tool("reorder", "Order more of a part.", "Ordered.")
}
# `value` is a list of the provider's own content blocks. ellmer sends it as it is.
blocks_tool <- function(name, description, block) {
  make_tool(
    name,
    description,
    ellmer::ContentToolResult(value = list(block)),
    argument = FALSE
  )
}
picture_tool <- function(provider) {
  url <- paste0("data:image/png;base64,", RED)
  blocks_tool(
    "picture",
    "Get the picture on the box label.",
    switch(
      provider,
      anthropic = list(
        type = "image",
        source = list(type = "base64", media_type = "image/png", data = RED)
      ),
      openai = list(type = "input_image", image_url = url),
      gemini = list(type = "image", mime_type = "image/png", data = RED)
    )
  )
}
notes_tool <- function() {
  blocks_tool(
    "notes",
    "Get the shelf notes.",
    list(
      type = "search_result",
      source = "notes://1",
      title = "Shelf notes",
      content = list(list(
        type = "text",
        text = "Part 28 is on shelf 9. Shelf 9 is dry, and part 28 rusts."
      )),
      citations = list(enabled = TRUE)
    )
  )
}

# Conversations recorded once and repeated by the probes that edit them.
# `requests` is how many calls the prompts should take. `need` are the replies
# that must hold signed reasoning, or the probes have nothing to test.
# `limit` stops the run after that many requests.
RECORDINGS <- list(
  "claude-base" = list(
    chat = list(display = "summarized"),
    tools = "lookup",
    prompts = c(ASK_TOOL, ASK_THINK),
    requests = 3,
    need = c(1, 3)
  ),
  # Claude takes one thinking setting for a whole tool round, so a probe that
  # sends `drop_block` inside a round needs a round that began with it.
  "claude-open" = list(
    chat = list(display = "summarized", binding = "drop_block"),
    tools = "lookup",
    prompts = ASK_TOOL,
    requests = 1,
    need = 1,
    limit = 1
  ),
  "claude-default" = list(
    chat = list(),
    tools = "lookup",
    prompts = c(ASK_TOOL, ASK_THINK),
    requests = 3,
    need = c(1, 3),
    probe = "C3"
  ),
  "claude-cited" = list(
    chat = list(display = "summarized", binding = "drop_block"),
    tools = "notes",
    prompts = "Call `notes`, then say which shelf holds part 28 and why. Cite the notes.",
    requests = 2,
    need = integer()
  ),
  "haiku-base" = list(
    chat = list(model = "claude-haiku-5-5", display = "summarized"),
    tools = "lookup",
    prompts = ASK_TOOL,
    requests = 2,
    need = 1
  ),
  "openai-base" = list(
    chat = list(effort = "medium"),
    tools = "lookup",
    prompts = c(ASK_TOOL, ASK_THINK),
    requests = 3,
    need = c(1, 3)
  ),
  "openai-plain" = list(
    chat = list(),
    tools = character(),
    prompts = c(ASK_THINK, "Do the same for 59 parts."),
    requests = 2,
    need = 2
  ),
  "gemini-base" = list(
    chat = list(effort = "medium"),
    tools = "lookup",
    prompts = c(ASK_TOOL, ASK_THINK),
    requests = 3,
    need = integer()
  )
)

# Everything a probe uses to talk to the gateway and to drive deputy.
probe_context <- function(provider, address) {
  seen <- list()
  recorded <- new.env()

  control <- function(what, lane, data = NULL) {
    request <- httr2::request(paste(address, "control", what, lane, sep = "/"))
    if (!is.null(data)) {
      request <- httr2::req_body_raw(
        request,
        serialize(data, NULL),
        type = "application/octet-stream"
      )
    }
    unserialize(httr2::resp_body_raw(httr2::req_perform(request)))
  }
  # `replay` are recorded exchanges to answer from. With `capture`, the first
  # request after them is kept and not sent.
  open_lane <- function(lane, probe, replay = list(), capture = FALSE) {
    replay <- lapply(replay, function(x) x[c("lane", "n")])
    control(
      "open",
      lane,
      list(
        provider = provider,
        probe = probe,
        replay = replay,
        capture = capture
      )
    )
    lane
  }
  exchanges <- function(lane) {
    out <- control("exchanges", lane)
    seen <<- c(Filter(function(x) x$lane != lane, seen), out)
    out
  }

  chat <- function(
    lane,
    cap,
    model = MODELS[[provider]],
    display = NULL,
    binding = NULL,
    effort = NULL,
    tool_choice = NULL
  ) {
    url <- paste(address, lane, provider, sep = "/")
    held <- function() "held-by-the-gateway"
    if (provider == "anthropic") {
      thinking <- NULL
      if (!is.null(display) || !is.null(binding)) {
        thinking <- list(type = "adaptive")
        thinking$display <- display
        if (!is.null(binding)) {
          thinking$block_binding <- list(prefix_mismatch_behavior = binding)
        }
      }
      args <- list(output_config = list(effort = effort %||% "high"))
      args$thinking <- thinking
      args$tool_choice <- tool_choice
      ellmer::chat_anthropic(
        SYSTEM,
        params = ellmer::params(max_tokens = cap),
        model = model,
        api_args = args,
        base_url = paste0(url, "/v1"),
        beta_headers = BINDING_BETA,
        credentials = held,
        echo = "none"
      )
    } else if (provider == "openai") {
      args <- list()
      args$tool_choice <- tool_choice
      params <- if (is.null(effort)) {
        ellmer::params(max_tokens = cap)
      } else {
        ellmer::params(max_tokens = cap, reasoning_effort = effort)
      }
      ellmer::chat_openai(
        SYSTEM,
        base_url = paste0(url, "/v1"),
        credentials = held,
        model = model,
        params = params,
        api_args = args,
        echo = "none"
      )
    } else {
      args <- list()
      if (!is.null(tool_choice)) {
        args$generation_config <- list(tool_choice = tool_choice)
      }
      ellmer::chat_google_gemini(
        SYSTEM,
        base_url = paste0(url, "/v1beta/"),
        credentials = held,
        model = model,
        params = ellmer::params(
          max_tokens = cap,
          reasoning_effort = effort %||% "medium"
        ),
        api_args = args,
        echo = "none"
      )
    }
  }

  tool_set <- function(names) {
    lapply(names, function(name) {
      switch(name, lookup = lookup_tool(), notes = notes_tool())
    })
  }

  new_agent <- function(
    lane,
    chat_args = list(),
    tools = list(),
    cap = PROBE_CAP,
    result_bytes = 65536
  ) {
    deputy::Agent$new(
      chat = do.call(chat, c(list(lane = lane, cap = cap), chat_args)),
      tools = tools,
      # No compaction except the one a probe asks for.
      context_policy = deputy::ContextPolicy(
        max_tokens = NULL,
        max_tool_result_bytes = result_bytes,
        offload_dir = tempfile("results-")
      )
    )
  }

  # Errors are expected here. The rules read what went over the wire.
  ask <- function(agent, prompt, limit = 10, wrap_up = FALSE) {
    limits <- deputy::UsageLimits(
      max_requests = limit,
      on_exceed = if (wrap_up) "wrap_up" else "stop"
    )
    tryCatch(
      suppressMessages(suppressWarnings(agent$run_sync(
        prompt,
        usage_limits = limits
      ))),
      error = identity
    )
  }

  finished <- function(x) {
    x$reply$ok &&
      x$reply$stop %in%
        c("end_turn", "tool_use", "completed", "requires_action")
  }

  # ellmer sends a Claude block back only if its text isn't empty, so a chat that
  # asked for summaries needs one.
  usable <- function(x, chat) {
    if (is.null(chat$display)) {
      length(x$reply$signatures) > 0
    } else {
      any(x$reply$visible)
    }
  }

  # Record a conversation, up to three times until its replies hold the signed
  # reasoning the probes need. A refusal or a provider problem ends it at once.
  record <- function(name) {
    if (!is.null(recorded[[name]])) {
      return(recorded[[name]])
    }
    spec <- RECORDINGS[[name]]
    for (try in 1:3) {
      lane <- open_lane(sprintf("record-%s-%d", name, try), spec$probe %||% "")
      agent <- new_agent(lane, spec$chat, tool_set(spec$tools), HISTORY_CAP)
      for (prompt in spec$prompts) {
        ask(agent, prompt, spec$limit %||% 10)
        got <- exchanges(lane)
        if (!all(vapply(got, function(x) x$reply$ok, NA))) break
      }
      why <- NULL
      for (x in got) {
        why <- why %||%
          trouble(x) %||%
          if (!x$reply$ok) {
            paste("the recording was refused:", describe_error(x))
          }
      }
      final <- !is.null(why)
      if (
        is.null(why) &&
          (length(got) != spec$requests || !all(vapply(got, finished, NA)))
      ) {
        why <- "the recording didn't follow the script"
      }
      if (is.null(why) && !all(vapply(got[spec$need], usable, NA, spec$chat))) {
        why <- "the recording holds no signed reasoning where the probe needs it"
      }
      if (is.null(why) || final) break
    }
    dirty <- any(lengths(lapply(got, function(x) x$reply$report)) > 0)
    recorded[[name]] <- list(
      name = name,
      spec = spec,
      exchanges = got,
      why = why,
      dirty = if (dirty) {
        "blocks were already dropped before the edit, so the edit can't be told apart"
      }
    )
    recorded[[name]]
  }

  # A new agent that has been through a recording. The gateway answers the
  # recorded requests, so this costs nothing and deputy's own code runs.
  resume <- function(
    recording,
    lane,
    probe,
    ...,
    cap = PROBE_CAP,
    capture = FALSE
  ) {
    spec <- recording$spec
    open_lane(lane, probe, recording$exchanges, capture)
    agent <- new_agent(
      lane,
      utils::modifyList(spec$chat, list(...)),
      tool_set(spec$tools),
      cap
    )
    for (prompt in spec$prompts) {
      ask(agent, prompt)
    }
    agent
  }

  # Send a hand-built body, with the headers ellmer sends.
  raw <- function(lane, body) {
    path <- if (provider == "anthropic") "/v1/messages" else "/v1/responses"
    request <- httr2::request(paste0(
      paste(address, lane, provider, sep = "/"),
      path
    ))
    if (provider == "anthropic") {
      request <- httr2::req_headers(
        request,
        `anthropic-version` = "2023-06-01",
        `anthropic-beta` = BINDING_BETA
      )
    }
    request <- httr2::req_body_raw(
      request,
      to_json(body),
      type = "application/json"
    )
    httr2::req_perform(httr2::req_error(request, is_error = function(resp) {
      FALSE
    }))
    invisible()
  }

  list(
    provider = provider,
    open_lane = open_lane,
    exchanges = exchanges,
    chat = chat,
    new_agent = new_agent,
    ask = ask,
    record = record,
    resume = resume,
    raw = raw,
    seen = function() seen
  )
}

# What is saved about one request.
evidence <- function(provider, x, origins) {
  reply <- x$reply
  stale <- if (provider != "gemini") {
    blocks <- tryCatch(
      stale_blocks(provider, x$body, origins),
      error = function(e) NULL
    )
    if (!is.null(blocks) && nrow(blocks)) blocks
  }
  list(
    conversation = x$lane,
    request = x$n,
    status = reply$status,
    error = if (!reply$ok) reply$error[c("type", "message")],
    input_transformations = if (isTRUE(reply$has_report)) reply$report,
    reasoning_context = reply$reasoning_context,
    usage = reply$usage,
    cost_usd = signif(x$cost, 3),
    reply = if (reply$ok) {
      list(
        kinds = as.list(reply$kinds),
        signed_blocks = length(reply$signatures),
        stop = reply$stop
      )
    },
    blocks_sent = stale,
    sent = outline(provider, x$body)
  )
}

worker_process <- function(code, root, provider, ids, address, out) {
  for (file in list.files(code, "[.]R$", full.names = TRUE)) {
    source(file)
  }
  forget_keys()
  options(
    ellmer_max_tries = 1,
    ellmer_timeout_s = 1200,
    cli.default_handler = function(...) NULL
  )
  suppressMessages(pkgload::load_all(
    root,
    quiet = TRUE,
    helpers = FALSE,
    export_all = FALSE
  ))
  context <- probe_context(provider, address)
  results <- list()
  # Requests already saved with an earlier probe, such as a shared recording.
  saved <- character()
  name_of <- function(x) paste(x$lane, x$n)
  for (id in ids) {
    probe <- PROBES[[id]]
    outcome <- tryCatch(
      probe$run(context),
      error = function(e) {
        unclear(paste("the harness failed:", tidy_message(conditionMessage(e))))
      }
    )
    used <- Filter(function(x) x$live && !name_of(x) %in% saved, context$seen())
    saved <- c(saved, vapply(used, name_of, ""))
    results[[id]] <- c(
      list(id = id, provider = provider),
      probe[c("question", "expected", "source")],
      list(
        verdict = outcome$verdict,
        got = outcome$got,
        means = switch(
          outcome$verdict,
          "as documented" = probe$yes,
          "not as documented" = probe$no,
          ""
        ),
        evidence = lapply(used, function(x) {
          evidence(provider, x, context$seen())
        })
      )
    )
    saveRDS(results, paste0(out, ".part"))
    file.rename(paste0(out, ".part"), out)
    cat(sprintf("%-4s %s: %s\n", id, outcome$verdict, outcome$got))
  }
  invisible(TRUE)
}
