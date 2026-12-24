#' @include value-properties.R
NULL

# Run-scoped usage accounting and limits.

#' Set usage limits for a run
#'
#' @description
#' `UsageLimits()` caps what one run of an [Agent] may use: model requests,
#' tool calls, tokens, estimated cost and time. Each run starts counting from
#' zero, so earlier turns in the conversation, or in a loaded session, don't
#' count against it. A `NULL` field sets no limit.
#'
#' When a run reaches a request, tool-call or time limit, the model gets one
#' more request to answer with what it has. Set
#' `on_exceed = "stop"` for a hard stop.
#'
#' @section Cost limits and prices:
#' Costs are estimates. Deputy has no prices of its own: it uses ellmer's, or
#' the ones you give the agent with `prices` (see [Agent]).
#'
#' A cost limit needs a price. When ellmer can't price the model, the run ends
#' with `"cost_unavailable"` and a warning before it sends a request. You can
#' then:
#'
#' * run [ellmer::models_update_prices()], which downloads ellmer's current
#'   price table. It adds models that are newer than your installed ellmer, but
#'   the newest models may not be in it yet.
#' * give the price yourself, as in
#'   `Agent$new(chat, prices = list("claude-opus-5-6" = c(input = 4, output = 20)))`.
#' * set `on_unknown_cost = "continue"`, and rely on the other limits.
#'
#' Deputy can check this in advance for Anthropic, DeepSeek, Google Gemini,
#' Google Vertex, Groq, Mistral and OpenAI. With any other provider, the run
#' stops after the first response if its cost is unknown.
#'
#' ellmer's price can also be too low, and then the run goes over
#' `max_cost_usd` by what is missing. ellmer 0.5.2 leaves out:
#'
#' | **Charge** | **Warning** |
#' |---|---|
#' | Web searches the provider runs, which have a fee for each search | yes |
#' | Claude's fast mode (`speed = "fast"`) | yes |
#' | OpenAI's `"fast"` tier, and other faster tiers of some models | yes |
#' | Claude's US-only inference (`inference_geo = "us"`) | yes |
#' | Claude's one-hour cache writes, which are priced as five-minute ones | yes |
#' | The higher price of long prompts, such as over 100,000 tokens on Claude Haiku 5.5 or 272,000 on GPT-6 | for models Deputy knows |
#' | OpenAI's cache writes, which are priced as ordinary input | no |
#'
#' A run with a cost limit warns once when it sees one of these, and says that
#' it cost at least the reported amount. The reported cost leaves them out in
#' every run. If one applies to all your requests, include it in `prices`.
#'
#' @section How limits combine:
#' Limits passed to `Agent$new()` apply to every run. Limits passed to a single
#' run take any `NULL` field from the agent's limits, so they can't remove a
#' limit the agent sets. A single run keeps its own `on_exceed` and
#' `on_unknown_cost`; the agent's values for those don't replace them. Subagent
#' runs are also capped by what is left of the lead's budget.
#'
#' @section When a limit ends a run:
#' With `on_exceed = "wrap_up"`, the default, a run that reaches
#' `max_requests`, `max_tool_calls` or `max_seconds` before the model has
#' answered starts no more tool calls and lets the ones that are running
#' finish. The model then gets one more request, with a short instruction to
#' answer now with what it has and say what it could not check. Its answer
#' becomes the result's `response`. The `stop_reason` still names the limit,
#' and `ending$wrapped_up` is `TRUE`.
#'
#' The model still sees its tools in that request, because changing them would
#' cost its reasoning and the prompt cache, but its calls are not run. A call
#' it makes anyway is refused and it is asked once more to answer. If it asks
#' for tools again, it gets a last request without any. Tools the provider runs
#' itself, such as its own web search, are not Deputy's to refuse and may still
#' run in those requests.
#'
#' Some runs end without that request:
#'
#' * a run that reaches `max_input_tokens`, `max_output_tokens`,
#'   `max_total_tokens` or `max_cost_usd`, or that has less left under a token
#'   limit than its conversation is estimated to take. The extra request is
#'   what those limits are there to prevent.
#' * a run in a delegation graph that has spent the graph's budget.
#' * a run with a structured output `type`, a task of
#'   `LeadAgent$parallel_delegate()`, and a run of an agent with an
#'   `approval_dir`, which pauses for approval when it can.
#' * a run that has answered, or that was stopped for another reason.
#'
#' If the model gives no answer, the run still ends on the limit.
#'
#' `Agent$request_wrap_up()` asks for the same answer at a time the host
#' chooses, whatever `on_exceed` is. It wins over request, tool-call and time
#' limits: the run answers and ends with `"wrap_up_requested"`, even past
#' `max_requests`, and with `on_exceed = "error"` no error is signaled. Token
#' and cost limits stay hard.
#'
#' @section How far a run can go past a limit:
#' * `max_requests`: by one request with `"wrap_up"`, so a run limited to 5 may
#'   make 6, and by up to three when its model goes on asking for tools. With
#'   `"stop"` or `"error"`, not at all. All of them count in the run's usage. A
#'   lead and everything it delegates stay within the lead's limit plus one,
#'   or a few more when a model goes on asking for tools.
#' * `max_tool_calls`: no call past the limit runs in R. A refused call still
#'   counts in `usage$tool_calls`. Web searches and page fetches that the
#'   provider runs itself (see [tools_web()]) count too, but the agent sees
#'   them only once the response arrives, so a run can go over by the calls in
#'   one response. To cap them beforehand, set a limit on the tool, such as
#'   `ellmer::claude_tool_web_search(max_uses = 3)`.
#' * Token and cost limits: by one response, because usage is known only when
#'   the response arrives. When subagents or background tasks run at the same
#'   time, each of them can go over by one response.
#' * `max_seconds`: by as long as the request or tool call under way takes.
#'   With `"wrap_up"`, the run waits at most a minute for running calls
#'   (`options(deputy.wrap_up_grace = )`, in seconds), and then the answer
#'   request takes its own time.
#'
#' @section Repeated tool calls:
#' When the same tool call returns the same result three times in a row, the
#' model is told so in that result, and again at the fourth. At the fifth, the
#' run ends with `"tool_loop"`, and with `"wrap_up"` the model answers first,
#' as it does for a limit. Identical calls in one response count once.
#'
#' A tool that is meant to be called again until something changes, such as
#' one that reads a job's status, can say so with `polling_hint = TRUE` in its
#' [ellmer::tool_annotations()]. Its calls are never counted as repeats. The
#' run's limits still apply to them.
#'
#' @section Subagents:
#' A [LeadAgent]'s subagents use the lead's `on_exceed`. A task gets what is
#' left of the lead's budget, less the request the lead keeps for its own
#' answer. Tasks sent in one reply share it equally. Retained agents, background
#' tasks and graph routes have limits of their own. The lowest of the limits that
#' apply to a task counts, and a task stops hard when that limit was set with
#' `"stop"`. `"stop"` on a delegation graph applies to all its routes.
#'
#' @section Telling the model its limits:
#' The model is told when it is time to answer, not what its limits are or how
#' much is left. A running count can make a model cut its work short. If the
#' model should plan around a limit, say so in the task or the system prompt,
#' for example "You can make about 10 searches, so start with the most useful
#' ones."
#'
#' The object is read-only: read fields with `$` and create a new one to change
#' a limit.
#'
#' @param max_requests Maximum model requests, counting failed requests,
#'   compaction summaries, structured-output extraction and corrections.
#'   ellmer's own HTTP retries don't count separately.
#' @param max_tool_calls Maximum tool calls the model may request. Denied
#'   calls and calls the provider runs count too.
#' @param max_input_tokens Maximum input tokens.
#' @param max_output_tokens Maximum output tokens.
#' @param max_total_tokens Maximum input plus output tokens. Cached input
#'   tokens are reported separately and aren't added again.
#' @param max_cost_usd Maximum estimated cost in US dollars. The model needs a
#'   price: without one the run ends with `"cost_unavailable"` before its first
#'   request, unless `on_unknown_cost = "continue"`. See "Cost limits and
#'   prices".
#' @param max_seconds Maximum seconds of elapsed time for one run, counted
#'   from the moment the run starts; the run stops with `"time_limit"`. All
#'   time counts, including time spent waiting on the model, on tools, and on
#'   hooks, for example for a person to answer. Time measured is the R
#'   process's elapsed time, so changing the system clock does not affect it;
#'   whether time the computer spends asleep counts depends on the operating
#'   system. A retained agent's time limit applies to each task it is given,
#'   not to all of them together. A subagent can use at most what is left of
#'   its lead's time.
#' @param on_exceed What happens when a limit is reached. Each choice returns
#'   an [AgentResult] whose `stop_reason` names the limit, such as
#'   `"request_limit"`, `"tool_call_limit"` or `"cost_limit"`. `"wrap_up"` (the
#'   default) first makes one more request, so the model can answer with what
#'   it has. `"stop"` makes no further request. `"error"` stops too, then
#'   signals an error that inherits from `deputy_budget` (see [deputy-errors])
#'   instead of returning the result, which is still available from
#'   `$last_run()`.
#' @param on_unknown_cost What happens when `max_cost_usd` is set and the model
#'   has no price, or the cost of a response is unknown. `"stop"` (the default)
#'   ends the run with `"cost_unavailable"`. `"continue"` lets the run go on.
#'   The limit is then checked against the cost that is known ([AgentUsage]'s
#'   `known_cost_usd`), and a subagent's budget is what that leaves.
#'
#' @return A `UsageLimits` object.
#' @seealso `Agent$request_wrap_up()` to end a run with an answer at a time of
#'   your choosing.
#' @examples
#' UsageLimits(max_requests = 5, max_tool_calls = 10)
#' UsageLimits(max_cost_usd = 0.25, on_exceed = "error")
#' # A hard stop: no answer request
#' UsageLimits(max_requests = 5, on_exceed = "stop")
#' UsageLimits(max_seconds = 600)
#' @export
UsageLimits <- S7::new_class(
  "UsageLimits",
  package = "deputy",
  properties = list(
    max_requests = readonly_property(
      "max_requests",
      S7::new_union(NULL, S7::class_integer)
    ),
    max_tool_calls = readonly_property(
      "max_tool_calls",
      S7::new_union(NULL, S7::class_integer)
    ),
    max_input_tokens = readonly_property(
      "max_input_tokens",
      S7::new_union(NULL, S7::class_integer)
    ),
    max_output_tokens = readonly_property(
      "max_output_tokens",
      S7::new_union(NULL, S7::class_integer)
    ),
    max_total_tokens = readonly_property(
      "max_total_tokens",
      S7::new_union(NULL, S7::class_integer)
    ),
    max_cost_usd = readonly_property(
      "max_cost_usd",
      S7::new_union(NULL, S7::class_double)
    ),
    max_seconds = readonly_property(
      "max_seconds",
      S7::new_union(NULL, S7::class_double)
    ),
    on_exceed = readonly_property("on_exceed", S7::class_character),
    on_unknown_cost = readonly_property(
      "on_unknown_cost",
      S7::class_character
    )
  ),
  constructor = function(
    max_requests = NULL,
    max_tool_calls = NULL,
    max_input_tokens = NULL,
    max_output_tokens = NULL,
    max_total_tokens = NULL,
    max_cost_usd = NULL,
    on_exceed = c("wrap_up", "stop", "error"),
    on_unknown_cost = c("stop", "continue"),
    max_seconds = NULL
  ) {
    on_exceed <- match.arg(on_exceed)
    on_unknown_cost <- match.arg(on_unknown_cost)
    value <- S7::new_object(
      S7::S7_object(),
      max_requests = validate_usage_limit(max_requests, "max_requests"),
      max_tool_calls = validate_usage_limit(max_tool_calls, "max_tool_calls"),
      max_input_tokens = validate_usage_limit(
        max_input_tokens,
        "max_input_tokens"
      ),
      max_output_tokens = validate_usage_limit(
        max_output_tokens,
        "max_output_tokens"
      ),
      max_total_tokens = validate_usage_limit(
        max_total_tokens,
        "max_total_tokens"
      ),
      max_cost_usd = validate_usage_limit(
        max_cost_usd,
        "max_cost_usd",
        integer = FALSE
      ),
      max_seconds = validate_usage_limit(
        max_seconds,
        "max_seconds",
        integer = FALSE
      ),
      on_exceed = on_exceed,
      on_unknown_cost = on_unknown_cost
    )
    freeze_value(value)
  }
)

