# What a response costs when ellmer's price table can't say, or says too
# little: prices the host supplies, the check that a model has a price before
# a cost limit pays for a request, and the charges ellmer leaves out. Deputy
# keeps no prices of its own.

# Prices the host supplies ----------------------------------------------------

normalize_model_prices <- function(prices, call = rlang::caller_env()) {
  models <- names(prices)
  if (
    !is.list(prices) ||
      (length(prices) &&
        (is.null(models) ||
          anyNA(models) ||
          !all(nzchar(models)) ||
          anyDuplicated(models)))
  ) {
    cli_abort(
      "{.arg prices} must be a list of prices named by model.",
      call = call
    )
  }
  for (model in models) {
    prices[[model]] <- normalize_model_price(prices[[model]], model, call)
  }
  prices
}

# One model's rates as a full vector: a rate that is left out is the input
# rate, which is what a provider charges when it has no separate one.
normalize_model_price <- function(price, model, call) {
  price <- unlist(price)
  rates <- c("input", "output", "cached_input", "cache_write")
  if (
    !is.numeric(price) ||
      !all(is.finite(price)) ||
      any(price < 0) ||
      is.null(names(price)) ||
      anyDuplicated(names(price)) ||
      !all(names(price) %in% rates) ||
      !all(c("input", "output") %in% names(price))
  ) {
    cli_abort(
      c(
        "The price of {.val {model}} in {.arg prices} is not valid.",
        "i" = "Give US dollars per million tokens, as in {.code c(input = 4, output = 20)}. {.field cached_input} and {.field cache_write} are optional."
      ),
      call = call
    )
  }
  price <- price[match(rates, names(price))]
  names(price) <- rates
  price[is.na(price)] <- price[["input"]]
  price
}

# Put the host's price on the response `chat` received last. The cost goes on
# the ellmer turn, where every reader of cost looks: the run's usage, the
# conversation's, and a saved session. Doing it again changes nothing.
#
# `earlier` is how many responses the conversation already had. Those keep
# their cost: another model may have written them.
apply_model_price <- function(chat, prices, earlier = 0L) {
  price <- if (length(prices)) prices[[chat$get_model()]]
  if (is.null(price)) {
    return(invisible(NULL))
  }
  turns <- chat$get_turns()
  last <- length(turns)
  responses <- vapply(
    turns,
    inherits,
    logical(1),
    what = "ellmer::AssistantTurn"
  )
  if (
    sum(responses) <= earlier ||
      !responses[[last]] ||
      inherits(turns[[last]], "ellmer::AssistantPartialTurn")
  ) {
    return(invisible(NULL))
  }
  cost <- priced_turn_cost(turns[[last]], price)
  if (!identical(as.numeric(turns[[last]]@cost), cost)) {
    turns[[last]]@cost <- cost
    chat$set_turns(turns)
  }
  invisible(NULL)
}

priced_turn_cost <- function(turn, price) {
  # ellmer's order: input, output, cached input. Its input includes Claude's
  # cache writes, which only the provider's own usage record tells apart.
  tokens <- as.numeric(turn@tokens)
  written <- turn@json[["usage"]][["cache_creation_input_tokens"]] %||% 0
  written <- min(written, tokens[[1L]])
  charged <- c(tokens[[1L]] - written, tokens[2:3], written)
  sum(charged * price) / 1e6
}

# Whether a model has a price --------------------------------------------------

# How to go on when a model has no price, for messages.
unknown_cost_advice <- paste0(
  "Run `ellmer::models_update_prices()` to fetch newer prices, give the ",
  "agent this model's price with `prices`, or let the run go on with ",
  "`UsageLimits(on_unknown_cost = \"continue\")`."
)

# TRUE only when it is certain that ellmer can't price `chat`'s model and the
# host gave no price. For a provider it can't look up, the first response
# decides, as before.
model_without_price <- function(chat, prices = list()) {
  model <- chat$get_model()
  if (!is.null(prices[[model]])) {
    return(FALSE)
  }
  rates <- ellmer_model_rates(chat$get_provider()@name, model)
  # A missing rate makes ellmer's cost unknown even for no tokens of its kind.
  !is.null(rates) && anyNA(rates)
}

# ellmer's standard rates for a model, in US dollars per million tokens: NA
# where it has none, NULL when there is no way to ask.
#
# ellmer exports no price lookup, but its exported `models_*()` functions add
# its prices to the models a provider lists. Here the reply is a list of the
# one model we ask about, so nothing is sent and no key is read.
ellmer_model_rates <- function(provider, model) {
  no_key <- function() "unused"
  list_models <- switch(
    provider,
    "Anthropic" = function() ellmer::models_claude(credentials = no_key),
    "DeepSeek" = function() ellmer::models_deepseek(credentials = no_key),
    "Google/Gemini" = function() {
      ellmer::models_google_gemini(credentials = no_key)
    },
    "Google/Vertex" = function() {
      ellmer::models_google_vertex("global", "unused", credentials = no_key)
    },
    "Groq" = function() ellmer::models_groq(credentials = no_key),
    "Mistral" = function() ellmer::models_mistral(api_key = "unused"),
    "OpenAI" = function() ellmer::models_openai(credentials = no_key)
  )
  if (is.null(list_models)) {
    return(NULL)
  }
  listed <- tryCatch(
    httr2::with_mocked_responses(
      function(req) httr2::response_json(body = model_listing(model)),
      list_models()
    ),
    error = function(error) NULL
  )
  rates <- c("input", "output", "cached_input")
  if (!identical(listed$id, model) || !all(rates %in% names(listed))) {
    return(NULL)
  }
  unlist(listed[rates])
}

