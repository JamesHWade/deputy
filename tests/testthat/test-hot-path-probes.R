# Per-request usage, token-count and tool-context probes avoid repeated
# failing calls without changing what callers observe.

probe_chat <- function(provider = NULL) {
  if (is.null(provider)) {
    return(ellmer::chat_openai_compatible(
      base_url = "http://127.0.0.1:9",
      credentials = function() "fixture",
      model = "fixture-model",
      echo = "none"
    ))
  }
  ellmer::Chat$new(provider = provider, model = "fixture-model")
}

probe_user <- function(text = "hi") {
  ellmer::UserTurn(list(ellmer::ContentText(text)))
}

probe_assistant <- function(input = 10, output = 5, cost = 0.01) {
  ellmer::AssistantTurn(
    list(ellmer::ContentText("ok")),
    tokens = c(input, output, 0),
    cost = cost
  )
}

probe_tool_result_turn <- function() {
  request <- ellmer::ContentToolRequest(id = "call_1", name = "t")
  ellmer::UserTurn(list(ellmer::ContentToolResult("done", request = request)))
}

uncached_usage_summary <- function(chat) {
  provider_usage_summary_for(chat, chat$get_turns(), FALSE)
}

# ellmer 0.5.0's get_tokens() fails on a history with a tool result that has
# no following response; later releases fixed it. Tests of how that failure is
# observed and avoided only apply where it still happens.
skip_unless_unpaired_token_table_fails <- function() {
  chat <- probe_chat()
  chat$set_turns(list(
    probe_user(),
    probe_assistant(10, 5, 0.01),
    probe_tool_result_turn()
  ))
  fails <- inherits(try(chat$get_tokens(), silent = TRUE), "try-error")
  testthat::skip_if_not(
    fails,
    "This ellmer builds a token table for an unpaired tool result."
  )
}

test_that("usage summaries are reused only while the turn list is unchanged", {
  chat <- probe_chat()
  chat$set_turns(list(probe_user(), probe_assistant(10, 5, 0.01)))
  computed <- 0L
  real <- provider_usage_summary_for
  local_mocked_bindings(
    provider_usage_summary_for = function(...) {
      computed <<- computed + 1L
      real(...)
    }
  )

  first <- provider_usage_summary(chat)
  second <- provider_usage_summary(chat)
  expect_identical(second, first)
  expect_identical(computed, 1L)
  expect_identical(first$requests, 1L)
  expect_equal(first$input, 10)

  # Appending a turn changes the length.
  chat$set_turns(c(
    chat$get_turns(),
    list(probe_user("again"), probe_assistant(20, 7, 0.02))
  ))
  appended <- provider_usage_summary(chat)
  expect_identical(computed, 2L)
  expect_identical(appended$requests, 2L)
  expect_equal(appended$input, 30)
  expect_equal(appended$total, 0.03)

  # Replacing the last turn keeps the length but changes its identity.
  turns <- chat$get_turns()
  turns[[4L]] <- probe_assistant(40, 7, 0.02)
  chat$set_turns(turns)
  replaced <- provider_usage_summary(chat)
  expect_identical(computed, 3L)
  expect_equal(replaced$input, 50)

  # Replacing an earlier turn is detected as well.
  turns <- chat$get_turns()
  turns[[2L]] <- probe_assistant(1, 5, NA_real_)
  chat$set_turns(turns)
  earlier <- provider_usage_summary(chat)
  expect_identical(computed, 4L)
  expect_equal(earlier$input, 41)
  expect_false(earlier$complete)

  expect_identical(provider_usage_summary(chat), earlier)
  expect_identical(computed, 4L)
  expect_identical(earlier, uncached_usage_summary(chat))
})

# A conversation whose tool failed inside a promise chain under Shiny: Shiny
# keeps the call stacks of the chain on the error (`deep.stack.trace`), and a
# call there can hold the chat itself as an argument. The failed result sits
# in the chat's turns.
cyclic_usage_chat <- function() {
  chat <- probe_chat()
  error <- simpleError("HTTP 500 Internal Server Error.")
  attr(error, "deep.stack.trace") <- list(list(
    as.call(list(as.name("finish_run"), chat))
  ))
  request <- ellmer::ContentToolRequest(id = "call_1", name = "web_search")
  failed <- ellmer::ContentToolResult(error = error, request = request)
  chat$set_turns(list(
    probe_user(),
    probe_assistant(10, 5, 0.01),
    ellmer::UserTurn(list(failed)),
    probe_assistant(3, 2, 0.01)
  ))
  chat
}

