test_that("delegations expose live records and settle in admission order", {
  state <- new.env(parent = emptyenv())
  lead <- parallel_test_lead(state)
  state$hold_a_until_b <- TRUE
  starts <- list()
  stops <- list()
  lead$add_hook(HookMatcher("SubagentStart", callback = function(...) {
    starts[[length(starts) + 1L]] <<- lead$list_subagents()
    NULL
  }))
  lead$add_hook(HookMatcher("SubagentStop", callback = function(context, ...) {
    stops[[context$delegation_id]] <<- lead$list_subagents()
    NULL
  }))

  batch <- lead$parallel_delegate(c(a = "first", b = "second", c = "third"))

  expect_identical(starts[[1]]$agent_name, c("a", "b", "c"))
  expect_identical(starts[[1]]$status, c("running", "queued", "queued"))
  expect_identical(is.na(starts[[1]]$completed_at), rep(TRUE, 3L))
  expect_identical(state$completed, c("b", "a", "c"))
  runs <- lead$list_subagents()
  expect_identical(runs$agent_name, c("a", "b", "c"))
  expect_identical(runs$stop_reason, rep("complete", 3L))
  expect_identical(runs$status, rep("completed", 3L))
  expect_identical(runs$delegation_id, starts[[1]]$delegation_id)
  expect_identical(anyNA(runs$completed_at), FALSE)
  for (id in names(stops)) {
    record <- stops[[id]]
    expect_identical(record$status[record$delegation_id == id], "completed")
  }
  expect_identical(
    vapply(lead$get_subagent_results(), function(x) x$run_id, character(1)),
    runs$run_id
  )
  expect_identical(batch$run$usage$requests, 3L)
})

test_that("ordinary delegation preserves non-complete results and exact reasons", {
  state <- new.env(parent = emptyenv())
  lead <- parallel_test_lead(
    state,
    usage_limits = UsageLimits(max_total_tokens = 1)
  )
  statuses <- character()
  lead$add_hook(HookMatcher("SubagentStop", callback = function(context, ...) {
    statuses <<- c(statuses, context$status)
    expect_identical(context$stop_reason, "total_token_limit")
    NULL
  }))
  answer <- resolve_async_value(lead$get_tools()$delegate_to_agent("a", "task"))

  expect_identical(jsonlite::fromJSON(answer)$answer, "a task")
  expect_identical(statuses, "stopped")
  expect_identical(lead$list_subagents()$status, "stopped")
  expect_identical(lead$list_subagents()$stop_reason, "total_token_limit")
  result <- lead$get_subagent_results()[[1L]]
  expect_identical(result$response, "a task")
  expect_equal(result$usage$total_tokens, 15)
  expect_length(lead$get_subagent_messages()[[1L]], 2L)
})

test_that("preparation failures retain admitted ordinary and batch records", {
  state <- new.env(parent = emptyenv())
  chat <- create_parallel_chat(state)
  chat$clone <- function(deep = FALSE) {
    cli::cli_abort("fixture preparation failed")
  }
  lead <- LeadAgent$new(
    chat,
    sub_agents = list(
      agent_definition("a", "A", "a"),
      agent_definition("b", "B", "b")
    )
  )
  ordinary <- tryCatch(
    lead$get_tools()$delegate_to_agent("a", "task"),
    error = identity
  )
  expect_s3_class(ordinary, "error")
  runs <- lead$list_subagents()
  expect_identical(runs$status, "failed")
  expect_identical(runs$stop_reason, "setup_error")
  expect_identical(is.na(runs$started_at), TRUE)
  expect_match(runs$error, "fixture preparation failed")
  expect_identical(lead$get_subagent_results(), list(NULL))

  batch <- tryCatch(
    lead$parallel_delegate(c(a = "one", b = "two")),
    error = identity
  )
  expect_s3_class(batch, "error")
  runs <- lead$list_subagents()
  expect_identical(runs$status, c("failed", "failed", "not_started"))
  expect_identical(
    runs$stop_reason,
    c("setup_error", "setup_error", "batch_error")
  )
  expect_length(unique(runs$delegation_id), 3L)
  expect_length(state$started, 0L)
})

