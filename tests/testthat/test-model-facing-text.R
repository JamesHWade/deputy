# What the texts Deputy writes tell the model, read from the requests it is
# sent. dev/model-facing-text.md has the rules they follow.

wire_tool_results <- function(body) {
  unlist(lapply(body$messages, function(message) {
    lapply(message$content, function(block) {
      if (!identical(block$type, "tool_result")) {
        return(NULL)
      }
      if (is.character(block$content)) {
        block$content
      } else {
        vapply(block$content, function(part) part$text, character(1))
      }
    })
  }))
}

wire_system <- function(body) {
  paste(vapply(body$system, function(part) part$text, ""), collapse = "\n")
}

# A lead and its scout, each on a scripted model of its own.
text_lead <- function(lead_model, scout_model, ...) {
  LeadAgent$new(
    lead_model$chat(),
    sub_agents = list(agent_definition(
      name = "scout",
      description = "Searches the package's source.",
      prompt = "You search source code.",
      tools = list(wire_tool())
    )),
    system_prompt = "You maintain an R package.",
    delegation_policy = DelegationPolicy(
      chat = function(...) scout_model$chat()
    ),
    permissions = permissions_full(),
    ...
  )
}

test_that("a lead is told what delegating costs and what an agent can't see", {
  lead_model <- local_wire_model(
    "claude",
    list(
      wire_call("delegate_to_agent", agent_name = "scout", task = "Find foo."),
      wire_call("delegate_to_agent", agent_name = "scout", task = "Find bar."),
      "Lead done."
    )
  )
  scout_model <- local_wire_model("claude", list("Found."))
  lead <- text_lead(lead_model, scout_model)

  lead$run_sync("Compare foo and bar")

  request <- lead_model$bodies()[[1]]
  system <- wire_system(request)
  tool <- request$tools[[1]]
  expect_identical(tool$name, "delegate_to_agent")
  expect_match(tool$description, "a few quick steps, work directly")
  expect_match(tool$description, "not this conversation or earlier tasks")
  # The prompt lists the agents and leaves the rest to the tool.
  expect_match(system, "## scout\nSearches the package's source.", fixed = TRUE)
  expect_no_match(system, "at the same time|quick steps|this conversation")

  # What the description says of the agent is so: it is sent its instructions
  # and the task, not the lead's prompt, the conversation or earlier tasks.
  scout <- scout_model$bodies()
  expect_length(scout, 2L)
  expect_match(wire_system(scout[[2]]), "You search source code.")
  sent <- jsonlite::toJSON(scout[[2]], auto_unbox = TRUE)
  expect_match(sent, "Find bar.", fixed = TRUE)
  expect_no_match(sent, "Find foo|You maintain an R package|Compare foo")
})

test_that("a lead is told tasks can run at once only when each has a limit", {
  lead_model <- local_wire_model(
    "claude",
    list(
      wire_call(
        "delegate_to_agent",
        agent_name = "scout",
        task = "Look.",
        n = 2L
      ),
      "Lead done."
    )
  )
  running <- 0L
  most <- 0L
  slow <- ellmer::tool(
    function() {
      running <<- running + 1L
      most <<- max(most, running)
      promises::promise(function(resolve, reject) {
        later::later(
          function() {
            running <<- running - 1L
            resolve("small result")
          },
          0.5
        )
      })
    },
    name = "look",
    description = "Look"
  )
  scouts <- 0L
  models <- list(
    local_wire_model("claude", list(wire_call("look"), "Found.")),
    local_wire_model("claude", list(wire_call("look"), "Found."))
  )
  lead <- LeadAgent$new(
    lead_model$chat(),
    sub_agents = list(agent_definition(
      name = "scout",
      description = "Looks",
      prompt = "Look.",
      tools = list(slow),
      max_requests = 3L
    )),
    delegation_policy = DelegationPolicy(chat = function(...) {
      scouts <<- scouts + 1L
      models[[scouts]]$chat()
    }),
    permissions = permissions_full()
  )

  lead$run_sync("Go")

  expect_identical(most, 2L)
  at_once <- "Several can work at the same time"
  expect_match(wire_system(lead_model$bodies()[[1]]), at_once, fixed = TRUE)

  # Without a limit of its own, the first task reserves all the lead has left.
  lead$register_sub_agent(agent_definition("other", "Other", "Other."))
  expect_no_match(lead$get_system_prompt(), at_once, fixed = TRUE)
})

