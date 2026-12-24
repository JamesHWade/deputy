# Which settings of a lead's chat reach a subagent whose definition names a
# "provider/model". Subagents that copy the lead's chat keep all of them, and
# a DelegationPolicy(chat = ) function decides for itself.

# The name ellmer gives a provider, by the prefix `ellmer::chat()` knows it by.
ellmer_provider_names <- c(
  anthropic = "Anthropic",
  aws_bedrock = "AWS/Bedrock",
  azure_openai = "Azure/OpenAI",
  claude = "Anthropic",
  cloudflare = "Cloudflare",
  databricks = "Databricks",
  deepseek = "DeepSeek",
  google_gemini = "Google/Gemini",
  google_vertex = "Google/Vertex",
  groq = "Groq",
  huggingface = "HuggingFace",
  lmstudio = "LM Studio",
  mistral = "Mistral",
  ollama = "Ollama",
  openai = "OpenAI",
  openrouter = "OpenRouter",
  perplexity = "Perplexity",
  portkey = "PortkeyAI",
  posit = "Posit",
  snowflake = "Snowflake/Cortex",
  vllm = "VLLM"
)

# ellmer builds these connections for one model (Azure puts it in the URL), so
# another model needs a connection of its own.
model_bound_providers <- c("AWS/Bedrock", "Azure/OpenAI", "PortkeyAI")

# Request fields about the account or the end user, which hold for any model
# of the provider. Other fields, such as Claude's `thinking`, may not suit the
# subagent's model.
account_request_fields <- c(
  # Where a request is processed, and what the provider keeps of it.
  "inference_geo",
  "prompt_cache_retention",
  "provider",
  "store",
  # Who it is for.
  "labels",
  "metadata",
  "safety_identifier",
  "user",
  "user_metadata",
  # What the provider checks, and the service it gives.
  "moderation",
  "safety_settings",
  "safetySettings",
  "service_tier"
)

# Fields that limit where the provider may process a request: Claude's data
# residency, and OpenRouter's choice of hosts and their data policy.
boundary_request_fields <- c("inference_geo", "provider")

# The public APIs of companies that serve their own models. A lead that sends
# its requests anywhere else, such as a gateway, a router, a cloud account or
# a local server, does so because the host chose it.
public_api_hosts <- c(
  "api.anthropic.com",
  "api.deepseek.com",
  "api.mistral.ai",
  "api.openai.com",
  "api.perplexity.ai",
  "generativelanguage.googleapis.com"
)

# A chat's connection and the extra fields of its requests, read through
# ellmer's public accessors. NULL for a chat without them. This holds
# credentials: report the names in it, never the values.
chat_request_settings <- function(chat) {
  provider <- tryCatch(chat$get_provider(), error = function(error) NULL)
  if (!inherits(provider, "ellmer::Provider")) {
    return(NULL)
  }
  model <- tryCatch(chat$get_model_object(), error = function(error) NULL)
  fields <- list()
  if (inherits(model, "ellmer::Model")) {
    # `ellmer::params()` keeps names it doesn't know in `extra_args`, and
    # ellmer sends those too. `api_args` wins over them.
    fields <- as.list(model@params[["extra_args"]])
    fields[names(model@extra_args)] <- model@extra_args
  }
  list(provider = provider, fields = fields)
}

# The settings beside `api_args` that a new connection would not have, by the
# name of the ellmer argument that sets them.
connection_setting_names <- function(provider) {
  tier <- if ("service_tier" %in% S7::prop_names(provider)) {
    provider@service_tier
  }
  c(
    if (length(provider@extra_headers)) "api_headers",
    if (length(tier) && !identical(tier, "auto")) "service_tier"
  )
}

# All of a chat's settings by name, for a subagent that copies the chat.
chat_setting_names <- function(chat) {
  settings <- chat_request_settings(chat)
  if (is.null(settings)) {
    return(character())
  }
  unique(c(
    "base_url",
    "credentials",
    connection_setting_names(settings$provider),
    names(settings$fields)
  ))
}

definition_on_provider <- function(definition, settings) {
  prefix <- sub("/.*$", "", definition$model)
  identical(unname(ellmer_provider_names[prefix]), settings$provider@name)
}

# Two URLs with the same identifier send requests to the same place. Bedrock
# serves some models from another host in the same region.
endpoint_id <- function(url) {
  url <- tolower(url)
  bedrock <- "^https://bedrock-(runtime|mantle)\\.([^./]+)\\..*$"
  if (grepl(bedrock, url)) {
    return(sub(bedrock, "bedrock \\2", url))
  }
  sub("^([a-z]+://[^/]+).*$", "\\1", url)
}

endpoint_is_public <- function(url) {
  sub("^https://", "", endpoint_id(url)) %in% public_api_hosts
}

