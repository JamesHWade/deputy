#' @include value-properties.R delegation-input.R
NULL

#' Record what a subagent started with
#'
#' Holds what a subagent was given when a delegation started: the task,
#' evidence, system prompt, first message, provider, model and request
#' parameters, tool names, and its permission and context settings. A [LeadAgent] keeps one in memory for each
#' delegation; read them with `$get_subagent_contexts()`. A manifest covers
#' the starting point only, not what happened during the run.
#'
#' @param input The task, as a list of [DelegationInput] fields.
#' @param definition The definition's name, prompt, memory, initial prompt and
#'   skill names, plus an `id` hash.
#' @param sources The evidence given to the subagent, each with a SHA-256
#'   `digest` of its text.
#' @param scope The lead's `delegation_scope`.
#' @param system_prompt The subagent's system prompt, including memory and
#'   skills.
#' @param message The first message sent to the subagent, including the
#'   definition's `initial_prompt` and the evidence.
#' @param model The model name. Credentials are never recorded.
#' @param provider The name of the subagent's provider, such as `"OpenAI"`.
#' @param params The request parameters set with [ellmer::params()] on the
#'   subagent's chat, such as `reasoning_effort`; `extra_args` are left out.
#' @param tools Names of the subagent's tools.
#' @param policies A summary of the permission, context and [DelegationPolicy]
#'   settings, with hashes that identify them. Callbacks are not recorded.
#'   `binding$chat_settings` names the settings of the lead's chat that the
#'   subagent has (`carried`) and runs without (`left_out`), never their
#'   values.
#' @param size `text_bytes`, `manifest_bytes` and `estimated_tokens` (`NULL`
#'   when unknown). The token count is an estimate, not a billed count.
#' @param schema_version Format version; must be `2L`.
#' @details
#' To store a manifest, save `S7::props(x)` (plain lists) and rebuild it with
#' `do.call(DelegationManifest, record)`. A manifest includes the task and
#' evidence text, so check who may see it before showing it to users;
#' `$get_subagent_contexts(redact = TRUE)` leaves that text out.
#' @return A `DelegationManifest` object.
#' @export
DelegationManifest <- S7::new_class(
  "DelegationManifest",
  package = "deputy",
  properties = list(
    schema_version = readonly_property("schema_version", S7::class_integer),
    input = readonly_property("input", S7::class_list),
    definition = readonly_property("definition", S7::class_list),
    sources = readonly_property("sources", S7::class_list),
    scope = readonly_property("scope", S7::class_list),
    system_prompt = readonly_property("system_prompt", S7::class_character),
    message = readonly_property("message", S7::class_character),
    model = readonly_property("model", S7::class_character),
    tools = readonly_property("tools", S7::class_character),
    policies = readonly_property("policies", S7::class_list),
    size = readonly_property("size", S7::class_list),
    provider = readonly_property("provider", S7::class_character),
    params = readonly_property("params", S7::class_list)
  ),
  constructor = function(
    input,
    definition,
    sources,
    scope,
    system_prompt,
    message,
    model,
    tools,
    policies,
    size,
    provider = "",
    params = list(),
    schema_version = 2L
  ) {
    if (
      !is.numeric(schema_version) ||
        length(schema_version) != 1L ||
        is.na(schema_version) ||
        schema_version != 2 ||
        !is.null(attributes(schema_version))
    ) {
      delegation_input_abort(
        "invalid",
        "Unsupported delegation manifest schema."
      )
    }
    if (!is.list(params) || (length(params) && is.null(names(params)))) {
      delegation_input_abort("invalid", "params must be a named list.")
    }
    value <- S7::new_object(
      S7::S7_object(),
      schema_version = 2L,
      input = S7::props(do.call(DelegationInput, input)),
      definition = normalize_run_context(definition),
      sources = lapply(sources, normalize_run_context),
      scope = normalize_run_context(scope),
      system_prompt = delegation_text(
        system_prompt,
        "system_prompt",
        empty = TRUE
      ),
      message = delegation_text(message, "message"),
      model = delegation_text(model, "model", empty = TRUE),
      tools = delegation_strings(tools, "tools", max_entries = Inf),
      policies = normalize_run_context(policies),
      size = normalize_run_context(size),
      provider = delegation_text(provider, "provider", empty = TRUE),
      params = normalize_run_context(params)
    )
    freeze_value(value)
  }
)

