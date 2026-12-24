# Text a tool hook gives the model goes at the end of the conversation, after
# the round's tool results. What the model has already seen stays as it was.

context_hook <- function(event, text) {
  HookMatcher(
    event = event,
    timeout = 0,
    callback = function(tool_name, ...) {
      said <- if (is.function(text)) text(tool_name) else text
      if (event == "PreToolUse") {
        HookResultPreToolUse(permission = "allow", additional_context = said)
      } else {
        HookResultPostToolUse(additional_context = said)
      }
    }
  )
}

hook_context_of <- function(turns) {
  found <- list()
  for (turn in turns) {
    found <- c(
      found,
      Filter(
        function(content) is_run_instruction(content, "hook_context"),
        turn@contents
      )
    )
  }
  vapply(found, function(content) content@text, character(1))
}

labelled <- function(text) {
  paste0("Context from the application, not from the user:\n", text)
}

for (format in wire_formats) {
  for (event in c("PreToolUse", "PostToolUse")) {
    test_that(paste(format, event, "context follows the tool results"), {
      model <- local_wire_model(
        format,
        list(wire_call("look", n = 2L), "One.", wire_call("look"), "Two.")
      )
      agent <- Agent$new(model$chat(), tools = list(wire_tool()))
      agent$add_hook(context_hook(event, "Mind the gap."))

      first <- agent$run_sync("First question")
      second <- agent$run_sync("Second question")

      expect_identical(trimws(first$response), "One.")
      expect_identical(trimws(second$response), "Two.")
      expect_identical(first$usage$requests, 2L)
      bodies <- model$bodies()
      expect_only_grows(bodies, requests = 4L)
      # After both results, said once however often the hook said it.
      last <- utils::tail(wire_parts(bodies[[2]])$items, 3L)
      expect_match(last[[1]], "small result", fixed = TRUE)
      expect_match(last[[2]], "small result", fixed = TRUE)
      expect_match(last[[3]], "Mind the gap.", fixed = TRUE)
      expect_identical(
        wire_user_text(bodies[[4]]),
        c("First question", labelled("Mind the gap."), "Second question")
      )
      expect_identical(agent$get_system_prompt(), "Base prompt.")
    })
  }
}

test_that("new hook context is sent each round, and the same text once", {
  model <- local_wire_model(
    "claude",
    list(wire_call("look"), wire_call("other"), wire_call("look"), "Done.")
  )
  agent <- Agent$new(
    model$chat(),
    tools = list(wire_tool(), wire_tool("other"))
  )
  agent$add_hook(context_hook("PostToolUse", function(tool_name) {
    paste("About", tool_name)
  }))

  agent$run_sync("Go")

  expect_only_grows(model$bodies(), requests = 4L)
  expect_identical(
    hook_context_of(agent$get_turns()),
    labelled(c("About look", "About other"))
  )
})

test_that("a hook that answers with a promise is waited for", {
  model <- local_wire_model("claude", list(wire_call("look"), "Done."))
  agent <- Agent$new(model$chat(), tools = list(wire_tool()))
  agent$add_hook(HookMatcher(
    event = "PostToolUse",
    callback = function(...) {
      later_value(HookResultPostToolUse(additional_context = "Slow note."))
    }
  ))

  agent$run_sync("Go")

  bodies <- model$bodies()
  expect_only_grows(bodies, requests = 2L)
  expect_identical(
    wire_user_text(bodies[[2]]),
    c("Go", labelled("Slow note."))
  )
})

test_that("streams and chat() go on over hook context without a seam", {
  replies <- list(wire_call("look"), "The answer.")
  hooked <- function(model) {
    agent <- Agent$new(model$chat(), tools = list(wire_tool()))
    agent$add_hook(context_hook("PostToolUse", "Mind the gap."))
    agent
  }

  model <- local_wire_model("claude", replies)
  chunks <- collect_async_stream(
    hooked(model)$stream_async("Go", stream = "content")
  )
  shown <- vapply(chunks, function(x) class(x)[[1]], character(1))
  expect_identical(sum(shown == "ellmer::ContentToolRequest"), 1L)
  expect_identical(sum(shown == "ellmer::ContentToolResult"), 1L)
  # A host showing the stream shows no text the hook wrote.
  text <- Filter(function(x) inherits(x, "ellmer::ContentText"), chunks)
  text <- Filter(function(x) !inherits(x, "ellmer::ContentThinking"), text)
  expect_identical(
    trimws(paste(vapply(text, function(x) x@text, ""), collapse = "")),
    "The answer."
  )
  expect_only_grows(model$bodies(), requests = 2L)

  model <- local_wire_model("claude", replies)
  expect_identical(trimws(hooked(model)$chat("Go")), "The answer.")
  expect_only_grows(model$bodies(), requests = 2L)
})

