# Tools described to the model only when it asks (ADR-0041). The model has two
# tools, `search_tools` and `call_tool`, so its tool list never changes. Deputy
# reads a `call_tool` request as a request for the tool it names: one request,
# one record, one count, checked and shown under the real name and arguments.
# Only the model's own context keeps `call_tool`.

deputy_tool_search_marker <- new.env(parent = emptyenv())

on_request_names <- c(search = "search_tools", call = "call_tool")
# Up to this many names, `call_tool` lists them as the allowed values.
on_request_max_listed <- 100L
on_request_max_listed_chars <- 4000L
on_request_max_other_names <- 20L

on_request_abort <- function(message, ..., .envir = parent.frame()) {
  tool_registration_error(message, ..., .envir = .envir)
}

#' Describe tools only when the model asks
#'
#' Every registered tool's description and arguments are sent with every model
#' request. With dozens of tools, that costs money on each request and makes it
#' harder for the model to choose. `tools_on_request()` replaces a list of
#' tools with two:
#'
#' * `search_tools(query)` finds tools by the words in their names and
#'   descriptions, and returns the best matches with their arguments.
#' * `call_tool(name, arguments)` calls one of them.
#'
#' The two tools stay the same for the whole conversation, whatever the model
#' looks up, so the provider's prompt cache keeps working.
#'
#' @details
#' **Calls are checked as the real tool.** A call through `call_tool` is a call
#' to the tool it names. Permissions, `can_use_tool`, hooks, `tool_allowlist`,
#' `tool_denylist`, usage limits, tool cards, events and `$get_turns()` all see
#' that tool's own name, arguments and annotations. Events and hook contexts
#' also have `called_through = "call_tool"`. Searching gives the model no
#' access: a denied tool can be found, but not called.
#'
#' **Arguments** arrive as JSON text, because no provider can check them against
#' a tool it hasn't been shown. Deputy checks them before anything runs and
#' tells the model what to fix. The tool then gets the same R values as if it
#' had been registered directly.
#'
#' **Counting.** A call through `call_tool` counts once toward
#' `max_tool_calls`. So does a search. A search usually takes one more model
#' request too.
#'
#' **Search** puts tools whose exact name is in the query first. Then a word in
#' a tool's name counts for more than one in its description, and a rare word
#' for more than a common one. No model is called.
#'
#' Give all the tools to one call: an agent can have only one `search_tools` and
#' one `call_tool`. Some tools have to be registered directly instead: tools that
#' run on the provider's servers, tools that delegate to other agents
#' ([delegation_tool()], [background_tools()]), [tools_interactive()], and tools
#' named in [TrustedResults()].
#'
#' @section When to use it:
#' Leave tools the model needs in most conversations registered directly, and
#' put the long tail here. With fewer than about 20 tools, or when most of them
#' are used every time, register them all: the search costs more than it saves.
#'
#' @param tools A list of tools: your own, a package's, or an MCP server's, such
#'   as `connection$tools()` or [tools_mcp()] returns.
#' @param max_results The most tools one search describes. The names of further
#'   matches are listed without their arguments.
#' @return A named list of two ellmer tools, `search_tools` and `call_tool`, for
#'   an agent's `tools`, `$register_tools()`, or an [agent_definition()]'s
#'   `tools`. `call_tool` works only in an [Agent].
#' @seealso [McpConnection], [tools_preset()], [Permissions]
#' @export
#' @examples
#' lookup <- function(id) paste("Order", id, "has shipped.")
#' tools <- list(
#'   ellmer::tool(
#'     lookup,
#'     name = "order_status",
#'     description = "Look up the delivery status of an order.",
#'     arguments = list(id = ellmer::type_string("Order number"))
#'   ),
#'   ellmer::tool(
#'     function(id) paste("Refunded", id),
#'     name = "refund_order",
#'     description = "Refund an order.",
#'     arguments = list(id = ellmer::type_string("Order number"))
#'   )
#' )
#' on_request <- tools_on_request(tools)
#' cat(on_request$search_tools("delivery status"))
#'
#' \dontrun{
#' agent <- Agent$new(
#'   chat = ellmer::chat("anthropic/claude-sonnet-5-5"),
#'   tools = c(list(tool_read_file), on_request)
#' )
#' agent$run_sync("Has order 1042 shipped?")
#' }
tools_on_request <- function(tools, max_results = 5) {
  max_results <- validate_positive_int(max_results, "max_results", FALSE)
  if (!is.list(tools) || !length(tools)) {
    on_request_abort("{.arg tools} must be a list of one or more tools.")
  }
  tools <- validate_tool_batch(tools)
  for (tool in tools) {
    on_request_check_tool(tool)
  }
  catalog <- list(
    tools = tools,
    index = on_request_index(tools),
    max_results = max_results
  )

  search <- ellmer::tool(
    function(query) on_request_search(catalog, query),
    name = on_request_names[["search"]],
    description = on_request_search_description(tools),
    arguments = list(
      query = ellmer::type_string(
        "Words that describe what you need to do, or exact tool names."
      )
    ),
    convert = FALSE,
    annotations = ellmer::tool_annotations(
      title = "Search tools",
      read_only_hint = TRUE,
      destructive_hint = FALSE,
      open_world_hint = FALSE,
      idempotent_hint = TRUE
    )
  )
  attr(search, "deputy_internal_tool") <- deputy_tool_search_marker

  name_type <- if (
    length(tools) <= on_request_max_listed &&
      sum(nchar(names(tools))) <= on_request_max_listed_chars
  ) {
    ellmer::type_enum(names(tools), "The tool's name.")
  } else {
    ellmer::type_string("The tool's exact name, as search_tools gave it.")
  }
  call <- ellmer::tool(
    # An Agent replaces this with the call to the tool itself.
    function(name, arguments) {
      abort_tool_execution(
        "{.fn call_tool} works only as a tool call in a deputy {.cls Agent}.",
        tool_name = on_request_names[["call"]]
      )
    },
    name = on_request_names[["call"]],
    description = paste(
      "Call a tool that search_tools described.",
      "If you do not have its argument schema, look the tool up by name first."
    ),
    arguments = list(
      name = name_type,
      arguments = ellmer::type_string(paste(
        "The tool's arguments: a JSON object, written as text, that follows",
        "the tool's schema. Use {} for none."
      ))
    ),
    convert = FALSE
  )

  attr(search, "deputy_on_request") <- catalog
  attr(call, "deputy_on_request") <- catalog
  rlang::set_names(list(search, call), unname(on_request_names))
}