register_dollar_prop(UsageLimits)

S7::method(print, UsageLimits) <- function(x, ...) {
  cli::cat_line(cli::cli_format_method({
    cli::cli_text("<UsageLimits>")
    cli::cli_div(theme = list(div = list("margin-left" = 2)))
    for (field in usage_limit_fields()) {
      value <- S7::prop(x, field)
      cli::cli_text("{field}: {value %||% \"unlimited\"}")
    }
    # Unset options are left out so that existing printed output does not
    # change.
    if (!is.null(x@max_seconds)) {
      cli::cli_text("max_seconds: {x@max_seconds}")
    }
    if (identical(x@on_unknown_cost, "continue")) {
      cli::cli_text("on_unknown_cost: continue")
    }
    cli::cli_text("on_exceed: {x@on_exceed}")
  }))
  invisible(x)
}

#' Create a usage record
#'
#' @description
#' A usage record counts model requests, tool calls, tokens and estimated cost.
#' [AgentResult]`$usage` and the `"usage"` and `"stop"` events cover a single
#' run. [Agent]`$usage()` covers the whole conversation, including turns that
#' compaction removed from the model's context. You rarely need to call
#' `AgentUsage()` yourself.
#'
#' Records are read-only. Read fields with `$`; `S7::props()` returns them all
#' as a plain list, which is handy for logging.
#'
#' @param requests Number of model requests.
#' @param tool_calls Number of tool calls requested, including denied calls and
#'   calls the provider ran.
#' @param input_tokens Input tokens reported by the provider.
#' @param output_tokens Output tokens reported by the provider.
#' @param cached_tokens Cached input tokens reported by the provider. They
#'   aren't added to `total_tokens`.
#' @param cost_usd Estimated cost in US dollars, or `NA_real_` if the cost of
#'   some responses is unknown. It can be too low; see "Cost limits and prices"
#'   in [UsageLimits()].
#' @param known_cost_usd The cost of the responses whose cost is known. When
#'   `cost_usd` is known this is ignored: the known cost is `cost_usd`. When
#'   `cost_usd` is `NA_real_`, it is a lower bound and `NULL` (the default)
#'   means `0`.
#'
#' @prop total_tokens `input_tokens + output_tokens`.
#' @prop known_cost_usd The cost of the responses whose cost is known.
#' @return An `AgentUsage` object.
#' @examples
#' AgentUsage(
#'   requests = 2,
#'   tool_calls = 1,
#'   input_tokens = 120,
#'   output_tokens = 30,
#'   cost_usd = 0.002
#' )
#' usage <- AgentUsage(input_tokens = 120, output_tokens = 30, cost_usd = NA_real_)
#' usage$total_tokens
#' S7::props(usage)
#' @export
AgentUsage <- S7::new_class(
  "AgentUsage",
  package = "deputy",
  properties = list(
    requests = readonly_property("requests", S7::class_integer),
    tool_calls = readonly_property("tool_calls", S7::class_integer),
    input_tokens = readonly_property("input_tokens", S7::class_double),
    output_tokens = readonly_property("output_tokens", S7::class_double),
    cached_tokens = readonly_property("cached_tokens", S7::class_double),
    total_tokens = readonly_property("total_tokens", S7::class_double),
    cost_usd = readonly_property("cost_usd", S7::class_double),
    known_cost_usd = readonly_property("known_cost_usd", S7::class_double)
  ),
  constructor = function(
    requests = 0L,
    tool_calls = 0L,
    input_tokens = 0,
    output_tokens = 0,
    cached_tokens = 0,
    cost_usd = 0,
    known_cost_usd = NULL
  ) {
    requests <- validate_agent_usage_value(requests, "requests", integer = TRUE)
    tool_calls <- validate_agent_usage_value(
      tool_calls,
      "tool_calls",
      integer = TRUE
    )
    input_tokens <- validate_agent_usage_value(input_tokens, "input_tokens")
    output_tokens <- validate_agent_usage_value(output_tokens, "output_tokens")
    cached_tokens <- validate_agent_usage_value(cached_tokens, "cached_tokens")
    cost_usd <- validate_agent_usage_value(
      cost_usd,
      "cost_usd",
      allow_unknown = TRUE
    )
    # Like total_tokens, the known cost is derived when the cost is known, so
    # a supplied value is ignored rather than allowed to disagree with it.
    known_cost_usd <- if (!is.na(cost_usd)) {
      cost_usd
    } else if (is.null(known_cost_usd)) {
      0
    } else {
      validate_agent_usage_value(known_cost_usd, "known_cost_usd")
    }
    value <- S7::new_object(
      S7::S7_object(),
      requests = requests,
      tool_calls = tool_calls,
      input_tokens = input_tokens,
      output_tokens = output_tokens,
      cached_tokens = cached_tokens,
      total_tokens = input_tokens + output_tokens,
      cost_usd = cost_usd,
      known_cost_usd = known_cost_usd
    )
    freeze_value(value)
  }
)

