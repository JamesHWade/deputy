# Model dispatch governance. ellmer owns provider IO and transport retries.

# Exported ellmer functions that take a Chat's provider, turns and tools and
# then make the requests and run the tools themselves. The ones that call the
# Chat's own `$chat()` or `$stream_async()`, such as `live_console()`, work
# with an Agent.
ellmer_batch_helpers <- c(
  "parallel_chat",
  "parallel_chat_text",
  "parallel_chat_structured",
  "batch_chat",
  "batch_chat_text",
  "batch_chat_structured",
  "batch_chat_completed"
)

# All of them ask the Chat for its provider before they send anything. Refuse
# when the call in progress was given this Agent. An Agent used further down,
# such as by a tool of the Chat it was given, isn't affected.
refuse_ellmer_batch_helper <- function(agent) {
  exported <- intersect(ellmer_batch_helpers, getNamespaceExports("ellmer"))
  helpers <- lapply(exported, getExportedValue, ns = "ellmer")
  for (frame in seq_len(sys.nframe())) {
    called <- vapply(helpers, identical, logical(1), sys.function(frame))
    if (!any(called)) {
      next
    }
    env <- sys.frame(frame)
    # The argument can be what is being evaluated now, which is an error to
    # read: then the Agent isn't the argument, but was used to make it.
    chat <- tryCatch(env$chat, error = function(error) NULL)
    if (!identical(chat, agent)) {
      next
    }
    name <- exported[called][[1L]]
    abort_deputy(
      c(
        "{.fn ellmer::{name}} can't use an {.cls Agent}.",
        "x" = paste(
          "It works outside the agent, so the agent's permissions, hooks and",
          "usage limits wouldn't apply."
        ),
        "i" = paste(
          "Use one agent per prompt with {.code $run_async()}, or",
          "{.code $parallel_delegate()} on a {.cls LeadAgent}."
        ),
        "i" = paste(
          "If you don't need the agent's permissions, pass a separate ellmer",
          "Chat."
        )
      ),
      class = "unsupported_helper",
      call = env
    )
  }
  invisible(NULL)
}

normalize_fallback_chats <- function(
  chats,
  primary,
  argument = "fallback_chats"
) {
  if (!is.list(chats)) {
    abort_deputy("{.arg {argument}} must be a list of Chats")
  }
  for (chat in chats) {
    validate_chat(chat)
    if (inherits(chat, "Agent") || identical(chat, primary)) {
      abort_deputy("Fallback templates must be independent ellmer Chats")
    }
    if (length(chat$get_turns()) || length(chat$get_tools())) {
      abort_deputy(
        "Fallback templates must have no conversation turns or tools"
      )
    }
  }
  # The caller can keep and change their templates without changing our policy.
  lapply(chats, clone_governed_chat)
}

# Keep only Deputy-owned registrations here. Public removal functions let us
# clone an active Chat without copying callbacks that close over its Agent.
# Existing caller callbacks remain registered and are cloned by ellmer.
install_request_callbacks <- function(agent) {
  private <- agent$.__enclos_env__$private
  chat <- private$.chat
  if (!is.function(chat$on_request_start)) {
    return(invisible(NULL))
  }
  callbacks <- list(
    on_request_start = function(turns) {
      request_start_async(agent, private, turns)
    },
    on_request_end = function(turn) end_model_request(agent, turn)
  )
  attr(chat, "deputy_request_callbacks") <- lapply(
    names(callbacks),
    function(name) {
      list(
        name = name,
        callback = callbacks[[name]],
        remove = chat[[name]](callbacks[[name]])
      )
    }
  )
  chat$conversation_id <- trace_conversation_id(private)
  invisible(NULL)
}