on_request_check_tool <- function(tool) {
  name <- tool@name
  reason <- if (inherits(tool, "ellmer::ToolBuiltIn")) {
    "runs on the provider's servers, so deputy cannot call it"
  } else if (!is.null(on_request_catalog_of(tool))) {
    "already looks up other tools"
  } else if (is_skill_loader(runtime_source_tool(tool))) {
    "lists the skills on offer, which the model must see to use one"
  } else if (name %in% on_request_names) {
    "has a name that {.fn tools_on_request} uses"
  } else if (
    !is.null(composition_tool_owner(tool)) || graph_tool_is_delegation(tool)
  ) {
    "delegates to other agents or manages their tasks"
  } else if (
    is_native_tool(tool) &&
      identical(normalize_native_tool_id(name), "ask_user")
  ) {
    "asks a person, which the model must be able to do at any time"
  }
  if (!is.null(reason)) {
    on_request_abort(
      c(
        paste0("Tool {.val {name}} ", reason, "."),
        "i" = "Register it directly instead."
      ),
      tool_name = name
    )
  }
  invisible(NULL)
}

# The tools behind a `search_tools` or `call_tool`, or NULL for another tool.
on_request_catalog_of <- function(tool) {
  if (is.null(tool)) {
    return(NULL)
  }
  attr(runtime_source_tool(tool), "deputy_on_request", exact = TRUE)
}