# A reply to "list your models" with one model, in the formats of the
# providers above.
model_listing <- function(model) {
  list(
    # Anthropic, and the OpenAI format the others share.
    data = list(list(
      id = model,
      name = model,
      display_name = model,
      created = 0L,
      created_at = "1970-01-01T00:00:00Z",
      owned_by = ""
    )),
    # Gemini, then Vertex.
    models = list(list(
      name = paste0("models/", model),
      supportedGenerationMethods = list("generateContent")
    )),
    publisherModels = list(list(
      name = paste0("publishers/google/models/", model),
      supportedActions = list(openGenerationAiStudio = list())
    ))
  )
}

# The limits that hold a run to a cost: its delegation graph's, then its own.
cost_limits_in_force <- function(private, limits) {
  Filter(
    function(limits) !is.null(limits$max_cost_usd),
    list(private$.delegation_tree$limits, limits)
  )
}

# Stop the run, before it pays for a request to `chat`, when a cost limit
# can't be checked because the model has no price. Returns whether the request
# can go ahead.
check_model_price <- function(agent, chat) {
  private <- agent$.__enclos_env__$private
  state <- private$current_run_state
  if (isTRUE(private$should_stop)) {
    return(FALSE)
  }
  limits <- Filter(
    function(limits) identical(limits$on_unknown_cost, "stop"),
    cost_limits_in_force(private, state$limits)
  )
  if (!length(limits)) {
    return(TRUE)
  }
  model <- chat$get_model()
  key <- paste(chat$get_provider()@name, model)
  if (key %in% state$priced_models) {
    return(TRUE)
  }
  if (!model_without_price(chat, private$.prices)) {
    state$priced_models <- c(state$priced_models, key)
    return(TRUE)
  }
  private$mark_usage_limit(list(
    field = "max_cost_usd",
    reason = "cost_unavailable",
    label = "estimated cost",
    actual = NA_real_,
    limit = limits[[1L]]$max_cost_usd,
    on_exceed = limits[[1L]]$on_exceed,
    no_price = TRUE,
    message = paste0(
      "No request was sent to ",
      model,
      ": the run has a cost limit, and ellmer can't price this model. ",
      unknown_cost_advice
    )
  ))
  FALSE
}

# What ellmer's price leaves out -----------------------------------------------

# Prompt sizes above which a model costs more. ellmer always charges the
# standard rate. These are not prices, and a model missing here only goes
# without the warning.
long_prompt_steps <- c(
  "claude-haiku-5-5" = 1e5,
  "gemini-(2\\.5|3\\.1)-pro" = 2e5,
  "^gpt-(5\\.[4-9]|6)(?!.*(mini|nano))" = 272e3
)

# The charges for one response that its cost leaves out, in words for a
# warning. All but the search fees are the host's to include once it gives the
# price itself.
charges_left_out <- function(turn, provider, model, host_price = FALSE) {
  if (
    !inherits(turn, "ellmer::AssistantTurn") ||
      inherits(turn, "ellmer::AssistantPartialTurn")
  ) {
    return(character())
  }
  searched <- any(vapply(
    turn@contents,
    inherits,
    logical(1),
    what = "ellmer::ContentToolRequestSearch"
  ))
  left_out <- if (searched) "the provider's web search fees"
  if (host_price) {
    return(as.character(left_out))
  }

  usage <- turn@json[["usage"]]
  tokens <- as.numeric(turn@tokens)
  step <- long_prompt_steps[vapply(
    names(long_prompt_steps),
    grepl,
    logical(1),
    x = model,
    perl = TRUE
  )]
  hour_writes <- usage[["cache_creation"]][["ephemeral_1h_input_tokens"]]
  as.character(c(
    left_out,
    if (identical(usage[["speed"]], "fast")) "fast mode",
    if (tier_left_out(turn, provider, model)) {
      paste0("the \"", turn@json[["service_tier"]], "\" service tier")
    },
    if (identical(usage[["inference_geo"]], "us")) "US-only inference",
    if (isTRUE(hour_writes > 0)) "one-hour cache writes",
    if (length(step) && isTRUE(tokens[[1L]] + tokens[[3L]] > step[[1L]])) {
      paste0(
        "the higher price of prompts over ",
        format(step[[1L]], big.mark = ",", scientific = FALSE),
        " tokens"
      )
    }
  ))
}

# ellmer has prices for some service tiers of some models, and uses the
# standard price for the rest.
tier_left_out <- function(turn, provider, model) {
  tier <- turn@json[["service_tier"]]
  if (
    !rlang::is_string(tier) || !tier %in% c("fast", "priority", "ultrafast")
  ) {
    return(FALSE)
  }
  rates <- ellmer_model_rates(provider, model)
  if (is.null(rates)) {
    return(FALSE)
  }
  isTRUE(all.equal(
    as.numeric(turn@cost),
    sum(as.numeric(turn@tokens) * rates[c("input", "output", "cached_input")]) /
      1e6
  ))
}

# Note what a response's cost leaves out, for the run's warning.
record_charges_left_out <- function(agent, state, chat, turn) {
  private <- agent$.__enclos_env__$private
  if (!length(cost_limits_in_force(private, state$limits))) {
    return(invisible(NULL))
  }
  model <- chat$get_model()
  state$charges_left_out <- unique(c(
    state$charges_left_out,
    charges_left_out(
      turn,
      chat$get_provider()@name,
      model,
      host_price = !is.null(private$.prices[[model]])
    )
  ))
  invisible(NULL)
}
