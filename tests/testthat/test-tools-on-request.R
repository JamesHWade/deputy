# `call_tool` requests go through real ellmer producers against a local
# server, so these tests see what a model, a policy and a host each see.

lookup_tool <- function(name, description, run, arguments, ...) {
  ellmer::tool(
    run,
    description,
    arguments = arguments,
    name = name,
    annotations = ellmer::tool_annotations(
      read_only_hint = TRUE,
      open_world_hint = FALSE,
      ...
    )
  )
}

# Forty tools with one of interest, `weather_forecast`; `calls` records its
# arguments.
forty_tools <- function(calls = new.env()) {
  calls$seen <- list()
  topics <- c("invoice", "customer", "shipment", "ticket", "warehouse")
  others <- lapply(1:39, function(i) {
    topic <- topics[[(i - 1L) %% length(topics) + 1L]]
    lookup_tool(
      sprintf("%s_report_%02d", topic, i),
      sprintf("Return %s report %d for one region and month.", topic, i),
      function(region, month = NULL) paste(region, month),
      list(
        region = ellmer::type_string("Region code, such as EMEA"),
        month = ellmer::type_string("Month as YYYY-MM", required = FALSE)
      )
    )
  })
  forecast <- lookup_tool(
    "weather_forecast",
    "Forecast the weather for a city.",
    function(city, days = 1L) {
      calls$seen <- c(calls$seen, list(list(city = city, days = days)))
      paste(city, "will be sunny for", days, "days")
    },
    list(
      city = ellmer::type_string("City name"),
      days = ellmer::type_integer("Number of days", required = FALSE)
    ),
    title = "Weather"
  )
  append(others, list(forecast), after = 20L)
}

call_reply <- function(id, name, arguments = "{}") {
  runtime_tool_calls_reply(list(list(
    id = id,
    name = "call_tool",
    arguments = list(name = name, arguments = arguments)
  )))
}

search_reply <- function(id, query) {
  runtime_tool_calls_reply(list(list(
    id = id,
    name = "search_tools",
    arguments = list(query = query)
  )))
}

sent_tools <- function(server) {
  vapply(
    server$requests(),
    function(request) json_text(request$body$tools),
    character(1)
  )
}

tool_message <- function(server, index) {
  message <- utils::tail(server$requests()[[index]]$body$messages, 1L)[[1L]]
  expect_identical(message$role, "tool")
  message$content
}

# One start event for each call.
started_calls <- function(agent) {
  starts <- runtime_events(agent, "tool_start")
  ids <- vapply(starts, function(event) event$tool_call_id, character(1))
  starts[!duplicated(ids)]
}

tool_requests <- function(turns) {
  contents <- unlist(lapply(turns, function(turn) turn@contents))
  Filter(
    function(content) inherits(content, "ellmer::ContentToolRequest"),
    contents
  )
}

forecast_replies <- function(answer = "done") {
  list(
    call_reply("c1", "weather_forecast", '{"city": "Oslo"}'),
    runtime_reply(answer)
  )
}

test_that("a model finds, corrects and uses one tool of forty", {
  calls <- new.env()
  server <- local_runtime_server(list(
    search_reply("c1", "weather in a city"),
    call_reply("c2", "weather_forecast", '{"town": "Oslo", "days": "two"}'),
    call_reply("c3", "weather_forecast", '{"city": "Oslo", "days": 2}'),
    runtime_reply("Sunny in Oslo.")
  ))
  agent <- Agent$new(
    runtime_chat(server),
    tools = tools_on_request(forty_tools(calls))
  )
  # ellmer warns about the call the model has to correct.
  result <- suppressWarnings(agent$run_sync("What is the weather in Oslo?"))

  expect_identical(trimws(result$response), "Sunny in Oslo.")
  expect_identical(calls$seen, list(list(city = "Oslo", days = 2L)))

  found <- jsonlite::parse_json(tool_message(server, 2L))
  expect_identical(found$tools[[1L]]$name, "weather_forecast")
  expect_identical(found$tools[[1L]]$arguments$required, list("city"))

  problem <- tool_message(server, 3L)
  expect_match(problem, "`city` is required", fixed = TRUE)
  expect_match(problem, "`town` is not an argument", fixed = TRUE)
  expect_match(problem, "`days` must be an integer, not a string", fixed = TRUE)
  expect_match(tool_message(server, 4L), "Oslo will be sunny for 2 days")

  # One tool list for the whole conversation, and a much smaller one.
  sent <- sent_tools(server)
  expect_length(unique(sent), 1L)
  registered <- local_runtime_server(list(runtime_reply()))
  Agent$new(runtime_chat(registered), tools = forty_tools())$run_sync("Hi")
  expect_lt(nchar(sent[[1L]]), nchar(sent_tools(registered)) / 4)

  # The host sees the tool that ran.
  starts <- started_calls(agent)
  expect_identical(
    unname(vapply(starts, function(event) event$tool_name, character(1))),
    c("search_tools", "weather_forecast", "weather_forecast")
  )
  expect_identical(starts[[3L]]$tool_input, list(city = "Oslo", days = 2L))
  expect_null(starts[[1L]]$called_through)
  expect_identical(starts[[3L]]$called_through, "call_tool")
  ends <- runtime_events(agent, "tool_end")
  expect_identical(ends[[3L]]$called_through, "call_tool")
  expect_identical(ends[[3L]]$tool_name, "weather_forecast")
  expect_identical(result$usage$tool_calls, 3L)
})