request_start_async <- function(agent, private, turns) {
  on_error <- function(error) {
    retain_pending_tool_results(agent, turns)
    rlang::cnd_signal(error)
  }
  run_after_hooks <- function() {
    state <- private$current_run_state
    pending <- utils::tail(turns, 1L)[[1L]]
    # A round's results go on with what hooks said about its calls.
    # A message that follows a stopped round holds both already.
    from_hooks <- private$.hook_context
    unsent_context <- function() {
      Filter(
        function(text) !hook_context_sent(text, list(pending)),
        waiting_hook_context(agent)
      )
    }
    context <- if (!is.null(state) && has_tool_results(pending)) {
      unsent_context()
    }
    start_request <- function(ignored = NULL) {
      if (length(context)) {
        hand_over_hook_context(agent, pending@contents)
      }
      begin_model_request(agent, pending@contents)
    }
    after_compaction <- function(compacted) {
      # A hook may have repeated what the removed turns said.
      if (!is.null(compacted) && has_tool_results(pending)) {
        private$.hook_context <- from_hooks
        context <<- unsent_context()
      }
      start_request()
    }
    # All tool results have settled; ellmer has not stored or dispatched
    # the pending user turn yet. Count its contents without appending it.
    # Compaction rewrites the turns the model is working from, so inside a run
    # it waits for the next run unless the context has passed the policy's
    # in-run ceiling. A run waiting to wrap up stops at this request, so there
    # is nothing to compact for. A request that follows a round's results with
    # hook context was prepared with them.
    prepared <- isTRUE(state$hook_context_prepared)
    if (prepared) {
      state$hook_context_prepared <- FALSE
    }
    if (
      !prepared &&
        state$task_requests > 0L &&
        !isTRUE(state$wrap_up_active) &&
        is.null(state$wrap_up_pending)
    ) {
      compacted <- private$maybe_auto_compact(
        messages = c(pending@contents, context),
        mid_run = TRUE
      )
      if (promises::is.promising(compacted)) {
        return(promises::then(compacted, after_compaction))
      }
    }
    start_request()
  }
  tryCatch(
    {
      # PostToolUse promises are waited for here because ellmer does not wait
      # for the tool-result callback. A stop a hook promised takes effect in
      # begin_model_request().
      held <- private$take_held_hooks()
      if (length(held)) {
        promises::then(
          promises::promise_all(.list = held),
          function(ignored) run_after_hooks()
        ) |>
          promises::catch(on_error)
      } else {
        res <- run_after_hooks()
        if (promises::is.promising(res)) {
          promises::catch(res, on_error)
        } else {
          promises::promise_resolve(res)
        }
      }
    },
    error = function(error) {
      retain_pending_tool_results(agent, turns)
      promises::promise_reject(error)
    }
  )
}

has_tool_results <- function(turn) {
  inherits(turn, "ellmer::UserTurn") &&
    any(vapply(
      turn@contents,
      inherits,
      logical(1),
      what = "ellmer::ContentToolResult"
    ))
}

has_tool_requests <- function(turn) {
  inherits(turn, "ellmer::AssistantTurn") &&
    any(vapply(
      turn@contents,
      inherits,
      logical(1),
      what = "ellmer::ContentToolRequest"
    ))
}

retain_pending_tool_results <- function(agent, request_turns) {
  pending <- utils::tail(request_turns, 1L)[[1L]]
  if (!has_tool_results(pending)) {
    return(invisible(NULL))
  }
  private <- agent$.__enclos_env__$private
  chat <- private$.chat
  current <- chat$get_turns()
  previous <- utils::head(request_turns, -1L)
  # The calls the run refused are kept marked as not run.
  pending@contents <- lapply(
    pending@contents,
    mark_not_run_result,
    state = private$current_run_state
  )
  # Compaction keeps the reply these results answer, though it may take
  # Claude's thinking out of it. If a host deliberately replaced that
  # conversation while we awaited, do not append orphaned tool results.
  last_reply <- function(turns) {
    remove_signed_thinking(utils::tail(turns, 1L))$turns
  }
  if (
    length(current) &&
      length(previous) &&
      identical(last_reply(current), last_reply(previous))
  ) {
    chat$set_turns(c(current, list(pending)))
  }
  invisible(NULL)
}

remove_request_callbacks <- function(chat) {
  callbacks <- attr(chat, "deputy_request_callbacks", exact = TRUE)
  for (callback in callbacks) {
    callback$remove()
  }
  attr(chat, "deputy_request_callbacks") <- NULL
  invisible(callbacks)
}

clone_governed_chat <- function(chat) {
  callbacks <- remove_request_callbacks(chat)
  on.exit(
    {
      if (length(callbacks)) {
        attr(chat, "deputy_request_callbacks") <- lapply(
          callbacks,
          function(callback) {
            callback$remove <- chat[[callback$name]](callback$callback)
            callback
          }
        )
      }
    },
    add = TRUE
  )
  args <- names(formals(chat$clone))
  cloned <- if (any(c("deep", "...") %in% args)) {
    chat$clone(deep = TRUE)
  } else {
    chat$clone()
  }
  if (identical(cloned, chat)) {
    abort_deputy("Chat cloning must return an independent instance")
  }
  cloned
}