test_that("a routing section from an earlier version is replaced whole", {
  saved <- paste(
    "Base prompt",
    deputy_lead_routing_start_marker,
    "# Available Sub-Agents",
    "",
    "## first",
    "First",
    "",
    "# End Available Sub-Agents",
    deputy_lead_routing_end_marker,
    "House style",
    sep = "\n"
  )
  definitions <- list(agent_definition("second", "Second", "Second."))
  expect_identical(
    lead_replace_prompt(saved, definitions),
    paste0(
      "Base prompt\n",
      lead_build_prompt(NULL, definitions),
      "House style"
    )
  )
})

test_that("every argument of the tools for delegating and asking is described", {
  owner <- Agent$new(create_mock_chat(), tools = list(wire_tool()))
  handle <- owner$retain_agent(
    Agent$new(create_mock_chat()),
    UsageLimits(max_requests = 2)
  )
  lead <- LeadAgent$new(create_mock_chat())
  tools <- list(
    lead$get_tools()$delegate_to_agent,
    delegation_tool(owner, handle, "ask", "Ask", UsageLimits(max_requests = 2)),
    owner$get_tools()$deputy_read_tool_result,
    tools_interactive()[[1]]
  )
  for (tool in tools) {
    for (name in names(tool@arguments@properties)) {
      expect_true(
        is_nonempty_string(tool@arguments@properties[[name]]@description),
        info = paste(tool@name, name)
      )
    }
  }
})

test_that("a call over a limit is said not to have run, without the counts", {
  refusal <- "Not run: the limit on tool calls was reached."
  runs <- list(
    run_sync = function(agent) agent$run_sync("Go"),
    chat = function(agent) agent$chat("Go"),
    stream_async = function(agent) {
      stream <- agent$stream_async("Go")
      resolve_async_value(coro::async_collect(stream))
    }
  )
  for (how in names(runs)) {
    model <- local_wire_model(
      "claude",
      list(wire_call("look", n = 2L), "Partial.")
    )
    agent <- Agent$new(
      model$chat(),
      tools = list(wire_tool()),
      permissions = permissions_full(),
      usage_limits = UsageLimits(max_tool_calls = 1L, on_exceed = "wrap_up")
    )
    suppressWarnings(runs[[how]](agent))
    results <- wire_tool_results(model$bodies()[[2]])
    expect_identical(results[[1]], "small result", info = how)
    expect_true(endsWith(results[[2]], refusal), info = how)
    expect_no_match(results[[2]], "2 / 1", fixed = TRUE)
  }

  # A run that stops there leaves the refusal for the next one to read. The
  # counts still go to the host.
  model <- local_wire_model("claude", list(wire_call("look", n = 2L), "Next."))
  agent <- Agent$new(
    model$chat(),
    tools = list(wire_tool()),
    permissions = permissions_full()
  )
  told <- NULL
  agent$add_hook(HookMatcher("Notification", function(message, ...) {
    told <<- c(told, message)
    NULL
  }))
  suppressWarnings(
    agent$run_sync("Go", usage_limits = UsageLimits(max_tool_calls = 1L))
  )
  agent$run_sync("Go on")
  results <- wire_tool_results(model$bodies()[[2]])
  expect_true(endsWith(results[[2]], refusal))
  expect_match(told, "tool calls: 2 / 1", fixed = TRUE, all = FALSE)
})

