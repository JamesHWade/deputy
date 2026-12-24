# Automatic context transitions share the run lifecycle and budget. Summary
# requests stay on isolated Chats; ellmer owns their IO, retries and cancellation.
governed_compaction <- function(agent, messages, mid_run = FALSE) {
  private <- agent$.__enclos_env__$private
  state <- private$current_run_state
  policy <- private$.context_policy
  if (
    is.null(policy$max_tokens) ||
      !length(private$.chat$get_turns())
  ) {
    return(promises::promise_resolve(NULL))
  }
  fast <- tryCatch(
    {
      if (!compaction_can_continue(agent)) {
        return(promises::promise_resolve(NULL))
      }
      estimate <- private$context_estimate(messages)
      estimated <- estimate$tokens
      threshold <- compaction_threshold(policy, mid_run)
      if (is.null(estimated) || estimated <= threshold) {
        return(promises::promise_resolve(NULL))
      }
      list(estimate = estimate, estimated = estimated)
    },
    error = function(error) {
      state$failure_phase <- "compaction"
      promises::promise_reject(error)
    }
  )
  if (promises::is.promising(fast)) {
    return(fast)
  }
  # The operation records artifacts here so cleanup runs however it settles.
  holder <- new.env(parent = emptyenv())
  holder$artifacts <- NULL
  operation <- governed_compaction_async(
    agent,
    private,
    messages,
    holder,
    mid_run,
    estimate = fast$estimate
  )
  operation <- promises::finally(operation, function() {
    artifacts <- holder$artifacts
    if (!is.null(artifacts)) private$finish_compaction_artifacts(artifacts)
  })
  promises::catch(operation, function(error) {
    state$failure_phase <- "compaction"
    rlang::cnd_signal(error)
  })
}

# coro caches each factory's state machine, so compaction factories are
# defined once and receive per-call values as arguments.
governed_compaction_async <- coro::async(function(
  agent,
  private,
  messages,
  holder,
  mid_run = FALSE,
  estimate = NULL
) {
  policy <- private$.context_policy
  if (
    is.null(policy$max_tokens) ||
      !length(private$.chat$get_turns()) ||
      !compaction_can_continue(agent)
  ) {
    return(NULL)
  }
  if (is.null(estimate)) {
    estimate <- private$context_estimate(messages)
  }
  estimated <- estimate$tokens
  # Between a tool call and its result only the in-run ceiling compacts.
  threshold <- compaction_threshold(policy, mid_run)
  if (is.null(estimated) || estimated <= threshold) {
    return(NULL)
  }
  target <- compaction_target(policy)
  cut <- compaction_cut_fitting(private$.chat$get_turns(), target, messages)
  # A long system prompt, tool list or user message can hold the context above
  # the threshold on its own. Compacting then on every request would cost a
  # summary and the prompt cache each time, for one round removed. So it waits
  # until there is as much to remove as it keeps.
  if (is.null(cut) || cut$removed < target) {
    return(NULL)
  }
  plan <- private$prepare_compaction(
    cut$first,
    NULL,
    TRUE,
    estimated,
    wait = TRUE
  )
  if (promises::is.promising(plan)) {
    plan <- coro::await(plan)
  }
  if (!is.null(plan$result)) {
    return(plan$result)
  }
  if (!compaction_can_continue(agent)) {
    return(NULL)
  }
  # A summary that takes the run's last request leaves the user no answer.
  if (
    is.null(plan$summary) &&
      identical(policy$fallback, "error") &&
      !compaction_has_room(agent)
  ) {
    return(NULL)
  }
  private$record_run_event(private$agent_event(
    "compaction_start",
    estimated_tokens = estimated,
    estimate_source = estimate$source,
    turns_compacted = length(plan$turns_to_compact),
    turns_kept = length(plan$turns_to_keep)
  ))
  holder$artifacts <- private$begin_compaction_artifacts()
  if (is.null(plan$summary)) {
    generated <- coro::await(compaction_summary_requests(
      agent,
      plan$turns_to_compact
    ))
  } else {
    generated <- list(
      summary = plan$summary,
      method = plan$method,
      usage = AgentUsage(),
      attempts = list()
    )
  }
  # Cancellation never installs a partial or deterministic recovery summary.
  # A completed summary is accepted even if it reached a token or cost limit.
  if (is.null(generated) || isTRUE(private$should_stop)) {
    return(NULL)
  }
  result <- private$install_compaction(
    plan,
    generated$summary,
    generated$method,
    generated$usage,
    generated$attempts,
    wait = TRUE
  )
  if (promises::is.promising(result)) {
    result <- coro::await(result)
  }
  compaction_can_continue(agent)
  result
})

