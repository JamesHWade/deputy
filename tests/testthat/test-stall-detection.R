test_that("tool request signatures ignore object key order", {
  first <- tool_request_signature(
    "lookup",
    list(query = "R", options = list(limit = 10L, exact = TRUE))
  )
  reordered <- tool_request_signature(
    "lookup",
    list(options = list(exact = TRUE, limit = 10L), query = "R")
  )
  changed <- tool_request_signature(
    "lookup",
    list(query = "R", options = list(limit = 20L, exact = TRUE))
  )

  expect_identical(first, reordered)
  expect_false(identical(first, changed))
})

test_that("tool cycle signatures canonicalize structured results", {
  request <- tool_request_signature("job_status", list(id = "job-42"))
  first <- tool_cycle_signature(
    request,
    list(status = "running", progress = list(done = 2L, total = 3L)),
    NULL
  )
  reordered <- tool_cycle_signature(
    request,
    list(progress = list(total = 3L, done = 2L), status = "running"),
    NULL
  )
  changed <- tool_cycle_signature(
    request,
    list(status = "succeeded", progress = list(done = 3L, total = 3L)),
    NULL
  )

  expect_identical(first, reordered)
  expect_false(identical(first, changed))
})

test_that("near-identical responses cannot hide identical tool cycles", {
  chat <- create_mock_chat()
  agent <- Agent$new(
    chat = chat,
    permissions = permissions_full()
  )
  private <- agent$.__enclos_env__$private
  response_text <- paste0(
    "I will inspect the file now",
    c(".", "!", "...", "?", ";")
  )

  for (index in seq_along(response_text)) {
    chat$set_turns(list(create_mock_assistant_turn(response_text[[index]])))
    request <- create_mock_tool_request(
      id = paste0("repeat-", index),
      name = "run_r_code",
      arguments = list(code = "1 + 1")
    )
    expect_no_error(private$handle_tool_request(request))
    expect_no_error(private$handle_tool_result(ellmer::ContentToolResult(
      value = 2,
      request = request
    )))
  }

  expect_identical(private$stop_reason, "tool_loop")
})

test_that("different tool arguments reset loop detection", {
  agent <- Agent$new(
    chat = create_mock_chat(),
    permissions = permissions_full()
  )
  private <- agent$.__enclos_env__$private
  arguments <- list(1L, 1L, 2L, 1L, 1L)

  for (index in seq_along(arguments)) {
    request <- create_mock_tool_request(
      id = paste0("varied-", index),
      name = "run_r_code",
      arguments = list(code = paste("identity", arguments[[index]]))
    )
    expect_no_error(private$handle_tool_request(request))
    expect_no_error(private$handle_tool_result(ellmer::ContentToolResult(
      value = "ok",
      request = request
    )))
  }

  expect_identical(private$stop_reason, NULL)
})

test_that("changing tool results reset loop detection for polling", {
  agent <- Agent$new(
    chat = create_mock_chat(),
    permissions = permissions_full()
  )
  private <- agent$.__enclos_env__$private
  results <- c("queued", "running", "succeeded")

  for (index in seq_along(results)) {
    request <- create_mock_tool_request(
      id = paste0("poll-", index),
      name = "job_status",
      arguments = list(id = "job-42")
    )
    expect_no_error(private$handle_tool_request(request))
    expect_no_error(private$handle_tool_result(ellmer::ContentToolResult(
      value = results[[index]],
      request = request
    )))
  }

  expect_identical(private$stop_reason, NULL)
})

test_that("a run of identical results counts model requests, not calls", {
  calls <- function(signatures, requests) {
    loop <- NULL
    for (index in seq_along(signatures)) {
      loop <- advance_tool_loop(loop, signatures[[index]], requests[[index]])
    }
    loop$calls
  }
  expect_identical(calls(list("a", "a", "a"), list(1L, 2L, 3L)), 3L)
  expect_identical(calls(list("a", "a", "a"), list(1L, 1L, 2L)), 2L)
  expect_identical(calls(list("a", "b", "a"), list(1L, 2L, 3L)), 1L)
  expect_identical(calls(list("a", NULL, "a"), list(1L, 2L, 3L)), 1L)
  expect_identical(calls(list("a", "a"), list(NULL, NULL)), 2L)
})

test_that("the note follows what the model reads of a result", {
  text <- function(x) ellmer::ContentText(x)
  image <- ellmer::ContentImageRemote("https://example.com/a.png")
  expect_identical(append_tool_note(c("a", "b"), "note"), "a\nb\n\nnote")
  expect_identical(append_tool_note(NULL, "note"), "note")
  expect_identical(append_tool_note(3L, "note"), "3\n\nnote")
  expect_identical(
    append_tool_note(jsonlite::toJSON(list(a = 1)), "note"),
    "{\"a\":[1]}\n\nnote"
  )
  expect_identical(
    append_tool_note(list(text("a"), text("b"), image), "note"),
    list(text("a"), text("b\n\nnote"), image)
  )
  expect_identical(
    append_tool_note(image, "note"),
    list(image, text("note"))
  )
  # A value ellmer cannot send either is left for ellmer to report.
  expect_identical(append_tool_note(emptyenv(), "note"), emptyenv())

  noted <- append_tool_note(
    ellmer::ContentToolResult("a", extra = list(display = "shown")),
    "note"
  )
  expect_identical(noted@value, "a\n\nnote")
  expect_identical(noted@extra, list(display = "shown"))
  failed <- append_tool_note(
    ellmer::ContentToolResult(error = simpleError("broken")),
    "note"
  )
  expect_identical(conditionMessage(failed@error), "broken\n\nnote")
})

test_that("equivalent tool errors ignore trace and environment identity", {
  first <- simpleError(
    "No matching observations",
    call = quote(first_attempt())
  )
  first$owner <- new.env(parent = emptyenv())
  first$owner$secret <- "first private state"
  second <- simpleError(
    "No matching observations",
    call = quote(second_attempt())
  )
  second$owner <- new.env(parent = emptyenv())
  second$owner$secret <- "second private state"
  signature <- tool_cycle_signature("request", NULL, first)
  expect_identical(signature, tool_cycle_signature("request", NULL, second))
  expect_false(identical(
    signature,
    tool_cycle_signature("request", NULL, simpleError("Data unavailable"))
  ))
  expect_type(signature, "character")
})