prepare_delegation_manifest <- function(lead, definition, prepared, child) {
  private <- lead$.__enclos_env__$private
  context <- child$context_policy
  context_fields <- normalize_run_context(S7::props(context)[c(
    "max_tokens",
    "compact_to",
    "fallback",
    "estimator",
    "max_tool_result_bytes",
    "max_tool_result_image_bytes",
    "max_tool_result_images"
  )])
  permissions <- normalize_run_context(S7::props(child$permissions)[c(
    "mode",
    "file_read",
    "file_write",
    "bash",
    "r_code",
    "web",
    "install_packages",
    "tool_allowlist",
    "tool_denylist",
    "permission_prompt_tool_name"
  )])
  callback_present <- !is.null(child$permissions$can_use_tool)
  policy <- list(
    permissions_id = delegation_digest(permissions),
    permission_mode = permissions$mode,
    permission_callback_present = callback_present,
    fingerprint_scope = "declarative settings; excludes callbacks, credentials and offload path",
    context_policy_id = delegation_digest(context_fields),
    context_policy = context_fields,
    binding = child$.__enclos_env__$private$.delegation_binding
  )
  system_prompt <- child$get_system_prompt() %||% ""
  text_bytes <- nchar(system_prompt, type = "bytes") +
    nchar(prepared$message, type = "bytes")
  if (text_bytes > private$delegation_max_bytes) {
    delegation_input_abort(
      "oversized",
      paste(
        "The agent's instructions and this task are over the limit of",
        "{private$delegation_max_bytes} bytes (delegation_max_bytes).",
        "Send a shorter task."
      )
    )
  }
  estimated <- tryCatch(
    child$.__enclos_env__$private$context_token_count(list(prepared$message)),
    error = function(error) NULL
  )
  if (
    !is.null(estimated) &&
      !is.null(context$max_tokens) &&
      estimated > context$max_tokens
  ) {
    delegation_input_abort(
      "oversized",
      paste(
        "The agent's instructions and this task do not fit its context of",
        "{context$max_tokens} tokens (max_tokens). Send a shorter task."
      )
    )
  }
  fields <- list(
    input = S7::props(prepared$input),
    definition = list(
      name = definition$name,
      prompt = definition$prompt,
      memory = definition$memory,
      initial_prompt = definition$initial_prompt,
      skills = unname(vapply(
        definition$skills,
        function(skill) if (is.character(skill)) skill else skill$name,
        character(1)
      ))
    ),
    sources = prepared$sources,
    scope = private$delegation_scope,
    system_prompt = system_prompt,
    message = prepared$message,
    model = child$get_model() %||% "",
    tools = names(callable_tools(child$get_tools())) %||% character(),
    policies = policy,
    size = list(text_bytes = text_bytes, estimated_tokens = estimated),
    provider = delegation_chat_provider(child),
    params = delegation_chat_params(child)
  )
  # Hash the declarative source separately from executable tool closures.
  fields$definition$id <- delegation_digest(list(
    definition = fields$definition,
    provider = fields$provider,
    model = fields$model,
    params = fields$params,
    tools = fields$tools
  ))
  # Canonical constructor output is the export representation. Include the
  # count itself until its decimal width stabilizes.
  finalize_delegation_manifest(
    fields,
    max_bytes = private$delegation_max_bytes,
    abort_fn = function() {
      delegation_input_abort(
        "oversized",
        paste(
          "The agent's instructions, this task and its evidence are over the",
          "limit of {private$delegation_max_bytes} bytes",
          "(delegation_max_bytes). Send less."
        )
      )
    }
  )
}

finalize_delegation_manifest <- function(fields, max_bytes, abort_fn) {
  fields$size$manifest_bytes <- 0L
  repeat {
    manifest <- do.call(DelegationManifest, fields)
    manifest_bytes <- delegation_bytes(S7::props(manifest))
    if (identical(manifest_bytes, fields$size$manifest_bytes)) {
      break
    }
    fields$size$manifest_bytes <- manifest_bytes
  }
  if (manifest_bytes > max_bytes) {
    abort_fn()
  }
  manifest
}

# What a subagent runs with, read through its public provider and model.
# Chats that don't offer them, such as test doubles, record nothing.
delegation_chat_provider <- function(agent) {
  name <- tryCatch(agent$get_provider()@name, error = function(error) NULL)
  if (is_nonempty_string(name)) name else ""
}

delegation_chat_params <- function(agent) {
  params <- tryCatch(
    agent$get_model_object()@params,
    error = function(error) NULL
  )
  if (!is.list(params) || is.null(names(params))) {
    return(list())
  }
  params <- params[setdiff(names(params), "extra_args")]
  params <- Filter(
    function(value) is.atomic(value) && length(value) > 0L,
    params
  )
  # A manifest holds plain values: names (as on a named stop_sequences) and
  # other attributes say nothing about the request and fail validation.
  lapply(params, as.vector)
}

redact_delegation_manifest <- function(manifest) {
  if (is.null(manifest)) {
    return(NULL)
  }
  list(
    schema_version = manifest$schema_version,
    content_redacted = TRUE,
    definition_id = manifest$definition$id,
    provider = manifest$provider,
    model = manifest$model,
    params = manifest$params,
    tools = manifest$tools,
    size = manifest$size,
    policies = c(
      manifest$policies[c(
        "permissions_id",
        "permission_mode",
        "context_policy_id"
      )],
      list(
        binding = manifest$policies$binding[c(
          "resource_mode",
          "hooks",
          "permissions",
          "approval",
          "human_input",
          "chat",
          "chat_settings",
          "cleanup"
        )]
      )
    ),
    sources = lapply(manifest$sources, function(source) {
      source[c(
        "source_id",
        "revision",
        "owner_id",
        "conversation_id",
        "digest"
      )]
    })
  )
}

lead_subagent_contexts <- function(lead, delegation_id, view, redact) {
  view <- match.arg(view, c("initial", "current"))
  if (!is.logical(redact) || length(redact) != 1L || is.na(redact)) {
    delegation_input_abort("invalid", "redact must be TRUE or FALSE.")
  }
  if (redact && view != "initial") {
    delegation_input_abort(
      "invalid",
      "redact is only supported for initial manifests."
    )
  }
  private <- lead$.__enclos_env__$private
  runs <- unname(private$subagent_runs)
  if (!is.null(delegation_id)) {
    runs <- Filter(
      function(run) identical(run$delegation_id, delegation_id),
      runs
    )
  }
  lapply(runs, function(run) {
    if (view == "initial") {
      if (redact) redact_delegation_manifest(run$manifest) else run$manifest
    } else {
      child <- private$active_subagents[[run$delegation_id]]
      if (!is.null(child)) {
        list(
          system_prompt = child$get_system_prompt(),
          turns = child$get_context_turns()
        )
      } else {
        run$working_context
      }
    }
  })
}

register_dollar_prop(DelegationManifest)