test_that("every permission check and hook refuses a call by the real name", {
  deny_seen <- function(seen) {
    function(tool_name, tool_input, context) {
      seen$calls <- c(
        seen$calls,
        list(list(
          name = tool_name,
          input = tool_input,
          through = context$called_through,
          read_only = context$tool_annotations$read_only_hint
        ))
      )
    }
  }
  callback <- new.env()
  hook <- new.env()
  policies <- list(
    denylist = list(
      permissions = Permissions(tool_denylist = "weather_forecast")
    ),
    allowlist = list(permissions = Permissions(tool_allowlist = "read_file")),
    readonly = list(permissions = permissions_readonly()),
    lookup = list(permissions = Permissions(tool_denylist = "call_tool")),
    can_use_tool = list(
      permissions = Permissions(
        can_use_tool = function(tool_name, tool_input, context) {
          deny_seen(callback)(tool_name, tool_input, context)
          PermissionResultDeny(reason = "Not today")
        }
      )
    ),
    hook = list(
      hook = HookMatcher(
        "PreToolUse",
        pattern = "^weather_forecast$",
        callback = function(tool_name, tool_input, context) {
          deny_seen(hook)(tool_name, tool_input, context)
          HookResultPreToolUse(permission = "deny", reason = "Not today")
        }
      )
    )
  )
  reasons <- c(
    denylist = "`weather_forecast` is not allowed: it is on the tool_denylist",
    allowlist = "`weather_forecast` is not allowed: it is not on the tool_allow",
    readonly = "`weather_forecast` is not allowed: this agent is in readonly",
    lookup = "`call_tool` is not allowed: it is on the tool_denylist",
    can_use_tool = "Not today",
    hook = "Not today"
  )
  for (case in names(policies)) {
    calls <- new.env()
    server <- local_runtime_server(forecast_replies())
    agent <- Agent$new(
      runtime_chat(server),
      tools = tools_on_request(forty_tools(calls)),
      permissions = policies[[case]]$permissions %||% Permissions()
    )
    if (!is.null(policies[[case]]$hook)) {
      agent$add_hook(policies[[case]]$hook)
    }
    suppressWarnings(agent$run_sync("Go"))
    expect_length(calls$seen, 0L)
    expect_match(
      tool_message(server, 2L),
      reasons[[case]],
      fixed = TRUE,
      info = case
    )
    expect_identical(started_calls(agent)[[1L]]$tool_name, "weather_forecast")
  }
  expected <- list(list(
    name = "weather_forecast",
    input = list(city = "Oslo"),
    through = "call_tool",
    read_only = TRUE
  ))
  expect_identical(callback$calls, expected)
  expect_identical(hook$calls, expected)
})

test_that("search works in every mode, and allowing a tool by name lets it run", {
  for (mode in c("readonly", "plan")) {
    calls <- new.env()
    server <- local_runtime_server(c(
      list(search_reply("c0", "weather")),
      forecast_replies()
    ))
    agent <- Agent$new(
      runtime_chat(server),
      tools = tools_on_request(forty_tools(calls)),
      permissions = Permissions(
        mode = mode,
        tool_allowlist = "weather_forecast"
      )
    )
    agent$run_sync("Go")
    expect_match(tool_message(server, 2L), "weather_forecast")
    expect_identical(calls$seen, list(list(city = "Oslo", days = 1L)))
  }
  server <- local_runtime_server(list(
    search_reply("c0", "weather"),
    runtime_reply()
  ))
  agent <- Agent$new(
    runtime_chat(server),
    tools = tools_on_request(forty_tools()),
    permissions = Permissions(tool_denylist = "search_tools")
  )
  suppressWarnings(agent$run_sync("Go"))
  expect_match(
    tool_message(server, 2L),
    "`search_tools` is not allowed: it is on the tool_denylist"
  )
})

test_that("a file tool on request keeps its path rules", {
  directory <- withr::local_tempdir()
  outside <- withr::local_tempfile()
  write <- function(path) {
    json_text(list(path = path, content = "text"))
  }
  server <- local_runtime_server(list(
    call_reply("c1", "write_file", write(outside)),
    call_reply("c2", "write_file", write("inside.txt")),
    runtime_reply()
  ))
  agent <- Agent$new(
    runtime_chat(server),
    tools = tools_on_request(list(tool_write_file)),
    permissions = permissions_standard(directory),
    working_dir = directory
  )
  suppressWarnings(agent$run_sync("Go"))
  expect_false(file.exists(outside))
  expect_true(file.exists(file.path(directory, "inside.txt")))
})

