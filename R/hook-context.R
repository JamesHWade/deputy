# Text a PreToolUse or PostToolUse hook gives the model (`additional_context`).
#
# The system prompt and the turns already sent stay as they are, so this text
# goes at the end of the conversation: after the round's tool results, as a
# user message of its own that a host can tell from the person's by its class
# (ContentRunInstruction). ellmer sends a round's results without a public way
# to add to them, so the run ends that stream before its request, keeps the
# results, and goes on in a new one that starts with the text
# (request_start_async(), governed_run_stream()).
#
# Text waits in the Agent's `.hook_context` until a request has carried it. A
# run that stops first leaves it for the next message, whichever that is: the
# answer request of a wrap-up, the next run or an approval's continuation.

hook_context_instruction <- function(text) {
  run_instruction(
    paste0("Context from the application, not from the user:\n", text),
    "hook_context"
  )
}

# Whether the model can still read `instruction` in `turns`. Text that
# compaction removed is not there, so a hook that returns it again is heard
# again.
hook_context_sent <- function(instruction, turns) {
  for (turn in turns) {
    for (content in turn@contents) {
      if (
        is_run_instruction(content, "hook_context") &&
          identical(content@text, instruction@text)
      ) {
        return(TRUE)
      }
    }
  }
  FALSE
}

# Keeps a hook's text for the next request, which leaves out what the model can
# already read. So a hook that returns the same text for every call is heard
# once.
add_hook_context <- function(agent, text) {
  if (is.null(text) || !nzchar(trimws(text))) {
    return(invisible(NULL))
  }
  private <- agent$.__enclos_env__$private
  waiting <- union(private$.hook_context, text)
  private$.hook_context <- waiting
  invisible(NULL)
}

# Drops the text the conversation now holds.
settle_hook_context <- function(agent) {
  private <- agent$.__enclos_env__$private
  if (!length(private$.hook_context)) {
    return(invisible(NULL))
  }
  turns <- private$.chat$get_turns()
  sent <- vapply(
    private$.hook_context,
    function(text) hook_context_sent(hook_context_instruction(text), turns),
    logical(1)
  )
  private$.hook_context <- private$.hook_context[!sent]
  invisible(NULL)
}

# The waiting text as message contents, for the request about to be made.
waiting_hook_context <- function(agent) {
  settle_hook_context(agent)
  lapply(
    agent$.__enclos_env__$private$.hook_context,
    hook_context_instruction
  )
}

# Stops ellmer's stream before it sends a round's results alone, for the run
# to send the waiting text after them. A run that may not make the request
# stops here as it would have.
hand_over_hook_context <- function(agent, pending) {
  check_model_request(agent, pending)
  state <- agent$.__enclos_env__$private$current_run_state
  state$hook_context_due <- TRUE
  cli_abort(
    "The run goes on with context from a hook",
    class = c("deputy_hook_context_due", "deputy_error")
  )
}

# Whether the stream that just failed was stopped for hook context. Asked
# once; the request it leads to has already been prepared.
take_hook_context_due <- function(state) {
  due <- isTRUE(state$hook_context_due)
  state$hook_context_due <- FALSE
  state$hook_context_prepared <- due
  due
}
