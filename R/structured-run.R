# A finite application correction policy around ellmer's structured API.
# There is no Deputy JSON parser, provider serializer, or type conversion here.
structured_run_spec <- function(
  type,
  validate = NULL,
  max_corrections = 0L,
  echo = "none",
  convert = TRUE
) {
  if (is.null(type)) {
    if (
      !is.null(validate) ||
        !identical(max_corrections, 0L) && !identical(max_corrections, 0)
    ) {
      abort_deputy(
        "{.arg validate} and {.arg max_corrections} require {.arg type}"
      )
    }
    return(NULL)
  }
  if (!inherits(type, "ellmer::Type")) {
    abort_deputy("{.arg type} must be an ellmer type")
  }
  if (!is.null(validate) && !is.function(validate)) {
    abort_deputy("{.arg validate} must be a function or NULL")
  }
  if (
    !is.numeric(max_corrections) ||
      length(max_corrections) != 1L ||
      is.na(max_corrections) ||
      !is.finite(max_corrections) ||
      max_corrections < 0 ||
      max_corrections != floor(max_corrections)
  ) {
    abort_deputy("{.arg max_corrections} must be a finite non-negative integer")
  }
  list(
    type = type,
    validate = validate,
    max_corrections = max_corrections,
    echo = echo,
    convert = convert
  )
}

# Some providers and models can't return properties a type doesn't list:
# ellmer always refuses `.additional_properties = TRUE` for strict OpenAI
# providers, Google (Gemini/Vertex), Ollama and Cloudflare, and current Claude
# models refuse the forced tool call ellmer falls back to. Left alone, the run
# fails at its last request, after the work is paid for, so the type is refused
# before anything is sent.
check_structured_type <- function(type, chat) {
  if (
    !type_allows_unlisted(type) || !provider_refuses_unlisted_properties(chat)
  ) {
    return(invisible(NULL))
  }
  model <- tryCatch(chat$get_model(), error = function(e) NULL)
  if (!is_nonempty_string(model)) {
    provider <- tryCatch(chat$get_provider(), error = function(e) NULL)
    model <- if (inherits(provider, "ellmer::Provider")) {
      provider@name
    } else {
      "this model"
    }
  }
  abort_deputy(c(
    "{.arg type} allows properties it doesn't list, and {.val {model}} can't return those",
    "i" = "List every property by name, in nested objects too.",
    "i" = "If you can't know the names, use an array of name and value pairs: {.code type_array(type_object(name = type_string(), value = type_string()))}."
  ))
}

provider_refuses_unlisted_properties <- function(chat) {
  if (claude_refuses_forced_tools(chat)) {
    return(TRUE)
  }
  provider <- tryCatch(chat$get_provider(), error = function(e) NULL)
  if (!inherits(provider, "ellmer::Provider")) {
    return(FALSE)
  }
  if (
    inherits(
      provider,
      c(
        "ellmer::ProviderGoogle",
        "ellmer::ProviderOllama",
        "ellmer::ProviderCloudflare"
      )
    )
  ) {
    return(TRUE)
  }
  inherits(provider, "ellmer::ProviderOpenAICompatible") &&
    "strict" %in% S7::prop_names(provider) &&
    isTRUE(provider@strict)
}

type_allows_unlisted <- function(type) {
  if (inherits(type, "ellmer::TypeObject")) {
    type@additional_properties ||
      any(vapply(type@properties, type_allows_unlisted, logical(1)))
  } else if (inherits(type, "ellmer::TypeArray")) {
    type_allows_unlisted(type@items)
  } else if (inherits(type, "ellmer::TypeJsonSchema")) {
    schema_allows_unlisted(type@json)
  } else {
    FALSE
  }
}

# Follows only the keywords that hold schemas: a schema can list a property
# that is itself named "additionalProperties".
schema_allows_unlisted <- function(schema) {
  if (!is.list(schema)) {
    return(FALSE)
  }
  if (!identical(schema[["additionalProperties"]] %||% FALSE, FALSE)) {
    return(TRUE)
  }
  nested <- c(
    schema[["properties"]],
    schema[["$defs"]],
    schema[["definitions"]],
    schema[["anyOf"]],
    schema[["allOf"]],
    list(schema[["items"]])
  )
  any(vapply(nested, schema_allows_unlisted, logical(1)))
}

# Anthropic lists the models that refuse a forced tool call: every one after
# 5.0 except Haiku.
# https://platform.claude.com/docs/en/agents-and-tools/tool-use/define-tools#forcing-tool-use
# Later versions of these families count before they are listed. A type refused
# by mistake costs nothing and has a fix; one let through costs the whole run.
# Bedrock or a gateway may answer differently, so only Anthropic's own API counts.
claude_refuses_forced_tools <- function(chat) {
  provider <- tryCatch(chat$get_provider(), error = function(e) NULL)
  if (!inherits(provider, "ellmer::Provider")) {
    return(FALSE)
  }
  identical(provider@name, "Anthropic") &&
    grepl("^https://api\\.anthropic\\.com(/|$)", provider@base_url) &&
    grepl(
      "^claude-(fable|mythos|opus|sonnet)-(5-[1-9]\\d?|[6-9]|[1-9]\\d)(-|$)",
      chat$get_model()
    )
}

