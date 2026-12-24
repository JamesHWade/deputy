# How long a lead's wrap-up waits for its subagents, measured with model
# requests that take time without holding R (helper-paced-models.R), as a
# live provider's streamed replies do. The margins are wide: a loaded machine
# runs timers late, never early.

# A lead that asks two specialists at once, as a host's own subagent tools
# do: the analyst fetches a page, then answers; the scout starts a search that
# takes `search` seconds. The lead is asked to wrap up as the tool `ask_when`
# starts. A specialist's answer request takes `answer` seconds; every
# other request takes a moment.
paced_wrap_up_fixture <- function(
  answer = 30,
  search = 30,
  specialists = c("analyst", "scout"),
  ask_when = "cas_search",
  .local_envir = parent.frame()
) {
  fixture <- new.env()
  calls <- lapply(specialists, function(name) {
    list(id = paste0("call_", name), name = paste0("ask_", name))
  })
  fixture$log <- local_paced_models(
    list(
      lead = function(body, n) {
        if (!asks_for_answer(body)) {
          list(delay = 0.05, reply = runtime_tool_calls_reply(calls))
        } else {
          list(delay = 0.05, reply = runtime_reply("Lead answer."))
        }
      },
      analyst = function(body, n) {
        if (asks_for_answer(body)) {
          list(delay = answer, reply = runtime_reply("Analyst answer."))
        } else {
          list(
            delay = 0.05,
            reply = note_and_call_reply(
              "BASF looks most relevant.",
              "fetch_page",
              list(url = "https://example.com/basf")
            )
          )
        }
      },
      scout = function(body, n) {
        if (asks_for_answer(body)) {
          list(delay = answer, reply = runtime_reply("Scout answer."))
        } else {
          list(
            delay = 0.05,
            reply = note_and_call_reply(
              "Searching CAS for polyethylene patents.",
              "cas_search"
            )
          )
        }
      }
    ),
    .local_envir = .local_envir
  )
  fixture$asked_at <- NULL
  fixture$returned <- list()
  fixture$lead <- Agent$new(
    paced_chat("lead"),
    permissions = permissions_full(),
    usage_limits = UsageLimits(max_requests = 20)
  )
  ask <- function() {
    if (is.null(fixture$asked_at)) {
      later::later(
        function() {
          fixture$asked_at <- run_clock() - fixture$log$origin
          fixture$lead$request_wrap_up("The time limit was reached.")
        },
        0.01
      )
    }
  }
  timed_tool <- function(name, seconds, value) {
    fun <- function(url = NULL) {
      if (identical(name, ask_when)) {
        ask()
      }
      promises::promise(function(resolve, reject) {
        cancel <- later::later(function() resolve(value), seconds)
        withr::defer(try(cancel(), silent = TRUE), envir = .local_envir)
      })
    }
    ellmer::tool(
      fun,
      name = name,
      description = name,
      arguments = list(url = ellmer::type_string("A page", required = FALSE))
    )
  }
  fixture$analyst <- Agent$new(
    paced_chat("analyst"),
    tools = list(timed_tool(
      "fetch_page",
      0.05,
      "BASF raised MDI capacity in Geismar (EVIDENCE-ALPHA)."
    )),
    permissions = permissions_full(),
    agent_name = "company_analyst"
  )
  fixture$scout <- Agent$new(
    paced_chat("scout"),
    tools = list(timed_tool(
      "cas_search",
      search,
      "LATE-PATENTS"
    )),
    permissions = permissions_full(),
    agent_name = "patent_scout"
  )
  for (name in specialists) {
    local({
      specialist <- name
      child <- fixture[[specialist]]
      tool_name <- paste0("ask_", specialist)
      handle <- fixture$lead$retain_agent(child, UsageLimits(max_requests = 8))
      fixture$lead$register_tool(ellmer::tool(
        coro::async(function(task = NULL) {
          result <- coro::await(fixture$lead$continue_agent_async(
            handle,
            "Look into it",
            UsageLimits(max_requests = 8),
            queue = TRUE
          ))
          fixture$returned[[specialist]] <- run_clock() - fixture$log$origin
          paste(c(result$response, result$gathered), collapse = "\n")
        }),
        name = tool_name,
        description = tool_name,
        arguments = list(task = ellmer::type_string("Task", required = FALSE))
      ))
    })
  }
  fixture
}