test_that("a tool gets the values it would get if it were registered", {
  received <- list()
  arguments <- list(
    text = ellmer::type_string(),
    count = ellmer::type_integer(),
    unit = ellmer::type_enum(c("day", "hour")),
    numbers = ellmer::type_array(ellmer::type_number()),
    flags = ellmer::type_array(ellmer::type_boolean(), required = FALSE),
    units = ellmer::type_array(ellmer::type_enum(c("day", "hour"))),
    grid = ellmer::type_array(ellmer::type_array(ellmer::type_integer())),
    rows = ellmer::type_array(ellmer::type_object(
      id = ellmer::type_integer(),
      label = ellmer::type_string(required = FALSE)
    )),
    range = ellmer::type_object(
      from = ellmer::type_string(),
      to = ellmer::type_string(required = FALSE)
    )
  )
  json <- paste0(
    '{"text":"a","count":3,"unit":"day","numbers":[1,2.5],',
    '"units":["hour"],"grid":[[1,2],[]],',
    '"rows":[{"id":1,"label":"x"},{"id":2}],"range":{"from":"a"}}'
  )
  for (convert in c(TRUE, FALSE)) {
    make <- function(key) {
      ellmer::tool(
        rlang::new_function(
          rlang::pairlist2(
            text = ,
            count = ,
            unit = ,
            numbers = ,
            flags = NULL,
            units = ,
            grid = ,
            rows = ,
            range =
          ),
          quote({
            received[[key]] <<- as.list(environment())
            "ok"
          })
        ),
        "Take many types.",
        arguments = arguments,
        name = "take",
        convert = convert,
        annotations = ellmer::tool_annotations(
          read_only_hint = TRUE,
          open_world_hint = FALSE
        )
      )
    }
    ordinary <- local_runtime_server(list(
      runtime_tool_calls_reply(list(list(
        id = "c1",
        name = "take",
        arguments = jsonlite::parse_json(json)
      ))),
      runtime_reply()
    ))
    Agent$new(runtime_chat(ordinary), tools = list(make("ordinary")))$run_sync(
      "Go"
    )
    looked_up <- local_runtime_server(list(
      call_reply("c1", "take", json),
      runtime_reply()
    ))
    Agent$new(
      runtime_chat(looked_up),
      tools = tools_on_request(list(make("looked_up")))
    )$run_sync("Go")
    expect_length(received, 2L)
    expect_identical(received$looked_up, received$ordinary)
    received <- list()
  }
})

test_that("a call the model can fix says how, and runs nothing", {
  checked <- character()
  cases <- list(
    list("weather_forecst", "{}", "There is no tool named `weather_forecst`"),
    list("weather_forecst", "{}", "Similar names: weather_forecast"),
    list("weather_forecast", "city: Oslo", "must be one JSON object"),
    list("weather_forecast", '["Oslo"]', "must be one JSON object"),
    list("weather_forecast", "{}", "`city` is required"),
    list("weather_forecast", '{"city": null}', "`city` is required"),
    list("read_file", "{}", "`read_file` is in your tool list")
  )
  calls <- new.env()
  server <- local_runtime_server(c(
    lapply(seq_along(cases), function(i) {
      call_reply(paste0("c", i), cases[[i]][[1L]], cases[[i]][[2L]])
    }),
    list(
      runtime_tool_calls_reply(list(list(
        id = "direct",
        name = "weather_forecast",
        arguments = list(city = "Oslo")
      ))),
      runtime_reply()
    )
  ))
  agent <- Agent$new(
    runtime_chat(server),
    tools = c(list(tool_read_file), tools_on_request(forty_tools(calls))),
    permissions = Permissions(can_use_tool = function(tool_name, ...) {
      checked <<- c(checked, tool_name)
      PermissionResultAllow()
    })
  )
  suppressWarnings(agent$run_sync("Go"))
  for (i in seq_along(cases)) {
    expect_match(tool_message(server, i + 1L), cases[[i]][[3L]], fixed = TRUE)
  }
  expect_match(
    tool_message(server, length(cases) + 2L),
    'Call it with call_tool(name = "weather_forecast"',
    fixed = TRUE
  )
  expect_length(calls$seen, 0L)
  expect_length(checked, 0L)
})

test_that("a call through call_tool counts once toward max_tool_calls", {
  calls <- new.env()
  server <- local_runtime_server(list(
    search_reply("c1", "weather"),
    call_reply("c2", "weather_forecast", '{"city": "Oslo"}'),
    call_reply("c3", "weather_forecast", '{"city": "Bergen"}'),
    runtime_reply()
  ))
  agent <- Agent$new(
    runtime_chat(server),
    tools = tools_on_request(forty_tools(calls)),
    usage_limits = UsageLimits(max_tool_calls = 2)
  )
  result <- suppressWarnings(agent$run_sync("Go"))
  expect_length(calls$seen, 1L)
  expect_identical(result$usage$tool_calls, 3L)
})