test_that("observer errors remain inspectable without duplicate outcomes", {
  state <- new.env(parent = emptyenv())
  lead <- parallel_test_lead(state)
  fail <- TRUE
  for (event in c("SubagentStart", "SubagentStop")) {
    lead$add_hook(HookMatcher(event, callback = function(...) {
      if (fail) {
        cli::cli_abort("fixture observer failure")
      }
      NULL
    }))
  }
  answer <- resolve_async_value(lead$get_tools()$delegate_to_agent("a", "task"))
  expect_identical(jsonlite::fromJSON(answer)$answer, "a task")
  runs <- lead$list_subagents()
  expect_equal(nrow(runs), 1L)
  expect_identical(runs$status, "completed")
  expect_identical(runs$stop_reason, "complete")
  expect_match(runs$hook_error, "SubagentStart: fixture observer failure")
  expect_match(runs$hook_error, "SubagentStop: fixture observer failure")
  fail <- FALSE
  again <- lead$parallel_delegate(c(a = "again", b = "next"))
  expect_identical(again$status, c(a = "completed", b = "completed"))
  expect_identical(again$run$usage$requests, 2L)
})

test_that("budget-stopped batches retain all selected records", {
  state <- new.env(parent = emptyenv())
  lead <- parallel_test_lead(state)
  result <- lead$parallel_delegate(
    c(a = "one", b = "two"),
    usage_limits = UsageLimits(max_requests = 0)
  )
  runs <- lead$list_subagents()
  expect_identical(runs$status, c("not_started", "not_started"))
  expect_identical(runs$stop_reason, rep("request_limit", 2L))
  expect_identical(is.na(runs$started_at), rep(TRUE, 2L))
  expect_identical(anyNA(runs$completed_at), FALSE)
  expect_identical(lead$get_subagent_results(), list(NULL, NULL))
  expect_identical(result$run$usage$requests, 0L)
})

test_that("released ellmer exposes ordinary child identity during a request", {
  reply <- fixture_gate(runtime_reply("child reply"), "child")
  server <- local_runtime_server(list(reply))
  chat <- ellmer::chat_openai_compatible(
    base_url = server$url,
    credentials = function() "fixture",
    model = "gpt-4o-mini",
    echo = "none"
  )
  lead <- LeadAgent$new(
    chat,
    sub_agents = list(agent_definition("a", "A", "a"))
  )
  promise <- lead$get_tools()$delegate_to_agent("a", "child task")
  running <- lead$list_subagents()
  expect_identical(running$status, "running")
  expect_match(running$run_id, "^run_")
  expect_match(running$session_id, "^session_")
  expect_identical(lead$get_subagent_results(), list(NULL))
  # The reply is withheld until the running state has been observed.
  server$release("child")
  expect_identical(
    trimws(
      jsonlite::fromJSON(
        resolve_async_value(promise, max_polls = 6000L)
      )$answer
    ),
    "child reply"
  )
  complete <- lead$list_subagents()
  expect_identical(complete$delegation_id, running$delegation_id)
  expect_identical(complete$run_id, running$run_id)
  expect_identical(complete$status, "completed")
  expect_length(
    lead$get_subagent_messages(session_id = complete$session_id)[[1]],
    2L
  )
  expect_length(server$requests(), 1L)
})