register_dollar_prop(AgentUsage)

validate_agent_usage_value <- function(
  value,
  name,
  integer = FALSE,
  allow_unknown = FALSE
) {
  if (
    isTRUE(allow_unknown) &&
      is.numeric(value) &&
      length(value) == 1L &&
      is.na(value)
  ) {
    return(NA_real_)
  }
  value <- validate_usage_limit(value, name, integer = integer)
  if (is.null(value)) {
    cli::cli_abort("{.arg {name}} must be a non-negative number")
  }
  value
}

S7::method(print, AgentUsage) <- function(x, ...) {
  cli::cat_line(cli::cli_format_method({
    cli::cli_text("<AgentUsage>")
    cli::cli_div(theme = list(div = list("margin-left" = 2)))
    cli::cli_text("requests: {x@requests}")
    cli::cli_text("tool_calls: {x@tool_calls}")
    cli::cli_text("tokens: {x@total_tokens}")
    cli::cli_text("cached_tokens: {x@cached_tokens}")
    cli::cli_text("cost_usd: {format_cost(x@cost_usd)}")
    # Shown only when it says something the cost line does not, so existing
    # printed output does not change.
    if (is.na(x@cost_usd) && x@known_cost_usd > 0) {
      cli::cli_text("known_cost_usd: {format_cost(x@known_cost_usd)}")
    }
  }))
  invisible(x)
}

