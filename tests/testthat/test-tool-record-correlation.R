# Regression tests for denied tool start deduplication (#357) and parallel
# calls sharing a provider tool-call ID, as with chat_google_vertex() (#382).

shared_id_tool_reply <- function(calls) {
  tool_calls <- lapply(seq_along(calls), function(i) {
    call <- calls[[i]]
    list(
      index = i - 1L,
      id = call$id %||% call$name,
      type = "function",
      `function` = list(
        name = call$name,
        arguments = as.character(jsonlite::toJSON(
          call$arguments %||% list(),
          auto_unbox = TRUE
        ))
      )
    )
  })
  chunks <- list(
    list(
      id = "fixture",
      model = "gpt-4o-mini",
      choices = list(list(
        index = 0L,
        delta = list(role = "assistant", tool_calls = tool_calls)
      ))
    ),
    list(
      id = "fixture",
      model = "gpt-4o-mini",
      choices = list(list(
        index = 0L,
        delta = list(),
        finish_reason = "tool_calls"
      )),
      usage = list(prompt_tokens = 10, completion_tokens = 5, total_tokens = 15)
    )
  )
  body <- paste0(
    paste0(
      vapply(
        chunks,
        function(x) {
          paste0(
            "data: ",
            jsonlite::toJSON(x, auto_unbox = TRUE, null = "null"),
            "\n\n"
          )
        },
        character(1)
      ),
      collapse = ""
    ),
    "data: [DONE]\n\n"
  )
  list(
    status = 200L,
    headers = list("Content-Type" = "text/event-stream"),
    body = body
  )
}

test_that("a denied tool call emits one tool_start and one tool_end (#357)", {
  server <- local_runtime_server(list(
    runtime_reply(tool = "note", arguments = list(text = "hi")),
    runtime_reply("done")
  ))
  note <- ellmer::tool(
    function(text) paste("noted:", text),
    name = "note",
    description = "Write a note",
    arguments = list(text = ellmer::type_string("Note text"))
  )
  agent <- Agent$new(
    runtime_chat(server),
    tools = list(note),
    permissions = Permissions(tool_denylist = "note")
  )
  result <- suppressWarnings(agent$run_sync("go"))
  types <- vapply(result$events, function(event) event$type, character(1))

  expect_identical(sum(types == "tool_start"), 1L)
  expect_identical(sum(types == "tool_end"), 1L)
  expect_lt(which(types == "tool_start"), which(types == "tool_end"))
  expect_length(result_tool_calls(result), 1L)
  expect_length(result_tool_results(result), 1L)
})

test_that("a PreToolUse hook denial also emits one tool_start and one tool_end (#357)", {
  server <- local_runtime_server(list(
    runtime_reply(tool = "note", arguments = list(text = "hi")),
    runtime_reply("done")
  ))
  note <- ellmer::tool(
    function(text) paste("noted:", text),
    name = "note",
    description = "Write a note",
    arguments = list(text = ellmer::type_string("Note text")),
    annotations = ellmer::tool_annotations(read_only_hint = TRUE)
  )
  agent <- Agent$new(
    runtime_chat(server),
    tools = list(note),
    permissions = permissions_full()
  )
  agent$add_hook(HookMatcher(
    "PreToolUse",
    function(tool_name, tool_input, context) {
      HookResultPreToolUse(permission = "deny", reason = "blocked by hook")
    }
  ))
  result <- suppressWarnings(agent$run_sync("go"))
  types <- vapply(result$events, function(event) event$type, character(1))

  expect_identical(sum(types == "tool_start"), 1L)
  expect_identical(sum(types == "tool_end"), 1L)
  expect_length(result_tool_calls(result), 1L)
})

