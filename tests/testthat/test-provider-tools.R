# Web searches and page fetches a provider runs inside a model request: which
# tools an agent accepts, and how it counts and reports their calls. Replies
# are real provider wire formats read by ellmer.

web_permissions <- function() {
  Permissions(web = TRUE, tool_allowlist = c("web_search", "web_fetch", "note"))
}

note_tool <- function(on_call = function() NULL) {
  ellmer::tool(
    function() {
      on_call()
      "noted"
    },
    name = "note",
    description = "Take a note",
    arguments = list(),
    annotations = ellmer::tool_annotations(
      read_only_hint = TRUE,
      destructive_hint = FALSE,
      open_world_hint = FALSE,
      idempotent_hint = TRUE
    )
  )
}

# A built-in tool whose request JSON the test chooses. A host can do the same
# to any tool ellmer makes.
provider_tool <- function(name, json) {
  tool <- ellmer::openai_tool_web_search()
  tool@name <- name
  tool@json <- json
  tool
}

sse_reply <- function(events) {
  lines <- vapply(
    events,
    function(event) {
      paste0(
        "event: ",
        event$type %||% event$event_type,
        "\ndata: ",
        jsonlite::toJSON(event, auto_unbox = TRUE, null = "null"),
        "\n\n"
      )
    },
    character(1)
  )
  list(
    status = 200L,
    headers = list("Content-Type" = "text/event-stream"),
    body = paste0(lines, collapse = "")
  )
}

claude_search <- function(query, id = "srv_1") {
  list(
    type = "server_tool_use",
    id = id,
    name = "web_search",
    input = list(query = query)
  )
}

claude_fetch <- function(url, id = "srv_2") {
  list(
    type = "server_tool_use",
    id = id,
    name = "web_fetch",
    input = list(url = url)
  )
}

claude_search_result <- function(id = "srv_1") {
  list(
    type = "web_search_tool_result",
    tool_use_id = id,
    content = list(list(
      type = "web_search_result",
      url = "https://example.com",
      title = "Example",
      encrypted_content = "abc"
    ))
  )
}

claude_text <- function(text) list(type = "text", text = text)

claude_note_call <- function(id = "tool_1") {
  list(
    type = "tool_use",
    id = id,
    name = "note",
    input = structure(list(), names = character())
  )
}

claude_reply <- function(..., stop_reason = "end_turn") {
  usage <- list(input_tokens = 10, output_tokens = 5)
  events <- list(list(
    type = "message_start",
    message = list(
      id = "msg",
      type = "message",
      role = "assistant",
      model = "claude-sonnet-5-5",
      content = list(),
      usage = usage
    )
  ))
  blocks <- list(...)
  for (i in seq_along(blocks)) {
    block <- blocks[[i]]
    delta <- NULL
    if (block$type == "text") {
      delta <- list(type = "text_delta", text = block$text)
      block$text <- ""
    } else if (block$type %in% c("tool_use", "server_tool_use")) {
      delta <- list(
        type = "input_json_delta",
        partial_json = as.character(
          jsonlite::toJSON(block$input, auto_unbox = TRUE)
        )
      )
      block$input <- structure(list(), names = character())
    }
    events <- c(
      events,
      list(list(
        type = "content_block_start",
        index = i - 1L,
        content_block = block
      )),
      if (!is.null(delta)) {
        list(list(
          type = "content_block_delta",
          index = i - 1L,
          delta = delta
        ))
      },
      list(list(type = "content_block_stop", index = i - 1L))
    )
  }
  sse_reply(c(
    events,
    list(
      list(
        type = "message_delta",
        delta = list(stop_reason = stop_reason),
        usage = usage
      ),
      list(type = "message_stop")
    )
  ))
}

# An unstreamed reply, as a structured request gets it.
claude_json_reply <- function(...) {
  list(
    status = 200L,
    headers = list("Content-Type" = "application/json"),
    body = as.character(jsonlite::toJSON(
      list(
        id = "msg",
        type = "message",
        role = "assistant",
        model = "claude-sonnet-5-5",
        content = list(...),
        stop_reason = "end_turn",
        usage = list(input_tokens = 10, output_tokens = 5)
      ),
      auto_unbox = TRUE
    ))
  )
}