test_that("lead interruption settles its ordinary child and balances hooks", {
  # Streaming: the gate opens itself and `when_gate()` interrupts before the
  # child's stream is consumed (see `fixture_gate()`).
  child_reply <- fixture_gate(
    runtime_reply("child reply"),
    "child",
    open_after = 0.1
  )
  server <- local_runtime_server(list(
    runtime_reply(
      tool = "delegate_to_agent",
      arguments = list(
        agent_name = "a",
        task = "child task"
      )
    ),
    child_reply,
    runtime_reply("lead reply")
  ))
  lead <- LeadAgent$new(
    ellmer::chat_openai_compatible(
      base_url = server$url,
      credentials = function() "fixture",
      model = "gpt-4o-mini",
      echo = "none"
    ),
    sub_agents = list(agent_definition("a", "A", "a")),
    permissions = permissions_full()
  )
  starts <- 0L
  stops <- 0L
  lead$add_hook(HookMatcher("SubagentStart", callback = function(...) {
    starts <<- starts + 1L
    NULL
  }))
  lead$add_hook(HookMatcher("SubagentStop", callback = function(...) {
    stops <<- stops + 1L
    NULL
  }))
  in_flight <- NULL
  cancel_timer <- server$when_gate("child", function() {
    in_flight <<- list(
      requests = length(server$requests()),
      status = lead$list_subagents()$status,
      interrupted = lead$interrupt("cancelled_by_host")
    )
  })
  withr::defer(cancel_timer())
  promise <- lead$run_async("Delegate this task")
  result <- resolve_async_value(promise, max_polls = 6000L)
  expect_identical(in_flight$requests, 2L)
  expect_identical(in_flight$status, "running")
  expect_identical(in_flight$interrupted, TRUE)
  expect_identical(result$stop_reason, "cancelled_by_host")
  record <- lead$list_subagents()
  expect_identical(record$status, "stopped")
  expect_identical(record$stop_reason, "cancelled_by_host")
  expect_identical(starts, 1L)
  expect_identical(stops, 1L)
  expect_identical(anyNA(record$completed_at), FALSE)
  expect_length(server$requests(), 2L)
  expect_equal(result$usage$requests, 2)
})

test_that("start cancellation prevents an ordinary child's first request", {
  server <- local_runtime_server(list(runtime_reply(
    tool = "delegate_to_agent",
    arguments = list(agent_name = "a", task = "task")
  )))
  lead <- LeadAgent$new(
    ellmer::chat_openai_compatible(
      base_url = server$url,
      credentials = function() "fixture",
      model = "gpt-4o-mini",
      echo = "none"
    ),
    sub_agents = list(agent_definition("a", "A", "a")),
    permissions = permissions_full()
  )
  stopped <- list()
  lead$add_hook(HookMatcher("SubagentStart", callback = function(...) {
    lead$interrupt("before_child_request")
    NULL
  }))
  lead$add_hook(HookMatcher("SubagentStop", callback = function(context, ...) {
    stopped[[length(stopped) + 1L]] <<- context
    NULL
  }))
  result <- lead$run_sync("Delegate this task")
  expect_length(server$requests(), 1L)
  expect_identical(result$stop_reason, "before_child_request")
  expect_identical(lead$list_subagents()$status, "not_started")
  expect_identical(lead$list_subagents()$stop_reason, "before_child_request")
  expect_length(stopped, 1L)
  expect_identical(stopped[[1]]$status, "not_started")
})

test_that("thrown child limits retain exact reasons and release reservations", {
  state <- new.env(parent = emptyenv())
  lead <- parallel_test_lead(
    state,
    usage_limits = UsageLimits(max_total_tokens = 1, on_exceed = "error")
  )
  failure <- tryCatch(
    resolve_async_value(lead$get_tools()$delegate_to_agent("a", "task")),
    error = identity
  )
  expect_s3_class(failure, "error")
  runs <- lead$list_subagents()
  expect_identical(runs$status, "failed")
  expect_identical(runs$stop_reason, "total_token_limit")
  expect_length(lead$get_subagent_messages()[[1L]], 2L)
  private <- lead$.__enclos_env__$private
  expect_length(private$delegation_usage_reservations, 0L)
  expect_length(private$active_subagents, 0L)
  expect_identical(private$current_external_usage$requests, 1L)
})

test_that("batch observer failures settle once and retain successful siblings", {
  state <- new.env(parent = emptyenv())
  lead <- parallel_test_lead(state)
  for (event in c("SubagentStart", "SubagentStop")) {
    lead$add_hook(HookMatcher(event, callback = function(agent_name, ...) {
      if (identical(agent_name, "a")) {
        cli::cli_abort("fixture batch observer failure")
      }
      NULL
    }))
  }
  batch <- lead$parallel_delegate(c(a = "one", b = "two"))
  runs <- lead$list_subagents()
  expect_identical(runs$status, c("completed", "completed"))
  expect_match(runs$hook_error[[1L]], "SubagentStart:")
  expect_match(runs$hook_error[[1L]], "SubagentStop:")
  expect_identical(is.na(runs$hook_error[[2L]]), TRUE)
  expect_identical(batch$run$usage$requests, 2L)
  expect_length(lead$.__enclos_env__$private$delegation_usage_reservations, 0L)
  expect_length(lead$.__enclos_env__$private$active_subagents, 0L)
})