# Stops a run that may not make its next model request. `pending` holds the
# contents of the user turn the request adds, which ellmer has yet to store.
check_model_request <- function(agent, pending = list()) {
  private <- agent$.__enclos_env__$private
  state <- private$current_run_state
  if (isTRUE(state$wrap_up_active)) {
    # A request the limit leaves for an answer; it is not checked against the
    # limit that allowed it. Checked now that any pending hooks have settled.
    if (!limit_wrap_up_may_ask(agent, state, pending)) {
      cli_abort(
        "The governed run has stopped",
        class = c("deputy_run_stopped", "deputy_error")
      )
    }
  } else {
    status <- limit_status_before_request(
      agent,
      state,
      private$limit_status(
        require_followup = TRUE,
        limits = state$limits,
        time = TRUE
      )
    )
    if (!is.null(status)) {
      private$mark_usage_limit(status)
    }
  }
  # Checked when the run started too; a fallback Chat is new here.
  if (!check_model_price(agent, private$.chat)) {
    cli_abort(
      "The governed run has stopped",
      class = c("deputy_run_stopped", "deputy_error")
    )
  }
  invisible(NULL)
}

# Whether the next request goes without the tools of its conversation: ellmer
# sends none with an output type, and a wrap-up takes them from its last request.
request_leaves_out_tools <- function(chat, state, type) {
  length(state$wrap_up_saved$tools) > 0L ||
    (!is.null(type) && length(chat$get_tools()) > 0L)
}

# Claude refuses thinking it signed while it had other tools, so none goes with
# such a request. Its reply is signed without them, so return_thinking() drops
# that reply's.
set_thinking_aside <- function(agent, state, type) {
  private <- agent$.__enclos_env__$private
  chat <- private$.chat
  provider <- tryCatch(chat$get_provider(), error = function(error) NULL)
  if (signs_thinking(provider) && request_leaves_out_tools(chat, state, type)) {
    private$.conversation_state$set_thinking_aside(chat)
  }
  invisible(NULL)
}

return_thinking <- function(agent) {
  private <- agent$.__enclos_env__$private
  private$.conversation_state$return_thinking(private$.chat)
}

# `type` is the output type the request asks for, if any.
begin_model_request <- function(agent, pending = list(), type = NULL) {
  private <- agent$.__enclos_env__$private
  state <- private$current_run_state
  if (is.null(state)) {
    return(invisible(NULL))
  }
  # The round before this request has its results stored; only the next
  # round's can be left behind (retain_settled_tool_results()).
  state$settled_results <- NULL
  check_model_request(agent, pending)
  if (isTRUE(state$wrap_up_active)) {
    limit_wrap_up_ask(agent, state)
  }
  private$current_outer_requests <- private$current_outer_requests + 1L
  state$request_number <- state$request_number + 1L
  state$task_requests <- state$task_requests + 1L
  state$request_turns_before <- length(private$.chat$get_turns())
  state$request_open <- TRUE
  state$request_provider_calls <- list()
  state$model_failure <- NULL
  private$record_run_event(private$agent_event(
    "request_start",
    request_number = state$request_number,
    fallback_index = state$fallback_index,
    provider = agent$provider()$name,
    model = agent$get_model()
  ))
  set_thinking_aside(agent, state, type %||% state$stream_type)
  invisible(NULL)
}

end_model_request <- function(agent, turn) {
  private <- agent$.__enclos_env__$private
  state <- private$current_run_state
  if (is.null(state)) {
    return(invisible(NULL))
  }
  state$response_seen <- TRUE
  record_charges_left_out(agent, state, private$.chat, turn)
  settle_hook_context(agent)
  # ellmer ends a request that was stopped part way with the partial turn:
  # an answer cut off is not the answer, and the run hands back instead. Nor
  # is a turn that asks for more tools.
  if (
    isTRUE(state$wrap_up_active) &&
      !inherits(turn, "ellmer::AssistantPartialTurn") &&
      !has_tool_requests(turn)
  ) {
    state$wrap_up_answered <- TRUE
  }
  record_provider_tool_calls(agent, list(turn))
  private$record_run_event(private$agent_event(
    "request_end",
    request_number = state$request_number,
    provider = agent$provider()$name,
    model = agent$get_model(),
    outcome = "response"
  ))
  # ellmer awaits this callback's promise, so the next request waits for it.
  fired <- fire_post_model_request(agent, state)
  if (!asks_for_withdrawn_tools(turn)) {
    return(fired)
  }
  # ellmer runs a response's tool calls whatever its finish reason, once this
  # callback returns. The error keeps it from doing so, and the run ends on
  # the response (governed_run_stream()).
  withdraw <- function(ignored) {
    state$response_withdrawn <- TRUE
    cli_abort(
      "The provider withdrew the response",
      class = c("deputy_response_withdrawn", "deputy_error")
    )
  }
  if (promises::is.promising(fired)) {
    return(promises::then(fired, withdraw))
  }
  withdraw()
}