# The tools a registered set lets the model call through `call_tool`, by name.
# An MCP tool whose connection was replaced is no longer one of them.
on_request_tools <- function(tools) {
  catalog <- on_request_catalog_of(tools[[on_request_names[["call"]]]])$tools
  Filter(mcp_tool_is_current, catalog %||% list())
}

# Every tool the model can call: those registered and those on request.
callable_tools <- function(tools) {
  c(tools, on_request_tools(tools))
}

# A complete registry must hold both tools of one `tools_on_request()` call,
# and no name twice: a call's name decides which tool's rules apply to it.
check_on_request_tools <- function(tools) {
  catalogs <- lapply(on_request_names, function(name) {
    on_request_catalog_of(tools[[name]])
  })
  if (all(vapply(catalogs, is.null, logical(1)))) {
    return(invisible(NULL))
  }
  if (!identical(catalogs[["search"]]$tools, catalogs[["call"]]$tools)) {
    on_request_abort(c(
      "{.val search_tools} and {.val call_tool} must come from the same {.fn tools_on_request} call.",
      "i" = "Give all the tools to one call, and register both of the tools it returns."
    ))
  }
  both <- intersect(names(catalogs[["call"]]$tools), names(tools))
  if (length(both)) {
    on_request_abort(
      c(
        "{cli::qty(both)}Tool{?s} {.val {both}} {?is/are} both registered and available on request.",
        "i" = "Keep each tool in one place."
      ),
      tool_name = both[[1L]]
    )
  }
  invisible(NULL)
}

# Search --------------------------------------------------------------------

on_request_stop_words <- c(
  "a",
  "an",
  "and",
  "for",
  "from",
  "in",
  "of",
  "on",
  "or",
  "the",
  "to",
  "tool",
  "tools",
  "with"
)

# Lower-case words, with names such as `getOpenOrders` and `get_open_orders`
# split, and plural endings dropped.
on_request_words <- function(text) {
  text <- gsub("([a-z0-9])([A-Z])", "\\1 \\2", paste(text, collapse = " "))
  words <- strsplit(tolower(text), "[^\\p{L}\\p{N}]+", perl = TRUE)[[1L]]
  words <- words[nzchar(words)]
  long <- nchar(words) > 3L
  words[long] <- sub("ies$", "y", words[long])
  words[long] <- sub("(ss|sh|ch|x)es$", "\\1", words[long])
  words[long] <- sub("([^s])s$", "\\1", words[long])
  unique(words)
}

on_request_source <- function(tool) {
  source <- tool_metadata(tool)$source
  source$server %||% source$package
}

on_request_index <- function(tools) {
  lapply(tools, function(tool) {
    list(
      name = on_request_words(tool@name),
      text = on_request_words(c(
        tool@annotations$title,
        tool@description,
        on_request_source(tool)
      ))
    )
  })
}

# Names of the matching tools, best first. Ties keep the order the host gave.
on_request_rank <- function(index, query) {
  names <- names(index)
  pieces <- tolower(strsplit(trimws(query), "[\\s,;]+", perl = TRUE)[[1L]])
  exact <- names[match(pieces, tolower(names))]
  if (length(exact) && !anyNA(exact)) {
    return(unique(exact))
  }
  exact <- unique(exact[!is.na(exact)])

  words <- on_request_words(query)
  words <- words[!words %in% on_request_stop_words]
  score <- numeric(length(index))
  for (word in words) {
    hit <- vapply(
      index,
      function(entry) {
        if (on_request_has_word(entry$name, word)) {
          2
        } else if (on_request_has_word(entry$text, word)) {
          1
        } else {
          0
        }
      },
      numeric(1)
    )
    if (any(hit > 0)) {
      score <- score + hit * log(1 + length(index) / sum(hit > 0))
    }
  }
  ranked <- names[order(-score)][seq_len(sum(score > 0))]
  union(exact, ranked)
}