claude_chat <- function(url = "http://127.0.0.1:1", ...) {
  ellmer::chat_anthropic(
    base_url = url,
    credentials = function() "fixture",
    model = "claude-sonnet-5-5",
    echo = "none",
    ...
  )
}

claude_agent <- function(
  server,
  ...,
  tools = list(
    ellmer::claude_tool_web_search(),
    ellmer::claude_tool_web_fetch(),
    note_tool()
  )
) {
  Agent$new(
    claude_chat(server$url),
    tools = tools,
    permissions = web_permissions(),
    ...
  )
}

provider_calls <- function(result) {
  lapply(
    Filter(function(e) e$type == "provider_tool_call", result$events),
    function(e) {
      e$data[intersect(
        c("tool_name", "query", "url", "provider", "request_number"),
        names(e$data)
      )]
    }
  )
}

event_types <- function(result) {
  vapply(result$events, function(event) event$type, character(1))
}

# Which tools are accepted ---------------------------------------------------

test_that("an agent accepts every search and fetch tool ellmer makes", {
  tools <- list(
    ellmer::claude_tool_web_search(max_uses = 2),
    ellmer::claude_tool_web_fetch(),
    ellmer::openai_tool_web_search(),
    ellmer::google_tool_web_search(),
    ellmer::google_tool_web_fetch()
  )
  for (tool in tools) {
    agent <- Agent$new(
      create_mock_chat(),
      tools = list(tool),
      permissions = web_permissions()
    )
    expect_named(agent$get_tools(), tool@name)
  }
})

test_that("a provider tool is judged by its type, not its name", {
  expect_refused <- function(json, message, name = "web_search") {
    expect_error(
      Agent$new(
        create_mock_chat(),
        tools = list(provider_tool(name, json)),
        permissions = web_permissions()
      ),
      message
    )
  }
  # Claude, OpenAI and Gemini code execution, and remote servers.
  expect_refused(
    list(type = "code_execution_20260521", name = "web_search"),
    "code_execution_20260521"
  )
  expect_refused(list(type = "code_interpreter"), "code_interpreter")
  expect_refused(list(code_execution = list()), "code_execution")
  expect_refused(list(type = "mcp", server_url = "https://x.test"), "mcp")
  # Something that isn't one tool.
  expect_refused(list(), "Unsupported provider-native tool")
  expect_refused(
    list(google_search = list(), code_execution = list()),
    "Unsupported provider-native tool"
  )
  # `typ` must not pass for `type`.
  expect_refused(list(types = "web_search"), "Unsupported")
  # A fetch tool can't use the permission given to searches.
  expect_refused(
    list(type = "web_fetch_20250910", name = "web_search"),
    "web_fetch"
  )
})

test_that("Claude search tools that code can call need direct calls only", {
  accept <- function(json) {
    Agent$new(
      create_mock_chat(),
      tools = list(provider_tool(json$name, json)),
      permissions = web_permissions()
    )
  }
  for (type in c("web_search_20260209", "web_search_20260318")) {
    json <- list(type = type, name = "web_search")
    expect_error(accept(json), "can run code")
    json$allowed_callers <- list("direct", "code_execution_20260120")
    expect_error(accept(json), "can run code")
    json$allowed_callers <- list("direct")
    expect_no_error(accept(json))
  }
  # The older type searches directly unless told otherwise.
  json <- list(type = "web_search_20250305", name = "web_search")
  expect_no_error(accept(json))
  json$allowed_callers <- list("code_execution_20260120")
  expect_error(accept(json), "can run code")
})

test_that("a refused provider tool leaves an agent's tools as they were", {
  agent <- Agent$new(
    create_mock_chat(),
    tools = list(note_tool()),
    permissions = web_permissions()
  )
  disguised <- provider_tool("web_search", list(type = "code_interpreter"))
  expect_error(agent$register_tool(disguised), "code_interpreter")
  expect_error(agent$set_tools(list(disguised)), "code_interpreter")
  expect_identical(
    setdiff(names(agent$get_tools()), "deputy_read_tool_result"),
    "note"
  )
})

# Tools set on the Chat itself -----------------------------------------------

code_tool_args <- function() {
  list(
    tools = list(list(
      type = "code_execution_20260521",
      name = "code_execution"
    ))
  )
}