asks_for_withdrawn_tools <- function(turn) {
  isTRUE(turn_finish_reason(turn) %in% withdrawn_finish_reasons) &&
    any(vapply(
      turn@contents,
      inherits,
      logical(1),
      what = "ellmer::ContentToolRequest"
    ))
}

# PostModelRequest, with the run's usage so far. Every model request of a run
# ends here: the task's, a structured request's and a compaction summary's.
# Returns a promise when a callback returned one, for the run to wait on.
fire_post_model_request <- function(agent, state) {
  private <- agent$.__enclos_env__$private
  fired <- private$fire_hook(
    "PostModelRequest",
    context = private$hook_context(
      usage = private$current_run_usage(),
      usage_limits = private$current_usage_limits,
      request_number = state$request_number,
      run_id = state$active_run_id
    )
  )
  if (promises::is.promising(fired)) {
    return(promises::then(fired, function(value) invisible(NULL)))
  }
  invisible(NULL)
}

record_model_failure <- function(agent, condition, structured = FALSE) {
  # Callback code can make HTTP requests too. In ordinary streams ellmer
  # records an AssistantPartialTurn after start callbacks and before IO, then
  # finalizes it before end callbacks. Require that public dispatch evidence.
  private <- agent$.__enclos_env__$private
  state <- private$current_run_state
  state$model_failure <- NULL
  if (!inherits(condition, c("httr2_failure", "httr2_http"))) {
    return(invisible(FALSE))
  }
  if (isTRUE(private$current_stream_controller$cancelled)) {
    return(invisible(FALSE))
  }
  turns <- private$.chat$get_turns()
  turn <- if (length(turns) > state$request_turns_before) {
    utils::tail(turns, 1L)[[1]]
  }
  partial <- inherits(turn, "ellmer::AssistantPartialTurn")
  # Structured value requests bypass request callbacks in ellmer 0.5.0 and
  # append their turn only after a response. A completed turn rules out IO
  # failure here too; preserve any subsequent application error as run_error.
  if ((!structured && !partial) || (structured && !is.null(turn) && !partial)) {
    return(invisible(FALSE))
  }
  state$model_failure <- condition
  private$record_run_event(private$agent_event(
    "request_error",
    request_number = private$current_run_state$request_number,
    provider = agent$provider()$name,
    model = agent$get_model(),
    condition = condition
  ))
  invisible(TRUE)
}

# Only transport failures known to be transient qualify. Authentication,
# validation, callbacks, and arbitrary application errors are terminal.
unbilled_fallback_http_error <- function(condition) {
  any(vapply(
    c(408L, 429L, 500L, 502L, 503L, 504L),
    function(status) {
      inherits(condition, paste0("httr2_http_", status))
    },
    logical(1)
  ))
}

fallback_transport_error <- function(condition) {
  inherits(condition, "httr2_failure") ||
    unbilled_fallback_http_error(condition)
}

# Usage for a failed attempt before fallback. A request the provider refused
# outright (408/429/5xx before any output) was not billed, so its missing cost
# counts as zero while still counting the request and keeping any earlier
# external usage intact. A dropped connection may have been billed, so its cost
# stays unknown.
fallback_attempt_usage <- function(private, condition) {
  usage <- private$current_run_usage()
  if (!unbilled_fallback_http_error(condition)) {
    return(usage)
  }
  baseline <- private$current_usage_baseline %||% AgentUsage()
  apply_model_price(private$.chat, private$.prices, baseline$requests)
  current <- agent_usage_snapshot(private$.chat)
  requests <- as.integer(max(
    current$requests - baseline$requests,
    private$current_outer_requests
  ))
  attempt <- agent_usage_difference(
    current,
    baseline,
    tool_calls = run_tool_calls(private),
    requests = requests
  )
  current_costs <- attr(current, "provider_cost_records", exact = TRUE)
  baseline_costs <- attr(baseline, "provider_cost_records", exact = TRUE)
  unbilled_only <- FALSE
  if (
    is.na(attempt$cost_usd) &&
      requests >= 1L &&
      !is.null(current_costs) &&
      !is.null(baseline_costs) &&
      length(current_costs) >= length(baseline_costs)
  ) {
    added_costs <- if (length(current_costs) > length(baseline_costs)) {
      current_costs[(length(baseline_costs) + 1L):length(current_costs)]
    } else {
      numeric()
    }
    cost_summary <- provider_cost_summary(
      data.frame(cost = added_costs),
      expected_records = requests
    )
    last_missing <- length(added_costs) < requests ||
      (length(added_costs) == requests &&
        (is.na(added_costs[[requests]]) || !is.finite(added_costs[[requests]])))
    unbilled_only <- identical(cost_summary$missing, 1L) && isTRUE(last_missing)
  }
  if (isTRUE(unbilled_only)) {
    attempt <- AgentUsage(
      requests = attempt$requests,
      tool_calls = attempt$tool_calls,
      input_tokens = attempt$input_tokens,
      output_tokens = attempt$output_tokens,
      cached_tokens = attempt$cached_tokens,
      cost_usd = attempt$known_cost_usd,
      known_cost_usd = attempt$known_cost_usd
    )
  }
  agent_usage_add(
    attempt,
    private$current_external_usage %||% AgentUsage()
  )
}

