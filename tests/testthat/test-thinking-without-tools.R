# ellmer sends no tools with an output type, and Claude refuses thinking it
# signed while it had them. Such a request goes without the thinking, which is
# back in the next one.

count_type <- function() {
  ellmer::type_object(count = ellmer::type_integer())
}

wire_agent <- function(model, ...) {
  Agent$new(
    model$chat(),
    tools = list(wire_tool(convert = FALSE)),
    permissions = permissions_full(),
    ...
  )
}

thinking_shown <- function(agent) {
  contents <- unlist(lapply(agent$get_turns(), function(turn) turn@contents))
  thinking <- Filter(
    function(content) inherits(content, "ellmer::ContentThinking"),
    contents
  )
  # Thinking that is still arriving has no signature yet.
  unlist(lapply(thinking, function(content) content@extra$signature))
}

test_that("Claude's thinking stays out of a structured result and its corrections", {
  model <- local_wire_model(
    "claude",
    list(
      wire_call("look"),
      "Done.",
      '{"count":0}',
      '{"count":1}',
      wire_call("look"),
      "Later."
    )
  )
  agent <- wire_agent(model)

  result <- agent$run_sync(
    "Go",
    type = count_type(),
    validate = function(x) if (x$count == 1L) TRUE else "count must equal 1",
    max_corrections = 1
  )
  shown <- thinking_shown(agent)
  agent$run_sync("And now?")

  expect_identical(result$structured_output, list(count = 1L))
  expect_identical(result$usage$requests, 4L)
  expect_identical(shown, c("signed-1", "signed-2"))
  bodies <- model$bodies()
  expect_length(bodies, 6L)
  expect_reasoning_holds(bodies)
  expect_identical(
    lapply(bodies, wire_signed),
    list(
      character(),
      "signed-1",
      character(),
      character(),
      c("signed-1", "signed-2"),
      c("signed-1", "signed-2", "signed-5")
    )
  )
})

test_that("OpenAI's reasoning still goes with a structured result", {
  model <- local_wire_model(
    "openai",
    list(wire_call("look"), "Done.", '{"count":1}', "Later.")
  )
  agent <- wire_agent(model)

  agent$run_sync("Go", type = count_type())
  agent$run_sync("And now?")

  expect_identical(
    lapply(model$bodies(), wire_signed),
    list(
      character(),
      "signed-1",
      c("signed-1", "signed-2"),
      c("signed-1", "signed-2", "signed-3")
    )
  )
})

test_that("a stream with an output type leaves the thinking out too", {
  model <- local_wire_model("claude", list("Hi.", '{"count":1}', "Later."))
  agent <- wire_agent(model)
  agent$run_sync("Hello")

  during <- list()
  coro::loop(
    for (chunk in agent$stream(
      "Count",
      type = count_type(),
      stream = "content"
    )) {
      during <- c(during, list(thinking_shown(agent)))
    }
  )
  shown <- thinking_shown(agent)
  agent$run_sync("And now?")

  # A host reads the whole conversation while the request is under way.
  expect_identical(unique(during), list("signed-1"))
  expect_identical(shown, "signed-1")
  bodies <- model$bodies()
  expect_reasoning_holds(bodies)
  expect_identical(
    lapply(bodies, wire_signed),
    list(character(), character(), "signed-1")
  )
})

test_that("a dropped stream with an output type gives the thinking back", {
  model <- local_wire_model("claude", list("Hi.", '{"count":1}', "Later."))
  agent <- wire_agent(model)
  agent$run_sync("Hello")

  stream <- agent$stream("Count", type = count_type(), stream = "content")
  stream()
  agent$interrupt("abandoned")
  rm(stream)
  invisible(gc())
  agent$run_sync("And now?")

  bodies <- model$bodies()
  expect_reasoning_holds(bodies)
  expect_identical(wire_signed(bodies[[3]]), "signed-1")
})

test_that("a first request without tools leaves no thinking behind", {
  model <- local_wire_model("claude", list('{"count":1}', "Later."))
  agent <- wire_agent(model)

  agent$chat_structured("Count", type = count_type())
  agent$run_sync("And now?")

  bodies <- model$bodies()
  expect_length(bodies, 2L)
  expect_reasoning_holds(bodies)
  expect_identical(wire_signed(bodies[[2]]), character())
})

test_that("a conversation without tools keeps its thinking", {
  model <- local_wire_model("claude", list("Hi.", '{"count":1}', "Later."))
  agent <- Agent$new(model$chat())

  agent$run_sync("Hello")
  agent$chat_structured("Count", type = count_type())
  agent$run_sync("And now?")

  bodies <- model$bodies()
  expect_only_grows(bodies, requests = 3L)
  expect_identical(wire_signed(bodies[[3]]), c("signed-1", "signed-2"))
})

refused <- function(status) {
  list(
    status = status,
    headers = list("Content-Type" = "application/json"),
    body = '{"type":"error","error":{"type":"api_error","message":"No."}}'
  )
}

test_that("a structured request that fails gives the thinking back", {
  model <- local_wire_model(
    "claude",
    list(wire_call("look"), "Done.", refused(400L), "Later.")
  )
  agent <- wire_agent(model)

  expect_error(
    agent$run_sync("Go", type = count_type()),
    class = "httr2_http_400"
  )
  expect_identical(thinking_shown(agent), c("signed-1", "signed-2"))
  agent$run_sync("And now?")

  bodies <- model$bodies()
  expect_length(bodies, 4L)
  expect_reasoning_holds(bodies)
  expect_identical(wire_signed(bodies[[4]]), c("signed-1", "signed-2"))
})

test_that("Claude's thinking does not come back after a fallback to OpenAI", {
  withr::local_options(ellmer_max_tries = 1)
  claude <- local_wire_model("claude", list("Hi.", refused(503L)))
  openai <- local_wire_model("openai", list('{"count":1}'))
  agent <- wire_agent(claude, fallback_chats = list(openai$chat(NULL)))
  agent$run_sync("Hello")
  before <- thinking_shown(agent)

  coro::collect(agent$stream("Count", type = count_type(), stream = "content"))

  expect_identical(before, "signed-1")
  expect_length(openai$bodies(), 1L)
  expect_null(thinking_shown(agent))
})

test_that("each round of a stream a Stop hook sends on leaves the thinking out", {
  model <- local_wire_model(
    "claude",
    list("Hi.", '{"count":0}', '{"count":1}', "Later.")
  )
  agent <- wire_agent(model)
  agent$run_sync("Hello")
  rounds <- 0L
  agent$add_hook(HookMatcher(
    "Stop",
    function(...) {
      rounds <<- rounds + 1L
      if (rounds == 1L) HookResultStop("Count again.")
    },
    timeout = 0
  ))

  coro::collect(agent$stream("Count", type = count_type(), stream = "content"))
  agent$run_sync("And now?")

  bodies <- model$bodies()
  expect_length(bodies, 4L)
  expect_reasoning_holds(bodies)
  expect_identical(
    lapply(bodies, wire_signed),
    list(character(), character(), character(), "signed-1")
  )
})