# Seconds from the wrap-up request to the lead's answer request.
paced_lead_answer_wait <- function(fixture) {
  answers <- Filter(
    function(request) request$answer,
    fixture$log$requests_of("lead")
  )
  expect_length(answers, 1L)
  answers[[1]]$started - fixture$asked_at
}

test_that("a subagent still at its tools when the grace period ends hands back at once", {
  grace <- 1
  withr::local_options(deputy.wrap_up_grace = grace)
  fixture <- paced_wrap_up_fixture(specialists = "scout")

  result <- suppressWarnings(fixture$lead$run_sync("Compare them"))

  expect_identical(result$stop_reason, "wrap_up_requested")
  # The scout was cut off at the end of the grace period, without a request
  # of its own to answer, and handed back what it had gathered.
  scout_requests <- fixture$log$requests_of("scout")
  expect_length(scout_requests, 1L)
  scout <- fixture$scout$last_run()
  expect_match(scout$gathered %||% "", "Searching CAS", fixed = TRUE)
  expect_match(scout$gathered %||% "", "cas_search", fixed = TRUE)
  expect_no_match(scout$gathered %||% "", "LATE-PATENTS", fixed = TRUE)
  # The lead answered once the grace period from the request was over; a
  # second grace period would take it past the margin.
  waited <- paced_lead_answer_wait(fixture)
  expect_gte(waited, grace - 0.05)
  expect_lt(waited, 15)
  lead_requests <- fixture$log$requests_of("lead")
  expect_length(lead_requests, 2L)
})

test_that("a subagent already answering gets one more grace period, then hands back", {
  grace <- 1.5
  withr::local_options(deputy.wrap_up_grace = grace)
  fixture <- paced_wrap_up_fixture()

  result <- suppressWarnings(fixture$lead$run_sync("Compare them"))

  expect_identical(result$stop_reason, "wrap_up_requested")
  # The analyst's answer request started inside the grace period and ran
  # on to the end of the second; it was stopped there.
  analyst_requests <- fixture$log$requests_of("analyst")
  expect_length(analyst_requests, 2L)
  expect_true(analyst_requests[[2]]$answer)
  expect_lt(analyst_requests[[2]]$started, fixture$asked_at + grace)
  expect_true(analyst_requests[[2]]$cancelled)
  # Its answer was cut off, so it hands back what it gathered, as a
  # subagent stopped at its tools does.
  analyst <- fixture$analyst$last_run()
  expect_false(isTRUE(analyst$ending$wrapped_up))
  expect_match(analyst$gathered %||% "", "EVIDENCE-ALPHA", fixed = TRUE)
  # The scout was cut off at the first grace period without answering.
  expect_length(fixture$log$requests_of("scout"), 1L)
  expect_match(
    fixture$scout$last_run()$gathered %||% "",
    "Searching CAS",
    fixed = TRUE
  )
  expect_lt(fixture$returned$scout - fixture$asked_at, 15)
  # Both were back, and the lead asked for its answer, two grace periods
  # after the request: not three.
  waited <- paced_lead_answer_wait(fixture)
  expect_gte(waited, 2 * grace - 0.05)
  expect_lt(waited, 15)
  expect_length(fixture$log$requests_of("lead"), 2L)
})

test_that("a subagent that answers within its second grace period is waited for", {
  grace <- 4
  withr::local_options(deputy.wrap_up_grace = grace)
  # The analyst starts its answer at once, and it takes longer than the first
  # grace period but less than the second.
  fixture <- paced_wrap_up_fixture(
    answer = 4.2,
    specialists = "analyst",
    ask_when = "fetch_page"
  )

  result <- suppressWarnings(fixture$lead$run_sync("Compare them"))

  expect_identical(result$stop_reason, "wrap_up_requested")
  analyst_requests <- fixture$log$requests_of("analyst")
  expect_length(analyst_requests, 2L)
  expect_false(analyst_requests[[2]]$cancelled)
  analyst <- fixture$analyst$last_run()
  expect_true(analyst$ending$wrapped_up)
  expect_match(analyst$response, "Analyst answer.", fixed = TRUE)
  expect_null(analyst$gathered)
  # The lead went on once the answer came, not at the end of the wait.
  waited <- paced_lead_answer_wait(fixture)
  expect_gt(waited, grace)
  expect_lt(waited, 2 * grace)
  expect_length(fixture$log$requests_of("lead"), 2L)
})