test_that("OpenAI, Claude and Gemini get the same tool list in every request", {
  sse <- function(events, named = FALSE) {
    list(
      status = 200L,
      headers = list("Content-Type" = "text/event-stream"),
      body = paste0(
        vapply(
          events,
          function(event) {
            paste0(
              if (named) paste0("event: ", event$type, "\n"),
              "data: ",
              json_text(event),
              "\n\n"
            )
          },
          character(1)
        ),
        collapse = ""
      )
    )
  }
  openai <- function(id, name, arguments) {
    output <- if (is.null(name)) {
      list(
        type = "message",
        id = id,
        role = "assistant",
        content = list(list(type = "output_text", text = "Sunny."))
      )
    } else {
      list(
        type = "function_call",
        id = id,
        call_id = id,
        name = name,
        arguments = json_text(arguments)
      )
    }
    sse(list(list(
      type = "response.completed",
      response = list(
        id = id,
        model = "gpt-6.2-sol",
        status = "completed",
        output = list(output),
        usage = list(input_tokens = 1, output_tokens = 1, total_tokens = 2)
      )
    )))
  }
  claude <- function(id, name, arguments) {
    block <- if (is.null(name)) {
      list(type = "text", text = "")
    } else {
      list(
        type = "tool_use",
        id = id,
        name = name,
        input = structure(list(), names = character())
      )
    }
    delta <- if (is.null(name)) {
      list(type = "text_delta", text = "Sunny.")
    } else {
      list(type = "input_json_delta", partial_json = json_text(arguments))
    }
    sse(
      list(
        list(
          type = "message_start",
          message = list(
            id = id,
            type = "message",
            role = "assistant",
            model = "claude-opus-5-5",
            content = list(),
            usage = list(input_tokens = 1, output_tokens = 1)
          )
        ),
        list(type = "content_block_start", index = 0L, content_block = block),
        list(type = "content_block_delta", index = 0L, delta = delta),
        list(type = "content_block_stop", index = 0L),
        list(
          type = "message_delta",
          delta = list(
            stop_reason = if (is.null(name)) "end_turn" else "tool_use"
          ),
          usage = list(output_tokens = 1)
        ),
        list(type = "message_stop")
      ),
      named = TRUE
    )
  }
  gemini <- function(id, name, arguments) {
    step <- if (is.null(name)) {
      list(
        type = "model_output",
        content = list(list(type = "text", text = "Sunny."))
      )
    } else {
      list(
        type = "function_call",
        id = id,
        name = name,
        arguments = json_text(arguments)
      )
    }
    status <- if (is.null(name)) "completed" else "requires_action"
    sse(list(
      list(event_type = "interaction.created", interaction = list(id = id)),
      list(event_type = "step.start", index = 0L, step = step),
      list(
        event_type = "interaction.completed",
        interaction = list(
          status = status,
          usage = list(total_input_tokens = 1, total_tokens = 2)
        )
      )
    ))
  }
  key <- function() "fixture"
  providers <- list(
    openai = list(openai, function(url) {
      ellmer::chat_openai(
        base_url = url,
        model = "gpt-6.2-sol",
        credentials = key,
        echo = "none"
      )
    }),
    claude = list(claude, function(url) {
      ellmer::chat_anthropic(
        base_url = url,
        model = "claude-opus-5-5",
        credentials = key,
        echo = "none"
      )
    }),
    gemini = list(gemini, function(url) {
      ellmer::chat_google_gemini(
        base_url = url,
        model = "gemini-4-neon",
        credentials = key,
        echo = "none"
      )
    })
  )
  for (provider in names(providers)) {
    reply <- providers[[provider]][[1L]]
    calls <- new.env()
    # The provider is asked to count the context's tokens before the second
    # request; this server can't.
    server <- local_runtime_server(c(
      list(reply("c1", "search_tools", list(query = "weather"))),
      list(
        runtime_failure(404L),
        reply(
          "c2",
          "call_tool",
          list(name = "weather_forecast", arguments = '{"city": "Oslo"}')
        ),
        reply("c3", NULL)
      )
    ))
    agent <- Agent$new(
      providers[[provider]][[2L]](server$url),
      tools = tools_on_request(forty_tools(calls))
    )
    result <- agent$run_sync("Weather in Oslo?")
    expect_identical(trimws(result$response), "Sunny.", info = provider)
    expect_length(calls$seen, 1L)
    asked <- Filter(
      function(request) !is.null(request$body$tools),
      server$requests()
    )
    sent <- vapply(
      asked,
      function(request) json_text(request$body$tools),
      character(1)
    )
    expect_identical(length(sent), 3L, info = provider)
    expect_length(unique(sent), 1L)
    expect_match(sent[[1L]], "weather_forecast", fixed = TRUE)
    # The model's own context still says what it called.
    expect_match(
      json_text(asked[[3L]]$body[c("input", "messages")]),
      "call_tool",
      fixed = TRUE
    )
  }
})

