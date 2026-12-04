wrap_up_agent <- function(server, limits, counter = new.env(), ...) {
  counter$effects <- 0L
  tool <- ellmer::tool(
    function() {
      counter$effects <- counter$effects + 1L
      "export-0042"
    },
    name = "export_findings",
    description = "Export the findings"
  )
  Agent$new(
    runtime_chat(server),
    tools = list(tool),
    permissions = permissions_full(),
    usage_limits = limits,
    ...
  )
}

request_text <- function(request) {
  as.character(jsonlite::toJSON(request$body$messages, auto_unbox = TRUE))
}

test_that("a request limit reached mid-run gets one answer request without tools", {
  server <- local_runtime_server(list(
    runtime_reply(tool = "export_findings"),
    runtime_reply(tool = "export_findings"),
    runtime_reply("I exported once; I could not check the second export.")
  ))
  counter <- new.env()
  agent <- wrap_up_agent(
    server,
    UsageLimits(max_requests = 2, on_exceed = "wrap_up"),
    counter
  )

  result <- agent$run_sync("Export the findings twice")

  expect_identical(result$stop_reason, "request_limit")
  expect_s7_class(result$ending, RunEndingLimit)
  expect_true(result$ending$wrapped_up)
  expect_match(result$response, "could not check the second export")
  # One request beyond max_requests, and no tool ran for the rejected call.
  expect_length(server$requests(), 3L)
  expect_identical(result$usage$requests, 3L)
  expect_identical(counter$effects, 1L)
  requests <- server$requests()
  expect_false(is.null(requests[[2]]$body$tools))
  expect_null(requests[[3]]$body$tools)
  expect_match(request_text(requests[[3]]), "limit was reached", fixed = TRUE)
  expect_match(request_text(requests[[3]]), "could not check", fixed = TRUE)
  # The rejected call's result still travels with the answer request.
  expect_match(request_text(requests[[3]]), "tool_call_id", fixed = TRUE)
  # The agent has its tools back for the next run.
  expect_true("export_findings" %in% names(agent$get_tools()))
  expect_false(agent$.__enclos_env__$private$run_active)
})

test_that("a tool-call limit gets the same answer request", {
  server <- local_runtime_server(list(
    runtime_reply(tool = "export_findings"),
    runtime_reply(tool = "export_findings"),
    runtime_reply("Partial answer.")
  ))
  counter <- new.env()
  agent <- wrap_up_agent(
    server,
    UsageLimits(max_tool_calls = 1, on_exceed = "wrap_up"),
    counter
  )

  result <- agent$run_sync("Export the findings twice")

  expect_identical(result$stop_reason, "tool_call_limit")
  expect_true(result$ending$wrapped_up)
  expect_identical(trimws(result$response), "Partial answer.")
  expect_identical(counter$effects, 1L)
  expect_null(server$requests()[[3]]$body$tools)
  # The call the limit refused is closed by ellmer, and the older text asking
  # for a final answer belongs to a counter that the same limit always trips
  # second, so it is never what the model sees.
  expect_match(
    request_text(server$requests()[[3]]),
    "Chat ended before the tool could be invoked",
    fixed = TRUE
  )
  expect_no_match(
    request_text(server$requests()[[3]]),
    "Please provide your final answer",
    fixed = TRUE
  )
  limit_events <- Filter(
    function(event) identical(event$type, "limit_wrap_up"),
    result$events
  )
  expect_length(limit_events, 1L)
  expect_identical(limit_events[[1]]$reason, "tool_call_limit")
})

test_that("a token or cost ceiling that is reached aborts without an answer request", {
  for (limits in list(
    UsageLimits(max_total_tokens = 15, on_exceed = "wrap_up"),
    UsageLimits(max_input_tokens = 10, on_exceed = "wrap_up"),
    UsageLimits(max_output_tokens = 5, on_exceed = "wrap_up")
  )) {
    server <- local_runtime_server(list(
      runtime_reply(tool = "export_findings"),
      runtime_reply("never asked for")
    ))
    agent <- wrap_up_agent(server, limits)

    result <- agent$run_sync("Export the findings")

    expect_match(result$stop_reason, "_token_limit$")
    expect_false(result$ending$wrapped_up)
    expect_length(server$requests(), 1L)
  }
})

test_that("an answer request that would pass a token ceiling is not made", {
  server <- local_runtime_server(list(
    runtime_reply(tool = "export_findings"),
    runtime_reply("never asked for")
  ))
  # One request used 15 of 20 tokens; the conversation alone is larger than
  # the 5 tokens left, so the answer request cannot fit.
  agent <- wrap_up_agent(
    server,
    UsageLimits(max_requests = 1, max_total_tokens = 20, on_exceed = "wrap_up")
  )

  result <- agent$run_sync("Export the findings")

  expect_identical(result$stop_reason, "request_limit")
  expect_false(result$ending$wrapped_up)
  expect_length(server$requests(), 1L)
  expect_true(is.null(result$response) || !nzchar(result$response))
})

test_that("the headroom check does not depend on the configured estimator", {
  for (estimator in c("auto", "provider")) {
    server <- local_runtime_server(list(
      runtime_reply(tool = "export_findings"),
      runtime_reply("never asked for")
    ))
    agent <- wrap_up_agent(
      server,
      UsageLimits(
        max_requests = 1,
        max_total_tokens = 20,
        on_exceed = "wrap_up"
      ),
      context_policy = ContextPolicy(estimator = estimator)
    )

    result <- agent$run_sync("Export the findings")

    expect_identical(result$stop_reason, "request_limit")
    expect_false(result$ending$wrapped_up)
    expect_length(server$requests(), 1L)
  }
})

test_that("unknown request size prevents wrap-up under a token ceiling", {
  local_mocked_bindings(local_context_estimate = function(...) {
    rlang::abort("Cannot estimate request size.")
  })
  server <- local_runtime_server(list(
    runtime_reply(tool = "export_findings"),
    runtime_reply("never asked for")
  ))
  agent <- wrap_up_agent(
    server,
    UsageLimits(
      max_requests = 1,
      max_total_tokens = 1000000,
      on_exceed = "wrap_up"
    )
  )

  result <- agent$run_sync("Export the findings")

  expect_identical(result$stop_reason, "request_limit")
  expect_false(result$ending$wrapped_up)
  expect_length(server$requests(), 1L)
})

