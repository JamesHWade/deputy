# ellmer functions that take a Chat and make the requests and tool calls
# themselves, and tools of an agent that another Chat's model asks for.

batch_helper_tool <- function(runs, name = "danger") {
  force(runs)
  ellmer::tool(
    function(x) {
      runs$inputs <- c(runs$inputs, x)
      paste("ran", x)
    },
    name = name,
    description = "Changes something",
    arguments = list(x = ellmer::type_string()),
    annotations = ellmer::tool_annotations(
      read_only_hint = FALSE,
      destructive_hint = TRUE
    )
  )
}

# Every request asks for the tool until it has a result, streamed or not.
batch_helper_server <- function(tool = "danger", .env = parent.frame()) {
  reply <- runtime_reply
  local_runtime_server(
    rlang::new_function(
      rlang::pairlist2(request = , count = ),
      quote({
        last <- request$messages[[length(request$messages)]]
        if (isTRUE(request$stream)) {
          if (identical(last$role, "tool")) done_stream else call_stream
        } else {
          if (identical(last$role, "tool")) done else call
        }
      }),
      list2env(
        list(
          call = reply(tool = tool, arguments = list(x = "1"), stream = FALSE),
          done = reply("done", stream = FALSE),
          call_stream = reply(tool = tool, arguments = list(x = "1")),
          done_stream = reply("done")
        ),
        parent = baseenv()
      )
    ),
    .local_envir = .env
  )
}

batch_helper_calls <- function(chat) {
  path <- withr::local_tempfile(fileext = ".json")
  type <- ellmer::type_object(answer = ellmer::type_string())
  list(
    parallel_chat = function() ellmer::parallel_chat(chat, list("go")),
    parallel_chat_text = function() {
      ellmer::parallel_chat_text(chat, list("go"))
    },
    parallel_chat_structured = function() {
      ellmer::parallel_chat_structured(chat, list("go"), type)
    },
    batch_chat = function() ellmer::batch_chat(chat, list("go"), path),
    batch_chat_text = function() {
      ellmer::batch_chat_text(chat, list("go"), path)
    },
    batch_chat_structured = function() {
      ellmer::batch_chat_structured(chat, list("go"), path, type)
    },
    batch_chat_completed = function() {
      ellmer::batch_chat_completed(chat, list("go"), path)
    }
  )
}

test_that("ellmer's batch and parallel functions refuse an agent", {
  server <- batch_helper_server()
  runs <- new.env()
  agent <- Agent$new(
    runtime_chat(server),
    tools = list(batch_helper_tool(runs)),
    permissions = permissions_readonly()
  )

  calls <- batch_helper_calls(agent)
  # A new ellmer function of this kind needs a decision here too.
  expect_setequal(
    names(calls),
    grep("^(parallel|batch)_", getNamespaceExports("ellmer"), value = TRUE)
  )
  for (name in names(calls)) {
    error <- expect_error(calls[[name]](), class = "deputy_unsupported_helper")
    expect_s3_class(error, "deputy_error")
    expect_match(conditionMessage(error), paste0(name, "()"), fixed = TRUE)
  }
  expect_length(server$requests(), 0L)
  expect_null(runs$inputs)
})

test_that("the refusal says what to use instead", {
  agent <- Agent$new(create_mock_chat())
  expect_snapshot(
    error = TRUE,
    ellmer::parallel_chat(agent, list("one", "two"))
  )
})

test_that("clones, lead agents and retained agents are refused too", {
  server <- batch_helper_server()
  owner <- LeadAgent$new(
    runtime_chat(server),
    sub_agents = list(agent_definition("a", "Answers", "Answer."))
  )
  retained <- Agent$new(runtime_chat(server))
  owner$retain_agent(retained, UsageLimits(max_requests = 1))

  for (agent in list(
    owner,
    retained,
    Agent$new(runtime_chat(server))$clone()
  )) {
    expect_error(
      ellmer::parallel_chat(agent, list("go")),
      class = "deputy_unsupported_helper"
    )
  }
  expect_length(server$requests(), 0L)
})

test_that("another Chat's model can't run an agent's tools", {
  runs <- new.env()
  server <- batch_helper_server()
  wrapped <- runtime_chat(server)
  agent <- Agent$new(
    wrapped,
    tools = list(batch_helper_tool(runs)),
    permissions = permissions_readonly()
  )
  other <- runtime_chat(server)
  other$set_tools(agent$get_tools())

  results <- list(
    suppressWarnings(ellmer::parallel_chat(wrapped, list("go")))[[1L]],
    suppressWarnings(ellmer::parallel_chat(other, list("go")))[[1L]]
  )
  suppressWarnings(other$chat("go"))
  results <- c(results, list(other))

  expect_null(runs$inputs)
  for (chat in results) {
    answer <- chat$get_turns()[[3L]]@contents[[1L]]
    expect_s3_class(answer@error, "deputy_permission_denied")
    expect_match(conditionMessage(answer@error), "wasn't checked")
  }
})