test_that("every way of running shows the real tool, and only the model's context keeps call_tool", {
  run <- list(
    run = function(agent) collect_agent_events(agent$run("Go")),
    run_async = function(agent) await_promise(agent$run_async("Go")),
    chat = function(agent) agent$chat("Go"),
    chat_async = function(agent) await_promise(agent$chat_async("Go")),
    stream = function(agent) coro::collect(agent$stream("Go")),
    stream_async = function(agent) {
      collect_async_stream(agent$stream_async("Go", stream = "content"))
    }
  )
  for (way in names(run)) {
    calls <- new.env()
    observed <- list()
    server <- local_runtime_server(forecast_replies())
    agent <- Agent$new(
      runtime_chat(server),
      tools = tools_on_request(forty_tools(calls))
    )
    agent$on_tool_request(function(request) {
      observed$request <<- request
    })
    agent$on_tool_result(function(result) observed$result <<- result@request)
    shown <- run[[way]](agent)
    if (way == "stream_async") {
      is_result <- vapply(
        shown,
        inherits,
        logical(1),
        "ellmer::ContentToolResult"
      )
      observed$streamed <- shown[[which(is_result)]]@request
      observed$streamed_request <- shown[[which(is_result) - 1L]]
    }
    observed$turn <- tool_requests(agent$get_turns())[[1L]]
    observed$result_turn <- agent$get_turns()[[3L]]@contents[[1L]]@request
    observed$last_run <- tool_requests(agent$last_run()$turns)[[1L]]

    expect_length(calls$seen, 1L)
    for (place in names(observed)) {
      request <- observed[[place]]
      info <- paste(way, place)
      expect_identical(request@name, "weather_forecast", info = info)
      expect_identical(request@arguments, list(city = "Oslo"), info = info)
      expect_identical(request@tool@annotations$title, "Weather", info = info)
      expect_identical(
        request@extra$deputy_on_request,
        "call_tool",
        info = info
      )
    }
    expect_identical(
      tool_requests(agent$get_context_turns())[[1L]]@name,
      "call_tool"
    )
  }
})

test_that("a conversation survives being saved, restored and given back", {
  calls <- new.env()
  tools <- tools_on_request(forty_tools(calls))
  make <- function(server) Agent$new(runtime_chat(server), tools = tools)
  agent <- make(local_runtime_server(forecast_replies("Sunny.")))
  agent$run_sync("Go")
  path <- withr::local_tempfile(fileext = ".rds")
  agent$save_session(path)
  recorded <- lapply(agent$get_turns(), ellmer::contents_record)

  restore <- list(
    session = function(agent) agent$load_session(path),
    turns = function(agent) {
      agent$set_turns(lapply(
        recorded,
        ellmer::contents_replay,
        tools = agent$get_tools()
      ))
    }
  )
  for (how in names(restore)) {
    server <- local_runtime_server(forecast_replies("Still sunny."))
    second <- make(server)
    restore[[how]](second)
    expect_identical(
      tool_requests(second$get_turns())[[1L]]@name,
      "weather_forecast",
      info = how
    )
    second$run_sync("Again")
    sent <- server$requests()[[1L]]$body$messages
    call <- Filter(function(message) length(message$tool_calls) > 0L, sent)
    sent_call <- call[[1L]]$tool_calls[[1L]]$`function`
    expect_identical(sent_call$name, "call_tool", info = how)
    expect_identical(
      jsonlite::parse_json(
        jsonlite::parse_json(sent_call$arguments)$arguments
      ),
      list(city = "Oslo"),
      info = how
    )
  }
  expect_length(calls$seen, 3L)
})

test_that("a finished call keeps its tool's name when the tools change", {
  other <- lookup_tool(
    "weather_forecast_v2",
    "Forecast the weather.",
    function() "rain",
    list()
  )
  shown <- function(agent) {
    turns <- agent$get_turns()
    request <- tool_requests(turns)[[1L]]
    list(
      request@name,
      request@arguments,
      turns[[3L]]@contents[[1L]]@request@name
    )
  }
  expected <- list(
    "weather_forecast",
    list(city = "Oslo"),
    "weather_forecast"
  )
  make <- function(replies = forecast_replies()) {
    server <- local_runtime_server(replies, .local_envir = parent.frame())
    agent <- Agent$new(
      runtime_chat(server),
      tools = tools_on_request(forty_tools())
    )
    agent$run_sync("Go")
    list(agent = agent, server = server)
  }

  # No tools, then other tools to look up.
  agent <- make()$agent
  agent$set_tools(list())
  expect_identical(shown(agent), expected)
  agent$set_tools(tools_on_request(list(other)))
  expect_identical(shown(agent), expected)

  # A compacted or saved copy holds no tool, and still knows the name.
  path <- withr::local_tempfile(fileext = ".rds")
  agent$save_session(path)
  agent$compact(keep_last = 0L, summary = "Asked for a forecast.")
  agent$set_tools(list())
  expect_identical(shown(agent), expected)
  empty <- local_runtime_server(list(runtime_reply()))
  loaded <- Agent$new(runtime_chat(empty))
  loaded$load_session(path)
  expect_identical(shown(loaded), expected)

  # Given back without the tools, the model's context has its own call.
  used <- make(c(forecast_replies(), list(runtime_reply("again"))))
  used$agent$set_tools(list())
  used$agent$set_turns(used$agent$get_turns())
  expect_identical(shown(used$agent), expected)
  used$agent$run_sync("Again")
  sent <- Filter(
    function(message) length(message$tool_calls) > 0L,
    used$server$requests()[[3L]]$body$messages
  )[[1L]]$tool_calls[[1L]]$`function`
  expect_identical(sent$name, "call_tool")
  expect_identical(
    jsonlite::parse_json(sent$arguments)$name,
    "weather_forecast"
  )
})