validate_usage_limit <- function(value, name, integer = TRUE) {
  if (is.null(value)) {
    return(NULL)
  }
  if (
    !is.numeric(value) ||
      length(value) != 1 ||
      is.na(value) ||
      !is.finite(value) ||
      value < 0
  ) {
    cli::cli_abort(
      "{.arg {name}} must be NULL or a non-negative length-1 number"
    )
  }
  if (isTRUE(integer) && value != floor(value)) {
    cli::cli_abort("{.arg {name}} must be a whole number")
  }
  max_integer <- .Machine$integer.max
  if (isTRUE(integer) && value > max_integer) {
    cli::cli_abort(
      "{.arg {name}} must be no greater than {.val {max_integer}}"
    )
  }
  if (isTRUE(integer)) as.integer(value) else as.numeric(value)
}

# The properties of UsageLimits that are limits; the others are options.
usage_limit_fields <- function() {
  c(
    "max_requests",
    "max_tool_calls",
    "max_input_tokens",
    "max_output_tokens",
    "max_total_tokens",
    "max_cost_usd"
  )
}

# Limits on time. They are not usage: a subagent is capped by what is left of
# its lead's, but nothing is set aside for it.
usage_time_fields <- function() {
  "max_seconds"
}

# The clock time limits are measured with, in seconds: the R process's
# elapsed time, which a change to the system clock does not move. Readings are
# only compared within one run, and a run never leaves its process.
run_clock <- function() {
  proc.time()[["elapsed"]]
}

# Seconds left of the active run's time limit, or NULL when it has none.
run_seconds_left <- function(private, limits) {
  limit <- limits$max_seconds
  started <- private$current_run_state$clock_started
  if (is.null(limit) || !isTRUE(private$run_active) || is.null(started)) {
    return(limit)
  }
  max(0, limit - (run_clock() - started))
}

# The time limit of the active run, when it is reached.
time_limit_status <- function(private, limits) {
  limit <- limits$max_seconds
  started <- private$current_run_state$clock_started
  if (is.null(limit) || is.null(started)) {
    return(NULL)
  }
  elapsed <- run_clock() - started
  if (elapsed < limit) {
    return(NULL)
  }
  list(
    field = "max_seconds",
    reason = "time_limit",
    label = "time",
    actual = elapsed,
    limit = limit,
    message = paste0(
      "Run time limit reached: ",
      round(elapsed, 1),
      " of ",
      limit,
      " seconds."
    )
  )
}

# The usage each limit is checked against, named by limit. A cost that is
# unknown is `NA`, unless the limits say to go on without it: then it is the
# cost that is known, a lower bound.
usage_against_limits <- function(usage, limits) {
  cost <- usage$cost_usd
  if (is.na(cost) && identical(limits$on_unknown_cost, "continue")) {
    cost <- usage$known_cost_usd
  }
  list(
    max_requests = usage$requests,
    max_tool_calls = usage$tool_calls,
    max_input_tokens = usage$input_tokens,
    max_output_tokens = usage$output_tokens,
    max_total_tokens = usage$total_tokens,
    max_cost_usd = cost
  )
}

