# Tools a provider runs inside a model request: which ones an Agent accepts,
# and the count and events kept for their calls. Deputy sees these calls only
# in the response, after they ran.

# The provider-run tools Deputy accepts, by the type in the JSON a request
# carries, with the name each one goes by. The type says what the tool is; its
# name is only a label. Only searches and page fetches are here because
# ellmer 0.5.2 reads no other provider-run results: a response with code
# execution, file search or MCP results ends the run with an error.
provider_tool_types <- c(
  # Claude
  web_search_20250305 = "web_search",
  web_search_20260209 = "web_search",
  web_search_20260318 = "web_search",
  web_fetch_20250910 = "web_fetch",
  web_fetch_20260209 = "web_fetch",
  web_fetch_20260309 = "web_fetch",
  web_fetch_20260318 = "web_fetch",
  # OpenAI
  web_search = "web_search",
  web_search_2025_08_26 = "web_search",
  # Gemini
  google_search = "web_search",
  url_context = "web_fetch"
)

# Claude's versions that call search and fetch from code the provider runs,
# unless `allowed_callers` says otherwise.
# https://platform.claude.com/docs/en/agents-and-tools/tool-use/server-tools
provider_tool_types_run_code <- c(
  "web_search_20260209",
  "web_search_20260318",
  "web_fetch_20260209",
  "web_fetch_20260309",
  "web_fetch_20260318"
)

# Claude and OpenAI name the type in a field; Gemini's type is the field.
provider_tool_type <- function(tool) {
  json <- tool@json
  if (!is.list(json)) {
    return(NULL)
  }
  type <- json[["type"]] %||% names(json)
  if (is_nonempty_string(type)) type
}

provider_tool_runs_code <- function(tool) {
  callers <- unlist(tool@json[["allowed_callers"]])
  if (is.null(callers)) {
    return(provider_tool_type(tool) %in% provider_tool_types_run_code)
  }
  !identical(unique(callers), "direct")
}

# Refuse a provider-run tool that isn't a plain web search or page fetch.
# Returns the name permissions know it by.
check_provider_tool <- function(tool) {
  type <- provider_tool_type(tool)
  known <- if (!is.null(type) && type %in% names(provider_tool_types)) {
    provider_tool_types[[type]]
  }
  if (is.null(known)) {
    cli_abort(c(
      "Unsupported provider-native tool: {.val {tool@name}}",
      "x" = "Its type is {.val {type %||% 'unknown'}}, which isn't a web search or web fetch tool Deputy knows.",
      "i" = "Deputy can't check or stop what a tool does on the provider's servers."
    ))
  }
  if (!identical(normalize_native_tool_id(tool@name), known)) {
    cli_abort(c(
      "Unsupported provider-native tool: {.val {tool@name}}",
      "x" = "Its type, {.val {type}}, is a {.val {known}} tool, and permissions go by the name.",
      "i" = "Name it {.val {known}}, as ellmer does."
    ))
  }
  if (provider_tool_runs_code(tool)) {
    cli_abort(c(
      "Provider-native tool {.val {tool@name}} can run code on the provider's servers.",
      "x" = "Claude calls {.val {type}} from code unless {.field allowed_callers} is only {.val direct}.",
      "i" = "Set {.code tool@json$allowed_callers <- list(\"direct\")}, or use the tool as ellmer makes it."
    ))
  }
  known
}

# Request fields that give the provider tools, or a place to run them. ellmer
# adds a Chat's own fields to every request, so they would skip the checks
# above and stay when Deputy takes an Agent's tools away.
provider_action_fields <- c(
  "tools",
  # Claude: remote MCP servers, and the container code and skills run in.
  "mcp_servers",
  "container",
  # OpenAI: subagents the provider starts.
  "multi_agent",
  # Gemini: an agent that runs in place of the model, and its machine.
  "agent",
  "environment"
)