test_that("a clone's observers see calls to the clone's own tools", {
  only_here <- lookup_tool(
    "tide_table",
    "Tides for a harbor.",
    function() "high at noon",
    list(),
    title = "Tides"
  )
  server <- local_runtime_server(list(
    call_reply("c1", "tide_table"),
    runtime_reply()
  ))
  agent <- Agent$new(
    runtime_chat(server),
    tools = tools_on_request(forty_tools())
  )
  seen <- list()
  agent$on_tool_request(function(request) {
    seen$request <<- request
  })
  agent$on_tool_result(function(result) seen$result <<- result@request)
  copy <- agent$clone()
  copy$set_tools(tools_on_request(list(only_here)))
  copy$run_sync("Go")
  for (request in seen[c("request", "result")]) {
    expect_identical(request@name, "tide_table")
    expect_identical(request@tool@annotations$title, "Tides")
  }
})

test_that("results keep the real tool's name when they are cleared or offloaded", {
  big <- lookup_tool(
    "big_export",
    "Export rows.",
    function() strrep("row ", 4000),
    list()
  )
  server <- local_runtime_server(list(
    call_reply("c1", "big_export"),
    runtime_reply()
  ))
  agent <- Agent$new(
    runtime_chat(server),
    tools = tools_on_request(list(big)),
    context_policy = ContextPolicy(
      max_tool_result_bytes = 2000,
      offload_dir = withr::local_tempdir()
    )
  )
  notice <- NULL
  agent$add_hook(HookMatcher("Notification", function(message, context) {
    notice <<- context
  }))
  agent$run_sync("Go")
  expect_identical(notice$code, "tool_result_offloaded")
  expect_identical(notice$tool_name, "big_export")
  expect_identical(
    agent$microcompact(keep_last = 0L, keep_tools = "big_export")$cleared,
    0L
  )
  expect_identical(agent$microcompact(keep_last = 0L)$cleared, 1L)
})

test_that("subagents and retained agents can look tools up", {
  calls <- new.env()
  lead_server <- local_runtime_server(list(
    runtime_reply(
      tool = "delegate_to_agent",
      arguments = list(agent_name = "forecaster", task = "Weather in Oslo?")
    ),
    runtime_reply("Sunny.")
  ))
  child_server <- local_runtime_server(c(
    list(call_reply("c0", "invoice_report_01", '{"region": "EMEA"}')),
    forecast_replies("It will be sunny.")
  ))
  lead <- LeadAgent$new(
    runtime_chat(lead_server),
    sub_agents = list(agent_definition(
      "forecaster",
      "Forecasts weather",
      "Forecast the weather.",
      tools = tools_on_request(forty_tools(calls)),
      disallowed_tools = "invoice_report_01"
    )),
    delegation_policy = DelegationPolicy(chat = function(...) {
      runtime_chat(child_server)
    }),
    delegation_disclosure = DelegationDisclosure(
      authorize = function(requester, scope) TRUE
    )
  )
  suppressWarnings(lead$run_sync("Go"))
  expect_length(calls$seen, 1L)
  # A tool the definition disallows is not on offer.
  expect_match(tool_message(child_server, 2L), "There is no tool named")
  expect_no_match(sent_tools(child_server)[[1L]], "invoice_report_01")
  view <- lead$inspect_subagents("host", transcript = TRUE)[[1L]]
  names <- vapply(
    tool_requests(view$turns),
    function(request) request@name,
    character(1)
  )
  expect_identical(utils::tail(names, 1L), "weather_forecast")

  owner <- Agent$new(
    runtime_chat(local_runtime_server(list(runtime_reply()))),
    permissions = Permissions(tool_denylist = "weather_forecast")
  )
  server <- local_runtime_server(forecast_replies())
  specialist <- Agent$new(
    runtime_chat(server),
    tools = tools_on_request(forty_tools(calls))
  )
  handle <- owner$retain_agent(specialist, UsageLimits(max_requests = 4))
  suppressWarnings(owner$continue_agent(
    handle,
    "Weather?",
    UsageLimits(max_requests = 4)
  ))
  # The owner's denylist applies to the tool, not to the lookup.
  expect_length(calls$seen, 0L)
  expect_match(tool_message(server, 2L), "weather_forecast")
})