# What is left of each limit after `usage`, less what is `reserved` for
# others: the budget a subagent or a retained conversation can be given.
# `NULL` where there is no limit, and `NA` where the cost is unknown and the
# limits stop on that.
usage_limits_remaining <- function(limits, usage, reserved = NULL) {
  used <- usage_against_limits(usage, limits)
  fields <- usage_limit_fields()
  remaining <- lapply(fields, function(field) {
    limit <- S7::prop(limits, field)
    if (is.null(limit)) {
      return(NULL)
    }
    held <- if (field %in% names(reserved)) reserved[[field]] else 0
    max(0, limit - used[[field]] - held)
  })
  stats::setNames(remaining, fields)
}

# One of `count` equal parts of what is left under each limit. Whole numbers
# round up, so the first tasks get the odd ones. `background` tasks that start
# in the same reply need no more than their own `background_limits`, and as
# much must stay for the run itself, or they are refused.
usage_limits_share <- function(
  remaining,
  count,
  background = 0L,
  background_limits = NULL
) {
  total <- count + background
  if (total <= 1L) {
    return(remaining)
  }
  for (field in names(remaining)) {
    left <- remaining[[field]]
    if (!is.null(left)) {
      if (identical(field, "max_tool_calls")) {
        # The delegations still to come are tool calls themselves.
        left <- max(0, left - (total - 1))
      }
      if (background > 0L) {
        own <- if (identical(field, "max_requests")) {
          delegation_request_allowance(background_limits)
        } else {
          S7::prop(background_limits, field)
        }
        part <- left / (total + 1)
        left <- left - (background + 1) * min(part, own %||% part)
      }
      part <- left / count
      remaining[[field]] <- if (identical(field, "max_cost_usd")) {
        part
      } else {
        ceiling(part)
      }
    }
  }
  remaining
}

# How many delegations need a part of what is left: the one `tool_call_id`
# asks for, and the others in the same reply that never had one and were not
# refused. A reply's calls start in order, but one that waits for a busy agent
# has no part until the agent is free.
# `background` counts the ones that start a background task.
delegations_to_fund <- function(private, tool_call_id) {
  alone <- list(count = 1L, background = 0L)
  if (!is_nonempty_string(tool_call_id)) {
    return(alone)
  }
  reply <- utils::tail(private$.chat$get_turns(), 1L)
  if (!length(reply) || !inherits(reply[[1L]], "ellmer::AssistantTurn")) {
    return(alone)
  }
  tools <- private$.chat$get_tools()
  requests <- Filter(
    function(content) inherits(content, "ellmer::ContentToolRequest"),
    reply[[1L]]@contents
  )
  is_delegation <- vapply(
    requests,
    function(content) {
      identical(content@name, "delegate_to_agent") ||
        composition_tool_delegates(tools[[content@name]])
    },
    logical(1)
  )
  delegation_positions <- which(is_delegation)
  if (!length(delegation_positions)) {
    return(alone)
  }
  delegations <- requests[delegation_positions]

  round <- private$current_run_state$request_number
  current_record <- Find(
    function(record) identical(record$tool_call_id, tool_call_id),
    rev(private$tool_call_records)
  )
  current_pos <- current_record$reply_position %||% NA_integer_
  if (is.na(current_pos)) {
    ids <- vapply(delegations, function(request) request@id, character(1))
    idx <- match(tool_call_id, ids)
    if (is.na(idx)) {
      return(alone)
    }
    current_pos <- delegation_positions[[idx]]
  }
  if (!current_pos %in% delegation_positions) {
    return(alone)
  }
  served_positions <- unlist(lapply(
    private$tool_call_records,
    function(record) {
      if (
        identical(record$request_number, round) &&
          (isTRUE(record$delegation_funded) || isTRUE(record$end_seen)) &&
          !is.na(record$reply_position %||% NA_integer_)
      ) {
        record$reply_position
      }
    }
  ))
  waiting_mask <- delegation_positions != current_pos &
    !delegation_positions %in% served_positions
  waiting <- delegations[waiting_mask]
  background <- sum(vapply(
    waiting,
    function(request) composition_tool_starts_background(tools[[request@name]]),
    logical(1)
  ))
  list(count = 1L + length(waiting) - background, background = background)
}

# Reserve a child's possible wrap-up with its requests so concurrent
# delegations draw from the same allowance.
delegation_request_allowance <- function(limits) {
  requests <- limits$max_requests
  if (isTRUE(requests > 0) && identical(limits$on_exceed, "wrap_up")) {
    return(requests + 1)
  }
  requests
}

merge_usage_limits <- function(override, defaults) {
  if (!S7::S7_inherits(override, UsageLimits)) {
    cli::cli_abort("{.arg usage_limits} must be created with UsageLimits()")
  }
  if (!S7::S7_inherits(defaults, UsageLimits)) {
    cli::cli_abort("{.arg defaults} must be created with UsageLimits()")
  }

  resolved <- S7::props(override)
  for (field in c(usage_limit_fields(), usage_time_fields())) {
    if (is.null(resolved[[field]])) {
      resolved[field] <- list(S7::prop(defaults, field))
    }
  }
  do.call(UsageLimits, resolved)
}