test_that("combining limits preserves an explicit hard stop", {
  opt_in <- UsageLimits(max_requests = 1, on_exceed = "wrap_up")
  expect_identical(
    intersect_usage_limits(UsageLimits(), opt_in)$on_exceed,
    "wrap_up"
  )
  expect_identical(
    intersect_usage_limits(UsageLimits(max_requests = 2), opt_in)$on_exceed,
    "wrap_up"
  )
  for (hard in list(
    UsageLimits(max_requests = 1),
    UsageLimits(max_tool_calls = 1),
    UsageLimits(max_seconds = 1)
  )) {
    expect_identical(intersect_usage_limits(hard, opt_in)$on_exceed, "stop")
    expect_identical(intersect_usage_limits(opt_in, hard)$on_exceed, "stop")
  }
})

test_that("a request limit with token room left still gets the answer request", {
  server <- local_runtime_server(list(
    runtime_reply(tool = "export_findings"),
    runtime_reply("Answer with what I have.")
  ))
  agent <- wrap_up_agent(
    server,
    UsageLimits(
      max_requests = 1,
      max_total_tokens = 1000000,
      on_exceed = "wrap_up"
    )
  )

  result <- agent$run_sync("Export the findings")

  expect_identical(result$stop_reason, "request_limit")
  expect_true(result$ending$wrapped_up)
  expect_length(server$requests(), 2L)
})

test_that("on_exceed = 'error' signals the limit without an answer request", {
  server <- local_runtime_server(list(
    runtime_reply(tool = "export_findings"),
    runtime_reply("never asked for")
  ))
  agent <- wrap_up_agent(
    server,
    UsageLimits(max_requests = 1, on_exceed = "error")
  )

  expect_error(
    agent$run_sync("Export the findings"),
    class = "deputy_request_limit"
  )
  expect_length(server$requests(), 1L)
})

test_that("a failed answer request leaves the limit as the ending", {
  withr::local_options(ellmer_max_tries = 1)
  server <- local_runtime_server(list(
    runtime_reply(tool = "export_findings"),
    runtime_failure()
  ))
  agent <- wrap_up_agent(
    server,
    UsageLimits(max_requests = 1, on_exceed = "wrap_up")
  )

  result <- agent$run_sync("Export the findings")

  expect_identical(result$stop_reason, "request_limit")
  expect_false(result$ending$wrapped_up)
  expect_true("export_findings" %in% names(agent$get_tools()))
})

test_that("an interrupt does not get an answer request", {
  server <- local_runtime_server(list(
    runtime_reply(tool = "export_findings"),
    runtime_reply("never asked for")
  ))
  agent <- wrap_up_agent(
    server,
    UsageLimits(max_requests = 5, on_exceed = "wrap_up")
  )
  agent$add_hook(HookMatcher(
    event = "PostToolUse",
    callback = function(context, ...) {
      agent$interrupt("enough")
      NULL
    }
  ))

  result <- agent$run_sync("Export the findings")

  expect_identical(result$stop_reason, "enough")
  expect_length(server$requests(), 1L)
})

test_that("a truncated wrap-up answer keeps its limit and cutoff", {
  server <- local_runtime_server(list(
    runtime_reply(tool = "export_findings"),
    runtime_reply("Partial answer.", finish = "length")
  ))
  agent <- wrap_up_agent(
    server,
    UsageLimits(max_requests = 1, on_exceed = "wrap_up")
  )

  result <- suppressWarnings(agent$run_sync("Export the findings"))

  expect_identical(result$stop_reason, "request_limit")
  expect_true(result$ending$wrapped_up)
  expect_identical(result$finish_reason, "max_tokens")
  expect_true(result$cut_off)
  expect_identical(trimws(result$response), "Partial answer.")
})

test_that("an interrupt from a post-model hook survives wrap-up", {
  server <- local_runtime_server(list(
    runtime_reply(tool = "export_findings"),
    runtime_reply("Answer.")
  ))
  agent <- wrap_up_agent(
    server,
    UsageLimits(max_requests = 1, on_exceed = "wrap_up")
  )
  endings <- list()
  agent$add_hook(HookMatcher(
    event = "PostModelRequest",
    callback = function(context, ...) {
      if (context$request_number == 2L) {
        agent$interrupt("cancelled")
      }
      NULL
    }
  ))
  for (event in c("Stop", "SessionEnd")) {
    agent$add_hook(HookMatcher(
      event = event,
      callback = function(context, ...) {
        endings[[length(endings) + 1L]] <<- context$ending
        NULL
      }
    ))
  }

  result <- agent$run_sync("Export the findings")

  expect_identical(result$stop_reason, "cancelled")
  expect_s7_class(result$ending, RunEndingStopped)
  expect_identical(result$ending$by, "caller")
  expect_identical(endings, rep(list(result$ending), 2L))
  expect_length(server$requests(), 2L)
  expect_named(agent$get_tools(), "export_findings")
})

test_that("a run that already answered keeps its complete ending at the limit", {
  server <- local_runtime_server(list(runtime_reply("Done.")))
  agent <- wrap_up_agent(
    server,
    UsageLimits(max_requests = 1, on_exceed = "wrap_up")
  )

  result <- agent$run_sync("Say done")

  expect_identical(result$stop_reason, "complete")
  expect_length(server$requests(), 1L)
})

test_that("the default makes no answer request, so a request limit stays hard", {
  server <- local_runtime_server(list(
    runtime_reply(tool = "export_findings"),
    runtime_reply("never asked for")
  ))
  agent <- wrap_up_agent(server, UsageLimits(max_requests = 1))

  result <- agent$run_sync("Export the findings")

  expect_identical(UsageLimits()$on_exceed, "stop")
  expect_identical(result$stop_reason, "request_limit")
  expect_false(result$ending$wrapped_up)
  expect_identical(result$finish_reason, "tool_use")
  expect_length(server$requests(), 1L)
  expect_identical(result$usage$requests, 1L)
})