test_that("an agent refuses a Chat whose requests carry their own tools", {
  chats <- list(
    tools = claude_chat(api_args = code_tool_args()),
    tools = claude_chat(
      params = do.call(ellmer::params, code_tool_args())
    ),
    mcp_servers = claude_chat(
      api_args = list(
        mcp_servers = list(list(type = "url", url = "https://x.test"))
      )
    ),
    container = claude_chat(
      api_args = list(container = list(skills = list(list(skill_id = "pdf"))))
    ),
    multi_agent = ellmer::chat_openai(
      model = "gpt-6.2-sol",
      credentials = function() "fixture",
      api_args = list(multi_agent = list(enabled = TRUE))
    ),
    agent = claude_chat(api_args = list(agent = "deep-research")),
    environment = claude_chat(api_args = list(environment = "remote")),
    toolConfig = claude_chat(
      api_args = list(toolConfig = list(tools = list(list(toolSpec = "x"))))
    )
  )
  for (i in seq_along(chats)) {
    error <- expect_error(Agent$new(chats[[i]]), class = "deputy_error")
    expect_match(conditionMessage(error), names(chats)[[i]], fixed = TRUE)
    # Say what to do instead.
    expect_match(conditionMessage(error), "tools_web(chat)", fixed = TRUE)
  }
})

test_that("an agent accepts a Chat with other request settings", {
  chat <- claude_chat(
    params = ellmer::params(max_tokens = 100, service_tier = "auto"),
    api_args = list(
      metadata = list(user_id = "u1"),
      tool_choice = list(type = "auto", tools = "note"),
      toolConfig = list(functionCallingConfig = list(mode = "AUTO")),
      tools = list()
    )
  )
  expect_no_error(Agent$new(chat))

  # A Chat made from a bare model name has no settings to check.
  named <- ellmer::Chat$new(
    provider = claude_chat()$get_provider(),
    model = "claude-sonnet-5-5"
  )
  expect_no_error(Agent$new(named))
})

test_that("every way to give an agent a Chat refuses the Chat's own tools", {
  with_tools <- function() claude_chat(api_args = code_tool_args())
  refused <- function(object) {
    expect_error(object, "run tools the agent can't check")
  }
  agent <- Agent$new(claude_chat())

  refused(agent$set_chat(with_tools()))
  refused(agent$initialize(with_tools()))
  refused(LeadAgent$new(with_tools()))
  refused(Agent$new(claude_chat(), fallback_chats = list(with_tools())))
  refused(ContextPolicy(summary_fallback_chats = list(with_tools())))
  refused(adopt_chat(
    with_tools(),
    agent,
    permissions = permissions_readonly(),
    usage_limits = UsageLimits(max_requests = 1),
    history = "fresh",
    callbacks = "replace"
  ))
  # The agent still has the Chat it started with.
  expect_identical(agent$get_model(), "claude-sonnet-5-5")
})

test_that("subagents refuse a Chat with its own tools before any request", {
  lead_server <- local_runtime_server(list(
    runtime_reply(
      tool = "delegate_to_agent",
      arguments = list(agent_name = "worker", task = "work")
    ),
    runtime_reply("lead done")
  ))
  child_server <- local_runtime_server(list(runtime_reply("child done")))
  lead <- LeadAgent$new(
    runtime_chat(lead_server),
    sub_agents = list(agent_definition("worker", "Works", "Work.")),
    delegation_policy = DelegationPolicy(
      chat = function(definition, context) {
        runtime_chat(child_server, api_args = code_tool_args())
      }
    ),
    permissions = permissions_full()
  )

  suppressWarnings(lead$run_sync("delegate"))
  result <- runtime_events(lead, "tool_end")[[1]]
  expect_match(
    conditionMessage(result$tool_error),
    "run tools the agent can't check"
  )

  expect_error(
    lead$parallel_delegate(c(worker = "work")),
    "run tools the agent can't check"
  )
  expect_length(child_server$requests(), 0L)
})

# Counting and events --------------------------------------------------------