normalize_usage_limits <- function(limits) {
  if (is.null(limits)) {
    return(UsageLimits(max_requests = 25))
  }
  if (!S7::S7_inherits(limits, UsageLimits)) {
    cli::cli_abort("{.arg usage_limits} must be created with UsageLimits()")
  }
  limits
}

usage_snapshot_from_summary <- function(summary, tool_calls = 0L) {
  usage <- AgentUsage(
    requests = summary$requests,
    tool_calls = tool_calls,
    input_tokens = summary$input,
    output_tokens = summary$output,
    cached_tokens = summary$cached,
    cost_usd = summary$total,
    known_cost_usd = summary$known
  )
  attr(usage, "provider_cost_records") <- summary$cost_records
  attr(usage, "provider_usage_totals") <- unlist(
    summary[c("input", "output", "cached")],
    use.names = TRUE
  )
  usage
}

agent_usage_snapshot <- function(chat) {
  usage_snapshot_from_summary(provider_usage_summary(chat))
}

conversation_usage_snapshot <- function(
  chat,
  compacted_turns = list(),
  tool_calls = 0L
) {
  usage_snapshot_from_summary(
    conversation_usage_summary(chat, compacted_turns),
    tool_calls = tool_calls
  )
}

agent_usage_difference <- function(
  current,
  baseline,
  tool_calls = 0L,
  requests = NULL
) {
  non_negative <- function(value) {
    if (is.na(value)) {
      return(NA_real_)
    }
    max(0, value)
  }
  current_costs <- attr(current, "provider_cost_records", exact = TRUE)
  baseline_costs <- attr(baseline, "provider_cost_records", exact = TRUE)
  request_difference <- non_negative(current$requests - baseline$requests)
  if (!is.null(requests)) {
    request_difference <- max(request_difference, requests)
  }
  known <- non_negative(current$known_cost_usd - baseline$known_cost_usd)
  cost <- if (!is.null(current_costs) && !is.null(baseline_costs)) {
    if (length(current_costs) < length(baseline_costs)) {
      NA_real_
    } else if (length(current_costs) > length(baseline_costs)) {
      first <- length(baseline_costs) + 1L
      added <- current_costs[first:length(current_costs)]
      added_cost <- provider_cost_summary(
        data.frame(cost = added),
        expected_records = request_difference
      )
      known <- added_cost$known
      added_cost$total
    } else {
      current_totals <- attr(
        current,
        "provider_usage_totals",
        exact = TRUE
      )
      baseline_totals <- attr(
        baseline,
        "provider_usage_totals",
        exact = TRUE
      )
      provider_changed <- !identical(current_costs, baseline_costs) ||
        !identical(current_totals, baseline_totals)
      if (isTRUE(provider_changed)) {
        non_negative(current$cost_usd - baseline$cost_usd)
      } else if (request_difference == 0L) {
        known <- 0
        0
      } else {
        NA_real_
      }
    }
  } else {
    non_negative(current$cost_usd - baseline$cost_usd)
  }

  AgentUsage(
    requests = request_difference,
    tool_calls = tool_calls,
    input_tokens = non_negative(current$input_tokens - baseline$input_tokens),
    output_tokens = non_negative(
      current$output_tokens - baseline$output_tokens
    ),
    cached_tokens = non_negative(
      current$cached_tokens - baseline$cached_tokens
    ),
    cost_usd = cost,
    known_cost_usd = known
  )
}

agent_usage_add <- function(left, right) {
  AgentUsage(
    requests = left$requests + right$requests,
    tool_calls = left$tool_calls + right$tool_calls,
    input_tokens = left$input_tokens + right$input_tokens,
    output_tokens = left$output_tokens + right$output_tokens,
    cached_tokens = left$cached_tokens + right$cached_tokens,
    cost_usd = left$cost_usd + right$cost_usd,
    known_cost_usd = left$known_cost_usd + right$known_cost_usd
  )
}

# Call after replacing conversation turns, using usage captured before the
# replacement. Run evidence survives mutable context; tool counts retain their
# separate authoritative runtime counter.
preserve_run_usage <- function(agent, usage) {
  if (is.null(usage)) {
    return(invisible(NULL))
  }
  private <- agent$.__enclos_env__$private
  private$current_external_usage <- AgentUsage(
    requests = usage@requests,
    tool_calls = usage@tool_calls - run_tool_calls(private),
    input_tokens = usage@input_tokens,
    output_tokens = usage@output_tokens,
    cached_tokens = usage@cached_tokens,
    cost_usd = usage@cost_usd,
    known_cost_usd = usage@known_cost_usd
  )
  private$current_outer_requests <- 0L
  private$current_usage_baseline <- agent_usage_snapshot(private$.chat)
  invisible(NULL)
}

usage_limit_status <- function(usage, limits, require_followup = FALSE) {
  used <- usage_against_limits(usage, limits)
  checks <- list(
    list(
      field = "max_requests",
      reason = "request_limit",
      label = "model requests",
      reached = require_followup
    ),
    list(
      field = "max_tool_calls",
      reason = "tool_call_limit",
      label = "tool calls",
      reached = FALSE
    ),
    list(
      field = "max_input_tokens",
      reason = "input_token_limit",
      label = "input tokens",
      reached = require_followup
    ),
    list(
      field = "max_output_tokens",
      reason = "output_token_limit",
      label = "output tokens",
      reached = require_followup
    ),
    list(
      field = "max_total_tokens",
      reason = "total_token_limit",
      label = "total tokens",
      reached = require_followup
    ),
    list(
      field = "max_cost_usd",
      reason = "cost_limit",
      label = "estimated cost",
      reached = require_followup
    )
  )

  for (check in checks) {
    limit <- S7::prop(limits, check$field)
    if (is.null(limit)) {
      next
    }
    check$actual <- used[[check$field]]
    # The cost is still unknown here only when the limits stop on that.
    if (identical(check$field, "max_cost_usd") && is.na(check$actual)) {
      check$reason <- "cost_unavailable"
      check$limit <- limit
      return(check)
    }
    exceeded <- check$actual > limit ||
      (isTRUE(check$reached) && check$actual >= limit)
    if (isTRUE(exceeded)) {
      return(c(check, list(limit = limit)))
    }
  }
  NULL
}