test_that("context from a hook that stops the run goes with the next message", {
  model <- local_wire_model("claude", list(wire_call("look"), "Understood."))
  agent <- Agent$new(model$chat(), tools = list(wire_tool()))
  agent$add_hook(HookMatcher(
    event = "PreToolUse",
    timeout = 0,
    callback = function(...) {
      HookResultPreToolUse(
        permission = "deny",
        reason = "Not today",
        continue = FALSE,
        additional_context = "Looking is closed until Monday."
      )
    }
  ))
  stopped <- agent$run_sync("Go")
  expect_identical(stopped$stop_reason, "hook_requested_stop")
  expect_length(model$bodies(), 1L)

  # It is saved with the conversation, and sent once.
  path <- withr::local_tempfile(fileext = ".rds")
  suppressMessages(agent$save_session(path))
  restored <- Agent$new(model$chat(), tools = list(wire_tool()))
  suppressMessages(restored$load_session(path))
  restored$run_sync("What now?")
  restored$run_sync("And then?")

  bodies <- model$bodies()
  expect_only_grows(bodies, requests = 3L)
  expect_identical(
    wire_user_text(bodies[[3]]),
    c(
      "Go",
      labelled("Looking is closed until Monday."),
      "What now?",
      "And then?"
    )
  )
})

test_that("waiting hook context leaves with the conversation it was about", {
  model <- local_wire_model("claude", list(wire_call("look"), "Hello."))
  agent <- Agent$new(model$chat(), tools = list(wire_tool()))
  agent$add_hook(HookMatcher(
    event = "PostToolUse",
    timeout = 0,
    callback = function(...) {
      HookResultPostToolUse(continue = FALSE, additional_context = "Old news.")
    }
  ))
  agent$run_sync("Go")

  agent$set_turns(list())
  agent$run_sync("New conversation")

  expect_identical(wire_user_text(model$bodies()[[2]]), "New conversation")
})

test_that("a request limit counts and stops the same with hook context", {
  replies <- list(wire_call("look"), wire_call("look"), "Partial answer.")
  model <- local_wire_model("claude", replies)
  agent <- Agent$new(model$chat(), tools = list(wire_tool()))
  agent$add_hook(context_hook("PostToolUse", "Mind the gap."))
  limits <- UsageLimits(max_requests = 1, on_exceed = "stop")
  result <- agent$run_sync("Go", usage_limits = limits)
  expect_identical(result$stop_reason, "request_limit")
  expect_identical(result$usage$requests, 1L)
  expect_length(model$bodies(), 1L)
  # Not lost: the results are kept and the context waits for the next message.
  agent$run_sync("Go on", usage_limits = limits)
  expect_identical(
    wire_user_text(model$bodies()[[2]]),
    c("Go", labelled("Mind the gap."), "Go on")
  )

  # The answer request of a wrap-up carries it too.
  model <- local_wire_model("claude", list(wire_call("look"), "Partial."))
  agent <- Agent$new(model$chat(), tools = list(wire_tool()))
  agent$add_hook(context_hook("PostToolUse", "Mind the gap."))
  result <- agent$run_sync(
    "Go",
    usage_limits = UsageLimits(max_requests = 1, on_exceed = "wrap_up")
  )
  expect_true(result$ending$wrapped_up)
  text <- wire_user_text(model$bodies()[[2]])
  expect_identical(text[1:2], c("Go", labelled("Mind the gap.")))
  expect_match(text[[3]], "Answer now", fixed = TRUE)
})

test_that("hook context the model can no longer read is said again", {
  model <- local_wire_model(
    "claude",
    list(wire_call("look"), "One.", wire_call("look"), "Two.")
  )
  agent <- Agent$new(model$chat(), tools = list(wire_tool()))
  agent$add_hook(context_hook("PostToolUse", "Mind the gap."))
  agent$run_sync("First")
  agent$compact(keep_last = 0L, summary = "They looked.")
  agent$run_sync("Second")

  text <- wire_user_text(utils::tail(model$bodies(), 1L)[[1]])
  expect_match(text[[1]], "They looked.", fixed = TRUE)
  expect_identical(text[-1L], c("First", "Second", labelled("Mind the gap.")))
})