# Refuse a subagent whose requests would leave where the host sent the lead's.
# The definition's provider name settles it, except on the lead's own provider
# when ellmer has to build a new connection: then `chat` is that connection.
check_subagent_boundary <- function(
  definition,
  settings,
  chat = NULL,
  call = rlang::caller_env()
) {
  new <- chat_request_settings(chat)
  if (is.null(settings)) {
    return(invisible(NULL))
  }
  url <- settings$provider@base_url
  on_provider <- definition_on_provider(definition, settings)
  if (on_provider) {
    lost <- if (
      !is.null(new) &&
        !identical(endpoint_id(url), endpoint_id(new$provider@base_url))
    ) {
      "base_url"
    }
  } else {
    lost <- c(
      if (!endpoint_is_public(url)) "base_url",
      intersect(boundary_request_fields, names(settings$fields))
    )
  }
  if (!length(lost)) {
    return(invisible(NULL))
  }
  # Routers and gateways name models the way `ellmer::chat()` names providers.
  prefix <- names(ellmer_provider_names)[
    match(settings$provider@name, ellmer_provider_names)
  ]
  own_id <- paste0(prefix, "/", definition$model)
  abort_deputy(
    c(
      "Subagent {.val {definition$name}} can't use the model {.val {definition$model}} without dropping a limit on where the lead's requests go.",
      "x" = "A new chat for it wouldn't have {.arg {lost}} from the lead's chat.",
      if ("base_url" %in% lost && !on_provider && !is.na(prefix)) {
        c(
          "i" = "If that is a model id on the lead's provider, use {.val {own_id}}."
        )
      },
      "i" = "To allow it, build the subagent's chat yourself with {.code DelegationPolicy(chat = )}."
    ),
    class = "delegation_binding",
    call = call
  )
}

# The settings a definition's chat starts from: those of the lead's chat, or of
# a chat a fallback replaced when only that one is on the definition's provider.
lead_settings_for <- function(definition, chat, left = list()) {
  current <- chat_request_settings(chat)
  Find(
    function(settings) definition_on_provider(definition, settings),
    Filter(Negate(is.null), c(list(current), left))
  ) %||%
    current
}

# Build the chat of a subagent whose definition names a "provider/model". On
# the lead's provider it uses the lead's own connection (endpoint, credentials
# and headers) with a new model. `left` holds the settings of chats a fallback
# replaced, so an outage doesn't change where a subagent's requests go.
# Returns the chat, and the names of the lead's settings it has and lacks.
build_provider_model_chat <- function(
  definition,
  chat,
  left = list(),
  call = rlang::caller_env()
) {
  settings <- lead_settings_for(definition, chat, left)
  on_provider <- !is.null(settings) &&
    definition_on_provider(definition, settings)
  fields <- settings$fields
  carried <- if (on_provider) {
    fields[names(fields) %in% account_request_fields]
  } else {
    list()
  }
  params <- if (length(definition$params)) definition$params
  connection <- if (!is.null(settings)) {
    connection_setting_names(settings$provider)
  }

  if (on_provider && !settings$provider@name %in% model_bound_providers) {
    model <- sub("^[^/]*/", "", definition$model)
    built <- ellmer::Chat$new(
      provider = settings$provider,
      model = ellmer::Model(
        name = model,
        params = params %||% list(),
        extra_args = carried
      )
    )
    # Lets a provider with more than one API pick the one for this model.
    built$set_model(model)
    connection <- c("base_url", "credentials", connection)
  } else {
    if (!on_provider) {
      check_subagent_boundary(definition, settings, call = call)
    }
    built <- tryCatch(
      if (on_provider) {
        ellmer::chat(
          definition$model,
          params = params,
          api_args = carried,
          api_headers = settings$provider@extra_headers
        )
      } else {
        ellmer::chat(definition$model, params = params)
      },
      error = function(e) {
        cli_abort(
          c(
            "Failed to create chat for sub-agent {.val {definition$name}}",
            "x" = "Invalid model: {.val {definition$model}}",
            "i" = "{conditionMessage(e)}"
          ),
          call = call
        )
      }
    )
    if (on_provider) {
      check_subagent_boundary(definition, settings, built, call = call)
    }
  }

  kept <- if (on_provider) c(connection, names(carried)) else character()
  list(
    chat = built,
    carried = unique(kept),
    left_out = setdiff(c(connection, names(fields)), kept)
  )
}

# Said once for each definition and set of names, not for each delegation.
warn_settings_left_out <- function(definition, left_out) {
  if (!length(left_out)) {
    return(invisible(NULL))
  }
  cli_warn(
    c(
      "Subagent {.val {definition$name}} runs without some settings of the lead's chat.",
      "!" = "Not used with {.val {definition$model}}: {.arg {left_out}}.",
      "i" = "Set the model's own settings with {.code agent_definition(params = )}. For the rest, build the subagent's chat with {.code DelegationPolicy(chat = )}."
    ),
    class = "deputy_settings_left_out",
    .frequency = "once",
    .frequency_id = paste(
      c(
        "deputy_settings_left_out",
        definition$name,
        definition$model,
        left_out
      ),
      collapse = "|"
    )
  )
}
