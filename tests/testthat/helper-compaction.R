runtime_compaction_chat <- function(server, model = "gpt-4o-mini", ...) {
  chat <- runtime_chat(server, model, ...)
  rlang::env_binding_unlock(chat, "token_count")
  chat$token_count <- function(...) 1000
  fixture <- jsonlite::fromJSON(
    test_path("fixtures", "compaction", "evidence-review.json"),
    simplifyVector = FALSE
  )
  chat$set_turns(lapply(fixture$turns, function(turn) {
    if (identical(turn$role, "user")) {
      ellmer::UserTurn(contents = list(ellmer::ContentText(turn$text)))
    } else {
      ellmer::AssistantTurn(contents = list(ellmer::ContentText(turn$text)))
    }
  }))
  chat
}

# The message that holds the summary in the model's context, or NULL before
# any compaction: its summary part as the model reads it, and what follows it.
compaction_message <- function(agent) {
  first <- utils::head(agent$get_context_turns(), 1L)
  if (!length(first) || !is_compaction_head(first[[1L]])) {
    return(NULL)
  }
  contents <- first[[1L]]@contents
  list(summary = contents[[1L]]@text, request = contents[-1L])
}

# Whether a request body asks for a compaction summary, in either form.
asks_for_summary <- function(body) {
  last <- utils::tail(body$messages %||% body$input, 1L)
  grepl(
    "a summary that (you write now )?will replace",
    jsonlite::toJSON(last, auto_unbox = TRUE)
  )
}

# `n` questions and their answers.
compaction_exchanges <- function(n) {
  unlist(
    lapply(seq_len(n), function(i) {
      list(
        create_mock_user_turn(paste0("Q", i)),
        create_mock_assistant_turn(paste0("A", i))
      )
    }),
    recursive = FALSE
  )
}

compaction_hook_log <- function(agent) {
  seen <- new.env(parent = emptyenv())
  seen$events <- character()
  seen$run_ids <- character()
  for (event in c(
    "SessionStart",
    "UserPromptSubmit",
    "PreCompact",
    "PostCompact",
    "Stop",
    "SessionEnd"
  )) {
    agent$add_hook(HookMatcher(
      event = event,
      timeout = 0,
      callback = local({
        name <- event
        function(context, ...) {
          seen$events <- c(seen$events, name)
          seen$run_ids <- c(seen$run_ids, context$run_id)
          NULL
        }
      })
    ))
  }
  seen
}

# Isolate process-wide ellmer probe observations within one test.
local_ellmer_observations <- function(env = parent.frame()) {
  saved <- as.list(ellmer_observations, all.names = TRUE)
  rm(
    list = ls(ellmer_observations, all.names = TRUE),
    envir = ellmer_observations
  )
  withr::defer(
    {
      rm(
        list = ls(ellmer_observations, all.names = TRUE),
        envir = ellmer_observations
      )
      list2env(saved, envir = ellmer_observations)
    },
    envir = env
  )
}