test_that("status polling does not materialize active Subagent transcripts", {
  state <- new.env(parent = emptyenv())
  chat <- create_parallel_chat(state)
  clone <- chat$clone
  reads <- 0L
  chat$clone <- function(deep = FALSE) {
    child <- clone(deep)
    get_turns <- child$get_turns
    child$get_turns <- function(...) {
      reads <<- reads + 1L
      get_turns(...)
    }
    child
  }
  lead <- LeadAgent$new(
    chat,
    sub_agents = list(agent_definition("a", "A", "a"))
  )
  promise <- lead$get_tools()$delegate_to_agent("a", "task")
  baseline <- reads
  lead$list_subagents()
  lead$get_subagent_results()
  expect_identical(reads, baseline)
  lead$get_subagent_messages()
  expect_gt(reads, baseline)
  resolve_async_value(promise)
})

test_that("direct delegation can be interrupted without an active lead run", {
  reply <- fixture_gate(runtime_reply("partial"), "child")
  server <- local_runtime_server(list(reply))
  lead <- LeadAgent$new(
    runtime_chat(server),
    sub_agents = list(agent_definition("a", "A", "a"))
  )
  promise <- lead$get_tools()$delegate_to_agent("a", "task")
  expect_identical(lead$interrupt("host_cancelled"), TRUE)
  # The reply can only arrive after the interrupt.
  server$release("child")
  resolve_async_value(promise, max_polls = 6000L)
  expect_identical(lead$list_subagents()$stop_reason, "host_cancelled")
  expect_identical(lead$list_subagents()$status, "stopped")
  expect_identical(lead$interrupt(), FALSE)
  resolve_async_value(
    lead$get_tools()$delegate_to_agent("a", "next"),
    max_polls = 6000L
  )
  expect_identical(tail(lead$list_subagents()$status, 1L), "completed")
})

test_that("an interrupt while a SubagentStart hook is pending keeps the child from starting", {
  state <- new.env(parent = emptyenv())
  lead <- parallel_test_lead(state)
  lead$add_hook(HookMatcher("SubagentStart", callback = function(...) {
    later::later(function() lead$interrupt("before_request"), 0.05)
    promises::promise(function(resolve, reject) {
      later::later(function() resolve(NULL), 0.3)
    })
  }))
  resolve_async_value(lead$get_tools()$delegate_to_agent("a", "task"))
  expect_length(state$started, 0L)
  expect_identical(lead$list_subagents()$status, "not_started")
  expect_identical(lead$list_subagents()$stop_reason, "before_request")
})

test_that("direct start-hook cancellation prevents the first Subagent request", {
  state <- new.env(parent = emptyenv())
  lead <- parallel_test_lead(state)
  lead$add_hook(HookMatcher("SubagentStart", callback = function(...) {
    expect_identical(lead$interrupt("before_request"), TRUE)
    NULL
  }))
  resolve_async_value(lead$get_tools()$delegate_to_agent("a", "task"))
  expect_length(state$started, 0L)
  expect_identical(lead$list_subagents()$status, "not_started")
  expect_identical(lead$list_subagents()$stop_reason, "before_request")
})

test_that("a delegated run waits for a SubagentStart hook's promise before the child starts", {
  state <- new.env(parent = emptyenv())
  lead <- parallel_test_lead(state)
  started_when_resolved <- NULL
  lead$add_hook(HookMatcher("SubagentStart", callback = function(...) {
    promises::promise(function(resolve, reject) {
      later::later(
        function() {
          started_when_resolved <<- state$started
          resolve(NULL)
        },
        0.05
      )
    })
  }))

  answer <- resolve_async_value(lead$get_tools()$delegate_to_agent("a", "task"))

  expect_identical(jsonlite::fromJSON(answer)$answer, "a task")
  expect_identical(started_when_resolved, character())
  expect_identical(state$started, "a")
})