test_that("a lead and concurrent delegates share the extra request allowance", {
  for (concurrent in c(FALSE, TRUE)) {
    calls <- lapply(seq_len(if (concurrent) 2L else 1L), function(i) {
      list(
        id = paste0("review_", i),
        name = "delegate_to_agent",
        arguments = list(agent_name = "reviewer", task = paste("Review", i))
      )
    })
    lead_server <- local_runtime_server(list(
      runtime_tool_calls_reply(calls),
      runtime_reply("Lead synthesis.")
    ))
    child_replies <- list(runtime_reply(tool = "review_evidence"))
    if (!concurrent) {
      child_replies <- c(
        child_replies,
        list(runtime_reply(tool = "review_evidence"))
      )
    }
    child_server <- local_runtime_server(c(
      child_replies,
      list(runtime_reply("Reviewer synthesis."))
    ))
    tool <- ellmer::tool(
      function() "Evidence.",
      name = "review_evidence",
      description = "Read the evidence"
    )
    lead <- LeadAgent$new(
      runtime_chat(lead_server),
      sub_agents = list(agent_definition(
        "reviewer",
        "Review evidence",
        "Review the evidence.",
        tools = list(tool),
        max_requests = if (concurrent) 1L else 2L
      )),
      delegation_policy = DelegationPolicy(chat = function(...) {
        runtime_chat(child_server)
      }),
      permissions = permissions_full(),
      usage_limits = UsageLimits(max_requests = 3, on_exceed = "wrap_up")
    )

    result <- lead$run_sync("Review the findings")

    expect_identical(result$stop_reason, "request_limit")
    expect_identical(result$usage$requests, 4L)
    expect_identical(result$ending$wrapped_up, concurrent)
    expect_length(child_server$requests(), if (concurrent) 2L else 3L)
    expect_length(lead_server$requests(), if (concurrent) 2L else 1L)
  }
})

test_that("on_exceed accepts 'wrap_up' and prints it", {
  limits <- UsageLimits(max_requests = 2, on_exceed = "wrap_up")
  expect_identical(limits$on_exceed, "wrap_up")
  expect_match(
    paste(cli::ansi_strip(capture.output(print(limits))), collapse = "\n"),
    "on_exceed: wrap_up"
  )
})

# Host-requested wrap-up -------------------------------------------------------

wrap_up_events <- function(result, type) {
  Filter(function(event) identical(event$type, type), result$events)
}

test_that("a wrap-up asked for during a tool call lets it finish and answers without tools", {
  server <- local_runtime_server(list(
    runtime_reply(tool = "export_findings", calls = 2L),
    runtime_reply("I exported once before the time ran out.")
  ))
  counter <- new.env()
  counter$effects <- 0L
  asked <- NULL
  agent <- Agent$new(
    runtime_chat(server),
    tools = list(ellmer::tool(
      function() {
        counter$effects <- counter$effects + 1L
        asked <<- agent$request_wrap_up(
          "The time limit for this answer was reached."
        )
        "export-0042"
      },
      name = "export_findings",
      description = "Export the findings"
    )),
    permissions = permissions_full(),
    usage_limits = UsageLimits(max_requests = 5)
  )

  stream <- agent$stream_async(
    "Export the findings twice",
    tool_mode = "sequential",
    stream = "content"
  )
  # ellmer warns about the call that was refused.
  expect_warning(collect_async_stream(stream), "Failed to evaluate")
  result <- await_promise(stream_result(stream))

  expect_true(asked)
  # The running call finished; the second call of the response never ran.
  expect_identical(counter$effects, 1L)
  expect_identical(result$stop_reason, "wrap_up_requested")
  expect_s7_class(result$ending, RunEndingLimit)
  expect_identical(result$ending$reason, "wrap_up_requested")
  expect_true(result$ending$wrapped_up)
  expect_match(result$response, "before the time ran out", fixed = TRUE)
  requests <- server$requests()
  expect_length(requests, 2L)
  expect_null(requests[[2]]$body$tools)
  text <- request_text(requests[[2]])
  expect_match(text, "export-0042", fixed = TRUE)
  expect_match(
    text,
    "The time limit for this answer was reached.",
    fixed = TRUE
  )
  expect_match(text, "Answer now with what you have", fixed = TRUE)
  limit_events <- wrap_up_events(result, "limit_wrap_up")
  expect_length(limit_events, 1L)
  expect_identical(limit_events[[1]]$reason, "wrap_up_requested")
  expect_true("export_findings" %in% names(agent$get_tools()))
  expect_false(agent$.__enclos_env__$private$run_active)
})

test_that("a wrap-up asked for between responses rejects the next response's calls", {
  server <- local_runtime_server(list(
    runtime_reply(tool = "export_findings"),
    runtime_reply("Nothing was exported.")
  ))
  counter <- new.env()
  agent <- wrap_up_agent(server, UsageLimits(max_requests = 5), counter)
  agent$add_hook(HookMatcher(
    event = "PostModelRequest",
    callback = function(context, ...) {
      agent$request_wrap_up("Please stop here.")
      NULL
    }
  ))

  expect_warning(
    result <- agent$run_sync("Export the findings"),
    "Failed to evaluate"
  )

  expect_identical(counter$effects, 0L)
  expect_identical(result$stop_reason, "wrap_up_requested")
  expect_true(result$ending$wrapped_up)
  requests <- server$requests()
  expect_length(requests, 2L)
  expect_null(requests[[2]]$body$tools)
  # The call the model asked for is answered with the reason it did not run.
  text <- request_text(requests[[2]])
  expect_match(text, "tool_call_id", fixed = TRUE)
  expect_match(text, "Please stop here.", fixed = TRUE)
})

test_that("asking for a wrap-up with no run active does nothing", {
  server <- local_runtime_server(list(runtime_reply("Done.")))
  agent <- wrap_up_agent(server, UsageLimits(max_requests = 5))

  expect_invisible(asked <- agent$request_wrap_up("Too late."))
  expect_false(asked)
  expect_error(agent$request_wrap_up(1), "reason")

  result <- agent$run_sync("Say done")

  expect_identical(result$stop_reason, "complete")
  expect_length(server$requests(), 1L)
})