# Chats that send the same kind of request. ellmer gives a provider with more
# than one API, such as Posit, a class for each.
same_provider_api <- function(from, to) {
  from <- from$get_provider()
  to <- to$get_provider()
  identical(from@name, to@name) && identical(class(from), class(to))
}

# A fallback may use the same API through another gateway or account. Only
# look up credentials when the history contains reasoning and the URLs match.
shares_reasoning <- function(from, to) {
  if (!same_provider_api(from, to)) {
    return(FALSE)
  }
  from <- from$get_provider()
  to <- to$get_provider()
  if (
    !is_nonempty_string(from@base_url) || !identical(from@base_url, to@base_url)
  ) {
    return(FALSE)
  }
  # A function that signs a request doesn't tell us which account it uses.
  credentials <- provider_credentials(from)
  known <- is_nonempty_string(credentials) ||
    (is.list(credentials) && length(credentials) > 0L)
  known && identical(credentials, provider_credentials(to))
}

provider_credentials <- function(provider) {
  tryCatch(
    if (is.function(provider@credentials)) {
      provider@credentials()
    } else {
      provider@credentials
    },
    error = function(e) NULL
  )
}

# The web tools ellmer has for each provider that runs its own, as ellmer makes
# them when no argument is set.
default_web_tools <- function() {
  google <- list(
    web_search = ellmer::google_tool_web_search(),
    web_fetch = ellmer::google_tool_web_fetch()
  )
  list(
    "Anthropic" = list(
      web_search = ellmer::claude_tool_web_search(),
      web_fetch = ellmer::claude_tool_web_fetch()
    ),
    "Google/Gemini" = google,
    "Google/Vertex" = google,
    "OpenAI" = list(web_search = ellmer::openai_tool_web_search())
  )
}

# Gemini before version 3, and any model on Vertex, refuses a request that has
# both kinds of tools.
refuses_mixed_tools <- function(chat) {
  switch(
    get_provider_name(chat),
    "Google/Gemini" = grepl("^gemini-[12]([^0-9]|$)", chat$get_model()),
    "Google/Vertex" = TRUE,
    FALSE
  )
}

# The tools a fallback Chat can use. A provider-run tool is written for one
# provider, and another rejects the whole request over it. A web tool with no
# settings of its own is replaced by the new provider's. One with settings,
# such as allowed domains, is left out: providers don't share those settings,
# and a search without them could reach more than the host allowed.
fallback_tools <- function(tools, from, to) {
  native <- vapply(tools, inherits, logical(1), what = "ellmer::ToolBuiltIn")
  if (!any(native) || same_provider_api(from, to)) {
    return(list(tools = tools, left_out = character()))
  }
  defaults <- default_web_tools()
  available <- if (!refuses_mixed_tools(to) || all(native)) {
    defaults[[get_provider_name(to)]]
  }
  adapted <- lapply(tools, function(tool) {
    if (!inherits(tool, "ellmer::ToolBuiltIn")) {
      return(tool)
    }
    id <- normalize_native_tool_id(tool@name)
    unchanged <- any(vapply(
      defaults,
      function(own) {
        !is.null(own[[id]]) && identical(own[[id]]@json, tool@json)
      },
      logical(1)
    ))
    if (unchanged) available[[id]]
  })
  left_out <- vapply(adapted, is.null, logical(1))
  list(
    tools = adapted[!left_out],
    left_out = vapply(
      unname(tools[left_out]),
      function(tool) tool@name,
      character(1)
    )
  )
}