# A word of four letters or more also finds the longer words it begins.
on_request_has_word <- function(words, word) {
  any(words == word) ||
    (nchar(word) >= 4L && any(startsWith(words, word)))
}

on_request_search <- function(catalog, query) {
  if (!is_nonempty_string(query)) {
    ellmer::tool_reject("query must be one non-empty string.")
  }
  current <- vapply(catalog$tools, mcp_tool_is_current, logical(1))
  tools <- catalog$tools[current]
  ranked <- on_request_rank(catalog$index[current], query)
  shown <- utils::head(ranked, catalog$max_results)
  others <- utils::tail(ranked, -length(shown))
  answer <- if (length(shown)) {
    c(
      list(
        tools = unname(lapply(tools[shown], on_request_describe)),
        matches = length(ranked)
      ),
      if (length(others)) {
        list(
          other_matches = as.list(utils::head(
            others,
            on_request_max_other_names
          ))
        )
      },
      list(
        next_step = "Call one with call_tool(name, arguments). Its arguments must follow its schema."
      )
    )
  } else {
    list(
      tools = list(),
      matches = 0L,
      next_step = paste(
        "No tool matches. Try other words for the task, or a tool's exact name.",
        on_request_sources_text(tools)
      )
    )
  }
  json_text(answer)
}

on_request_describe <- function(tool) {
  list(
    name = tool@name,
    description = tool@description,
    arguments = type_schema(tool@arguments)
  )
}

on_request_sources_text <- function(tools) {
  sources <- vapply(
    tools,
    function(tool) on_request_source(tool) %||% "",
    character(1)
  )
  counts <- sort(table(sources[nzchar(sources)]), decreasing = TRUE)
  if (!length(counts)) {
    return(NULL)
  }
  counts <- utils::head(counts, 10L)
  paste0(
    "They come from ",
    paste0(names(counts), " (", counts, ")", collapse = ", "),
    if (sum(counts) < length(tools)) " and other sources",
    "."
  )
}

on_request_search_description <- function(tools) {
  paste(
    c(
      "Find tools that are not in your tool list.",
      length(tools),
      if (length(tools) == 1L) "more tool is" else "more tools are",
      "available through call_tool.",
      on_request_sources_text(tools),
      "Search before you decide that something cannot be done,",
      "and again whenever you no longer have a tool's argument schema."
    ),
    collapse = " "
  )
}

# A definition's `disallowed_tools` also name tools behind `call_tool`. The
# lookup is made again without them, and goes when nothing is left or when
# either of its own tools is disallowed.
on_request_without <- function(tools, disallowed) {
  lookup <- !vapply(
    tools,
    function(tool) is.null(on_request_catalog_of(tool)),
    logical(1)
  )
  if (!any(lookup)) {
    return(tools)
  }
  catalog <- on_request_catalog_of(tools[lookup][[1L]])
  kept <- catalog$tools[!tolower(names(catalog$tools)) %in% disallowed]
  if (sum(lookup) < 2L || !length(kept)) {
    return(tools[!lookup])
  }
  if (length(kept) == length(catalog$tools)) {
    return(tools)
  }
  c(tools[!lookup], tools_on_request(kept, catalog$max_results))
}

# Reading a call ------------------------------------------------------------

is_tool_request <- function(value) {
  S7::S7_inherits(value, ellmer::ContentToolRequest)
}

is_tool_result <- function(value) {
  S7::S7_inherits(value, ellmer::ContentToolResult)
}

# A `call_tool` request as a request for the tool it names. One that cannot be
# read that way, because the name or the JSON is wrong, stays as it is, and so
# does every other request. `tools` are the registered tools; without them, the
# request's own copy of `call_tool` says what it can call.
on_request_view <- function(request, tools = NULL) {
  if (
    !is_tool_request(request) ||
      !identical(request@name, on_request_names[["call"]])
  ) {
    return(request)
  }
  tool <- on_request_named_tool(request, tools)
  if (is.null(tool)) {
    return(request)
  }
  on_request_set_view(request, tool@name, tool)
}

