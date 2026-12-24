# Delegations that a model asks for in one reply share what is left of its
# agent's limits.

# A lead whose model sends `tasks` tasks in its first reply. Each subagent
# calls a tool `rounds` times and then answers.
shared_budget_lead <- function(
  tasks,
  rounds,
  limits,
  max_requests = NULL,
  .local_envir = parent.frame()
) {
  lead_model <- local_wire_model(
    "claude",
    list(
      wire_call(
        "delegate_to_agent",
        agent_name = "scout",
        task = "Look.",
        n = tasks
      ),
      "Lead done."
    ),
    .local_envir = .local_envir
  )
  replies <- c(rep(list(wire_call("look")), rounds), list("Scouted."))
  scouts <- lapply(seq_len(tasks), function(i) {
    local_wire_model("claude", replies, .local_envir = .local_envir)
  })
  # Each call finds something new, so the subagent is not stuck in a loop.
  looked <- 0L
  look <- ellmer::tool(
    function() {
      looked <<- looked + 1L
      paste("Result", looked)
    },
    name = "look",
    description = "Looks"
  )
  started <- 0L
  LeadAgent$new(
    lead_model$chat(),
    sub_agents = list(agent_definition(
      name = "scout",
      description = "Looks",
      prompt = "Look.",
      tools = list(look),
      max_requests = max_requests
    )),
    usage_limits = limits,
    delegation_policy = DelegationPolicy(chat = function(...) {
      started <<- started + 1L
      scouts[[started]]$chat()
    }),
    permissions = permissions_full()
  )
}

# What the model was given for each task, in the order it asked.
shared_budget_outcomes <- function(agent) {
  contents <- unlist(lapply(agent$get_turns(), function(turn) turn@contents))
  results <- Filter(
    function(content) inherits(content, "ellmer::ContentToolResult"),
    contents
  )
  lapply(results, function(result) jsonlite::fromJSON(result@value))
}

test_that("every task a model sends in one reply gets to run", {
  withr::local_options(cli.default_handler = function(...) NULL)
  for (limits in list(
    # The default.
    NULL,
    UsageLimits(max_requests = 25, on_exceed = "wrap_up"),
    # One for the lead's first reply, and two for each task.
    UsageLimits(max_requests = 7, on_exceed = "stop"),
    # Each reply is 15 tokens.
    UsageLimits(max_requests = 25, max_total_tokens = 130),
    # Three to delegate, and one for each task.
    UsageLimits(max_requests = 25, max_tool_calls = 6)
  )) {
    lead <- shared_budget_lead(tasks = 3L, rounds = 1L, limits = limits)
    result <- suppressWarnings(lead$run_sync("Go"))
    outcomes <- shared_budget_outcomes(lead)
    expect_length(outcomes, 3L)
    expect_identical(
      vapply(outcomes, function(x) trimws(x$answer), ""),
      rep("Scouted.", 3L)
    )
    # One reply of the lead, two of each subagent, and the lead's answer.
    expect_lte(result$usage$requests, 8L)
  }
})

test_that("tasks in one reply can't overspend together", {
  withr::local_options(cli.default_handler = function(...) NULL)
  lead <- shared_budget_lead(
    tasks = 3L,
    rounds = 20L,
    limits = UsageLimits(max_requests = 13, on_exceed = "stop"),
    max_requests = 10L
  )
  result <- lead$run_sync("Go")
  expect_identical(result$stop_reason, "request_limit")
  expect_identical(result$usage$requests, 13L)
  spent <- vapply(
    lead$get_subagent_results(),
    function(result) result$usage$requests,
    numeric(1)
  )
  expect_equal(unname(spent), c(4, 4, 4))
})

test_that("a task that is alone in its reply may use all that is left", {
  withr::local_options(cli.default_handler = function(...) NULL)
  lead <- shared_budget_lead(
    tasks = 1L,
    rounds = 8L,
    limits = UsageLimits(max_requests = 11, on_exceed = "stop")
  )
  result <- lead$run_sync("Go")
  expect_identical(result$stop_reason, "complete")
  expect_identical(result$usage$requests, 11L)
})

test_that("tasks sent with delegation_tool() in one reply share too", {
  withr::local_options(cli.default_handler = function(...) NULL)
  model <- local_wire_model(
    "claude",
    list(
      wire_call(c("ask_first", "ask_second"), task = "Look.", n = 2L),
      "Owner done."
    )
  )
  owner <- Agent$new(model$chat(), permissions = permissions_full())
  for (name in c("ask_first", "ask_second")) {
    specialist <- local_wire_model("claude", list("Looked."))
    handle <- owner$retain_agent(
      Agent$new(specialist$chat()),
      UsageLimits(max_requests = 100)
    )
    owner$register_tool(delegation_tool(
      owner,
      handle,
      name,
      "Looks",
      UsageLimits(max_requests = 50)
    ))
  }
  owner$run_sync("Go")
  expect_identical(
    vapply(
      shared_budget_outcomes(owner),
      function(x) trimws(x$answer),
      character(1)
    ),
    c("Looked.", "Looked.")
  )
})