usage_limit_message <- function(status) {
  if (!is.null(status$message)) {
    return(status$message)
  }
  if (identical(status$reason, "cost_unavailable")) {
    return(paste0(
      "Run cost limit cannot be enforced because the cost of a response is ",
      "unknown. ",
      unknown_cost_advice
    ))
  }
  paste0(
    "Run limit reached for ",
    status$label,
    ": ",
    status$actual,
    " / ",
    status$limit,
    if (isTRUE(status$reserved > 0)) {
      paste0(" (", status$reserved, " set aside for background tasks)")
    },
    "."
  )
}

intersect_usage_limits <- function(left, right) {
  fields <- S7::props(left)
  for (name in c(usage_limit_fields(), usage_time_fields())) {
    values <- c(S7::prop(left, name), S7::prop(right, name))
    fields[name] <- list(if (length(values)) min(values) else NULL)
  }
  fields$on_unknown_cost <- if (
    "stop" %in% c(left$on_unknown_cost, right$on_unknown_cost)
  ) {
    "stop"
  } else {
    "continue"
  }
  settings <- c(left$on_exceed, right$on_exceed)
  # A looser hard ceiling still holds when the tighter limit allows one
  # more request. Keep the hard stop when its ceiling determines the limit.
  hard_wrap_up_limit <- function(limits) {
    identical(limits$on_exceed, "stop") &&
      (isTRUE(limits$max_requests == fields$max_requests) ||
        isTRUE(limits$max_tool_calls == fields$max_tool_calls) ||
        isTRUE(limits$max_seconds == fields$max_seconds))
  }
  fields$on_exceed <- if ("error" %in% settings) {
    "error"
  } else if (hard_wrap_up_limit(left) || hard_wrap_up_limit(right)) {
    "stop"
  } else if ("wrap_up" %in% settings) {
    "wrap_up"
  } else {
    "stop"
  }
  do.call(UsageLimits, fields)
}