on_request_set_view <- function(request, name, tool = NULL) {
  arguments <- on_request_parse(request@arguments[["arguments"]])
  if (is.null(arguments)) {
    return(request)
  }
  S7::set_props(
    request,
    name = name,
    arguments = arguments,
    tool = tool,
    extra = utils::modifyList(
      request@extra,
      list(deputy_on_request = on_request_names[["call"]])
    )
  )
}

# The same for a call already made, which keeps its tool's name after the
# registered tools change. The request's own copy of `call_tool` knows it, then
# the registered one, then the name noted when that copy was dropped.
on_request_view_past <- function(request, tools = NULL) {
  if (
    !is_tool_request(request) ||
      !identical(request@name, on_request_names[["call"]])
  ) {
    return(request)
  }
  name <- request@arguments[["name"]]
  if (!is_nonempty_string(name)) {
    return(request)
  }
  # A call to a tool whose MCP connection was since replaced is still its call.
  for (call_tool in list(request@tool, tools[[on_request_names[["call"]]]])) {
    tool <- on_request_catalog_of(call_tool)$tools[[name]]
    if (!is.null(tool)) {
      return(on_request_set_view(request, name, tool))
    }
  }
  if (identical(request@extra$deputy_on_request, name)) {
    return(on_request_set_view(request, name))
  }
  request
}

# Notes the tool a `call_tool` request called, for a copy of the request that
# loses its tool. A viewed request has the two names the other way around.
on_request_note <- function(request) {
  viewed <- on_request_view_past(request)
  if (is_tool_request(viewed) && !identical(viewed@name, request@name)) {
    request@extra$deputy_on_request <- viewed@name
  }
  request
}

on_request_named_tool <- function(request, tools = NULL) {
  tools <- tools %||%
    rlang::set_names(list(request@tool), on_request_names[["call"]])
  name <- request@arguments[["name"]]
  if (is_nonempty_string(name)) on_request_tools(tools)[[name]]
}

# The arguments as a list, or NULL when they are not a JSON object. A model
# that sends an object instead of its text has said the same thing.
on_request_parse <- function(arguments) {
  if (is_nonempty_string(arguments)) {
    arguments <- tryCatch(
      jsonlite::parse_json(arguments),
      error = function(error) NULL
    )
  } else if (is.null(arguments) || identical(arguments, "")) {
    arguments <- list()
  }
  if (
    !is.list(arguments) ||
      (length(arguments) > 0L && !rlang::is_named(arguments))
  ) {
    return(NULL)
  }
  arguments
}

# Whether a viewed request came through `call_tool`.
called_on_request <- function(request) {
  if (
    is_tool_request(request) &&
      identical(request@extra$deputy_on_request, on_request_names[["call"]])
  ) {
    on_request_names[["call"]]
  }
}