test_that("call_bound schedules one grace for non-answering and two for answering subagents", {
  withr::local_options(deputy.wrap_up_grace = 60)
  clock <- new.env(parent = emptyenv())
  clock$now <- 1000
  scheduled <- list()
  stopped_ids <- character()

  lead <- Agent$new(create_mock_chat())
  child <- Agent$new(create_mock_chat())
  lead_private <- lead$.__enclos_env__$private

  make_state <- function() {
    state <- new.env(parent = emptyenv())
    state$finished <- FALSE
    state$wrap_up_signal <- new_wrap_up_signal()
    state$wrap_up_signal$fired <- TRUE
    state$wrap_up_signal$fired_at <- 1000
    state$wrap_up_pending <- wrap_up_request_status()
    bound <- call_bound(state)
    bound$calls <- list("1" = function(grace) NULL)
    state
  }

  local_mocked_bindings(
    run_clock = function() clock$now,
    call_bound_after = function(agent, state, delay, callback) {
      scheduled[[length(scheduled) + 1L]] <<- list(
        delay = delay,
        callback = callback
      )
      invisible(NULL)
    },
    interrupt_delegation = function(owner, id, reason, by = "caller") {
      stopped_ids <<- c(stopped_ids, id)
      owner$.__enclos_env__$private$active_subagents[[id]] <- NULL
      TRUE
    },
    abandon_admitted_calls = function(...) invisible(TRUE),
    subagent_answering = function(...) FALSE
  )

  # Non-answering subagent: one 60s wait, then zero-delay stop and drain.
  state <- make_state()
  lead_private$active_subagents <- list(del_1 = child)
  call_bound_start(lead, state)
  expect_length(scheduled, 1L)
  expect_equal(scheduled[[1L]]$delay, 60)

  clock$now <- 1060
  cb <- scheduled[[1L]]$callback
  scheduled <- list()
  cb()
  expect_identical(stopped_ids, "del_1")
  expect_length(scheduled, 1L)
  expect_equal(scheduled[[1L]]$delay, 0)

  cb <- scheduled[[1L]]$callback
  scheduled <- list()
  cb()
  expect_length(scheduled, 1L)
  expect_equal(scheduled[[1L]]$delay, 0)
  bound <- call_bound(state)
  bound$calls <- list()
  scheduled[[1L]]$callback()
  expect_identical(bound$phase, "done")

  # Answering subagent: kept until cutoff + grace (120s from asked_at).
  clock$now <- 1000
  scheduled <- list()
  stopped_ids <- character()
  state2 <- make_state()
  lead_private$active_subagents <- list(del_2 = child)
  local_mocked_bindings(
    subagent_answering = function(c, before = Inf) {
      identical(c, child) && isTRUE(before >= 1060)
    }
  )

  call_bound_start(lead, state2)
  expect_equal(scheduled[[1L]]$delay, 60)

  clock$now <- 1060
  cb <- scheduled[[1L]]$callback
  scheduled <- list()
  cb()
  expect_length(stopped_ids, 0L)
  expect_equal(scheduled[[1L]]$delay, 0)

  cb <- scheduled[[1L]]$callback
  scheduled <- list()
  cb()
  expect_length(stopped_ids, 0L)
  expect_equal(scheduled[[1L]]$delay, 0.05)

  clock$now <- 1119
  cb <- scheduled[[1L]]$callback
  scheduled <- list()
  cb()
  expect_length(stopped_ids, 0L)

  clock$now <- 1120
  cb <- scheduled[[1L]]$callback
  scheduled <- list()
  cb()
  expect_identical(stopped_ids, "del_2")
  expect_equal(scheduled[[1L]]$delay, 0.05)

  cb <- scheduled[[1L]]$callback
  scheduled <- list()
  cb()
  expect_equal(scheduled[[1L]]$delay, 0)
  bound2 <- call_bound(state2)
  bound2$calls <- list()
  scheduled[[1L]]$callback()
  expect_identical(bound2$phase, "done")
})