test_that("Claude's searches and fetches count and are reported", {
  server <- local_runtime_server(list(claude_reply(
    claude_search("r news"),
    claude_search_result(),
    claude_fetch("https://example.com/a"),
    claude_text("Here.")
  )))
  agent <- claude_agent(server)

  result <- agent$run_sync("search")

  expect_identical(result$stop_reason, "complete")
  expect_match(result$response, "Here.", fixed = TRUE)
  expect_identical(result$usage$tool_calls, 2L)
  expect_identical(agent$usage()$tool_calls, 2L)
  expect_identical(
    provider_calls(result),
    list(
      list(
        tool_name = "web_search",
        query = "r news",
        provider = "Anthropic",
        request_number = 1L
      ),
      list(
        tool_name = "web_fetch",
        url = "https://example.com/a",
        provider = "Anthropic",
        request_number = 1L
      )
    )
  )
  # These never came to the agent's own tools.
  expect_length(result_tool_calls(result), 0L)
  expect_output(print(result), "provider_tool_calls: 2")
})

test_that("OpenAI's searches count and are reported", {
  search <- function(id, action) {
    list(
      type = "web_search_call",
      id = id,
      status = "completed",
      action = action
    )
  }
  output <- list(
    search("ws_1", list(type = "search", query = "r news")),
    search("ws_2", list(type = "open_page", url = "https://example.com/a")),
    list(
      type = "message",
      id = "msg",
      role = "assistant",
      status = "completed",
      content = list(list(type = "output_text", text = "Here."))
    )
  )
  server <- local_runtime_server(list(sse_reply(list(
    list(
      type = "response.output_text.delta",
      item_id = "msg",
      delta = "Here."
    ),
    list(
      type = "response.completed",
      response = list(
        id = "resp",
        object = "response",
        status = "completed",
        model = "gpt-6.2-sol",
        service_tier = "default",
        usage = list(
          input_tokens = 10,
          input_tokens_details = list(cached_tokens = 0),
          output_tokens = 5
        ),
        output = output
      )
    )
  ))))
  agent <- Agent$new(
    ellmer::chat_openai(
      base_url = server$url,
      credentials = function() "fixture",
      model = "gpt-6.2-sol",
      echo = "none"
    ),
    tools = list(ellmer::openai_tool_web_search()),
    permissions = web_permissions()
  )

  result <- agent$run_sync("search")

  expect_match(result$response, "Here.", fixed = TRUE)
  expect_identical(result$usage$tool_calls, 2L)
  calls <- provider_calls(result)
  expect_identical(calls[[1]]$query, "r news")
  expect_identical(calls[[2]]$tool_name, "web_fetch")
  expect_identical(calls[[2]]$url, "https://example.com/a")
  expect_identical(calls[[2]]$provider, "OpenAI")
})

test_that("each query and page in one Gemini step counts", {
  steps <- list(
    list(
      type = "google_search_call",
      id = "s1",
      arguments = list(queries = list("r news", "r blogs"))
    ),
    list(
      type = "url_context_call",
      id = "u1",
      arguments = list(urls = list("https://example.com/a"))
    ),
    list(
      type = "model_output",
      content = list(list(type = "text", text = "Here."))
    )
  )
  events <- c(
    list(list(
      event_type = "interaction.created",
      interaction = list(id = "int", model = "gemini-4-neon")
    )),
    lapply(seq_along(steps), function(i) {
      list(event_type = "step.start", index = i - 1L, step = steps[[i]])
    }),
    list(list(
      event_type = "interaction.completed",
      interaction = list(
        id = "int",
        status = "completed",
        usage = list(
          total_input_tokens = 10,
          total_cached_tokens = 0,
          total_output_tokens = 5,
          total_tokens = 15
        )
      )
    ))
  )
  server <- local_runtime_server(list(sse_reply(events)))
  agent <- Agent$new(
    ellmer::chat_google_gemini(
      base_url = server$url,
      credentials = function() "fixture",
      model = "gemini-4-neon",
      echo = "none"
    ),
    tools = list(
      ellmer::google_tool_web_search(),
      ellmer::google_tool_web_fetch()
    ),
    permissions = web_permissions()
  )

  result <- agent$run_sync("search")

  expect_identical(result$usage$tool_calls, 3L)
  calls <- provider_calls(result)
  expect_identical(
    lapply(calls, function(call) call$query %||% call$url),
    list("r news", "r blogs", "https://example.com/a")
  )
  expect_match(calls[[1]]$provider, "Google")
})