# Why a viewed request cannot run, in words the model can act on, or NULL.
on_request_problem <- function(request, tools) {
  if (!is_tool_request(request) || !is_nonempty_string(request@name)) {
    return(NULL)
  }
  available <- on_request_tools(tools)
  tool <- available[[request@name]]
  if (!is.null(tool)) {
    # The model skipped `call_tool`; the provider was never shown this tool.
    if (is.null(request@tool)) {
      return(paste0(
        "`",
        request@name,
        "` is not in your tool list. Call it with call_tool(name = \"",
        request@name,
        "\", arguments = \"<JSON object>\")."
      ))
    }
    problems <- schema_problems(request@arguments, type_schema(tool@arguments))
    if (length(problems)) {
      return(on_request_schema_problem(tool, problems))
    }
    return(NULL)
  }
  if (
    !identical(request@name, on_request_names[["call"]]) ||
      is.null(on_request_catalog_of(tools[[request@name]]))
  ) {
    return(NULL)
  }
  named <- on_request_named_tool(request, tools)
  if (!is.null(named)) {
    return(on_request_schema_problem(
      named,
      "`arguments` must be one JSON object, written as text."
    ))
  }
  name <- request@arguments[["name"]]
  if (!is_nonempty_string(name)) {
    return("`name` must be the name of one tool.")
  }
  name <- inspection_text(name, 128L)
  if (name %in% names(tools)) {
    return(paste0("`", name, "` is in your tool list. Call it directly."))
  }
  close <- agrep(name, names(available), ignore.case = TRUE, value = TRUE)
  paste0(
    "There is no tool named `",
    name,
    "`.",
    if (length(close)) {
      paste0(
        " Similar names: ",
        paste(utils::head(close, 5L), collapse = ", "),
        "."
      )
    },
    " Use search_tools to find the right one."
  )
}

on_request_schema_problem <- function(tool, problems) {
  paste0(
    "`",
    tool@name,
    "` did not run. ",
    paste(problems, collapse = " "),
    " Its arguments: ",
    json_text(type_schema(tool@arguments))
  )
}

# Shown and stored contents ---------------------------------------------------

on_request_view_content <- function(
  content,
  tools,
  view = on_request_view
) {
  if (is_tool_request(content)) {
    return(view(content, tools))
  }
  if (is_tool_result(content) && is_tool_request(content@request)) {
    viewed <- view(content@request, tools)
    if (!identical(viewed@name, content@request@name)) {
      content@request <- viewed
    }
  }
  content
}

on_request_view_past_content <- function(content, tools) {
  on_request_view_content(content, tools, on_request_view_past)
}

# The reverse, for turns that go back into the model's context: it called
# `call_tool`, and has no tool of the other name.
on_request_restore_content <- function(content, tools) {
  if (is_tool_result(content)) {
    if (!is.null(called_on_request(content@request))) {
      content@request <- on_request_restore_content(content@request, tools)
    }
    return(content)
  }
  if (is.null(called_on_request(content))) {
    return(content)
  }
  extra <- content@extra
  extra$deputy_on_request <- content@name
  arguments <- content@arguments
  call_tool <- tools[[on_request_names[["call"]]]]
  S7::set_props(
    content,
    name = on_request_names[["call"]],
    arguments = list(
      name = content@name,
      arguments = if (length(arguments)) json_text(arguments) else "{}"
    ),
    tool = if (!is.null(on_request_catalog_of(call_tool))) call_tool,
    extra = extra
  )
}

# Whether two records of a request are the same one. A pending approval names
# the tool the host is asked about; its saved turn has the model's `call_tool`.
on_request_same_record <- function(saved, viewed) {
  if (
    identical(viewed$props$extra$deputy_on_request, on_request_names[["call"]])
  ) {
    called <- saved$props$arguments
    return(
      identical(saved$props$id, viewed$props$id) &&
        identical(saved$props$name, on_request_names[["call"]]) &&
        identical(called[["name"]], viewed$props$name) &&
        identical(
          on_request_parse(called[["arguments"]]),
          viewed$props$arguments
        )
    )
  }
  identical(saved, viewed)
}

on_request_map_turns <- function(turns, tools, convert) {
  lapply(turns, function(turn) {
    calls <- vapply(
      turn@contents,
      function(content) {
        is_tool_request(content) || is_tool_result(content)
      },
      logical(1)
    )
    if (any(calls)) {
      contents <- turn@contents
      contents[calls] <- lapply(contents[calls], convert, tools = tools)
      turn@contents <- contents
    }
    turn
  })
}

on_request_view_turns <- function(turns, tools) {
  on_request_map_turns(turns, tools, on_request_view_past_content)
}

on_request_restore_turns <- function(turns, tools) {
  on_request_map_turns(turns, tools, on_request_restore_content)
}