test_that("parallel ordinary tool calls with shared provider IDs keep distinct starts and ends (#382)", {
  server <- local_runtime_server(list(
    shared_id_tool_reply(list(
      list(
        id = "echo_tool",
        name = "echo_tool",
        arguments = list(label = "first")
      ),
      list(
        id = "echo_tool",
        name = "echo_tool",
        arguments = list(label = "second")
      )
    )),
    runtime_reply("both echoed")
  ))
  echo_tool <- ellmer::tool(
    function(label) paste0("out:", label),
    name = "echo_tool",
    description = "Echo a label",
    arguments = list(label = ellmer::type_string("Label")),
    annotations = ellmer::tool_annotations(read_only_hint = TRUE)
  )
  agent <- Agent$new(
    runtime_chat(server),
    tools = list(echo_tool),
    permissions = permissions_full()
  )
  result <- agent$run_sync("echo both")
  expect_identical(result$stop_reason, "complete")

  starts <- Filter(function(e) identical(e$type, "tool_start"), result$events)
  ends <- Filter(function(e) identical(e$type, "tool_end"), result$events)
  expect_length(starts, 2L)
  expect_length(ends, 2L)

  start_ids <- vapply(starts, function(e) e$tool_call_id, character(1))
  end_ids <- vapply(ends, function(e) e$tool_call_id, character(1))
  expect_length(unique(start_ids), 2L)
  expect_setequal(start_ids, end_ids)

  # Every tool_start precedes its matching tool_end.
  for (id in start_ids) {
    start_pos <- which(vapply(
      result$events,
      function(e) {
        identical(e$type, "tool_start") && identical(e$tool_call_id, id)
      },
      logical(1)
    ))
    end_pos <- which(vapply(
      result$events,
      function(e) {
        identical(e$type, "tool_end") && identical(e$tool_call_id, id)
      },
      logical(1)
    ))
    expect_lt(start_pos, end_pos)
  }
})

test_that("PostToolUse hooks on offloaded large results with shared IDs get their own values (#382)", {
  server <- local_runtime_server(list(
    shared_id_tool_reply(list(
      list(id = "big_tool", name = "big_tool", arguments = list(which = "A")),
      list(id = "big_tool", name = "big_tool", arguments = list(which = "B"))
    )),
    runtime_reply("all read")
  ))
  big_a <- paste0("MARKER_A_", strrep("a", 2000L))
  big_b <- paste0("MARKER_B_", strrep("b", 2000L))
  big_tool <- ellmer::tool(
    function(which) {
      # Finish B before A so out-of-order completion also stays correlated.
      if (identical(which, "A")) {
        later_value(big_a, 0.05)
      } else {
        promises::promise_resolve(big_b)
      }
    },
    name = "big_tool",
    description = "Return a large string",
    arguments = list(which = ellmer::type_string("Which payload")),
    annotations = ellmer::tool_annotations(read_only_hint = TRUE)
  )
  agent <- Agent$new(
    runtime_chat(server),
    tools = list(big_tool),
    permissions = permissions_full(),
    context_policy = ContextPolicy(
      max_tool_result_bytes = 512L,
      offload_dir = withr::local_tempdir()
    )
  )
  seen <- list()
  agent$add_hook(HookMatcher(
    "PostToolUse",
    function(tool_name, tool_result, tool_error, context) {
      seen[[context$tool_call_id]] <<- tool_result
      NULL
    }
  ))
  result <- agent$run_sync("fetch both")
  expect_identical(result$stop_reason, "complete")
  expect_length(seen, 2L)

  starts <- Filter(function(e) identical(e$type, "tool_start"), result$events)
  id_for <- function(which) {
    match_event <- Find(
      function(e) identical(e$tool_input$which, which),
      starts
    )
    match_event$tool_call_id
  }
  expect_identical(seen[[id_for("A")]], big_a)
  expect_identical(seen[[id_for("B")]], big_b)
})