# Internal R6 methods for agent usage accounting, limit enforcement, and
# delegation budget reservations.
deputy_agent_usage_methods <- function(self = NULL, private = NULL) {
  list(
    # The limits for one run: the run's own, merged over the agent's.
    run_usage_limits = function(usage_limits) {
      limits <- if (is.null(usage_limits)) {
        self$usage_limits
      } else {
        merge_usage_limits(usage_limits, self$usage_limits)
      }
      normalize_usage_limits(limits)
    },

    # `tool_call_id` is the call that delegates, when a model's call does.
    # Delegations in one reply share what is left. `answers` is FALSE for
    # responders, which never make an answer request.
    derive_subagent_usage_limits = function(
      def,
      tool_call_id = NULL,
      answers = TRUE
    ) {
      limits <- private$current_usage_limits %||% self$usage_limits
      current <- if (isTRUE(private$run_active)) {
        private$current_run_usage()
      } else {
        AgentUsage()
      }
      remaining <- usage_limits_remaining(
        limits,
        current,
        private$reserved_delegation_usage()
      )
      tasks <- delegations_to_fund(private, tool_call_id)
      remaining <- usage_limits_share(
        remaining,
        tasks$count,
        tasks$background,
        private$.background$limits
      )
      # A subagent that reaches a limit makes one more request, to answer. It
      # comes out of the subagent's part, so that the lead can still make its
      # own. With one request there is no room for both: the subagent stops
      # hard and hands back what it gathered.
      on_exceed <- limits$on_exceed
      if (
        isTRUE(answers) &&
          identical(on_exceed, "wrap_up") &&
          isTRUE(remaining$max_requests > 0)
      ) {
        if (remaining$max_requests > 1) {
          remaining$max_requests <- remaining$max_requests - 1
        } else {
          on_exceed <- "stop"
        }
      }
      if (!is.null(def$max_requests)) {
        remaining$max_requests <- if (is.null(remaining$max_requests)) {
          def$max_requests
        } else {
          min(remaining$max_requests, def$max_requests)
        }
      }

      do.call(
        UsageLimits,
        c(
          remaining,
          list(
            max_seconds = run_seconds_left(private, limits),
            on_unknown_cost = limits$on_unknown_cost,
            on_exceed = on_exceed
          )
        )
      )
    },

    reserve_delegation_usage = function(delegation_id, limits) {
      fields <- usage_limit_fields()
      reservation <- vapply(
        fields,
        function(field) S7::prop(limits, field) %||% 0,
        numeric(1)
      )
      reservation[["max_requests"]] <- delegation_request_allowance(
        limits
      ) %||%
        0
      private$delegation_usage_reservations[[delegation_id]] <- reservation
      private$tool_call_records <- lapply(
        private$tool_call_records,
        function(record) {
          if (identical(record$delegation_id, delegation_id)) {
            record$delegation_funded <- TRUE
          }
          record
        }
      )
      if (is.function(private$.job_checkpoint)) {
        private$.job_checkpoint(
          self,
          list(
            type = "delegation_reserved",
            delegation_id = delegation_id
          )
        )
      }
      invisible(NULL)
    },

    release_delegation_usage = function(delegation_id) {
      private$delegation_usage_reservations[[delegation_id]] <- NULL
      if (is.function(private$.job_checkpoint)) {
        private$.job_checkpoint(
          self,
          list(
            type = "delegation_released",
            delegation_id = delegation_id
          )
        )
      }
      invisible(NULL)
    },

    reserved_delegation_usage = function() {
      fields <- usage_limit_fields()
      reserved <- stats::setNames(numeric(length(fields)), fields)
      for (reservation in private$delegation_usage_reservations) {
        reserved <- reserved + reservation[fields]
      }
      reserved
    },

    current_run_usage = function() {
      # Every reader of a live run's cost comes through here, other agents of
      # its graph included, so none sees a response before the host's price
      # is on it.
      baseline <- private$current_usage_baseline %||% AgentUsage()
      apply_model_price(private$.chat, private$.prices, baseline$requests)
      current <- agent_usage_snapshot(private$.chat)
      requests <- max(
        current$requests - baseline$requests,
        private$current_outer_requests
      )
      usage <- agent_usage_difference(
        current,
        baseline,
        tool_calls = run_tool_calls(private),
        requests = requests
      )
      agent_usage_add(
        usage,
        private$current_external_usage %||% AgentUsage()
      )
    },

    add_external_usage = function(usage) {
      if (!S7::S7_inherits(usage, AgentUsage)) {
        return(invisible(FALSE))
      }
      private$current_external_usage <- agent_usage_add(
        private$current_external_usage %||% AgentUsage(),
        usage
      )
      if (!is.null(private$current_usage_limits)) {
        limit_status <- private$limit_status(require_followup = TRUE)
        if (!is.null(limit_status)) {
          private$mark_usage_limit(limit_status)
        }
      }
      invisible(TRUE)
    },

    # The run's limit status: graph-tree ceilings take precedence over the
    # agent's own limits (less unsettled background-task reservations), and
    # those over the time limit, which is checked only when `time` is TRUE:
    # before a request or a tool call starts.
    limit_status = function(
      require_followup = FALSE,
      usage = NULL,
      limits = NULL,
      time = FALSE
    ) {
      limits <- limits %||% private$current_usage_limits %||% self$usage_limits
      status <- tree_usage_status(
        self,
        require_followup = require_followup
      ) %||%
        background_limit_status(
          private,
          usage %||% private$current_run_usage(),
          limits,
          require_followup
        )
      if (is.null(status) && isTRUE(time)) {
        status <- time_limit_status(private, limits)
      }
      status
    },

    mark_usage_limit = function(status) {
      if (is.null(status)) {
        return(invisible(NULL))
      }
      # A delegate's usage, added when it settles, can reach a limit that
      # yields to the wrap-up the run waits on. The run stops on that wrap-up
      # before its next request, once the calls that are running finish.
      state <- private$current_run_state
      if (isTRUE(private$run_active) && !is.null(state)) {
        pending <- state$wrap_up_pending
        if (!is.null(pending)) {
          precedent <- wrap_up_precedence(self, state, status)
          marked <- isTRUE(private$should_stop) &&
            identical(private$stop_reason, pending$reason)
          if (
            identical(precedent, pending) &&
              (marked || !identical(status, pending))
          ) {
            return(invisible(pending))
          }
          if (!identical(precedent, pending) && !is.null(precedent)) {
            status <- precedent
          }
          # A limit that beat the pending wrap-up (a token/cost ceiling or a
          # shared graph budget) is what the run ends on.
          if (
            identical(private$last_limit_status, pending) &&
              !identical(status, pending)
          ) {
            private$last_limit_status <- status
          }
        }
      }
      if (is.null(private$last_limit_status)) {
        private$last_limit_status <- status
      }
      private$should_stop <- TRUE
      private$stop_reason <- status$reason
      private$stop_requested_by <- NULL

      # A tool loop is reported when it is found, before the run stops on it.
      if (!isTRUE(status$notified)) {
        private$notify(
          usage_limit_message(status),
          level = status$level %||% "warning",
          code = status$reason,
          usage = private$current_run_usage(),
          limit = status$limit
        )
      }

      private$request_stream_stop(status$reason)
      invisible(status)
    },

    abort_usage_limit = function(status) {
      if (is.null(status)) {
        return(invisible(NULL))
      }
      message <- usage_limit_message(status)
      if (identical(status$reason, "request_limit")) {
        abort_request_limit(
          "{message}",
          current_requests = status$actual,
          max_requests = status$limit,
          run_id = private$current_run_id
        )
      }
      if (identical(status$reason, "cost_unavailable")) {
        abort_cost_unavailable(
          "{message}",
          max_cost = status$limit,
          run_id = private$current_run_id
        )
      }
      abort_budget_exceeded(
        "{message}",
        current_cost = if (identical(status$reason, "cost_limit")) {
          status$actual
        } else {
          NULL
        },
        max_cost = if (identical(status$reason, "cost_limit")) {
          status$limit
        } else {
          NULL
        },
        budget_type = status$field,
        actual = status$actual,
        limit = status$limit,
        run_id = private$current_run_id
      )
    }
  )
}