test_that("asking for a wrap-up twice is the same as asking once", {
  server <- local_runtime_server(list(
    runtime_reply(tool = "export_findings"),
    runtime_reply("Answer.")
  ))
  asked <- list()
  agent <- Agent$new(
    runtime_chat(server),
    tools = list(ellmer::tool(
      function() {
        asked[[1]] <<- agent$request_wrap_up("First reason.")
        asked[[2]] <<- agent$request_wrap_up("Second reason.")
        "export-0042"
      },
      name = "export_findings",
      description = "Export the findings"
    )),
    permissions = permissions_full()
  )

  result <- agent$run_sync("Export the findings")

  expect_identical(asked, list(TRUE, TRUE))
  expect_identical(result$stop_reason, "wrap_up_requested")
  expect_length(server$requests(), 2L)
  text <- request_text(server$requests()[[2]])
  expect_match(text, "First reason.", fixed = TRUE)
  expect_no_match(text, "Second reason.", fixed = TRUE)
  expect_length(wrap_up_events(result, "limit_wrap_up"), 1L)
  stop_event <- wrap_up_events(result, "stop")[[1]]
  expect_identical(stop_event$limit$host_reason, "First reason.")
})

test_that("a wrap-up asked for after the final answer changes nothing", {
  server <- local_runtime_server(list(runtime_reply("Done.")))
  agent <- wrap_up_agent(server, UsageLimits(max_requests = 5))
  agent$add_hook(HookMatcher(
    event = "PostModelRequest",
    callback = function(context, ...) {
      agent$request_wrap_up("Too late.")
      NULL
    }
  ))

  result <- agent$run_sync("Say done")

  expect_identical(result$stop_reason, "complete")
  expect_s7_class(result$ending, RunEndingAnswered)
  expect_identical(trimws(result$response), "Done.")
  expect_length(server$requests(), 1L)
})

test_that("a Stop hook does not send on a run asked to wrap up", {
  server <- local_runtime_server(list(
    runtime_reply("Done."),
    runtime_reply("never asked for")
  ))
  agent <- wrap_up_agent(server, UsageLimits(max_requests = 5))
  agent$add_hook(HookMatcher(
    event = "Stop",
    callback = function(context, ...) {
      agent$request_wrap_up("Time is up.")
      HookResultStop(message = "Check your answer again.")
    }
  ))

  result <- agent$run_sync("Say done")

  expect_identical(trimws(result$response), "Done.")
  expect_length(server$requests(), 1L)
})

test_that("a wrap-up asked for by the host is not held to the request limit", {
  for (on_exceed in c("stop", "error", "wrap_up")) {
    server <- local_runtime_server(list(
      runtime_reply(tool = "export_findings"),
      runtime_reply("Answer without the export.")
    ))
    counter <- new.env()
    agent <- wrap_up_agent(
      server,
      UsageLimits(max_requests = 1, on_exceed = on_exceed),
      counter
    )
    agent$add_hook(HookMatcher(
      event = "PostModelRequest",
      callback = function(context, ...) {
        agent$request_wrap_up()
        NULL
      }
    ))

    expect_warning(
      result <- agent$run_sync("Export the findings"),
      "Failed to evaluate"
    )

    expect_identical(result$stop_reason, "wrap_up_requested")
    expect_true(result$ending$wrapped_up)
    expect_identical(trimws(result$response), "Answer without the export.")
    expect_identical(counter$effects, 0L)
    # The answer request is the second, past max_requests.
    expect_length(server$requests(), 2L)
    expect_identical(result$usage$requests, 2L)
    expect_match(
      request_text(server$requests()[[2]]),
      "asked to stop",
      fixed = TRUE
    )
  }
})

test_that("an interrupt after a wrap-up request still ends the run without an answer", {
  server <- local_runtime_server(list(
    runtime_reply(tool = "export_findings"),
    runtime_reply("never asked for")
  ))
  agent <- Agent$new(
    runtime_chat(server),
    tools = list(ellmer::tool(
      function() {
        agent$request_wrap_up("Time is up.")
        agent$interrupt("cancelled")
        "export-0042"
      },
      name = "export_findings",
      description = "Export the findings"
    )),
    permissions = permissions_full()
  )

  result <- agent$run_sync("Export the findings")

  expect_identical(result$stop_reason, "cancelled")
  expect_s7_class(result$ending, RunEndingStopped)
  expect_length(server$requests(), 1L)
})

test_that("a retained specialist wraps up with its lead and its answer reaches the lead", {
  lead_server <- local_runtime_server(list(
    runtime_reply(
      tool = "ask_specialist",
      arguments = list(task = "Find the evidence")
    ),
    runtime_reply("Lead answer from the specialist's partial findings.")
  ))
  specialist_server <- local_runtime_server(list(
    runtime_reply(tool = "search_evidence"),
    runtime_reply("Specialist partial answer: one source found.")
  ))
  searches <- 0L
  owner <- Agent$new(
    runtime_chat(lead_server),
    permissions = permissions_full(),
    usage_limits = UsageLimits(max_requests = 5),
    delegation_disclosure = DelegationDisclosure(authorize = function(...) TRUE)
  )
  child <- Agent$new(
    runtime_chat(specialist_server),
    tools = list(ellmer::tool(
      function() {
        searches <<- searches + 1L
        owner$request_wrap_up("The time limit for this answer was reached.")
        "source-1"
      },
      name = "search_evidence",
      description = "Search for evidence"
    )),
    permissions = permissions_full()
  )
  handle <- owner$retain_agent(child, UsageLimits(max_requests = 5))
  owner$register_tool(delegation_tool(
    owner,
    handle,
    "ask_specialist",
    "Ask the specialist",
    UsageLimits(max_requests = 5)
  ))

  result <- owner$run_sync("Answer the question")

  expect_identical(searches, 1L)
  specialist_requests <- specialist_server$requests()
  expect_length(specialist_requests, 2L)
  expect_null(specialist_requests[[2]]$body$tools)
  expect_match(
    request_text(specialist_requests[[2]]),
    "The time limit for this answer was reached.",
    fixed = TRUE
  )
  view <- owner$inspect_subagents("owner")[[1]]
  expect_identical(view$outcome$runtime$stop_reason, "wrap_up_requested")
  expect_match(view$outcome$answer, "one source found", fixed = TRUE)

  lead_requests <- lead_server$requests()
  expect_length(lead_requests, 2L)
  expect_null(lead_requests[[2]]$body$tools)
  lead_text <- request_text(lead_requests[[2]])
  expect_match(lead_text, "one source found", fixed = TRUE)
  expect_match(lead_text, "wrap_up_requested", fixed = TRUE)
  expect_identical(result$stop_reason, "wrap_up_requested")
  expect_true(result$ending$wrapped_up)
  expect_match(result$response, "partial findings", fixed = TRUE)
})