test_that("two parallel delegation_tool() calls sharing a provider ID both succeed (#382)", {
  lead_server <- local_runtime_server(list(
    shared_id_tool_reply(list(
      list(
        id = "ask_worker",
        name = "ask_worker",
        arguments = list(task = "part one")
      ),
      list(
        id = "ask_worker",
        name = "ask_worker",
        arguments = list(task = "part two")
      )
    )),
    runtime_reply("combined")
  ))
  worker_server <- local_runtime_server(list(
    runtime_reply("answer one"),
    runtime_reply("answer two")
  ))
  owner <- Agent$new(
    runtime_chat(lead_server),
    permissions = permissions_full()
  )
  worker <- Agent$new(
    runtime_chat(worker_server),
    permissions = permissions_full()
  )
  handle <- owner$retain_agent(worker, UsageLimits(max_requests = 10))
  owner$register_tool(delegation_tool(
    owner,
    handle,
    "ask_worker",
    "Ask worker",
    UsageLimits(max_requests = 5)
  ))

  result <- owner$run_sync("do both parts")
  expect_identical(result$stop_reason, "complete")
  expect_identical(trimws(result$response), "combined")
  subagents <- owner$list_subagents()
  expect_identical(nrow(subagents), 2L)
  expect_identical(subagents$status, c("completed", "completed"))
  expect_length(unique(subagents$tool_call_id), 2L)
})

test_that("several delegate_to_agent calls sharing a provider ID split the shared budget (#382)", {
  lead_server <- local_runtime_server(list(
    shared_id_tool_reply(list(
      list(
        id = "delegate_to_agent",
        name = "delegate_to_agent",
        arguments = list(agent_name = "helper", task = "task 1")
      ),
      list(
        id = "delegate_to_agent",
        name = "delegate_to_agent",
        arguments = list(agent_name = "helper", task = "task 2")
      )
    )),
    runtime_reply("lead done")
  ))
  helper_server <- local_runtime_server(list(
    runtime_reply("helper 1"),
    runtime_reply("helper 2")
  ))
  helper <- agent_definition(
    name = "helper",
    description = "Helper",
    prompt = "Help."
  )
  lead <- LeadAgent$new(
    runtime_chat(lead_server),
    sub_agents = list(helper),
    permissions = permissions_full(),
    usage_limits = UsageLimits(max_requests = 5, on_exceed = "stop"),
    delegation_policy = DelegationPolicy(
      chat = function(...) runtime_chat(helper_server)
    )
  )
  # With max_requests = 5 and 1 used by the lead, 4 remain; split across 2
  # parallel delegations sharing the same ID, each gets 2 (not 4 and 0!).
  seen_limits <- list()
  private_env <- lead$.__enclos_env__$private
  orig_create <- private_env$create_sub_agent
  rlang::env_binding_unlock(private_env, "create_sub_agent")
  private_env$create_sub_agent <- function(
    def,
    correlation = NULL,
    usage_limits = NULL,
    stateless = FALSE
  ) {
    seen_limits[[length(seen_limits) + 1L]] <<- usage_limits$max_requests
    orig_create(def, correlation, usage_limits, stateless)
  }

  result <- lead$run_sync("delegate both")
  expect_identical(result$stop_reason, "complete")
  expect_identical(unlist(seen_limits), c(2L, 2L))
})

test_that("two task_start calls sharing a provider ID both run and hand back (#382)", {
  lead_server <- local_runtime_server(list(
    shared_id_tool_reply(list(
      list(
        id = "task_start",
        name = "task_start",
        arguments = list(agent = "worker", task = "job 1")
      ),
      list(
        id = "task_start",
        name = "task_start",
        arguments = list(agent = "worker", task = "job 2")
      )
    )),
    runtime_reply("initial answer"),
    runtime_reply("final answer with both jobs")
  ))
  worker_server <- local_runtime_server(list(
    runtime_reply("done 1"),
    runtime_reply("done 2")
  ))
  owner <- Agent$new(
    runtime_chat(lead_server),
    permissions = permissions_full(),
    usage_limits = UsageLimits(max_requests = 10)
  )
  worker <- Agent$new(
    runtime_chat(worker_server),
    permissions = permissions_full()
  )
  handle <- owner$retain_agent(worker, UsageLimits(max_requests = 10))
  owner$register_tools(background_tools(
    owner,
    agents = c(worker = handle),
    usage_limits = UsageLimits(max_requests = 2)
  ))

  result <- owner$run_sync("start both")
  expect_identical(result$stop_reason, "complete")
  expect_identical(trimws(result$response), "final answer with both jobs")
  tasks <- owner$background_tasks()
  expect_identical(nrow(tasks), 2L)
  expect_identical(tasks$state, c("completed", "completed"))
  expect_length(unique(tasks$tool_call_id), 2L)
})