test_that("a pending approval names the real tool and resumes it", {
  directory <- withr::local_tempdir()
  sent <- character()
  send <- ellmer::tool(
    function(to, text) {
      sent <<- c(sent, paste(to, text))
      "sent"
    },
    "Send a message.",
    arguments = list(to = ellmer::type_string(), text = ellmer::type_string()),
    name = "send_message",
    convert = FALSE,
    annotations = ellmer::tool_annotations(
      destructive_hint = FALSE,
      open_world_hint = FALSE
    )
  )
  server <- local_runtime_server(list(
    call_reply("c1", "send_message", '{"to": "Ana", "text": "Hi"}'),
    runtime_reply("Sent it."),
    call_reply("c2", "send_message", '{"to": "Bo", "text": "Hi"}'),
    runtime_reply("Fine.")
  ))
  make <- function() {
    Agent$new(
      runtime_chat(server),
      tools = tools_on_request(list(send)),
      permissions = Permissions(can_use_tool = function(tool_name, ...) {
        PermissionResultPending("Check the message")
      }),
      approval_dir = directory,
      working_dir = directory,
      session_id = "session",
      agent_id = "agent"
    )
  }
  agent <- make()
  agent$run_sync("Tell Ana hi")
  pending <- agent$pending_approval()
  expect_identical(pending$request$name, "send_message")
  expect_identical(
    pending$request$tool_input %||% pending$request$arguments,
    list(to = "Ana", text = "Hi")
  )
  expect_length(sent, 0L)

  # A new process can resume it, with edited arguments.
  resumed <- make()
  result <- resumed$resume_approval(
    pending$source$path,
    "approve",
    tool_input = list(to = "Ana", text = "Hello")
  )
  expect_identical(sent, "Ana Hello")
  expect_identical(trimws(result$response), "Sent it.")
  # The model sees its own call_tool request, with the arguments that ran.
  messages <- server$requests()[[2L]]$body$messages
  call <- Filter(function(message) length(message$tool_calls) > 0L, messages)
  call <- call[[1L]]$tool_calls[[1L]]$`function`
  expect_identical(call$name, "call_tool")
  expect_match(call$arguments, "Hello")

  resumed$run_sync("Tell Bo hi")
  denied <- resumed$resume_approval(
    resumed$pending_approval()$source$path,
    "deny"
  )
  expect_identical(trimws(denied$response), "Fine.")
  expect_identical(sent, "Ana Hello")
})

test_that("an MCP server's tools can be looked up, within what the host admitted", {
  config <- mcp_test_config("tools")
  server <- local_runtime_server(list(
    search_reply("c0", "fixture state"),
    call_reply("c1", "state", '{"operation": "set", "value": "alpha"}'),
    call_reply("c2", "state", '{"operation": 1}'),
    runtime_reply()
  ))
  agent <- Agent$new(runtime_chat(server))
  connection <- McpConnection$new(
    config$path,
    "fixture",
    agent,
    tools = "state"
  )
  withr::defer(connection$close())
  agent$register_tools(tools_on_request(connection$tools()))
  suppressWarnings(await_promise(agent$run_async("Go"), timeout = 30))

  expect_match(
    sent_tools(server)[[1L]],
    "They come from fixture (1).",
    fixed = TRUE
  )
  found <- jsonlite::parse_json(tool_message(server, 2L))$tools[[1L]]
  expect_identical(found$arguments$properties$operation$type, "string")
  expect_identical(found$arguments$required, list("operation"))
  expect_match(tool_message(server, 3L), "alpha")
  expect_match(tool_message(server, 4L), "`operation` must be a string")

  # Another agent cannot use this agent's connection through the lookup.
  other <- Agent$new(runtime_chat(server))
  expect_error(
    other$register_tools(tools_on_request(connection$tools())),
    class = "deputy_error"
  )
})

test_that("tools_on_request() refuses tools it cannot stand in for", {
  tool <- lookup_tool("a", "A.", function() 1, list())
  owner <- owned_test_owner()
  handle <- owner$retain_agent(owned_test_agent(), UsageLimits())
  refused <- list(
    "provider's servers" = ellmer::claude_tool_web_search(),
    "delegates to other agents" = delegation_tool(
      owner,
      handle,
      "ask_specialist",
      "Ask.",
      UsageLimits(max_requests = 1)
    ),
    "asks a person" = tools_interactive()[[1L]],
    "looks up other tools" = tools_on_request(list(tool))$call_tool,
    "lists the skills on offer" = skills_on_request(Skill(
      name = "tables",
      description = "Makes tables.",
      prompt = "Use gt."
    ))[[1L]],
    "has a name that" = lookup_tool("call_tool", "A.", function() 1, list()),
    "reserved" = lookup_tool(
      "deputy_read_tool_result",
      "A.",
      function() 1,
      list()
    )
  )
  for (reason in names(refused)) {
    expect_error(
      tools_on_request(list(refused[[reason]])),
      reason,
      class = "deputy_tool_registration",
      info = reason
    )
  }
  expect_error(tools_on_request(list()), "one or more tools")
  expect_error(tools_on_request(list(tool, tool)), "Duplicate")
  expect_error(tools_on_request(list(tool), max_results = 0), "max_results")
})

test_that("an agent refuses half a lookup, two lookups and a tool in two places", {
  tool <- function(name) lookup_tool(name, "A.", function() 1, list())
  first <- tools_on_request(list(tool("a")))
  second <- tools_on_request(list(tool("b")))
  agent <- function(tools) Agent$new(create_mock_chat(), tools = tools)
  expect_error(agent(first["call_tool"]), "same `tools_on_request\\(\\)` call")
  expect_error(agent(first["search_tools"]), "same `tools_on_request")
  expect_error(
    agent(list(first$search_tools, second$call_tool)),
    "same `tools_on_request"
  )
  expect_error(
    agent(c(first, list(tool("a")))),
    "both registered and available"
  )
  registered <- agent(first)
  expect_error(registered$register_tool(tool("a")), "both registered")
  expect_error(registered$register_tools(second), "already registered")
  registered$register_tools(second, replace = TRUE)
  expect_match(registered$get_tools()$search_tools("b"), '"name":"b"')
  expect_error(
    registered$get_tools()$call_tool(name = "b", arguments = "{}"),
    class = "deputy_tool_execution"
  )
})