compaction_threshold <- function(policy, mid_run) {
  if (isTRUE(mid_run)) policy$max_tokens_in_run else policy$max_tokens
}

# About how many tokens of recent turns stay after a compaction.
compaction_target <- function(policy) {
  floor(policy$max_tokens * policy$compact_to)
}

compaction_can_continue <- function(agent) {
  private <- agent$.__enclos_env__$private
  if (
    isTRUE(private$current_stream_controller$cancelled) &&
      !isTRUE(private$should_stop)
  ) {
    private$request_stream_stop("interrupted")
  }
  if (isTRUE(private$should_stop)) {
    return(FALSE)
  }
  status <- private$limit_status(require_followup = TRUE)
  if (!is.null(status)) {
    private$mark_usage_limit(status)
    return(FALSE)
  }
  TRUE
}

# Whether the run can ask for a summary and still have a request to answer with.
compaction_has_room <- function(agent) {
  private <- agent$.__enclos_env__$private
  one <- AgentUsage(requests = 1L)
  tree <- private$.delegation_tree
  is.null(private$limit_status(
    require_followup = TRUE,
    usage = agent_usage_add(private$current_run_usage(), one)
  )) &&
    (is.null(tree) ||
      is.null(usage_limit_status(
        agent_usage_add(tree_usage(tree), one),
        tree$limits,
        require_followup = TRUE
      )))
}

compaction_summary_requests <- function(agent, turns) {
  private <- agent$.__enclos_env__$private
  compaction_summary_requests_async(agent, private, turns)
}

compaction_summary_requests_async <- coro::async(function(
  agent,
  private,
  turns
) {
  steps <- compaction_steps(
    private$.chat,
    private$.context_policy$summary_fallback_chats
  )
  attempts <- list()
  usage <- AgentUsage()
  condition <- NULL
  index <- 1L
  while (!is.null(index)) {
    if (
      !compaction_can_continue(agent) ||
        !check_model_price(agent, steps[[index]]$template)
    ) {
      return(NULL)
    }
    if (!compaction_has_room(agent)) {
      condition <- condition %||%
        simpleError("The run has no model request left for a summary.")
      break
    }
    step <- steps[[index]]
    if (length(attempts) && step$fallback_index > 0L) {
      private$record_run_event(private$agent_event(
        "fallback",
        phase = "compaction",
        fallback_index = step$fallback_index,
        condition = condition,
        usage = private$current_run_usage()
      ))
    }
    attempt <- coro::await(compaction_summary_attempt(agent, step, turns))
    usage <- agent_usage_add(usage, attempt$usage)
    attempts <- c(attempts, list(compaction_attempt_record(attempt)))
    if (
      isTRUE(private$current_stream_controller$cancelled) ||
        isTRUE(private$should_stop)
    ) {
      private$request_stream_stop(
        private$stop_reason %||% "interrupted"
      )
      return(NULL)
    }
    condition <- attempt$condition
    if (is.null(condition)) {
      return(list(
        summary = attempt$summary,
        method = "llm",
        usage = usage,
        attempts = attempts
      ))
    }
    index <- compaction_next_step(
      steps,
      index,
      condition,
      unreachable = attempt$unreachable
    )
  }
  if (!compaction_can_continue(agent)) {
    return(NULL)
  }
  compaction_handle_failure(
    private = private,
    turns = turns,
    fallback = private$.context_policy$fallback,
    condition = condition,
    usage = usage,
    attempts = attempts
  )
})

# What `$last_compaction()$attempts` keeps of one attempt.
compaction_attempt_record <- function(attempt) {
  attempt[c(
    "form",
    "fallback_index",
    "provider",
    "model",
    "usage",
    "condition"
  )]
}

# One attempt of a manual `$compact()`, which blocks.
compaction_attempt_now <- function(private, step, turns) {
  request <- NULL
  summary <- NULL
  condition <- tryCatch(
    {
      request <- compaction_request(private, step, turns)
      if (is.function(request$chat$on_request_end)) {
        request$chat$on_request_end(stop_at_tool_request)
      }
      request$chat$chat(request$prompt, echo = "none")
      summary <- compaction_reply_text(request$chat$last_turn())
      NULL
    },
    error = identity
  )
  usage <- AgentUsage()
  if (!is.null(request)) {
    apply_model_price(
      request$chat,
      private$.prices,
      request$baseline$requests
    )
    usage <- agent_usage_difference(
      agent_usage_snapshot(request$chat),
      request$baseline
    )
  }
  list(
    summary = summary,
    usage = usage,
    condition = condition,
    form = step$form,
    fallback_index = step$fallback_index,
    provider = step$template$get_provider()@name,
    model = step$template$get_model()
  )
}