test_that("durable approvals handle repeated provider IDs in a single batch (#382)", {
  approval_dir <- withr::local_tempdir()
  server <- local_runtime_server(list(
    shared_id_tool_reply(list(
      list(
        id = "write_item",
        name = "write_item",
        arguments = list(value = "a")
      ),
      list(
        id = "write_item",
        name = "write_item",
        arguments = list(value = "b")
      )
    )),
    runtime_reply("all written")
  ))
  written <- character()
  write_item <- ellmer::tool(
    function(value) {
      written <<- c(written, value)
      paste0("wrote:", value)
    },
    name = "write_item",
    description = "Write an item",
    arguments = list(value = ellmer::type_string("Value")),
    convert = FALSE
  )
  callback <- function(tool_name, tool_input, context) {
    if (identical(tool_input$value, "b")) {
      return(PermissionResultPending("Approve b"))
    }
    PermissionResultAllow()
  }
  make_agent <- function(
    session_id = "sess_shared",
    agent_id = "agent_shared"
  ) {
    Agent$new(
      runtime_chat(server),
      tools = list(write_item),
      permissions = Permissions(
        mode = "full",
        can_use_tool = callback
      ),
      approval_dir = approval_dir,
      session_id = session_id,
      agent_id = agent_id
    )
  }

  agent <- make_agent()
  paused <- agent$run_sync("write a and b")
  expect_identical(paused$stop_reason, "approval_pending")
  expect_identical(written, "a")

  approval_event <- Find(
    function(e) identical(e$type, "approval"),
    paused$events
  )
  snapshot <- approval_read(approval_event$path)
  expect_identical(snapshot$request$tool_input$value, "b")

  resumed <- make_agent()$resume_approval(approval_event$path, "approve")
  expect_identical(resumed$stop_reason, "complete")
  expect_identical(trimws(resumed$response), "all written")
  expect_identical(written, c("a", "b"))
})

test_that("durable approvals scope sibling journal lookups to the pending batch", {
  approval_dir <- withr::local_tempdir()
  server <- local_runtime_server(list(
    # Round 1: two completed calls at positions 1 and 2.
    shared_id_tool_reply(list(
      list(
        id = "r1_1",
        name = "write_item",
        arguments = list(value = "r1_a")
      ),
      list(
        id = "r1_2",
        name = "write_item",
        arguments = list(value = "r1_b")
      )
    )),
    # Round 2: position 1 completes, position 2 pauses, position 3 unexecuted.
    shared_id_tool_reply(list(
      list(
        id = "r2_shared",
        name = "write_item",
        arguments = list(value = "r2_a")
      ),
      list(
        id = "r2_shared",
        name = "write_item",
        arguments = list(value = "r2_b")
      ),
      list(
        id = "r2_shared",
        name = "write_item",
        arguments = list(value = "r2_c")
      )
    )),
    runtime_reply("round 2 done")
  ))
  written <- character()
  write_item <- ellmer::tool(
    function(value) {
      written <<- c(written, value)
      paste0("wrote:", value)
    },
    name = "write_item",
    description = "Write an item",
    arguments = list(value = ellmer::type_string("Value")),
    convert = FALSE
  )
  callback <- function(tool_name, tool_input, context) {
    if (identical(tool_input$value, "r2_b")) {
      return(PermissionResultPending("Approve r2_b"))
    }
    PermissionResultAllow()
  }
  make_agent <- function() {
    Agent$new(
      runtime_chat(server),
      tools = list(write_item),
      permissions = Permissions(
        mode = "full",
        can_use_tool = callback
      ),
      approval_dir = approval_dir,
      session_id = "sess_multi_round",
      agent_id = "agent_multi_round"
    )
  }

  paused <- make_agent()$run_sync("run both rounds")
  expect_identical(paused$stop_reason, "approval_pending")
  expect_identical(written, c("r1_a", "r1_b", "r2_a"))

  approval_event <- Find(
    function(e) identical(e$type, "approval"),
    paused$events
  )
  resumed <- make_agent()$resume_approval(approval_event$path, "approve")
  expect_identical(resumed$stop_reason, "complete")
  expect_identical(written, c("r1_a", "r1_b", "r2_a", "r2_b"))

  # Inspect the tool results sent on the wire for the resumed round 2 turn.
  resumed_request <- tail(server$requests(), 1L)[[1L]]
  tool_messages <- Filter(
    function(msg) identical(msg$role, "tool"),
    resumed_request$body$messages
  )
  expect_length(tool_messages, 5L)
  round2_results <- vapply(
    tail(tool_messages, 3L),
    function(msg) msg$content,
    character(1)
  )
  expect_identical(round2_results[[1L]], "wrote:r2_a")
  expect_identical(round2_results[[2L]], "wrote:r2_b")
  expect_match(round2_results[[3L]], "Not executed")
})