test_that("a structured request's searches count", {
  server <- local_runtime_server(list(
    claude_reply(
      claude_search("r news"),
      claude_search_result(),
      claude_text("Yes.")
    ),
    claude_json_reply(
      claude_search("r blogs"),
      claude_search_result(),
      claude_text('{"answer":"yes"}')
    )
  ))
  agent <- claude_agent(
    server,
    tools = list(ellmer::claude_tool_web_search())
  )

  result <- agent$run_sync(
    "search",
    type = ellmer::type_object(answer = ellmer::type_string())
  )

  expect_identical(result$structured_output, list(answer = "yes"))
  expect_identical(result$usage$tool_calls, 2L)
  expect_identical(
    lapply(provider_calls(result), function(call) call$query),
    list("r news", "r blogs")
  )
})

test_that("$run() yields provider calls before the run stops", {
  server <- local_runtime_server(list(claude_reply(
    claude_search("r news"),
    claude_search_result(),
    claude_text("Here.")
  )))
  agent <- claude_agent(server)

  types <- vapply(
    coro::collect(agent$run("search")),
    function(event) event$type,
    character(1)
  )

  expect_identical(sum(types == "provider_tool_call"), 1L)
  expect_lt(
    match("provider_tool_call", types),
    match("request_end", types)
  )
})

test_that("$chat() and $stream_async() count and still show the search", {
  reply <- claude_reply(
    claude_search("r news"),
    claude_search_result(),
    claude_text("Here.")
  )
  server <- local_runtime_server(list(reply, reply))
  agent <- claude_agent(server)

  agent$chat("search")
  expect_identical(agent$last_run()$usage$tool_calls, 1L)

  shown <- await_promise(coro::async_collect(
    agent$stream_async("again", stream = "content")
  ))
  expect_true(any(vapply(
    shown,
    inherits,
    logical(1),
    "ellmer::ContentToolRequestSearch"
  )))
  expect_identical(agent$last_run()$usage$tool_calls, 1L)
  expect_length(runtime_events(agent, "provider_tool_call"), 1L)
  expect_identical(agent$usage()$tool_calls, 2L)
})

# Limits ---------------------------------------------------------------------

test_that("provider calls stop a run before its next request", {
  server <- local_runtime_server(list(
    claude_reply(
      claude_search("one", "srv_1"),
      claude_search_result("srv_1"),
      claude_search("two", "srv_2"),
      claude_search_result("srv_2"),
      claude_note_call(),
      stop_reason = "tool_use"
    ),
    claude_reply(claude_text("never asked for"))
  ))
  noted <- 0L
  agent <- claude_agent(
    server,
    tools = list(
      ellmer::claude_tool_web_search(),
      note_tool(function() noted <<- noted + 1L)
    ),
    usage_limits = UsageLimits(max_tool_calls = 2, on_exceed = "stop")
  )

  result <- suppressWarnings(agent$run_sync("search"))

  expect_identical(result$stop_reason, "tool_call_limit")
  expect_length(server$requests(), 1L)
  # The two searches used up the allowance, so the local call didn't run.
  expect_identical(noted, 0L)
  expect_identical(result$usage$tool_calls, 3L)
  expect_equal(result$ending$limit, 2)
})

test_that("a run that answered over its tool limit keeps the answer", {
  server <- local_runtime_server(list(
    claude_reply(
      claude_search("one", "srv_1"),
      claude_search_result("srv_1"),
      claude_search("two", "srv_2"),
      claude_search_result("srv_2"),
      claude_text("Here.")
    ),
    claude_reply(claude_text("never asked for"))
  ))
  agent <- claude_agent(
    server,
    usage_limits = UsageLimits(max_tool_calls = 1, on_exceed = "wrap_up")
  )

  result <- suppressWarnings(agent$run_sync("search"))

  expect_identical(result$stop_reason, "tool_call_limit")
  expect_match(result$response, "Here.", fixed = TRUE)
  expect_length(server$requests(), 1L)
})

test_that("a search is counted once when its result comes a response later", {
  server <- local_runtime_server(list(
    claude_reply(
      claude_search("r news"),
      claude_note_call(),
      stop_reason = "tool_use"
    ),
    claude_reply(claude_search_result(), claude_text("Here."))
  ))
  agent <- claude_agent(server)

  result <- agent$run_sync("search")

  expect_identical(result$stop_reason, "complete")
  expect_identical(result$usage$tool_calls, 2L)
  expect_length(provider_calls(result), 1L)
  expect_length(result_tool_calls(result), 1L)
  expect_identical(agent$usage()$tool_calls, 2L)
})