# Whether R's check for a cycle before an assignment (R_cycle_detected() in
# R's duplicate.c, run by `@<-`, `$<-` and `attr<-` on a referenced value)
# would come back to a node it is already inside when it walks `x`. It walks
# attributes, lists, pairlists and calls, and stops at an environment's
# contents but not at its attributes. It keeps no record of where it has
# been, so such a loop never ends: the C stack overflows and the process dies.
assignment_walk_loops <- function(x) {
  inside <- new.env(parent = emptyenv())
  walk <- function(node) {
    address <- rlang::obj_address(node)
    if (!is.null(inside[[address]])) {
      return(TRUE)
    }
    inside[[address]] <- TRUE
    on.exit(rm(list = address, envir = inside))
    for (value in attributes(node)) {
      if (walk(value)) {
        return(TRUE)
      }
    }
    if (is.pairlist(node) || is.call(node)) {
      for (value in as.list(node)) {
        if (!is.symbol(value) && walk(value)) {
          return(TRUE)
        }
      }
    } else if (is.list(node)) {
      for (i in seq_along(node)) {
        if (walk(.subset2(node, i))) {
          return(TRUE)
        }
      }
    }
    FALSE
  }
  walk(x)
}

test_that("the usage cache does not loop R's assignment cycle check", {
  chat <- cyclic_usage_chat()
  provider_usage_summary(chat)

  expect_false(assignment_walk_loops(chat$get_turns()))
  # Still a cache.
  expected <- uncached_usage_summary(chat)
  computed <- 0L
  real <- provider_usage_summary_for
  local_mocked_bindings(
    provider_usage_summary_for = function(...) {
      computed <<- computed + 1L
      real(...)
    }
  )
  expect_identical(provider_usage_summary(chat), expected)
  expect_identical(computed, 0L)
})

test_that("a cached usage summary does not crash the next assignment", {
  skip_on_cran()
  root <- normalizePath(test_path("..", ".."), mustWork = FALSE)
  dev <- !testthat::is_checking() &&
    file.exists(file.path(root, "DESCRIPTION"))
  outcome <- callr::r(
    child_function(
      function(root, dev, helpers) {
        if (dev) {
          pkgload::load_all(root, quiet = TRUE, helpers = FALSE)
        } else {
          library(deputy)
        }
        env <- environment()
        for (name in names(helpers)) {
          fn <- helpers[[name]]
          environment(fn) <- env
          assign(name, fn, envir = env)
        }
        chat <- cyclic_usage_chat()
        deputy:::provider_usage_summary(chat)
        # What ellmer does as it builds the next request (turn_contents_expand())
        # and deputy as it ends a run: a property set to a value holding the
        # failed result.
        turn <- probe_user()
        turn@contents <- chat$get_turns()[[3L]]@contents
        "survived"
      },
      globalenv()
    ),
    args = list(
      root = root,
      dev = dev,
      helpers = lapply(
        list(
          cyclic_usage_chat = cyclic_usage_chat,
          probe_chat = probe_chat,
          probe_user = probe_user,
          probe_assistant = probe_assistant
        ),
        child_function
      )
    ),
    error = "error"
  )
  expect_identical(outcome, "survived")
})

test_that("usage summaries are not cached for replaced token methods", {
  chat <- probe_chat()
  chat$set_turns(list(probe_user(), probe_assistant()))
  reported <- 1
  rlang::env_binding_unlock(chat, "get_tokens")
  chat$get_tokens <- function() {
    data.frame(input = reported, output = 0, cached_input = 0, cost = 0)
  }

  expect_equal(provider_usage_summary(chat)$input, 1)
  reported <- 7
  expect_equal(provider_usage_summary(chat)$input, 7)
  expect_null(attr(chat, "deputy_usage_summary", exact = TRUE))
})

test_that("unpaired token tables use the same fallback once observed", {
  local_ellmer_observations()
  skip_unless_unpaired_token_table_fails()
  shapes <- list(
    list(probe_user(), probe_assistant(10, 5, 0.01), probe_tool_result_turn()),
    list(
      probe_user(),
      probe_assistant(10, 5, 0.01),
      probe_tool_result_turn(),
      probe_assistant(3, 2, NA_real_),
      probe_tool_result_turn()
    )
  )
  expected <- lapply(shapes, function(turns) {
    chat <- probe_chat()
    chat$set_turns(turns)
    expect_error(chat$get_tokens())
    uncached_usage_summary(chat)
  })
  expect_null(ellmer_observations$token_table)

  for (index in seq_along(shapes)) {
    chat <- probe_chat()
    chat$set_turns(shapes[[index]])
    expect_identical(provider_usage_summary(chat), expected[[index]])
  }
  expect_true(ellmer_observations$token_table$unpaired_fails)
  expect_true(ellmer_token_table_fails(shapes[[2L]]))

  # With the observation in place, get_tokens() is no longer called for an
  # unpaired history (so no failure is observed), and the result is unchanged.
  observed <- 0L
  real_observe <- ellmer_token_table_observe
  local_mocked_bindings(
    ellmer_token_table_observe = function(...) {
      observed <<- observed + 1L
      real_observe(...)
    }
  )
  chat <- probe_chat()
  chat$set_turns(shapes[[2L]])
  expect_identical(provider_usage_summary(chat), expected[[2L]])
  expect_identical(observed, 0L)

  # Paired histories are still read from ellmer's own table.
  paired <- probe_chat()
  paired$set_turns(list(probe_user(), probe_assistant(10, 5, 0.01)))
  expect_false(ellmer_token_table_fails(paired$get_turns()))
  expect_identical(
    provider_usage_summary(paired),
    uncached_usage_summary(paired)
  )
})