test_that("durable approvals do not substitute earlier-round effects for unexecuted siblings", {
  approval_dir <- withr::local_tempdir()
  server <- local_runtime_server(list(
    # Round 1: two completed calls at positions 1 and 2.
    shared_id_tool_reply(list(
      list(
        id = "r1_1",
        name = "write_item",
        arguments = list(value = "r1_a")
      ),
      list(
        id = "r1_2",
        name = "write_item",
        arguments = list(value = "r1_b")
      )
    )),
    # Round 2: position 1 pauses immediately, position 2 never runs.
    shared_id_tool_reply(list(
      list(
        id = "r2_1",
        name = "write_item",
        arguments = list(value = "r2_a")
      ),
      list(
        id = "r2_2",
        name = "write_item",
        arguments = list(value = "r2_b")
      )
    )),
    runtime_reply("done")
  ))
  written <- character()
  write_item <- ellmer::tool(
    function(value) {
      written <<- c(written, value)
      paste0("wrote:", value)
    },
    name = "write_item",
    description = "Write an item",
    arguments = list(value = ellmer::type_string("Value")),
    convert = FALSE
  )
  callback <- function(tool_name, tool_input, context) {
    if (identical(tool_input$value, "r2_a")) {
      return(PermissionResultPending("Approve r2_a"))
    }
    PermissionResultAllow()
  }
  make_agent <- function() {
    Agent$new(
      runtime_chat(server),
      tools = list(write_item),
      permissions = Permissions(
        mode = "full",
        can_use_tool = callback
      ),
      approval_dir = approval_dir,
      session_id = "sess_unexec",
      agent_id = "agent_unexec"
    )
  }

  paused <- make_agent()$run_sync("run both rounds")
  expect_identical(paused$stop_reason, "approval_pending")
  expect_identical(written, c("r1_a", "r1_b"))

  approval_event <- Find(
    function(e) identical(e$type, "approval"),
    paused$events
  )
  resumed <- make_agent()$resume_approval(approval_event$path, "approve")
  expect_identical(resumed$stop_reason, "complete")
  expect_identical(written, c("r1_a", "r1_b", "r2_a"))

  resumed_request <- tail(server$requests(), 1L)[[1L]]
  tool_messages <- Filter(
    function(msg) identical(msg$role, "tool"),
    resumed_request$body$messages
  )
  expect_length(tool_messages, 4L)
  round2_results <- vapply(
    tail(tool_messages, 2L),
    function(msg) msg$content,
    character(1)
  )
  expect_identical(round2_results[[1L]], "wrote:r2_a")
  expect_match(round2_results[[2L]], "Not executed")
})