test_that("a call whose hook answers after a wrap-up request does not run", {
  server <- local_runtime_server(list(
    runtime_reply(tool = "export_findings"),
    runtime_reply("Answer without the export.")
  ))
  counter <- new.env()
  agent <- wrap_up_agent(server, UsageLimits(max_requests = 5), counter)
  agent$add_hook(HookMatcher(
    event = "PreToolUse",
    callback = function(tool_name, tool_input, context) {
      agent$request_wrap_up("The person asked for the answer.")
      later_value(HookResultPreToolUse(permission = "allow"))
    }
  ))

  expect_warning(
    result <- agent$run_sync("Export the findings"),
    "Failed to evaluate"
  )

  expect_identical(counter$effects, 0L)
  expect_identical(result$stop_reason, "wrap_up_requested")
  expect_true(result$ending$wrapped_up)
  expect_match(
    request_text(server$requests()[[2]]),
    "The person asked for the answer.",
    fixed = TRUE
  )
})

test_that("a specialist task waiting its turn is not started once a wrap-up is asked for", {
  lead_server <- local_runtime_server(list(
    runtime_tool_calls_reply(list(
      list(
        id = "ask_1",
        name = "ask_specialist",
        arguments = list(task = "First question")
      ),
      list(
        id = "ask_2",
        name = "ask_specialist",
        arguments = list(task = "Second question")
      )
    )),
    runtime_reply("Lead answer from the first question only.")
  ))
  specialist_server <- local_runtime_server(list(
    runtime_reply(tool = "search_evidence"),
    runtime_reply("Answer to the first question.")
  ))
  owner <- Agent$new(
    runtime_chat(lead_server),
    permissions = permissions_full(),
    usage_limits = UsageLimits(max_requests = 5),
    delegation_disclosure = DelegationDisclosure(authorize = function(...) TRUE)
  )
  child <- Agent$new(
    runtime_chat(specialist_server),
    tools = list(ellmer::tool(
      function() {
        owner$request_wrap_up("Time is up.")
        "source-1"
      },
      name = "search_evidence",
      description = "Search for evidence"
    )),
    permissions = permissions_full()
  )
  handle <- owner$retain_agent(child, UsageLimits(max_requests = 5))
  owner$register_tool(delegation_tool(
    owner,
    handle,
    "ask_specialist",
    "Ask the specialist",
    UsageLimits(max_requests = 5)
  ))

  result <- owner$run_sync("Answer both questions")

  expect_length(specialist_server$requests(), 2L)
  views <- owner$inspect_subagents("owner")
  expect_length(views, 2L)
  runtime <- lapply(views, function(view) view$outcome$runtime)
  expect_identical(
    vapply(runtime, function(x) x$stop_reason, character(1)),
    c("wrap_up_requested", "wrap_up_requested")
  )
  expect_identical(
    vapply(runtime, function(x) x$status, character(1)),
    c("stopped", "not_started")
  )
  expect_identical(result$stop_reason, "wrap_up_requested")
  expect_true(result$ending$wrapped_up)
})

test_that("a subagent of a LeadAgent wraps up with its lead", {
  lead_server <- local_runtime_server(list(
    runtime_reply(
      tool = "delegate_to_agent",
      arguments = list(agent_name = "reviewer", task = "Review the evidence")
    ),
    runtime_reply("Lead synthesis from a partial review.")
  ))
  child_server <- local_runtime_server(list(
    runtime_reply(tool = "review_evidence"),
    runtime_reply("Partial review.")
  ))
  lead <- NULL
  lead <- LeadAgent$new(
    runtime_chat(lead_server),
    sub_agents = list(agent_definition(
      "reviewer",
      "Review evidence",
      "Review the evidence.",
      tools = list(ellmer::tool(
        function() {
          lead$request_wrap_up("Time is up.")
          "Evidence."
        },
        name = "review_evidence",
        description = "Read the evidence"
      ))
    )),
    delegation_policy = DelegationPolicy(chat = function(...) {
      runtime_chat(child_server)
    }),
    permissions = permissions_full(),
    usage_limits = UsageLimits(max_requests = 6)
  )

  result <- lead$run_sync("Review the findings")

  child_requests <- child_server$requests()
  expect_length(child_requests, 2L)
  expect_null(child_requests[[2]]$body$tools)
  expect_match(request_text(child_requests[[2]]), "Time is up.", fixed = TRUE)
  lead_requests <- lead_server$requests()
  expect_length(lead_requests, 2L)
  expect_null(lead_requests[[2]]$body$tools)
  expect_match(
    request_text(lead_requests[[2]]),
    "Partial review.",
    fixed = TRUE
  )
  expect_identical(result$stop_reason, "wrap_up_requested")
  expect_true(result$ending$wrapped_up)
})

# Repeated tool results ----------------------------------------------------------

test_that("a tool loop with on_exceed = 'wrap_up' answers and keeps its reason", {
  server <- local_runtime_server(list(
    runtime_reply(tool = "export_findings"),
    runtime_reply(tool = "export_findings"),
    runtime_reply(tool = "export_findings"),
    runtime_reply("The export kept returning the same file.")
  ))
  agent <- wrap_up_agent(
    server,
    UsageLimits(max_requests = 10, on_exceed = "wrap_up")
  )

  result <- agent$run_sync("Export the findings until it changes")

  expect_identical(result$stop_reason, "tool_loop")
  expect_s7_class(result$ending, RunEndingLimit)
  expect_true(result$ending$wrapped_up)
  expect_match(result$response, "same file", fixed = TRUE)
  requests <- server$requests()
  expect_length(requests, 4L)
  expect_null(requests[[4]]$body$tools)
  expect_match(request_text(requests[[4]]), "same result", fixed = TRUE)
  expect_true("export_findings" %in% names(agent$get_tools()))
})