test_that("a subagent is not told its lead's own limit as its reason", {
  # The lead's `look` returns the same result three times while its scout
  # works, so the lead wraps up as a tool loop and the scout with it.
  reply <- runtime_reply(
    tool = "look",
    arguments = list(task = "Search."),
    calls = 4L
  )
  reply$body <- sub(
    "\"name\":\"look\"",
    "\"name\":\"ask_scout\"",
    reply$body,
    fixed = TRUE
  )
  lead_server <- local_runtime_server(list(reply, runtime_reply("Lead done.")))
  scout_server <- local_runtime_server(list(
    runtime_reply(tool = "search"),
    runtime_reply("Partial.")
  ))
  started <- FALSE
  when <- function(ready, value) {
    promises::promise(function(resolve, reject) {
      check <- function() {
        if (ready()) resolve(value) else later::later(check, 0.01)
      }
      check()
    })
  }
  lead <- Agent$new(
    runtime_chat(lead_server),
    tools = list(ellmer::tool(
      function(task) when(function() started, "same"),
      name = "look",
      description = "Look",
      arguments = list(task = ellmer::type_string())
    )),
    permissions = permissions_full(),
    usage_limits = UsageLimits(max_requests = 9, on_exceed = "wrap_up")
  )
  wrapping_up <- function() {
    !is.null(lead$.__enclos_env__$private$current_run_state$wrap_up_pending)
  }
  scout <- Agent$new(
    runtime_chat(scout_server),
    tools = list(ellmer::tool(
      function() {
        started <<- TRUE
        when(wrapping_up, "found one")
      },
      name = "search",
      description = "Search"
    )),
    permissions = permissions_full()
  )
  handle <- lead$retain_agent(scout, UsageLimits(max_requests = 5))
  lead$register_tool(delegation_tool(
    lead,
    handle,
    "ask_scout",
    "Ask the scout",
    UsageLimits(max_requests = 5)
  ))

  result <- lead$run_sync("Go")

  expect_identical(result$stop_reason, "tool_loop")
  requests <- scout_server$requests()
  expect_length(requests, 2L)
  told <- jsonlite::toJSON(requests[[2]]$body$messages, auto_unbox = TRUE)
  expect_match(told, "The run you are working for is wrapping up.")
  expect_no_match(told, "same result|look")
})

test_that("a denied call names the tool, the reason and the setting", {
  sent <- function(permissions, tool = wire_tool()) {
    model <- local_wire_model("claude", list(wire_call("look"), "Done."))
    agent <- Agent$new(
      model$chat(),
      tools = list(tool),
      permissions = permissions
    )
    suppressWarnings(agent$run_sync("Go"))
    wire_tool_results(model$bodies()[[2]])
  }
  expect_match(
    sent(Permissions(tool_denylist = "look")),
    "`look` is not allowed: it is on the tool_denylist.",
    fixed = TRUE
  )
  expect_match(
    sent(Permissions(mode = "readonly")),
    "`look` is not allowed: this agent is in readonly mode",
    fixed = TRUE
  )
  # One fact has one wording, whichever mode checks it.
  outside <- list(
    tool_annotations = list(read_only_hint = TRUE, open_world_hint = TRUE)
  )
  reasons <- vapply(
    c("standard", "readonly", "plan"),
    function(mode) {
      permissions_check(
        Permissions(mode = mode, web = FALSE),
        "lookup",
        list(),
        outside
      )$reason
    },
    character(1)
  )
  expect_length(unique(reasons), 1L)
  expect_match(reasons[[1]], "this agent has no web access")
})

test_that("questions left unanswered send the model on to its reply", {
  questions <- list(list(
    question = "Which format?",
    header = "Format",
    options = list(
      list(label = "CSV", description = "Comma-separated"),
      list(label = "JSON", description = "Nested")
    )
  ))
  handlers <- list(
    sync = function(questions, context) stop("dialog closed."),
    promise = function(questions, context) {
      promises::promise_reject(simpleError("dialog closed."))
    }
  )
  for (handler in names(handlers)) {
    model <- local_wire_model(
      "claude",
      list(wire_call("ask_user", questions = questions), "CSV, then?")
    )
    agent <- Agent$new(
      model$chat(),
      tools = tools_interactive(handlers[[handler]])
    )
    suppressWarnings(agent$run_sync("Export it"))
    expect_match(
      wire_tool_results(model$bodies()[[2]]),
      paste(
        "The questions were not answered: dialog closed.",
        "You can ask in your reply instead."
      ),
      fixed = TRUE,
      info = handler
    )
  }
})

test_that("a host's own wording of ask_user is what the model gets", {
  model <- local_wire_model("claude", list("Done."))
  ask <- tools_interactive(function(questions, context) NULL)[[1]]
  ask@description <- "Ask before you change any file."
  agent <- Agent$new(model$chat(), tools = list(ask))
  agent$run_sync("Go")
  expect_identical(
    model$bodies()[[1]]$tools[[1]]$description,
    "Ask before you change any file."
  )
})

test_that("a blocked shell command is told what was blocked", {
  check <- hook_block_dangerous_bash()@callback
  result <- check("run_bash", list(command = "sudo rm notes.txt"), list())
  expect_identical(
    result$reason,
    "Not run: the command contains `sudo`, which is blocked as possibly dangerous."
  )
  expect_null(check("run_bash", list(command = "ls"), list()))
})
