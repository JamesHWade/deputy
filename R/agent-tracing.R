# Deputy records governance; ellmer records model, HTTP, and tool execution.

# The conversation a run's spans are filed under (`gen_ai.conversation.id`):
# the host's, when it named one (shinychat's chat_server() does before each
# reply), so a trace reader groups the run with the conversation the user
# sees. Without one, the Agent's session. The session outlives a host
# conversation (one Agent answers every conversation in a browser session),
# so filing a host's runs under it would merge them. Read once when a run
# starts and kept on the run state: the host may clear its id mid-run (New
# chat), and a fallback that reinstalls the request callbacks must not move
# the rest of the run to another id.
trace_conversation_id <- function(private) {
  private$current_run_state$trace_conversation_id %||%
    private$.conversation_id %||%
    private$.inherited_conversation_id %||%
    private$.session_id
}

start_run_trace <- function(agent, state) {
  if (!requireNamespace("otel", quietly = TRUE)) {
    return(NULL)
  }
  private <- agent$.__enclos_env__$private
  attributes <- Filter(
    Negate(is.null),
    list(
      "deputy.run.id" = state$active_run_id,
      "deputy.agent.id" = agent$agent_id,
      "deputy.parent.run.id" = private$.parent_run_id,
      "deputy.delegation.id" = private$.delegation_id,
      "deputy.session.id" = private$.session_id,
      "gen_ai.conversation.id" = trace_conversation_id(private)
    )
  )
  otel::start_span(
    "deputy.run",
    attributes = attributes,
    tracer = otel::get_tracer("co.posit.r-package.deputy")
  )
}

with_run_trace <- function(state, expr) {
  span <- state$trace_span
  if (!is.null(span)) {
    promises::local_otel_promise_domain()
    otel::local_active_span(span)
  }
  force(expr)
}

trace_governance_event <- function(span, event) {
  if (
    is.null(span) ||
      !event$type %in%
        c(
          "file_checkpoint",
          "warning",
          "stop",
          "permission",
          "fallback",
          "structured_attempt",
          "hook",
          "compaction",
          "delegation",
          "provider_tool_call"
        )
  ) {
    return(invisible(NULL))
  }
  # Deliberate allowlist: no prompt, tool arguments, result, run_context,
  # condition messages, filesystem paths, or validation feedback is exported.
  fields <- intersect(
    names(event@data),
    c(
      "run_id",
      "tool_call_id",
      "delegation_id",
      "checkpoint_id",
      "code",
      "decision",
      "hook",
      "attempt",
      "valid",
      "fallback_index",
      # One of two names here, never the query or URL.
      if (identical(event$type, "provider_tool_call")) "tool_name"
    )
  )
  attributes <- Filter(
    function(value) is.atomic(value) && length(value) == 1L && !is.na(value),
    event@data[fields]
  )
  span$add_event(paste0("deputy.", event$type), attributes = attributes)
  invisible(NULL)
}

finish_run_trace <- function(state) {
  span <- state$trace_span
  if (is.null(span)) {
    return(invisible(NULL))
  }
  span$set_attribute("deputy.stop_reason", trace_stop_reason(state$reason))
  # A response the provider cut short finished its request, so the status
  # stays "ok" (it would raise error alerts); the attributes say it was cut.
  if (!is.null(state$finish_reason)) {
    span$set_attribute("deputy.finish_reason", state$finish_reason)
  }
  if (!is.null(state$ending)) {
    span$set_attribute(
      "deputy.cut_off",
      is_cut_off_finish_reason(state$finish_reason)
    )
  }
  span$set_status(if (identical(state$reason, "complete")) "ok" else "error")
  otel::end_span(span)
  invisible(NULL)
}

trace_stop_reason <- function(reason) {
  known <- c(
    "complete",
    "error",
    "provider_error",
    "interrupted",
    "abandoned",
    "request_limit",
    "tool_call_limit",
    "input_token_limit",
    "output_token_limit",
    "total_token_limit",
    "cost_limit",
    "cost_unavailable",
    "time_limit",
    "wrap_up_requested",
    "permission_denied",
    "tool_loop",
    "hook_requested_stop",
    "delegation_error",
    "file_checkpoint_error"
  )
  if (reason %in% known) reason else "custom"
}
