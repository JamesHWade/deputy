# Text Deputy itself adds to a conversation as a user message. The model reads
# it as any other text; hosts can tell it from what a person typed by its
# class instead of by its words.

run_instruction_kinds <- c(
  "wrap_up",
  "background_tasks",
  "full_results",
  "shortened_results",
  "compaction_summary",
  "approval_continuation",
  "stop_hook",
  "hook_context",
  "structured_correction",
  "structured_extraction"
)

#' Text Deputy adds to a conversation that nobody typed
#'
#' @description
#' Some user messages in an agent's conversation are written by Deputy, not
#' by a person: the instruction to answer now when a run wraps up, a Stop
#' hook's request to go on, and the like. Deputy sends them as
#' `ContentRunInstruction` values. The class extends
#' [ellmer::ContentText], so every provider sends exactly the same text to
#' the model as for plain text, and recorded conversations replay it. A host
#' that shows a conversation can use the class to leave these messages out
#' of the person's own, or show them differently.
#'
#' @param text The text the model reads.
#' @param kind What the instruction is for. Deputy uses:
#'   * `"wrap_up"`: the instruction to answer now, after a limit or
#'     `Agent$request_wrap_up()`.
#'   * `"background_tasks"`: the results of [background_tools()] tasks the
#'     model had not read when it answered, or when a run wraps up.
#'   * `"full_results"`: the text of a large tool result the model had been
#'     given in part, for that answer. It is the tool's output.
#'   * `"shortened_results"`: which large tool results were shortened for
#'     that answer.
#'   * `"compaction_summary"`: the summary that stands for the turns
#'     compaction removed, before the user's latest message from them.
#'   * `"approval_continuation"`: the message that goes on after
#'     `Agent$resume_approval()`.
#'   * `"stop_hook"`: the message of a [HookResultStop()] that sends a run on.
#'   * `"hook_context"`: the `additional_context` of a [HookResultPreToolUse()]
#'     or [HookResultPostToolUse()], after the tool results it came with.
#'   * `"structured_correction"`: validation feedback asking for a corrected
#'     structured result.
#'   * `"structured_extraction"`: the request for a structured result at the
#'     end of a task.
#'
#'   Other non-empty strings are accepted, so conversations saved by a later
#'   version still load.
#' @return A `ContentRunInstruction` object.
#' @export
#' @examples
#' instruction <- ContentRunInstruction(
#'   "Tool calls are no longer run. Answer now.",
#'   kind = "wrap_up"
#' )
#' S7::S7_inherits(instruction, ellmer::ContentText)
#' instruction@kind
ContentRunInstruction <- S7::new_class(
  "ContentRunInstruction",
  parent = ellmer::ContentText,
  package = "deputy",
  properties = list(kind = S7::class_character),
  constructor = function(text = character(), kind = "wrap_up") {
    S7::new_object(ellmer::ContentText(text = text), kind = kind)
  },
  validator = function(self) {
    if (!is_nonempty_string(self@kind)) {
      "@kind must be one non-empty string"
    }
  }
)

# The instruction `text` as content of `kind`.
run_instruction <- function(text, kind) {
  ContentRunInstruction(text = text, kind = kind)
}

is_run_instruction <- function(x, kind = NULL) {
  S7::S7_inherits(x, ContentRunInstruction) &&
    (is.null(kind) || identical(x@kind, kind))
}

# Remove Deputy's own instructions from turns before shinychat displays them,
# dropping any turn that held nothing else.
strip_run_instructions <- function(turns) {
  out <- list()
  for (turn in turns) {
    if (!inherits(turn, "ellmer::Turn")) {
      out[[length(out) + 1L]] <- turn
      next
    }
    keep <- Filter(Negate(is_run_instruction), turn@contents)
    if (length(keep) == 0L) {
      next
    }
    if (length(keep) != length(turn@contents)) {
      turn@contents <- keep
    }
    out[[length(out) + 1L]] <- turn
  }
  out
}

shinychat_contents_generic <- S7::new_external_generic(
  "shinychat",
  "contents_shinychat",
  "content"
)

S7::method(shinychat_contents_generic, ContentRunInstruction) <- function(
  content
) {
  NULL
}

S7::method(
  shinychat_contents_generic,
  S7::new_S3_class("Agent")
) <- function(content) {
  turns <- strip_run_instructions(content$get_turns())
  tools <- content$get_tools()
  proxy <- structure(
    list(
      get_turns = function() turns,
      get_tools = function() tools
    ),
    class = c("Chat", "R6")
  )
  shinychat::contents_shinychat(proxy)
}