compaction_summary_attempt <- function(agent, step, turns) {
  private <- agent$.__enclos_env__$private
  state <- private$current_run_state
  compaction_summary_attempt_async(agent, private, state, step, turns)
}

compaction_summary_attempt_async <- coro::async(function(
  agent,
  private,
  state,
  step,
  turns
) {
  request <- NULL
  chat <- NULL
  dispatched <- 0L
  responded <- FALSE
  fallback_index <- step$fallback_index
  provider <- step$template$get_provider()@name
  model <- step$template$get_model()
  condition <- NULL
  summary <- NULL
  tryCatch(
    {
      request <- compaction_request(private, step, turns)
      chat <- request$chat
      chat$on_request_start(function(turns) {
        if (!compaction_can_continue(agent)) {
          abort_deputy(
            "The governed run has stopped",
            class = "run_stopped"
          )
        }
        dispatched <<- dispatched + 1L
        state$request_number <- state$request_number + 1L
        # Charge the dispatch now. Tokens and cost settle after the attempt;
        # reaching the request limit must not cancel this in-flight response.
        private$current_external_usage <- agent_usage_add(
          private$current_external_usage,
          AgentUsage(requests = 1L)
        )
        private$record_run_event(private$agent_event(
          "request_start",
          phase = "compaction",
          request_number = state$request_number,
          fallback_index = fallback_index,
          form = step$form,
          provider = provider,
          model = model
        ))
      })
      chat$on_request_end(function(turn) {
        responded <<- TRUE
        record_charges_left_out(agent, state, chat, turn)
        private$record_run_event(private$agent_event(
          "request_end",
          phase = "compaction",
          request_number = state$request_number,
          provider = provider,
          model = model,
          outcome = "response"
        ))
        stop_at_tool_request(turn)
      })
      stream <- chat$stream_async(
        request$prompt,
        controller = private$current_stream_controller
      )
      repeat {
        chunk <- coro::await(with_run_trace(state, stream()))
        if (coro::is_exhausted(chunk)) {
          break
        }
      }
      if (!isTRUE(private$current_stream_controller$cancelled)) {
        summary <- compaction_reply_text(chat$last_turn())
      }
    },
    error = function(error) {
      condition <<- error
    }
  )

  if (dispatched > 0L) {
    apply_model_price(chat, private$.prices, request$baseline$requests)
    usage <- agent_usage_difference(
      agent_usage_snapshot(chat),
      request$baseline,
      requests = dispatched
    )
  } else {
    usage <- AgentUsage()
  }
  # Dispatch already counted requests; settlement adds the reported resources.
  settled <- AgentUsage(
    requests = 0L,
    tool_calls = usage@tool_calls,
    input_tokens = usage@input_tokens,
    output_tokens = usage@output_tokens,
    cached_tokens = usage@cached_tokens,
    cost_usd = usage@cost_usd,
    known_cost_usd = usage@known_cost_usd
  )
  private$current_external_usage <- agent_usage_add(
    private$current_external_usage,
    settled
  )
  # A summary request is a model request of the run. Its hook fires here,
  # once its tokens and cost are in the run's usage, and the run waits for
  # it before it goes on to the task. A response that is then rejected as a
  # summary was still a response, so the hook is told of it too.
  if (responded) {
    ended <- fire_post_model_request(agent, state)
    if (promises::is.promising(ended)) {
      coro::await(ended)
    }
  }
  last_turn <- NULL
  if (!is.null(chat)) {
    last_turn <- tryCatch(chat$last_turn(), error = function(e) NULL)
  }
  model_error <- inherits(condition, c("httr2_failure", "httr2_http")) &&
    inherits(last_turn, "ellmer::AssistantPartialTurn") &&
    dispatched > 0L
  if (!is.null(condition)) {
    private$record_run_event(private$agent_event(
      if (model_error) "request_error" else "compaction_error",
      phase = "compaction",
      request_number = state$request_number,
      fallback_index = fallback_index,
      provider = provider,
      model = model,
      condition = condition,
      usage = usage
    ))
  }
  list(
    summary = summary,
    usage = usage,
    condition = condition,
    unreachable = model_error && fallback_transport_error(condition),
    form = step$form,
    provider = provider,
    model = model,
    fallback_index = fallback_index
  )
})