test_that("a delegation waits for a SubagentStop hook's promise before it returns", {
  state <- new.env(parent = emptyenv())
  lead <- parallel_test_lead(state)
  moments <- character()
  lead$add_hook(HookMatcher("SubagentStop", callback = function(...) {
    promises::promise(function(resolve, reject) {
      later::later(
        function() {
          moments <<- c(moments, "SubagentStop resolved")
          resolve(NULL)
        },
        0.05
      )
    })
  }))

  delegation <- lead$get_tools()$delegate_to_agent("a", "task")
  promises::then(delegation, function(value) {
    moments <<- c(moments, "delegation returned")
  })
  answer <- resolve_async_value(delegation)

  expect_identical(jsonlite::fromJSON(answer)$answer, "a task")
  expect_identical(moments, c("SubagentStop resolved", "delegation returned"))
})

test_that("a rejected SubagentStart promise is kept with the delegation", {
  state <- new.env(parent = emptyenv())
  lead <- parallel_test_lead(state)
  lead$add_hook(HookMatcher("SubagentStart", callback = function(...) {
    promises::promise(function(resolve, reject) {
      later::later(
        function() {
          reject(simpleError("fixture start promise failed"))
        },
        0.02
      )
    })
  }))

  answer <- resolve_async_value(lead$get_tools()$delegate_to_agent("a", "task"))

  expect_identical(jsonlite::fromJSON(answer)$answer, "a task")
  runs <- lead$list_subagents()
  expect_identical(runs$status, "completed")
  expect_match(runs$hook_error, "SubagentStart: fixture start promise failed")
})

test_that("a SubagentStart hook's error is kept once when a later hook answers with a promise", {
  state <- new.env(parent = emptyenv())
  lead <- parallel_test_lead(state)
  lead$add_hook(HookMatcher("SubagentStart", callback = function(...) {
    stop("first failed")
  }))
  lead$add_hook(HookMatcher("SubagentStart", callback = function(...) {
    later_value(NULL, 0.05)
  }))

  answer <- resolve_async_value(lead$get_tools()$delegate_to_agent("a", "task"))

  expect_identical(jsonlite::fromJSON(answer)$answer, "a task")
  hook_error <- lead$list_subagents()$hook_error
  expect_identical(
    lengths(regmatches(
      hook_error,
      gregexpr("first failed", hook_error, fixed = TRUE)
    )),
    1L
  )
})

test_that("a rejected SubagentStart promise is kept with its own delegation, not its sibling's", {
  state <- new.env(parent = emptyenv())
  lead <- parallel_test_lead(state)
  lead$add_hook(HookMatcher(
    "SubagentStart",
    callback = function(agent_name, ...) {
      if (identical(agent_name, "a")) {
        return(promises::promise(function(resolve, reject) {
          later::later(
            function() reject(simpleError("fixture first start failed")),
            0.05
          )
        }))
      }
      promises::promise(function(resolve, reject) {
        later::later(function() resolve(NULL), 0.2)
      })
    }
  ))

  resolve_async_value(lead$parallel_delegate_async(c(
    a = "first",
    b = "second"
  )))

  runs <- lead$list_subagents()
  expect_identical(runs$agent_name, c("a", "b"))
  expect_match(
    runs$hook_error[[1L]],
    "SubagentStart: fixture first start failed"
  )
  expect_identical(is.na(runs$hook_error[[2L]]), TRUE)
})

