# The tool that reads saved results is there from a conversation's first
# request, or not at all: a large result, a saved session or another
# conversation doesn't change what the model has already seen.

reader_name <- "deputy_read_tool_result"
large_value <- strrep("large result ", 400L)

reader_policy <- function(...) {
  ContextPolicy(
    max_tokens = NULL,
    max_tool_result_bytes = 2000L,
    offload_dir = withr::local_tempdir(.local_envir = parent.frame()),
    ...
  )
}

saves_nothing <- function() {
  ContextPolicy(
    max_tool_result_bytes = NULL,
    max_tool_result_image_bytes = NULL,
    max_tool_result_images = NULL
  )
}

# The reference a saved `value` gets, whichever store it is in.
reference_for <- function(value) {
  policy <- ContextPolicy(offload_dir = withr::local_tempdir())
  offload_tool_result(value, "look", policy, "scratch", "a", TRUE)$uri
}

for (format in wire_formats) {
  test_that(paste(format, "keeps its tools when a result is saved and read"), {
    model <- local_wire_model(
      format,
      list(
        wire_call("look"),
        wire_call(reader_name, reference = reference_for(large_value)),
        "One.",
        "Two."
      )
    )
    agent <- Agent$new(
      model$chat(),
      tools = list(wire_tool(value = large_value)),
      context_policy = reader_policy()
    )
    first <- agent$run_sync("First question")
    second <- agent$run_sync("Second question")

    expect_identical(trimws(first$response), "One.")
    expect_identical(trimws(second$response), "Two.")
    bodies <- model$bodies()
    expect_only_grows(bodies, requests = 4L)
    expect_identical(wire_tool_names(bodies[[1]]), c("look", reader_name))
    results <- wire_parts(bodies[[3]])$items
    expect_match(results[[4]], "Tool result offloaded", fixed = TRUE)
    expect_match(utils::tail(results, 1L), "total_chars: 5200", fixed = TRUE)
  })
}

test_that("streams and chat() keep the tools when a result is saved", {
  ask <- list(
    chat = function(agent, text) agent$chat(text, echo = "none"),
    stream = function(agent, text) coro::collect(agent$stream(text)),
    stream_async = function(agent, text) {
      resolve_async_value(coro::async_collect(agent$stream_async(text)))
    }
  )
  for (how in names(ask)) {
    model <- local_wire_model("claude", list(wire_call("look"), "One.", "Two."))
    agent <- Agent$new(
      model$chat(),
      tools = list(wire_tool(value = large_value)),
      context_policy = reader_policy()
    )
    ask[[how]](agent, "First question")
    ask[[how]](agent, "Second question")
    expect_only_grows(model$bodies(), requests = 3L)
  }
})

test_that("one agent serves several conversations with the same tools", {
  model <- local_wire_model(
    "claude",
    list("Small.", wire_call("look"), "Large.", "Small again.")
  )
  agent <- Agent$new(
    model$chat(),
    tools = list(wire_tool(value = large_value)),
    context_policy = reader_policy()
  )
  agent$run_sync("A question")
  small <- agent$snapshot_session()
  agent$set_turns(list())
  agent$run_sync("Another conversation")
  agent$restore_session(small)
  agent$run_sync("Back to the first")

  bodies <- model$bodies()
  expect_length(bodies, 4L)
  # Without the other conversation's requests, the first one only grew.
  expect_only_grows(bodies[c(1L, 4L)], requests = 2L)
})

test_that("a session goes on in a new agent with the tools it had", {
  model <- local_wire_model("claude", list(wire_call("look"), "One.", "Two."))
  policy <- reader_policy()
  agent <- function() {
    Agent$new(
      model$chat(),
      tools = list(wire_tool(value = large_value), wire_tool("other")),
      context_policy = policy
    )
  }
  file <- withr::local_tempfile(fileext = ".rds")
  first <- agent()
  first$run_sync("First question")
  first$save_session(file)
  second <- agent()
  suppressMessages(second$load_session(file))
  second$run_sync("Second question")
  expect_only_grows(model$bodies(), requests = 3L)
})

test_that("a subagent and its lead keep their tools when results are saved", {
  lead_model <- local_wire_model(
    "claude",
    list(
      wire_call("delegate_to_agent", agent_name = "scout", task = "Look."),
      "Lead done."
    )
  )
  scout_model <- local_wire_model("claude", list(wire_call("look"), "Found."))
  lead <- LeadAgent$new(
    lead_model$chat(),
    sub_agents = list(agent_definition(
      name = "scout",
      description = "Looks",
      prompt = "Look.",
      tools = list(wire_tool(value = large_value))
    )),
    delegation_policy = DelegationPolicy(
      chat = function(...) scout_model$chat()
    ),
    context_policy = reader_policy()
  )
  result <- lead$run_sync("Go")
  expect_identical(trimws(result$response), "Lead done.")
  expect_only_grows(lead_model$bodies(), requests = 2L)
  scout <- scout_model$bodies()
  expect_only_grows(scout, requests = 2L)
  expect_identical(wire_tool_names(scout[[1]]), c("look", reader_name))
})