# Moves the run to its next fallback Chat. Returns the messages to send there,
# or NULL when there is none to move to.
try_chat_fallback <- function(agent, condition, messages) {
  private <- agent$.__enclos_env__$private
  state <- private$current_run_state
  if (
    isTRUE(private$should_stop) ||
      isTRUE(state$response_seen) ||
      private$current_tool_calls > 0L ||
      isTRUE(private$.approval_resume$executed) ||
      !identical(state$model_failure, condition) ||
      !fallback_transport_error(condition) ||
      state$fallback_index >= length(private$.fallback_chats)
  ) {
    return(NULL)
  }

  # Even content recorded upstream but not yet yielded locks out fallback.
  turns <- private$.chat$get_turns()
  added <- utils::tail(
    turns,
    max(0L, length(turns) - length(state$dispatch_turns))
  )
  if (
    any(vapply(
      added,
      function(turn) {
        inherits(turn, "ellmer::AssistantTurn") &&
          (!inherits(turn, "ellmer::AssistantPartialTurn") ||
            length(turn@contents) > 0L)
      },
      logical(1)
    ))
  ) {
    return(NULL)
  }

  usage <- fallback_attempt_usage(private, condition)
  status <- usage_limit_status(usage, state$limits, require_followup = TRUE)
  if (!is.null(status)) {
    private$mark_usage_limit(status)
    return(NULL)
  }
  selected <- state$fallback_index + 1L
  replacement <- clone_governed_chat(private$.fallback_chats[[selected]])
  private$.conversation_state$set_prompt(
    replacement,
    private$.chat$get_system_prompt()
  )
  # ellmer itself leaves out the searches another provider ran.
  turns <- state$dispatch_turns
  kept <- seq_along(turns)
  if (
    turns_have_thinking(turns) && !shares_reasoning(private$.chat, replacement)
  ) {
    turns <- portable_turns(turns)
    kept <- attr(turns, "kept")
    attr(turns, "kept") <- NULL
  }
  files_left_out <- lost_uploads(
    c(turns, messages),
    private$.chat,
    replacement
  )
  if (!is.null(files_left_out)) {
    turns <- replace_uploads(turns)
    messages <- replace_uploads(messages)
    # A wrap-up asked for before the first answer sends these.
    state$run_messages <- replace_uploads(state$run_messages)
  }
  retained_lost <- !is.null(lost_uploads(
    private$.conversation_state$retained_turns(),
    private$.chat,
    replacement
  ))
  replacement$set_turns(turns)
  # Adapt the current registry again to retain the same authority and working
  # directory. The replacement never imports executable tools from a template.
  adapted <- fallback_tools(
    private$.chat$get_tools(),
    private$.chat,
    replacement
  )
  replacement$set_tools(lapply(adapted$tools, private$adapt_tool))
  remove_request_callbacks(private$.chat)
  unmark_chat_owner(private$.chat, agent)
  mark_chat_owner(replacement, agent)
  private$.fallback_settings <- c(
    list(chat_request_settings(private$.chat)),
    private$.fallback_settings
  )
  private$.chat <- replacement
  dropped <- length(state$dispatch_turns) - length(turns)
  state$dispatch_turns <- turns
  if (dropped > 0L) {
    follow_kept_turns(private, kept)
    # A fallback happens before the run's first reply, so every turn here was
    # there when the run began.
    state$turns_before <- max(0L, state$turns_before - dropped)
    state$transcript_turns_before <- max(
      0L,
      state$transcript_turns_before - dropped
    )
  }
  if (retained_lost) {
    private$.conversation_state$replace_retained_uploads()
  }
  replacement$on_tool_request(private$handle_tool_request)
  replacement$on_tool_result(private$handle_tool_result)
  rebind_tool_observers(agent)
  private$current_external_usage <- usage
  private$current_outer_requests <- 0L
  private$current_usage_baseline <- agent_usage_snapshot(replacement)
  state$fallback_index <- selected
  private$.fallback_position <- selected
  private$mark_usage_stale()
  install_request_callbacks(agent)
  private$record_run_event(private$agent_event(
    "fallback",
    fallback_index = selected,
    provider = agent$provider()$name,
    model = agent$get_model(),
    condition = condition,
    usage = usage,
    tools_left_out = adapted$left_out,
    files_left_out = files_left_out
  ))
  if (length(adapted$left_out)) {
    cli_warn(
      c(
        "The agent continues without {.val {adapted$left_out}} on its fallback chat.",
        "x" = "The first provider runs {cli::qty(adapted$left_out)}{?this tool/these tools}, and Deputy can't move {?it/them} to {agent$provider()$name}.",
        "i" = "Use {.code tools_web()} for web tools that work with every provider."
      ),
      class = "deputy_tools_left_out"
    )
  }
  messages
}

# An Agent marks the Chat it wraps, so set_chat() can't take over a Chat that
# still backs another Agent: rewiring it would bind that Agent's calls to the
# wrong permissions, hooks and tools. The weak reference frees the Chat once
# its Agent is gone.
# Every live Agent built on a Chat, held by weak reference: Agents may share a
# Chat, and set_chat() must not move one away from under another.
chat_owners <- function(chat) {
  refs <- attr(chat, "deputy_agent_owners", exact = TRUE)
  owners <- lapply(refs, function(ref) {
    if (rlang::is_weakref(ref)) rlang::wref_key(ref)
  })
  Filter(Negate(is.null), owners)
}