test_that("a hard stop at a limit settles LeadAgent subagents before Stop/SessionEnd and allows a second run (#380)", {
  multi_call_reply <- function(calls) {
    tool_calls <- lapply(seq_along(calls), function(i) {
      call <- calls[[i]]
      list(
        index = i - 1L,
        id = paste0("call_", i),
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
        usage = list(
          prompt_tokens = 10,
          completion_tokens = 5,
          total_tokens = 15
        )
      )
    )
    list(
      status = 200L,
      headers = list("Content-Type" = "text/event-stream"),
      body = paste0(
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
    )
  }

  lead_server <- local_runtime_server(list(
    multi_call_reply(list(
      list(
        name = "delegate_to_agent",
        arguments = list(agent_name = "helper", task = "do work")
      ),
      list(name = "look", arguments = list())
    )),
    runtime_reply("second run worked")
  ))
  helper_server <- local_runtime_server(list(
    runtime_reply("helper reply")
  ))
  look <- ellmer::tool(
    function() "looked",
    name = "look",
    description = "Look around"
  )
  helper <- agent_definition(
    name = "helper",
    description = "Helper agent",
    prompt = "Help."
  )
  lead <- LeadAgent$new(
    runtime_chat(lead_server),
    tools = list(look),
    sub_agents = list(helper),
    permissions = permissions_full(),
    usage_limits = UsageLimits(max_tool_calls = 1, on_exceed = "stop"),
    delegation_policy = DelegationPolicy(
      chat = function(...) runtime_chat(helper_server)
    )
  )

  hook_order <- character()
  lead$add_hook(HookMatcher("SubagentStop", function(...) {
    hook_order <<- c(hook_order, "SubagentStop")
    NULL
  }))
  lead$add_hook(HookMatcher("Stop", function(...) {
    hook_order <<- c(hook_order, "Stop")
    expect_false(any(lead$list_subagents()$status == "running"))
    NULL
  }))
  lead$add_hook(HookMatcher("SessionEnd", function(...) {
    hook_order <<- c(hook_order, "SessionEnd")
    NULL
  }))

  first <- lead$run_sync("Go")
  expect_identical(first$stop_reason, "tool_call_limit")
  # Let any orphaned ellmer tool-invocation ticks drain to verify no late
  # subagent is spawned after the lead run ended.
  later::run_now(0.05)
  runs <- lead$list_subagents()
  expect_false(any(runs$status == "running"))
  expect_length(lead$.__enclos_env__$private$active_subagents, 0L)
  expect_length(helper_server$requests(), 0L)

  # A second run works immediately without "Wait for active child conversations".
  second <- lead$run_sync("Again")
  expect_identical(second$stop_reason, "complete")
  expect_identical(trimws(second$response), "second run worked")

  # When the subagent has already started before a sibling tool triggers a hard
  # stop, the lead waits for it to settle before Stop/SessionEnd and includes
  # its usage.
  lead_server2 <- local_runtime_server(list(
    multi_call_reply(list(
      list(
        name = "delegate_to_agent",
        arguments = list(agent_name = "helper", task = "do work")
      ),
      list(name = "look", arguments = list())
    )),
    runtime_reply("second run worked too")
  ))
  helper_server2 <- local_runtime_server(list(
    runtime_reply(tool = "child_step"),
    runtime_reply("helper never finishes")
  ))
  child_step <- ellmer::tool(
    function() later_value("stepped", 0.05),
    name = "child_step",
    description = "Child step"
  )
  helper2 <- agent_definition(
    name = "helper",
    description = "Helper agent",
    prompt = "Help.",
    tools = list(child_step)
  )
  lead2 <- LeadAgent$new(
    runtime_chat(lead_server2),
    tools = list(look),
    sub_agents = list(helper2),
    permissions = permissions_full(),
    usage_limits = UsageLimits(max_tool_calls = 2, on_exceed = "stop"),
    delegation_policy = DelegationPolicy(
      chat = function(...) runtime_chat(helper_server2)
    )
  )
  # Delay `look`'s PreToolUse hook so `delegate_to_agent` starts its child,
  # then stop the lead hard from the hook while the child is running.
  lead2$add_hook(HookMatcher(
    "PreToolUse",
    pattern = "look",
    callback = function(...) {
      promises::promise(function(resolve, reject) {
        later::later(
          function() {
            resolve(HookResultPreToolUse(
              permission = "deny",
              reason = "hard stop",
              continue = FALSE,
              stop_reason = "hook_hard_stop"
            ))
          },
          0.03
        )
      })
    }
  ))
  hook_order2 <- character()
  lead2$add_hook(HookMatcher("SubagentStop", function(...) {
    hook_order2 <<- c(hook_order2, "SubagentStop")
    NULL
  }))
  lead2$add_hook(HookMatcher("Stop", function(...) {
    hook_order2 <<- c(hook_order2, "Stop")
    expect_false(any(lead2$list_subagents()$status == "running"))
    NULL
  }))
  lead2$add_hook(HookMatcher("SessionEnd", function(...) {
    hook_order2 <<- c(hook_order2, "SessionEnd")
    NULL
  }))

  stopped2 <- suppressWarnings(lead2$run_sync("Go"))
  expect_identical(stopped2$stop_reason, "hook_hard_stop")
  runs2 <- lead2$list_subagents()
  expect_identical(nrow(runs2), 1L)
  expect_false(identical(runs2$status[[1L]], "running"))
  expect_false(is.na(runs2$completed_at[[1L]]))
  expect_length(lead2$.__enclos_env__$private$active_subagents, 0L)
  expect_identical(hook_order2, c("SubagentStop", "Stop", "SessionEnd"))
  expect_gte(stopped2$usage$requests, 2L)

  resumed2 <- lead2$run_sync("Again")
  expect_identical(resumed2$stop_reason, "complete")
  expect_identical(trimws(resumed2$response), "second run worked too")
})

test_that("an interrupt while a LeadAgent subagent is starting settles it and keeps its usage (#380)", {
  lead_server <- local_runtime_server(list(
    runtime_reply(
      tool = "delegate_to_agent",
      arguments = list(agent_name = "helper", task = "slow work")
    ),
    runtime_reply("after interrupt")
  ))
  helper_server <- local_runtime_server(list(
    runtime_reply(tool = "slow_step"),
    runtime_reply("helper never gets here")
  ))
  lead <- NULL
  slow_step <- ellmer::tool(
    function() {
      # Interrupt the lead after the child has completed 1 model request and
      # started a tool call, so the child has real usage to settle back.
      lead$interrupt("user_stop")
      later_value("step done", 0.05)
    },
    name = "slow_step",
    description = "Slow child step"
  )
  helper <- agent_definition(
    name = "helper",
    description = "Helper",
    prompt = "Help.",
    tools = list(slow_step)
  )
  lead <- LeadAgent$new(
    runtime_chat(lead_server),
    sub_agents = list(helper),
    permissions = permissions_full(),
    usage_limits = UsageLimits(max_requests = 10, on_exceed = "wrap_up"),
    delegation_policy = DelegationPolicy(
      chat = function(...) runtime_chat(helper_server)
    )
  )

  # Also test interrupting during SubagentStart with a second lead.
  lead_start <- LeadAgent$new(
    runtime_chat(local_runtime_server(list(
      runtime_reply(
        tool = "delegate_to_agent",
        arguments = list(agent_name = "helper", task = "start work")
      ),
      runtime_reply("second ok")
    ))),
    sub_agents = list(agent_definition(
      name = "helper",
      description = "Helper",
      prompt = "Help."
    )),
    permissions = permissions_full(),
    delegation_policy = DelegationPolicy(
      chat = function(...) {
        runtime_chat(local_runtime_server(list(runtime_reply("unused"))))
      }
    )
  )
  lead_start$add_hook(HookMatcher("SubagentStart", function(...) {
    promises::promise(function(resolve, reject) {
      later::later(
        function() {
          lead_start$interrupt("stop_during_start")
          resolve(NULL)
        },
        0.02
      )
    })
  }))

  first <- lead$run_sync("Go")
  expect_identical(first$stop_reason, "user_stop")
  runs <- lead$list_subagents()
  expect_identical(nrow(runs), 1L)
  expect_false(identical(runs$status[[1L]], "running"))
  expect_length(lead$.__enclos_env__$private$active_subagents, 0L)
  # Lead made 1 request and helper made 1 request before interrupt.
  expect_gte(first$usage$requests, 2L)

  second <- lead$run_sync("Again")
  expect_identical(second$stop_reason, "complete")
  expect_identical(trimws(second$response), "after interrupt")

  interrupted_start <- lead_start$run_sync("Start")
  expect_identical(interrupted_start$stop_reason, "stop_during_start")
  expect_false(identical(lead_start$list_subagents()$status[[1L]], "running"))
  expect_length(lead_start$.__enclos_env__$private$active_subagents, 0L)
  resumed_start <- lead_start$run_sync("Next")
  expect_identical(resumed_start$stop_reason, "complete")
  expect_identical(trimws(resumed_start$response), "second ok")
})