# Hoisted at package load so coro caches the state machine across runs.
governed_structured_request_async <- coro::async(function(
  agent,
  private,
  state,
  messages,
  spec
) {
  attempt <- 0L
  repeat {
    begin_model_request(agent, type = spec$type)
    attempt <- attempt + 1L
    before <- length(private$.chat$get_turns())
    condition <- NULL
    value <- tryCatch(
      coro::await(with_run_trace(
        state,
        do.call(
          private$.chat$chat_structured_async,
          c(messages, spec[c("type", "echo", "convert")])
        )
      )),
      error = function(error) {
        condition <<- error
        NULL
      }
    )
    turn <- NULL
    if (length(private$.chat$get_turns()) > before) {
      turn <- private$.chat$last_turn()
    }
    return_thinking(agent)
    if (isTRUE(private$should_stop)) {
      return(NULL)
    }
    if (
      !is.null(condition) &&
        !structured_parse_failure(turn, condition)
    ) {
      record_model_failure(agent, condition, structured = TRUE)
      refusal <- turn_refusal(turn)
      if (!is.null(refusal)) {
        abort_structured_refusal(refusal, condition)
      }
      rlang::cnd_signal(condition)
    }
    # ellmer's request callbacks do not run for a structured request, so
    # the wait for a PostModelRequest hook's promise is here.
    ended <- end_model_request(agent, turn)
    if (promises::is.promising(ended)) {
      coro::await(ended)
    }
    # A stop from the hook, or one that arrived while it was pending.
    if (isTRUE(private$should_stop)) {
      return(NULL)
    }
    feedback <- NULL
    if (!is.null(condition)) {
      feedback <- conditionMessage(condition)
    }
    if (is.null(condition) && !is.null(spec$validate)) {
      # Exceptions/NA mean the validator could not decide. They are terminal,
      # not evidence that asking the model again can repair the result.
      validation <- spec$validate(value)
      if (identical(validation, FALSE)) {
        feedback <- "The result did not pass application validation."
      } else if (
        is.character(validation) &&
          length(validation) &&
          !anyNA(validation) &&
          all(nzchar(validation))
      ) {
        feedback <- paste(validation, collapse = "\n")
      } else if (!isTRUE(validation)) {
        cli_abort(
          "The validator must return TRUE, FALSE, or non-empty feedback text",
          class = c("deputy_validation_unavailable", "deputy_error")
        )
      }
    }
    private$record_run_event(private$agent_event(
      "structured_attempt",
      attempt = attempt,
      valid = is.null(feedback),
      value = value,
      turn = turn,
      condition = condition,
      feedback = feedback
    ))
    if (is.null(feedback)) {
      return(value)
    }
    if (attempt > spec$max_corrections) {
      cli_abort(
        "Structured output did not pass validation after {attempt} attempt{?s}",
        class = c("deputy_structured_output_invalid", "deputy_error"),
        parent = condition
      )
    }
    messages <- list(run_instruction(
      paste(
        "Your structured result was not accepted:",
        feedback,
        "Send a corrected one, using what is already in this conversation.",
        sep = "\n"
      ),
      "structured_correction"
    ))
  }
})

# ellmer reports an OpenAI refusal as a response without any JSON.
abort_structured_refusal <- function(refusal, parent) {
  abort_deputy(
    c(
      "The model refused, so there is no structured output.",
      if (nzchar(refusal)) c("x" = "It said: {refusal}")
    ),
    parent = parent
  )
}

governed_structured_request <- function(agent, messages, spec) {
  private <- agent$.__enclos_env__$private
  state <- private$current_run_state
  governed_structured_request_async(agent, private, state, messages, spec)
}

# ellmer owns parsing. Reproduce only its public ContentJson parse failure;
# an arbitrary rejection after a recorded turn is not validation feedback.
# Unclassified conversion or application errors remain terminal.
structured_parse_failure <- function(turn, condition) {
  if (!inherits(turn, "ellmer::AssistantTurn")) {
    return(FALSE)
  }
  json <- Filter(function(x) inherits(x, "ellmer::ContentJson"), turn@contents)
  if (!length(json)) {
    return(FALSE)
  }
  # A failed S7 getter can leave its recursion guard on the original object.
  # Use its public class constructor for a fresh value, preserving the turn.
  constructor <- S7::S7_class(json[[1]])
  fresh <- constructor(data = json[[1]]@data, string = json[[1]]@string)
  failure <- tryCatch(
    {
      S7::prop(fresh, "parsed")
      NULL
    },
    error = identity
  )
  inherits(failure, "error") &&
    identical(class(failure), class(condition)) &&
    identical(conditionMessage(failure), conditionMessage(condition))
}