mark_chat_owner <- function(chat, agent) {
  owners <- chat_owners(chat)
  if (!any(vapply(owners, identical, logical(1), agent))) {
    owners <- c(owners, list(agent))
  }
  attr(chat, "deputy_agent_owners") <- lapply(owners, rlang::new_weakref)
  invisible(chat)
}

unmark_chat_owner <- function(chat, agent) {
  owners <- Filter(function(owner) !identical(owner, agent), chat_owners(chat))
  attr(chat, "deputy_agent_owners") <- if (length(owners)) {
    lapply(owners, rlang::new_weakref)
  }
  invisible(chat)
}

other_chat_owners <- function(chat, agent) {
  Filter(function(owner) !identical(owner, agent), chat_owners(chat))
}

# Agent$set_chat(): a host-selected replacement, moved between runs the way
# try_chat_fallback() moves a failed request. The new Chat receives the prompt,
# the history and this Agent's own adapted tools; the old Chat keeps no Deputy
# callbacks, observers or tools that could run outside the Agent.
replace_agent_chat <- function(agent, chat) {
  private <- agent$.__enclos_env__$private
  if (isTRUE(private$run_active)) {
    conversation_abort("Wait for the active run before replacing the Chat.")
  }
  if (!is.null(private$.pending_approval_path)) {
    approval_abort(
      "This Agent has a pending approval; resume or deny it before replacing the Chat."
    )
  }
  check_conversation_lease(agent, NULL)
  validate_chat(chat)
  if (inherits(chat, "Agent")) {
    abort_deputy("{.arg chat} must be an ellmer Chat, not an Agent")
  }
  check_incoming_conversation(chat)
  old <- private$.chat
  if (identical(chat, old)) {
    return(invisible(agent))
  }
  # Another Agent built on the same Chat would lose its tools and callbacks
  # when this one moves away.
  if (length(other_chat_owners(old, agent))) {
    abort_deputy(c(
      "This Agent's Chat is shared with another Agent",
      "i" = "Give each Agent its own Chat before replacing one."
    ))
  }
  if (length(other_chat_owners(chat, agent))) {
    abort_deputy("This Chat already belongs to another Agent")
  }
  if (length(chat$get_turns()) || length(chat$get_tools())) {
    abort_deputy("The new Chat must have no conversation turns or tools")
  }
  tools <- old$get_tools()
  native <- names(tools)[vapply(
    tools,
    inherits,
    logical(1),
    what = "ellmer::ToolBuiltIn"
  )]
  if (length(native)) {
    abort_deputy(c(
      "Provider-native tools can't move to another Chat: {.val {native}}",
      "i" = "Remove them with {.code $set_tools()} before replacing the Chat."
    ))
  }

  # If moving fails, the destination is returned empty, with its own prompt,
  # so the caller can retry with it.
  destination_prompt <- chat$get_system_prompt()
  moved_turns <- portable_turns(old$get_turns())
  kept <- attr(moved_turns, "kept")
  attr(moved_turns, "kept") <- NULL
  retained <- private$.conversation_state$retained_turns()
  uploads_lost <- !is.null(lost_uploads(c(retained, moved_turns), old, chat))
  if (uploads_lost) {
    moved_turns <- replace_uploads(moved_turns)
  }
  # The old Chat is untouched until the move succeeds; only the observer
  # removers and the result reader are rebound, so keep them to restore.
  removers <- private$.tool_observer_removers
  reader <- private$.tool_result_reader
  moved <- tryCatch(
    {
      private$.conversation_state$set_prompt(chat, old$get_system_prompt())
      chat$set_turns(moved_turns)
      chat$set_tools(tools)
      private$.chat <- chat
      private$rewire_chat_runtime()
      NULL
    },
    error = function(error) error
  )
  if (!is.null(moved)) {
    private$.chat <- old
    private$.tool_observer_removers <- removers
    private$.tool_result_reader <- reader
    # Tool callbacks on the destination are cleared on success too (see
    # set_chat()); here they may be Deputy's own, half installed.
    try(clear_chat_tool_callbacks(chat), silent = TRUE)
    try(chat$set_tools(list()), silent = TRUE)
    try(chat$set_turns(list()), silent = TRUE)
    try(
      private$.conversation_state$set_prompt(chat, destination_prompt),
      silent = TRUE
    )
    rlang::cnd_signal(moved)
  }
  # Only after the destination Chat has been rewired.
  follow_kept_turns(private, kept)
  if (uploads_lost) {
    private$.conversation_state$replace_retained_uploads()
  }
  unmark_chat_owner(old, agent)
  mark_chat_owner(chat, agent)
  # Fallbacks start again from the new primary Chat.
  private$.fallback_position <- 0L
  private$.fallback_settings <- list()
  private$mark_usage_stale()
  # The Agent now runs on the new Chat, so failing to clear the old one is
  # reported rather than presented as a failed swap.
  cleared <- tryCatch(
    {
      clear_chat_tool_callbacks(old)
      old$set_tools(list())
      NULL
    },
    error = function(error) error
  )
  if (!is.null(cleared)) {
    cli::cli_warn(
      c(
        "The Agent now uses the new Chat, but the old Chat couldn't be cleared.",
        "i" = "Don't reuse the old Chat; its tools may still be bound to this Agent."
      ),
      parent = cleared
    )
  }
  invisible(agent)
}