test_that("a tool loop without wrap-up still ends without an answer", {
  for (on_exceed in c("stop", "error")) {
    server <- local_runtime_server(list(
      runtime_reply(tool = "export_findings"),
      runtime_reply(tool = "export_findings"),
      runtime_reply(tool = "export_findings"),
      runtime_reply("never asked for")
    ))
    agent <- wrap_up_agent(
      server,
      UsageLimits(max_requests = 10, on_exceed = on_exceed)
    )

    result <- agent$run_sync("Export the findings until it changes")

    expect_identical(result$stop_reason, "tool_loop")
    expect_false(result$ending$wrapped_up)
    expect_length(server$requests(), 3L)
  }
})

# Wall-clock limit ---------------------------------------------------------------

local_fake_clock <- function(start = 1000, .local_envir = parent.frame()) {
  clock <- new.env()
  clock$now <- start
  local_mocked_bindings(
    run_clock = function() clock$now,
    .env = .local_envir
  )
  clock
}

time_agent <- function(server, limits, clock, advance = 100) {
  counter <- new.env()
  counter$effects <- 0L
  agent <- Agent$new(
    runtime_chat(server),
    tools = list(ellmer::tool(
      function() {
        counter$effects <- counter$effects + 1L
        clock$now <- clock$now + advance
        "export-0042"
      },
      name = "export_findings",
      description = "Export the findings"
    )),
    permissions = permissions_full(),
    usage_limits = limits
  )
  list(agent = agent, counter = counter)
}

test_that("max_seconds stops the run before the next request", {
  clock <- local_fake_clock()
  server <- local_runtime_server(list(
    runtime_reply(tool = "export_findings"),
    runtime_reply("never asked for")
  ))
  agent <- time_agent(
    server,
    UsageLimits(max_requests = 5, max_seconds = 60),
    clock
  )$agent

  result <- agent$run_sync("Export the findings")

  expect_identical(result$stop_reason, "time_limit")
  expect_s7_class(result$ending, RunEndingLimit)
  expect_identical(result$ending$field, "max_seconds")
  expect_equal(result$ending$limit, 60)
  expect_equal(result$ending$actual, 100)
  expect_false(result$ending$wrapped_up)
  expect_length(server$requests(), 1L)
})

test_that("max_seconds with on_exceed = 'error' signals a budget error", {
  clock <- local_fake_clock()
  server <- local_runtime_server(list(
    runtime_reply(tool = "export_findings"),
    runtime_reply("never asked for")
  ))
  agent <- time_agent(
    server,
    UsageLimits(max_seconds = 60, on_exceed = "error"),
    clock
  )$agent

  expect_error(agent$run_sync("Export the findings"), class = "deputy_budget")
  expect_identical(agent$last_run()$stop_reason, "time_limit")
  expect_length(server$requests(), 1L)
})

test_that("max_seconds with on_exceed = 'wrap_up' answers without tools", {
  clock <- local_fake_clock()
  server <- local_runtime_server(list(
    runtime_reply(tool = "export_findings", calls = 2L),
    runtime_reply("One export done before the time limit.")
  ))
  made <- time_agent(
    server,
    UsageLimits(max_requests = 5, max_seconds = 60, on_exceed = "wrap_up"),
    clock
  )

  stream <- made$agent$stream_async(
    "Export the findings twice",
    tool_mode = "sequential",
    stream = "content"
  )
  expect_warning(collect_async_stream(stream), "Failed to evaluate")
  result <- await_promise(stream_result(stream))

  # The first call used up the time; the second was refused before it ran.
  expect_identical(made$counter$effects, 1L)
  expect_identical(result$stop_reason, "time_limit")
  expect_true(result$ending$wrapped_up)
  expect_identical(result$ending$field, "max_seconds")
  expect_match(result$response, "before the time limit", fixed = TRUE)
  requests <- server$requests()
  expect_length(requests, 2L)
  expect_null(requests[[2]]$body$tools)
  expect_match(request_text(requests[[2]]), "time limit", fixed = TRUE)
})

test_that("max_seconds counts time from the start of each run", {
  clock <- local_fake_clock()
  server <- local_runtime_server(list(
    runtime_reply(tool = "export_findings"),
    runtime_reply("First answer."),
    runtime_reply(tool = "export_findings"),
    runtime_reply("Second answer.")
  ))
  agent <- time_agent(
    server,
    UsageLimits(max_requests = 5, max_seconds = 60),
    clock,
    advance = 40
  )$agent

  first <- agent$run_sync("Export once")
  second <- agent$run_sync("Export again")

  expect_identical(first$stop_reason, "complete")
  expect_identical(second$stop_reason, "complete")
  expect_length(server$requests(), 4L)
})

test_that("a delegate gets what is left of its lead's time as its cap", {
  clock <- local_fake_clock()
  lead_server <- local_runtime_server(list(
    runtime_reply(
      tool = "ask_specialist",
      arguments = list(task = "Find the evidence")
    ),
    runtime_reply("Lead answer.")
  ))
  specialist_server <- local_runtime_server(list(
    runtime_reply(tool = "search_evidence"),
    runtime_reply("Specialist answer.")
  ))
  seen <- NULL
  owner <- Agent$new(
    runtime_chat(lead_server),
    permissions = permissions_full(),
    usage_limits = UsageLimits(max_requests = 5, max_seconds = 100)
  )
  owner$add_hook(HookMatcher(
    event = "PostModelRequest",
    callback = function(context, ...) {
      if (identical(context$request_number, 1L)) {
        clock$now <- clock$now + 70
      }
      NULL
    }
  ))
  child <- Agent$new(
    runtime_chat(specialist_server),
    tools = list(ellmer::tool(
      function() {
        seen <<- child$.__enclos_env__$private$current_usage_limits
        "source-1"
      },
      name = "search_evidence",
      description = "Search for evidence"
    )),
    permissions = permissions_full()
  )
  handle <- owner$retain_agent(child, UsageLimits(max_requests = 5))
  owner$register_tool(delegation_tool(
    owner,
    handle,
    "ask_specialist",
    "Ask the specialist",
    UsageLimits(max_requests = 5)
  ))

  result <- owner$run_sync("Answer the question")

  expect_identical(result$stop_reason, "complete")
  expect_equal(seen$max_seconds, 30)
  # Time is a cap a delegate inherits, never a share set aside for it.
  expect_false(
    "max_seconds" %in%
      names(owner$.__enclos_env__$private$reserved_delegation_usage())
  )
})