# Every Chat an Agent uses comes through here (validate_chat()). Other fields,
# such as service tiers, metadata and reasoning settings, are the host's.
check_chat_request_fields <- function(chat) {
  # An Agent is a Chat too, and the one it wraps was checked already.
  if (inherits(chat, "Agent") || !is.function(chat$get_model_object)) {
    return(invisible(chat))
  }
  model <- chat$get_model_object()
  # `ellmer::Chat$new()` also takes a bare model name, which has no fields.
  if (!S7::S7_inherits(model)) {
    return(invisible(chat))
  }
  # `ellmer::params()` puts names it doesn't know in `extra_args`, and ellmer
  # sends those too.
  fields <- c(model@extra_args, model@params[["extra_args"]])
  fields <- fields[lengths(fields) > 0L]
  found <- intersect(names(fields), provider_action_fields)
  # Bedrock keeps its tools one level down. Gemini has a field of the same
  # name that holds only settings.
  configs <- Filter(is.list, fields[names(fields) %in% "toolConfig"])
  if (any(lengths(lapply(configs, `[[`, "tools")) > 0L)) {
    found <- c(found, "toolConfig")
  }
  if (length(found)) {
    abort_deputy(c(
      "This Chat lets the provider run tools the agent can't check.",
      "x" = "Its requests carry {.field {found}}, set through {.arg api_args} or {.fn ellmer::params}.",
      "i" = "Create the Chat without {cli::qty(found)}{?that field/those fields}.",
      "i" = "For web search or fetch, use the agent's {.arg tools}: {.code tools_web(chat)} for the provider's own, which {.fn Permissions} must allow, or {.code tools_web()} for tools that also work in subagents."
    ))
  }
  invisible(chat)
}

is_provider_tool_call <- function(content) {
  inherits(
    content,
    c("ellmer::ContentToolRequestSearch", "ellmer::ContentToolRequestFetch")
  )
}

# Count and record the calls in a response. ellmer gives one request content
# per query or page, whatever the provider and whether or not the reply is
# streamed; results are not counted, because Claude can return one in the
# response after the call's.
record_provider_tool_calls <- function(agent, turns) {
  private <- agent$.__enclos_env__$private
  state <- private$current_run_state
  state$request_open <- FALSE
  calls <- unlist(
    lapply(turns, function(turn) {
      if (inherits(turn, "ellmer::AssistantTurn")) {
        Filter(is_provider_tool_call, turn@contents)
      }
    }),
    recursive = FALSE
  )
  # ellmer adds content to the turn after Deputy has read it, so a reply
  # stopped on a call has streamed one more than its turn holds.
  if (length(state$request_provider_calls) > length(calls)) {
    calls <- state$request_provider_calls
  }
  private$current_provider_tool_calls <-
    private$current_provider_tool_calls + length(calls)
  for (call in calls) {
    target <- if (inherits(call, "ellmer::ContentToolRequestSearch")) {
      list(tool_name = "web_search", query = call@query)
    } else {
      list(tool_name = "web_fetch", url = call@url)
    }
    private$record_run_event(do.call(
      private$agent_event,
      c(
        list("provider_tool_call"),
        target,
        list(
          provider = agent$provider()$name,
          request_number = state$request_number
        )
      )
    ))
  }
  invisible(NULL)
}

# A request that was stopped or failed part way may never reach
# end_model_request(), but the calls in the reply so far ran.
record_unfinished_provider_tool_calls <- function(agent, state) {
  if (isTRUE(state$request_open)) {
    turns <- agent$.__enclos_env__$private$.chat$get_turns()
    record_provider_tool_calls(
      agent,
      turns[seq_along(turns) > state$request_turns_before]
    )
  }
  invisible(NULL)
}

# Tool calls of the active run: those that came to Deputy and those the
# provider ran.
run_tool_calls <- function(private) {
  private$current_tool_calls + private$current_provider_tool_calls
}