# Microcompacted results, activity cards and host notes are keyed by their
# turn's position. Turns dropped on the way to another Chat shift them.
follow_kept_turns <- function(private, kept) {
  chat <- private$.chat
  private$.conversation_state$remap_context(chat, kept)
  offset <- private$.conversation_state$position_offset(chat)
  private$.activity_overlay <- overlay_remap(
    private$.activity_overlay,
    kept,
    offset = offset
  )
  private$.note_overlay <- overlay_remap(
    private$.note_overlay,
    kept,
    offset = offset
  )
  invisible(NULL)
}

# Reasoning content carries a signature or encrypted state that only the
# provider which produced it accepts, so history moving to another Chat keeps
# every other content type. An assistant turn that held only reasoning (a
# response stopped while thinking) is dropped: providers reject empty
# assistant messages, and they accept consecutive user messages.
# The result records the original positions of the turns it keeps as the
# "kept" attribute.
portable_turns <- function(turns) {
  turns <- lapply(turns, function(turn) {
    if (!inherits(turn, "ellmer::AssistantTurn")) {
      return(turn)
    }
    keep <- Filter(
      function(content) !inherits(content, "ellmer::ContentThinking"),
      turn@contents
    )
    if (length(keep) == length(turn@contents)) {
      return(turn)
    }
    if (length(keep) == 0L) {
      return(NULL)
    }
    turn@contents <- keep
    turn
  })
  kept <- which(!vapply(turns, is.null, logical(1)))
  structure(turns[kept], kept = kept)
}

# ellmer resets a cancelled controller when a stream starts. A governed stream
# starts lazily, so reset once the run is accepted, before a host such as
# shinychat reads the controller for the new run.
reset_stream_controller <- function(controller) {
  if (
    inherits(controller, "ellmer_stream_controller") &&
      isTRUE(controller$cancelled)
  ) {
    controller$reset()
  }
  invisible(controller)
}

register_tool_observer <- function(agent, phase, callback) {
  check_conversation_lease(agent, NULL)
  private <- agent$.__enclos_env__$private
  field <- paste0(".tool_", phase, "_observers")
  remove <- bind_tool_observer(private, phase, callback)
  private$.tool_observer_id <- private$.tool_observer_id + 1L
  id <- as.character(private$.tool_observer_id)
  private[[field]][[id]] <- callback
  private$.tool_observer_removers[[id]] <- remove
  function() {
    check_conversation_lease(agent, NULL)
    remove <- private$.tool_observer_removers[[id]]
    if (is.function(remove)) {
      remove()
    }
    private$.tool_observer_removers[[id]] <- NULL
    private[[field]][[id]] <- NULL
    invisible(NULL)
  }
}

# Registers a host's callback on the current Chat. It sees a call as this
# agent's tools describe it, so a clone binds its own wrapper.
bind_tool_observer <- function(private, phase, callback) {
  # With the callback's own arguments, so ellmer checks them as it always does.
  content <- rlang::sym(phase)
  observer <- rlang::new_function(
    formals(callback),
    rlang::expr({
      !!content <- on_request_view_content(
        !!content,
        private$.chat$get_tools()
      )
      callback(!!content)
    })
  )
  private$.chat[[paste0("on_tool_", phase)]](observer)
}

rebind_tool_observers <- function(agent) {
  private <- agent$.__enclos_env__$private
  private$.tool_observer_removers <- list()
  for (phase in c("request", "result")) {
    observers <- private[[paste0(".tool_", phase, "_observers")]]
    for (id in names(observers)) {
      private$.tool_observer_removers[[id]] <- bind_tool_observer(
        private,
        phase,
        observers[[id]]
      )
    }
  }
  invisible(NULL)
}