test_that("tasks that answer at their limit leave the lead its answer", {
  withr::local_options(cli.default_handler = function(...) NULL)
  # After the lead's first reply six are left: two for each task, of which one
  # is for its answer. The lead's own answer is the one past the limit.
  lead <- shared_budget_lead(
    tasks = 3L,
    rounds = 1L,
    limits = UsageLimits(max_requests = 7, on_exceed = "wrap_up")
  )
  result <- suppressWarnings(lead$run_sync("Go"))
  expect_identical(trimws(result$response), "Lead done.")
  expect_identical(result$usage$requests, 8L)
  expect_identical(
    vapply(shared_budget_outcomes(lead), function(x) trimws(x$answer), ""),
    rep("Scouted.", 3L)
  )
})

test_that("what is left is split so that small budgets go round", {
  split <- function(left, tasks) {
    parts <- numeric()
    for (count in rev(seq_len(tasks))) {
      part <- usage_limits_share(
        list(max_requests = left, max_total_tokens = NULL),
        count
      )$max_requests
      parts <- c(parts, part)
      left <- left - part
    }
    parts
  }
  expect_equal(split(24, 3), c(8, 8, 8))
  expect_equal(split(8, 3), c(3, 3, 2))
  expect_equal(split(2, 3), c(1, 1, 0))
  expect_equal(
    usage_limits_share(list(max_cost_usd = 1, max_requests = NULL), 4L),
    list(max_cost_usd = 0.25, max_requests = NULL)
  )
})

test_that("background tasks started in the same reply take no more than they can use", {
  limits <- list(max_requests = 12, max_total_tokens = 1000, max_cost_usd = 1)
  own <- UsageLimits(
    max_requests = 1,
    max_total_tokens = 50,
    max_cost_usd = 0.5,
    on_exceed = "stop"
  )
  share <- usage_limits_share(limits, 1L, 2L, own)
  # One for each background task and one for the run itself. They could use
  # more than an equal part of the cost, so that is split four ways.
  expect_equal(
    share,
    list(max_requests = 9, max_total_tokens = 850, max_cost_usd = 0.25)
  )
  # Two tasks of the reply that wait for their answers split the same.
  expect_equal(
    usage_limits_share(limits, 2L, 1L, own)$max_requests,
    5
  )
})

test_that("a task that waits for a busy agent keeps its part", {
  withr::local_options(cli.default_handler = function(...) NULL)
  model <- local_wire_model(
    "claude",
    list(
      wire_call(c("ask_first", "ask_first", "ask_second"), task = "Go", n = 3L),
      "Owner done."
    )
  )
  owner <- Agent$new(
    model$chat(),
    permissions = permissions_full(),
    usage_limits = UsageLimits(max_requests = 11, on_exceed = "stop")
  )
  looked <- 0L
  look <- ellmer::tool(
    function() {
      looked <<- looked + 1L
      paste("Result", looked)
    },
    name = "look",
    description = "Looks"
  )
  look_twice <- list(wire_call("look"), wire_call("look"))
  replies <- list(
    ask_first = c(look_twice, "One.", look_twice, "Two."),
    # This one would use all that is left.
    ask_second = list(wire_call("look"))
  )
  for (name in names(replies)) {
    specialist <- local_wire_model("claude", replies[[name]])
    handle <- owner$retain_agent(
      Agent$new(
        specialist$chat(),
        tools = list(look),
        permissions = permissions_full()
      ),
      UsageLimits(max_requests = 100)
    )
    owner$register_tool(delegation_tool(
      owner,
      handle,
      name,
      "Looks",
      UsageLimits(max_requests = 50)
    ))
  }
  owner$run_sync("Go")
  answers <- vapply(
    shared_budget_outcomes(owner),
    function(x) trimws(x$answer),
    character(1)
  )
  expect_identical(answers[1:2], c("One.", "Two."))
})

test_that("tasks share again when a later reply uses the same call IDs", {
  withr::local_options(cli.default_handler = function(...) NULL)
  delegate <- function(id) {
    list(
      id = id,
      name = "delegate_to_agent",
      arguments = list(agent_name = "scout", task = "Look.")
    )
  }
  both <- runtime_tool_calls_reply(list(delegate("call_0"), delegate("call_1")))
  server <- local_runtime_server(list(both, both, runtime_reply("Lead done.")))
  look <- ellmer::tool(function() "Seen.", name = "look", description = "Looks")
  started <- 0L
  lead <- LeadAgent$new(
    runtime_chat(server),
    sub_agents = list(agent_definition(
      name = "scout",
      description = "Looks",
      prompt = "Look.",
      tools = list(look)
    )),
    # One request for each reply of the lead, and two for each task.
    usage_limits = UsageLimits(max_requests = 11, on_exceed = "stop"),
    delegation_policy = DelegationPolicy(chat = function(...) {
      started <<- started + 1L
      model <- local_wire_model(
        "claude",
        # The first two answer at once. The third would use all that is left.
        switch(
          as.character(started),
          "3" = list(wire_call("look", n = 1L)),
          list("Scouted.")
        ),
        .local_envir = parent.env(environment())
      )
      model$chat()
    }),
    permissions = permissions_full()
  )
  lead$run_sync("Go")
  answers <- vapply(
    shared_budget_outcomes(lead),
    function(x) trimws(x$answer),
    character(1)
  )
  expect_length(answers, 4L)
  expect_identical(answers[-3], rep("Scouted.", 3L))
})