test_that("a search in a response the host interrupts still counts", {
  server <- local_runtime_server(list(claude_reply(
    claude_search("r news"),
    claude_search_result(),
    claude_text("Here.")
  )))
  agent <- claude_agent(server)

  events <- agent$run("search")
  repeat {
    event <- events()
    if (coro::is_exhausted(event)) {
      break
    }
    if (
      identical(event$type, "content") &&
        inherits(event$content, "ellmer::ContentToolRequestSearch")
    ) {
      agent$interrupt()
    }
  }

  result <- agent$last_run()
  expect_identical(result$stop_reason, "interrupted")
  expect_identical(result$usage$tool_calls, 1L)
  expect_length(provider_calls(result), 1L)
})

test_that("a search in a response that fails part way still counts", {
  reply <- claude_reply(claude_search("r news"), claude_search_result())
  reply$body <- paste0(
    sub("event: message_delta.*$", "", reply$body),
    "event: error\ndata: ",
    '{"type":"error","error":{"type":"overloaded_error","message":"busy"}}',
    "\n\n"
  )
  server <- local_runtime_server(list(reply))
  agent <- claude_agent(server)

  expect_error(suppressWarnings(agent$run_sync("search")))

  result <- agent$last_run()
  expect_identical(result$usage$tool_calls, 1L)
  types <- event_types(result)
  expect_lt(match("provider_tool_call", types), match("stop", types))
})

test_that("PostModelRequest hooks see the count with the response's calls", {
  server <- local_runtime_server(list(claude_reply(
    claude_search("r news"),
    claude_search_result(),
    claude_text("Here.")
  )))
  agent <- claude_agent(server)
  seen <- NULL
  agent$add_hook(HookMatcher(
    "PostModelRequest",
    function(context) {
      seen <<- context$usage$tool_calls
      NULL
    },
    timeout = 0
  ))

  agent$run_sync("search")

  expect_identical(seen, 1L)
})

# Saved conversations --------------------------------------------------------

test_that("saving, loading and compacting never count a search again", {
  reply <- claude_reply(
    claude_search("r news"),
    claude_search_result(),
    claude_text("Here.")
  )
  server <- local_runtime_server(list(reply, reply))
  agent <- claude_agent(server)
  agent$run_sync("search")
  path <- withr::local_tempfile(fileext = ".rds")
  agent$save_session(path)

  restored <- claude_agent(server)
  restored$load_session(path)
  expect_identical(restored$usage()$tool_calls, 1L)

  second <- restored$run_sync("again")
  expect_identical(second$usage$tool_calls, 1L)
  expect_length(provider_calls(second), 1L)
  expect_identical(restored$usage()$tool_calls, 2L)

  restored$compact(keep_last = 1L, summary = "Searched for R news.")
  expect_identical(restored$usage()$tool_calls, 2L)
})

# What the CLI and traces show -----------------------------------------------

test_that("the CLI shows a provider's searches in verbose mode only", {
  withr::local_options(cli.num_colors = 1, cli.width = 200)
  event <- AgentEvent(
    "provider_tool_call",
    tool_name = "web_search",
    query = "r {news}",
    provider = "Anthropic"
  )
  debug <- character()
  quiet <- capture.output(
    cli_render_event(
      event,
      debug_log = function(...) debug <<- c(debug, paste0(...))
    ),
    type = "message"
  )
  verbose <- capture.output(
    cli_render_event(event, verbose = TRUE),
    type = "message"
  )

  expect_length(quiet, 0L)
  expect_identical(debug, "provider_tool_call: web_search r {news}")
  expect_match(verbose, "Anthropic ran", all = FALSE, fixed = TRUE)
  expect_match(verbose, "r {news}", all = FALSE, fixed = TRUE)
})

test_that("traces name the provider's tool but not what it looked up", {
  recorded <- list()
  span <- list(add_event = function(name, attributes) {
    recorded[[name]] <<- attributes
  })
  trace_governance_event(
    span,
    AgentEvent(
      "provider_tool_call",
      run_id = "run_1",
      tool_name = "web_search",
      query = "private query",
      provider = "Anthropic"
    )
  )
  expect_identical(
    recorded,
    list(
      deputy.provider_tool_call = list(
        run_id = "run_1",
        tool_name = "web_search"
      )
    )
  )
})