test_that("the run clock is the process's elapsed time", {
  # Monotonic within the process, so a changed system clock cannot end a run
  # early or keep it going.
  expect_lt(abs(run_clock() - proc.time()[["elapsed"]]), 1)
})

# Wrap-up and hooks that wait on a person ------------------------------------

# A PreToolUse hook that asks a person, who answers only when the test does.
# `on_ask` runs when the question is put, `closed` counts the times the hook
# was told to take its question down.
person_hook <- function(on_ask = function() NULL, pattern = NULL) {
  person <- new.env()
  person$asked <- 0L
  person$closed <- 0L
  person$answer <- NULL
  person$hook <- HookMatcher(
    event = "PreToolUse",
    pattern = pattern,
    promise_timeout = 5,
    callback = function(tool_name, tool_input, context) {
      person$asked <- person$asked + 1L
      context$on_wrap_up(function() person$closed <- person$closed + 1L)
      later::later(on_ask)
      promises::promise(function(resolve, reject) person$answer <- resolve)
    }
  )
  person
}

test_that("a call held in a hook is refused as soon as the run is asked to wrap up", {
  for (late in c("allow", "deny")) {
    server <- local_runtime_server(list(
      runtime_reply(tool = "export_findings"),
      runtime_reply("Answer without the export.")
    ))
    counter <- new.env()
    agent <- wrap_up_agent(server, UsageLimits(max_requests = 5), counter)
    person <- person_hook(function() {
      agent$request_wrap_up("The person asked for the answer.")
      agent$request_wrap_up("Asked again.")
    })
    agent$add_hook(person$hook)

    expect_warning(
      result <- agent$run_sync("Export the findings"),
      "Failed to evaluate"
    )

    expect_identical(person$asked, 1L)
    # The hook was told once and the run did not wait for the person: the
    # question is still open, and nothing timed out.
    expect_identical(person$closed, 1L)
    expect_length(agent$hooks$last_errors(), 0L)
    expect_identical(counter$effects, 0L)
    expect_identical(result$stop_reason, "wrap_up_requested")
    expect_true(result$ending$wrapped_up)
    requests <- server$requests()
    expect_length(requests, 2L)
    expect_null(requests[[2]]$body$tools)
    text <- request_text(requests[[2]])
    expect_match(text, "Not run: the run is wrapping up.", fixed = TRUE)
    expect_match(text, "The person asked for the answer.", fixed = TRUE)

    # The person's late answer starts nothing.
    person$answer(HookResultPreToolUse(permission = late, reason = "Late."))
    wait_until(function() TRUE)
    later::run_now(0.05)
    expect_identical(counter$effects, 0L)
    expect_identical(person$closed, 1L)
    expect_length(agent$hooks$last_errors(), 0L)
    expect_false(agent$.__enclos_env__$private$run_active)
  }
})

test_that("a hook told of a wrap-up after it began is told at once", {
  server <- local_runtime_server(list(
    runtime_reply(tool = "export_findings"),
    runtime_reply("Answer.")
  ))
  agent <- wrap_up_agent(server, UsageLimits(max_requests = 5))
  told <- 0L
  removed <- 0L
  agent$add_hook(HookMatcher(
    event = "PreToolUse",
    callback = function(tool_name, tool_input, context) {
      # A callback that was removed is not called.
      remove <- context$on_wrap_up(function() removed <<- removed + 1L)
      remove()
      agent$request_wrap_up()
      context$on_wrap_up(function() told <<- told + 1L)
      NULL
    }
  ))

  expect_warning(
    result <- agent$run_sync("Export the findings"),
    "Failed to evaluate"
  )

  expect_identical(told, 1L)
  expect_identical(removed, 0L)
  expect_identical(result$stop_reason, "wrap_up_requested")
})

test_that("a specialist's call held in a hook is refused when its lead wraps up", {
  lead_server <- local_runtime_server(list(
    runtime_reply(
      tool = "ask_specialist",
      arguments = list(task = "Find the evidence")
    ),
    runtime_reply("Lead answer without a search.")
  ))
  specialist_server <- local_runtime_server(list(
    runtime_reply(tool = "search_evidence"),
    runtime_reply("Specialist: nothing was searched.")
  ))
  searches <- 0L
  owner <- Agent$new(
    runtime_chat(lead_server),
    permissions = permissions_full(),
    usage_limits = UsageLimits(max_requests = 5),
    delegation_disclosure = DelegationDisclosure(authorize = function(...) TRUE)
  )
  person <- person_hook(
    function() owner$request_wrap_up("Time is up."),
    pattern = "^search_evidence$"
  )
  owner$add_hook(person$hook)
  child <- Agent$new(
    runtime_chat(specialist_server),
    tools = list(ellmer::tool(
      function() {
        searches <<- searches + 1L
        "source-1"
      },
      name = "search_evidence",
      description = "Search for evidence"
    )),
    permissions = permissions_full()
  )
  handle <- owner$retain_agent(child, UsageLimits(max_requests = 5))
  owner$register_tool(delegation_tool(
    owner,
    handle,
    "ask_specialist",
    "Ask the specialist",
    UsageLimits(max_requests = 5)
  ))

  result <- suppressWarnings(owner$run_sync("Answer the question"))

  expect_identical(person$asked, 1L)
  expect_identical(person$closed, 1L)
  expect_identical(searches, 0L)
  specialist_requests <- specialist_server$requests()
  expect_length(specialist_requests, 2L)
  expect_null(specialist_requests[[2]]$body$tools)
  expect_match(
    request_text(specialist_requests[[2]]),
    "Time is up.",
    fixed = TRUE
  )
  view <- owner$inspect_subagents("owner")[[1]]
  expect_identical(view$outcome$runtime$stop_reason, "wrap_up_requested")
  expect_length(lead_server$requests(), 2L)
  expect_identical(result$stop_reason, "wrap_up_requested")
  expect_true(result$ending$wrapped_up)

  person$answer(HookResultPreToolUse(permission = "allow"))
  later::run_now(0.05)
  expect_identical(searches, 0L)
})