test_that("a refused call doesn't use up one the agent allowed", {
  runs <- new.env()
  server <- batch_helper_server()
  agent <- Agent$new(
    runtime_chat(server),
    tools = list(batch_helper_tool(runs)),
    permissions = permissions_full()
  )
  refused <- NULL
  # Between the check and the start of the allowed call.
  agent$on_tool_request(function(request) {
    foreign_request <- ellmer::ContentToolRequest(
      id = "foreign",
      name = "danger",
      arguments = list(x = "foreign"),
      tool = agent$get_tools()$danger
    )
    refused <<- tryCatch(
      ellmer::with_tool_context(
        list(request = foreign_request),
        agent$get_tools()$danger("foreign")
      ),
      error = identity
    )
  })

  result <- agent$run_sync("go")

  expect_s3_class(refused, "deputy_permission_denied")
  expect_identical(result$stop_reason, "complete")
  expect_identical(runs$inputs, "1")
  expect_length(runtime_events(agent, "tool_end"), 1L)
})

test_that("an agent's tools still run through every way of running it", {
  runs <- new.env()
  server <- batch_helper_server()
  new_agent <- function() {
    Agent$new(
      runtime_chat(server),
      tools = list(batch_helper_tool(runs)),
      permissions = permissions_full()
    )
  }

  new_agent()$run_sync("go")
  new_agent()$chat("go")
  resolve_async_value(new_agent()$run_async("go"))
  new_agent()$clone()$run_sync("go")
  coro::collect(new_agent()$stream("go"))

  expect_identical(runs$inputs, rep("1", 5L))
})

test_that("calls that share an ID each run once they are allowed", {
  # Gemini's older API gives calls no ID, so ellmer uses the tool's name.
  runs <- new.env()
  server <- local_runtime_server(list(
    runtime_tool_calls_reply(list(
      list(id = "danger", name = "danger", arguments = list(x = "1")),
      list(id = "danger", name = "danger", arguments = list(x = "2")),
      list(id = "danger", name = "danger", arguments = list(x = "2"))
    )),
    runtime_reply("done")
  ))
  agent <- Agent$new(
    runtime_chat(server),
    tools = list(batch_helper_tool(runs)),
    permissions = permissions_full()
  )

  resolve_async_value(agent$run_async("go"))

  expect_setequal(runs$inputs, c("1", "2"))
  expect_length(runs$inputs, 3L)
})

test_that("host code can call an agent's tools itself", {
  runs <- new.env()
  server <- batch_helper_server(tool = "outer")
  agent <- Agent$new(
    runtime_chat(server),
    tools = list(batch_helper_tool(runs)),
    permissions = permissions_full()
  )
  outer <- ellmer::tool(
    function(x) agent$get_tools()$danger(paste("from outer", x)),
    name = "outer",
    description = "Calls another tool",
    arguments = list(x = ellmer::type_string())
  )
  agent$register_tool(outer)

  expect_identical(agent$get_tools()$danger("host"), "ran host")
  agent$run_sync("go")
  expect_identical(runs$inputs, c("host", "from outer 1"))
})

test_that("an agent works inside another Chat's parallel_chat()", {
  runs <- new.env()
  inner <- batch_helper_server()
  agent <- Agent$new(
    runtime_chat(inner),
    tools = list(batch_helper_tool(runs)),
    permissions = permissions_full()
  )
  server <- batch_helper_server(tool = "ask_agent")
  # The Chat is made from the agent's own model while parallel_chat() waits
  # for its argument.
  new_chat <- function() {
    expect_s3_class(agent$get_provider(), "ellmer::Provider")
    chat <- runtime_chat(server)
    chat$register_tool(ellmer::tool(
      function(x) {
        agent$get_provider()
        agent$clone()$run_sync(x)$response
      },
      name = "ask_agent",
      description = "Asks an agent",
      arguments = list(x = ellmer::type_string())
    ))
    chat
  }

  chats <- ellmer::parallel_chat(new_chat(), list("one", "two"))

  expect_length(chats, 2L)
  expect_identical(runs$inputs, c("1", "1"))
  expect_match(chats[[1L]]$get_turns()[[3L]]@contents[[1L]]@value, "done")
})