test_that("a retained agent keeps the order of its tools", {
  model <- local_wire_model(
    "claude",
    list(wire_call("look"), "One.", "Two.", "Three.")
  )
  agent <- Agent$new(
    model$chat(),
    tools = list(wire_tool(value = large_value)),
    context_policy = reader_policy()
  )
  agent$run_sync("First question")
  agent$register_tool(wire_tool("late"))
  expect_named(agent$get_tools(), c("look", "late", reader_name))
  agent$run_sync("Second question")

  owner <- Agent$new(create_mock_chat())
  handle <- owner$retain_agent(agent, UsageLimits(max_requests = 9))
  owner$continue_agent(handle, "Go on.", UsageLimits(max_requests = 5))
  bodies <- model$bodies()
  expect_length(bodies, 4L)
  # Only the host's own change is one.
  expect_identical(wire_changes(bodies), "request 3: tools")
})

test_that("the reader follows from the tools, the policy and the conversation", {
  has_reader <- function(agent) reader_name %in% names(agent$get_tools())
  new_agent <- function(...) Agent$new(create_mock_chat(), ...)

  expect_true(has_reader(new_agent(tools = list(wire_tool()))))
  # Nothing to save, or a policy that saves nothing.
  expect_false(has_reader(new_agent()))
  quiet <- new_agent(
    tools = list(wire_tool()),
    context_policy = saves_nothing()
  )
  expect_false(has_reader(quiet))
  quiet$set_context_policy(ContextPolicy())
  expect_true(has_reader(quiet))

  agent <- new_agent()
  agent$register_tool(wire_tool())
  expect_true(has_reader(agent))
  agent$set_tools(list())
  expect_false(has_reader(agent))

  # A conversation that cites a saved result keeps the means to read it.
  agent$set_turns(list(
    create_mock_user_turn(paste("See", reference_for(large_value)))
  ))
  expect_true(has_reader(agent))
  agent$set_tools(list())
  expect_true(has_reader(agent))
  agent$set_turns(list())
  expect_false(has_reader(agent))
})

test_that("an owner can read what its retained agents save", {
  has_reader <- function(agent) reader_name %in% names(agent$get_tools())
  owner <- Agent$new(create_mock_chat(), context_policy = saves_nothing())
  quiet <- Agent$new(create_mock_chat())
  saving <- Agent$new(create_mock_chat(), tools = list(wire_tool()))

  owner$retain_agent(quiet, UsageLimits(max_requests = 1))
  expect_false(has_reader(owner))
  handle <- owner$retain_agent(saving, UsageLimits(max_requests = 1))
  expect_true(has_reader(owner))
  owner$release_agent(handle)
  expect_false(has_reader(owner))
})

test_that("a graph member can read what the agents it calls save", {
  root <- Agent$new(create_mock_chat())
  caller <- Agent$new(create_mock_chat(), context_policy = saves_nothing())
  saving <- Agent$new(create_mock_chat(), tools = list(wire_tool()))
  route <- function(target) {
    list(
      target = target,
      description = paste("Ask", target),
      usage_limits = UsageLimits(max_requests = 1)
    )
  }
  root$retain_agent_graph(
    agents = list(caller = caller, saving = saving),
    routes = list(
      root = list(ask_caller = route("caller")),
      caller = list(ask_saving = route("saving"))
    ),
    usage_limits = UsageLimits(max_requests = 5),
    max_depth = 3L,
    max_delegations = 2L,
    max_concurrency = 3L
  )
  expect_named(caller$get_tools(), c("ask_saving", reader_name))
  root$release_agent_graph()
  expect_length(caller$get_tools(), 0L)
})

test_that("another agent's tools come with a reader of their own", {
  value <- wire_tool(value = large_value)
  model <- local_wire_model("claude", list(wire_call("look"), "Done."))
  first <- Agent$new(create_mock_chat(), tools = list(value))
  second <- Agent$new(
    model$chat(),
    tools = first$get_tools(),
    context_policy = reader_policy()
  )
  second$run_sync("Look")
  read <- second$get_tools()[[reader_name]]
  expect_match(read(reference_for(large_value)), "large result", fixed = TRUE)
  expect_error(
    first$get_tools()[[reader_name]](reference_for(large_value)),
    "No saved tool result"
  )
  second$register_tools(first$get_tools(), replace = TRUE)
  expect_named(second$get_tools(), c("look", reader_name))
})

test_that("the reader works in every permission mode, past an allowlist", {
  for (mode in c("standard", "plan", "readonly", "full")) {
    model <- local_wire_model(
      "claude",
      list(
        wire_call("look"),
        wire_call(reader_name, reference = reference_for(large_value)),
        "Done."
      )
    )
    agent <- Agent$new(
      model$chat(),
      tools = list(wire_tool(value = large_value)),
      permissions = Permissions(mode = mode, tool_allowlist = "look"),
      context_policy = reader_policy()
    )
    agent$run_sync("Look")
    expect_match(
      utils::tail(wire_parts(model$bodies()[[3]])$items, 1L),
      "total_chars: 5200",
      fixed = TRUE
    )
  }
})