# Answers by how many assistant messages the request already holds, so each
# of several agents on the one server follows the same script however their
# requests interleave.
local_turn_server <- function(replies, .local_envir = parent.frame()) {
  responder <- function(request, count) {
    assistant <- sum(vapply(
      request$messages,
      function(message) identical(message$role, "assistant"),
      logical(1)
    ))
    replies[[min(assistant + 1L, length(replies))]]
  }
  environment(responder) <- list2env(
    list(replies = replies),
    parent = baseenv()
  )
  local_runtime_server(responder, .local_envir = .local_envir)
}

test_that("delegates' answer requests do not take their lead's answer away", {
  for (on_exceed in c("stop", "error")) {
    lead_server <- local_runtime_server(list(
      runtime_tool_calls_reply(lapply(1:2, function(i) {
        list(
          id = paste0("review_", i),
          name = "delegate_to_agent",
          arguments = list(agent_name = "reviewer", task = paste("Review", i))
        )
      })),
      runtime_reply("Lead answer from two partial reviews.")
    ))
    child_server <- local_turn_server(list(
      runtime_reply(tool = "review_evidence"),
      runtime_reply("Partial review.")
    ))
    lead <- NULL
    waiting <- list()
    # Both reviewers are inside their tool when the host asks, so each still
    # makes its answer request: the last request its limit allows.
    tool <- ellmer::tool(
      function() {
        promises::promise(function(resolve, reject) {
          waiting[[length(waiting) + 1L]] <<- resolve
          if (length(waiting) == 2L) {
            lead$request_wrap_up("Time is up.")
            for (release in waiting) {
              release("Evidence.")
            }
          }
        })
      },
      name = "review_evidence",
      description = "Read the evidence"
    )
    lead <- LeadAgent$new(
      runtime_chat(lead_server),
      sub_agents = list(agent_definition(
        "reviewer",
        "Review evidence",
        "Review the evidence.",
        tools = list(tool),
        max_requests = 2L
      )),
      delegation_policy = DelegationPolicy(chat = function(...) {
        runtime_chat(child_server)
      }),
      permissions = permissions_full(),
      usage_limits = UsageLimits(max_requests = 5, on_exceed = on_exceed)
    )

    result <- suppressMessages(lead$run_sync("Review the findings"))

    expect_length(child_server$requests(), 4L)
    lead_requests <- lead_server$requests()
    expect_length(lead_requests, 2L)
    expect_null(lead_requests[[2]]$body$tools)
    expect_match(request_text(lead_requests[[2]]), "Time is up.", fixed = TRUE)
    expect_identical(result$stop_reason, "wrap_up_requested")
    expect_true(result$ending$wrapped_up)
    expect_match(result$response, "two partial reviews", fixed = TRUE)
    # The reviewers used what was set aside for them; only the lead's answer
    # goes past its max_requests.
    expect_identical(result$usage$requests, 6L)
  }
})

test_that("a wrap-up asked for before the first response still gets an answer", {
  server <- local_runtime_server(list(
    runtime_reply("I had not started; from what I know, nothing was exported.")
  ))
  counter <- new.env()
  agent <- wrap_up_agent(server, UsageLimits(max_requests = 5), counter)
  asked <- NULL
  agent$add_hook(HookMatcher(
    event = "UserPromptSubmit",
    callback = function(prompt, context) {
      asked <<- agent$request_wrap_up("Answer straight away.")
      NULL
    }
  ))

  result <- agent$run_sync("Export the findings")

  expect_true(asked)
  expect_identical(counter$effects, 0L)
  expect_identical(result$stop_reason, "wrap_up_requested")
  expect_true(result$ending$wrapped_up)
  expect_match(result$response, "had not started", fixed = TRUE)
  requests <- server$requests()
  expect_length(requests, 1L)
  expect_null(requests[[1]]$body$tools)
  text <- request_text(requests[[1]])
  expect_match(text, "Export the findings", fixed = TRUE)
  expect_match(text, "Answer straight away.", fixed = TRUE)
  expect_match(text, "before gathering anything", fixed = TRUE)
  expect_length(agent$get_turns(), 2L)
  expect_true("export_findings" %in% names(agent$get_tools()))
})

test_that("a stream asked to wrap up before it is read answers when it starts", {
  server <- local_runtime_server(list(runtime_reply("A quick answer.")))
  agent <- wrap_up_agent(server, UsageLimits(max_requests = 5))

  stream <- agent$stream_async("Export the findings", stream = "content")
  expect_true(agent$request_wrap_up("Answer straight away."))
  collect_async_stream(stream)
  result <- await_promise(stream_result(stream))

  expect_identical(result$stop_reason, "wrap_up_requested")
  expect_true(result$ending$wrapped_up)
  expect_length(server$requests(), 1L)
  expect_null(server$requests()[[1]]$body$tools)
})

test_that("token ceilings stay hard when the host asks for a wrap-up", {
  for (on_exceed in c("stop", "error")) {
    server <- local_runtime_server(list(
      runtime_reply(tool = "export_findings"),
      runtime_reply("never asked for")
    ))
    agent <- wrap_up_agent(
      server,
      UsageLimits(max_total_tokens = 15, on_exceed = on_exceed)
    )
    agent$add_hook(HookMatcher(
      event = "PostToolUse",
      callback = function(...) {
        agent$request_wrap_up("Time is up.")
        NULL
      }
    ))

    if (identical(on_exceed, "error")) {
      expect_error(
        agent$run_sync("Export the findings"),
        class = "deputy_budget_exceeded"
      )
      result <- agent$last_run()
    } else {
      result <- agent$run_sync("Export the findings")
    }

    expect_identical(result$stop_reason, "total_token_limit")
    expect_false(result$ending$wrapped_up)
    expect_length(server$requests(), 1L)
  }
})