test_that("compaction inside a run keeps the question ahead of hook context", {
  model <- local_wire_model(
    "openai",
    list("Zero.", wire_call("look"), wire_call("look", q = "b"), "Done.")
  )
  agent <- Agent$new(
    model$chat(),
    tools = list(wire_tool(value = strrep("word ", 3000))),
    context_policy = ContextPolicy(
      max_tokens = 3000,
      max_tokens_in_run = 3000
    )
  )
  agent$add_hook(context_hook("PostToolUse", "Mind the gap."))
  compactions <- 0L
  agent$add_hook(HookMatcher(
    event = "PreCompact",
    timeout = 0,
    callback = function(...) {
      compactions <<- compactions + 1L
      HookResultPreCompact(summary = "SUMMARY")
    }
  ))
  agent$run_sync("Earlier question")
  result <- agent$run_sync("The question")

  expect_identical(trimws(result$response), "Done.")
  expect_gt(compactions, 0L)
  last <- utils::tail(model$bodies(), 1L)[[1]]
  text <- wire_user_text(last)
  expect_match(text[[1]], "SUMMARY", fixed = TRUE)
  expect_identical(text[-1L], c("The question", labelled("Mind the gap.")))
})

test_that("a lead's hook context reaches the subagent whose call it is about", {
  lead_model <- local_wire_model(
    "claude",
    list(wire_call("ask_kid", task = "Look around"), "Lead done.")
  )
  kid_model <- local_wire_model("claude", list(wire_call("look"), "Kid done."))
  lead <- Agent$new(lead_model$chat(), permissions = permissions_full())
  kid <- Agent$new(
    kid_model$chat(),
    tools = list(wire_tool()),
    permissions = permissions_full()
  )
  handle <- lead$retain_agent(kid, usage_limits = UsageLimits(max_requests = 5))
  lead$register_tool(delegation_tool(
    lead,
    handle,
    name = "ask_kid",
    description = "Ask the kid",
    usage_limits = UsageLimits(max_requests = 5)
  ))
  lead$add_hook(HookMatcher(
    event = "PostToolUse",
    pattern = "^look$",
    timeout = 0,
    callback = function(...) {
      HookResultPostToolUse(additional_context = "Mind the gap.")
    }
  ))

  result <- lead$run_sync("Go")

  expect_identical(trimws(result$response), "Lead done.")
  expect_only_grows(kid_model$bodies(), requests = 2L)
  expect_identical(
    wire_user_text(kid_model$bodies()[[2]]),
    c("Look around", labelled("Mind the gap."))
  )
  expect_only_grows(lead_model$bodies(), requests = 2L)
  expect_identical(wire_user_text(lead_model$bodies()[[2]]), "Go")
})

test_that("hook context said before an approval pause goes on with it", {
  model <- local_wire_model(
    "claude",
    list(wire_call("look", n = 2L), "Approved and done.")
  )
  dir <- withr::local_tempdir()
  Sys.chmod(dir, "0700")
  calls <- 0L
  approving <- function() {
    Agent$new(
      model$chat(),
      tools = list(wire_tool(convert = FALSE)),
      permissions = Permissions(can_use_tool = function(...) {
        calls <<- calls + 1L
        if (calls == 1L) {
          PermissionResultAllow()
        } else {
          PermissionResultPending("ask")
        }
      }),
      approval_dir = dir,
      session_id = "session",
      agent_id = "agent",
      working_dir = dir
    )
  }
  agent <- approving()
  agent$add_hook(context_hook("PostToolUse", "Mind the gap."))
  agent$run_sync("Go")
  path <- agent$pending_approval()$source$path

  # Another Agent resumes it; its own hooks say nothing.
  result <- approving()$resume_approval(path, "approve")

  expect_identical(trimws(result$response), "Approved and done.")
  bodies <- model$bodies()
  expect_only_grows(bodies, requests = 2L)
  expect_identical(
    wire_user_text(bodies[[2]])[1:2],
    c("Go", labelled("Mind the gap."))
  )
})

test_that("the run after a hook stopped one answers", {
  withr::local_options(warn = -1)
  stop_with_text <- list(
    PreToolUse = function(...) {
      HookResultPreToolUse(continue = FALSE, additional_context = "In euros.")
    },
    PostToolUse = function(...) {
      HookResultPostToolUse(continue = FALSE, additional_context = "In euros.")
    }
  )
  for (event in names(stop_with_text)) {
    model <- local_wire_model("claude", list(wire_call("look"), "Two."))
    # With an `approval_dir`, a stopped round's result is not kept.
    dir <- withr::local_tempdir()
    Sys.chmod(dir, "700")
    agent <- Agent$new(
      model$chat(),
      tools = list(ellmer::tool(
        function() "small result",
        name = "look",
        description = "Look",
        convert = FALSE
      )),
      permissions = permissions_full(),
      approval_dir = dir
    )
    agent$add_hook(HookMatcher(event, callback = stop_with_text[[event]]))
    first <- agent$run_sync("First")
    second <- agent$run_sync("Second")

    expect_identical(first$stop_reason, "hook_requested_stop")
    expect_identical(trimws(second$response), "Two.")
    bodies <- model$bodies()
    expect_length(bodies, 2L)
    expect_length(grep("In euros.", wire_user_text(bodies[[2]])), 1L)
  }
})