test_that("an observation is ignored for a different get_tokens method", {
  local_ellmer_observations()
  turns <- list(probe_user(), probe_assistant(), probe_tool_result_turn())
  ellmer_observations$token_table <- list(
    unpaired_fails = TRUE,
    body = quote(stop("another ellmer"))
  )
  expect_false(ellmer_token_table_fails(turns))
})

test_that("providers that cannot count tokens are probed once", {
  local_ellmer_observations()
  provider <- create_mock_provider()
  chat <- probe_chat(provider)
  chat$set_turns(list(probe_user(), probe_assistant()))
  agent <- Agent$new(chat = chat)
  count <- function() {
    agent$.__enclos_env__$private$context_token_count(list("hello"))
  }
  failures <- 0L
  real_observe <- ellmer_token_count_observe
  local_mocked_bindings(
    ellmer_token_count_observe = function(...) {
      failures <<- failures + 1L
      real_observe(...)
    }
  )

  expect_null(count())
  expect_identical(failures, 1L)
  expect_true(
    ellmer_token_count_unsupported(agent$.__enclos_env__$private$.chat)
  )
  expect_null(count())
  expect_null(count())
  expect_identical(failures, 1L)

  # Other provider classes are still asked.
  counting <- ellmer::chat_openai(
    base_url = "http://127.0.0.1:9",
    credentials = function() "fixture",
    model = "fixture-model",
    echo = "none"
  )
  expect_false(ellmer_token_count_unsupported(counting))

  # Replacement token counters are always called, whatever their provider.
  replaced <- probe_chat(provider)
  rlang::env_binding_unlock(replaced, "token_count")
  replaced$token_count <- function(...) 42
  expect_false(ellmer_token_count_unsupported(replaced))
  expect_identical(chat_token_count(replaced, list("hello")), 42)
})

test_that("token-count observations expire when namespaces change", {
  local_ellmer_observations()
  chat <- probe_chat(create_mock_provider())
  expect_null(chat_token_count(chat, list("hello")))
  expect_true(ellmer_token_count_unsupported(chat))

  observed <- ellmer_observations$token_count
  observed$namespaces <- c(observed$namespaces, "deputy.not.loaded")
  ellmer_observations$token_count <- observed
  expect_false(ellmer_token_count_unsupported(chat))
})

test_that("other token-count failures are not recorded as unsupported", {
  local_ellmer_observations()
  skip_unless_unpaired_token_table_fails()
  chat <- probe_chat()
  chat$set_turns(list(
    probe_user(),
    probe_assistant(),
    probe_tool_result_turn()
  ))
  expect_null(chat_token_count(chat, list("hello")))
  expect_null(ellmer_observations$token_count)
  expect_true(ellmer_observations$token_table$unpaired_fails)
  expect_false(ellmer_token_count_unsupported(chat))
})

test_that("nested R session context is read only inside Deputy's extent", {
  expect_null(r_session_tool_context())

  request <- ellmer::ContentToolRequest(id = "inner", name = "t")
  context <- structure(
    list(
      request = request,
      turns = list(),
      deputy_r_session_nested = TRUE,
      parent_tool_call_id = "parent",
      r_session_execution_id = "execution",
      r_session_generation = "generation"
    ),
    class = "ellmer_tool_context"
  )
  nested <- with_r_session_tool_context(context, r_session_tool_context())
  expect_identical(
    nested,
    list(
      parent_tool_call_id = "parent",
      execution_id = "execution",
      generation = "generation"
    )
  )
  expect_identical(r_session_nested_contexts$depth, 0L)

  # An ordinary tool context inside the extent is not a nested request.
  inner <- with_r_session_tool_context(
    context,
    ellmer::with_tool_context(
      list(request = request, turns = list()),
      r_session_tool_context()
    )
  )
  expect_null(inner)

  expect_error(
    with_r_session_tool_context(context, stop("boom")),
    "boom"
  )
  expect_identical(r_session_nested_contexts$depth, 0L)
  expect_null(r_session_tool_context())
})