test_that("a trusted tool cannot be looked up, and other tools keep its rules", {
  report <- lookup_tool("report", "Report.", function() 1, list())
  note <- lookup_tool("note", "Note.", function() 1, list())
  post <- ellmer::tool(function() 1, "Post.", name = "post")
  agent <- function(tools) {
    Agent$new(
      create_mock_chat(),
      tools = tools,
      trusted_results = TrustedResults(total = "report")
    )
  }
  expect_error(
    agent(tools_on_request(list(report, note))),
    "must be registered directly"
  )
  expect_error(
    agent(c(list(report), tools_on_request(list(note, post)))),
    "could bypass a trusted tool"
  )
  expect_no_error(agent(c(list(report), tools_on_request(list(note)))))
})

test_that("search puts exact names first, then name words, then descriptions", {
  tool <- function(name, description) {
    lookup_tool(name, description, function() 1, list())
  }
  tools <- list(
    tool("export_rows", "Write rows to a file. Refunds are not included."),
    tool("refund_order", "Give money back for an order."),
    tool("getOrderStatus", "Where an order is."),
    tool("list_categories", "Every category, with its orders."),
    tool("order", "Place an order.")
  )
  found <- function(query, ...) {
    jsonlite::parse_json(tools_on_request(tools, ...)$search_tools(query))
  }
  names_of <- function(answer) {
    vapply(answer$tools, function(tool) tool$name, character(1))
  }
  expect_identical(names_of(found("refund")), c("refund_order", "export_rows"))
  expect_identical(names_of(found("REFUNDS")), c("refund_order", "export_rows"))
  expect_identical(
    names_of(found("order status"))[1:2],
    c("order", "getOrderStatus")
  )
  expect_identical(names_of(found("category")), "list_categories")
  # Exact names only: nothing else is wanted.
  expect_identical(
    names_of(found("Order, export_rows")),
    c("order", "export_rows")
  )
  expect_identical(names_of(found("use order for me"))[[1L]], "order")

  few <- found("order", max_results = 1)
  expect_identical(few$matches, 1L)
  few <- found("orders placed", max_results = 1)
  expect_identical(few$matches, 4L)
  expect_length(few$tools, 1L)
  expect_length(few$other_matches, 3L)

  none <- found("telescope")
  expect_length(none$tools, 0L)
  expect_match(none$next_step, "No tool matches")
})

test_that("a large set names its servers instead of every tool", {
  many <- lapply(1:101, function(i) {
    lookup_tool(paste0("tool_", i), "Do it.", function() 1, list())
  })
  attr(many[[1L]], "deputy_tool_source") <- list(type = "mcp", server = "crm")
  small <- tools_on_request(many[1:100])
  large <- tools_on_request(many)
  expect_match(json_text(type_schema(small$call_tool@arguments)), "tool_99")
  expect_no_match(json_text(type_schema(large$call_tool@arguments)), "tool_99")
  expect_match(large$search_tools@description, "crm (1)", fixed = TRUE)
  # OpenAI has refused longer descriptions.
  expect_lt(nchar(large$search_tools@description), 1024)
})

test_that("an R session works through the lookup and cannot call it", {
  agent <- Agent$new(create_mock_chat())
  agent$register_tools(tools_on_request(forty_tools()))
  expect_error(
    RSession$new(agent, tools = "call_tool"),
    "cannot bridge",
    class = "deputy_error"
  )

  server <- local_runtime_server(list(
    call_reply("c1", "run_r_code", '{"code": "6 * 7"}'),
    runtime_reply()
  ))
  agent <- Agent$new(runtime_chat(server), permissions = permissions_full())
  session <- RSession$new(agent)
  withr::defer(session$close())
  agent$register_tools(tools_on_request(session$tools()))
  await_promise(agent$run_async("Go"), timeout = 30)
  expect_match(json_text(server$requests()[[2L]]$body$messages), "42")
})

test_that("the same wrong lookup call gets the note about repeated calls", {
  withr::local_options(warn = -1)
  server <- local_runtime_server(c(
    lapply(1:3, function(i) {
      call_reply(paste0("c", i), "weather_forecast", "{}")
    }),
    list(runtime_reply("I could not look it up."))
  ))
  agent <- Agent$new(
    runtime_chat(server),
    tools = tools_on_request(forty_tools()),
    permissions = permissions_full()
  )
  result <- agent$run_sync("Go")

  expect_identical(trimws(result$response), "I could not look it up.")
  expect_match(tool_message(server, 3L), "`city` is required", fixed = TRUE)
  expect_no_match(tool_message(server, 3L), "times in a row", fixed = TRUE)
  expect_match(tool_message(server, 4L), "`city` is required", fixed = TRUE)
  expect_match(tool_message(server, 4L), "3 times in a row", fixed = TRUE)
})
