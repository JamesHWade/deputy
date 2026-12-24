# What the model works from after compaction: the unchanged system prompt and
# tools, one user message that holds the summary and the latest request from the
# removed part, and the most recent rounds as they were (ADR-0040).
#
# These functions read and build turns. `ConversationState` installs them.

# The first message of a compacted context. `request` is what the user last
# asked in the removed part, as the content objects they sent. `removed` is
# everything compaction has removed from the conversation and `kept` the turns
# that stay, to name the attached files the model can no longer open.
compaction_head <- function(
  summary,
  request = list(),
  removed = list(),
  kept = list()
) {
  files <- removed_file_lines(
    removed,
    kept = c(request, unlist(lapply(kept, turn_request), recursive = FALSE))
  )
  text <- paste0(
    "Context from the application, not from the user: this summary replaces ",
    "the earlier part of the conversation.\n\n",
    summary,
    "\n\nEnd of the summary.",
    if (length(files)) {
      paste0(
        "\n\nThe user attached these files in that part, and you can no ",
        "longer open them. If you need one, ask for it to be attached again.\n",
        paste(files, collapse = "\n"),
        "\n\n"
      )
    } else {
      " "
    },
    if (length(request)) {
      paste0(
        "The user's latest message from that part follows, exactly as they ",
        "sent it."
      )
    }
  )
  ellmer::UserTurn(
    contents = c(
      list(run_instruction(trimws(text, "right"), "compaction_summary")),
      request
    )
  )
}

is_compaction_head <- function(turn) {
  inherits(turn, "ellmer::UserTurn") &&
    length(turn@contents) > 0L &&
    is_run_instruction(turn@contents[[1L]], "compaction_summary")
}

# What a person sent in `turn`: its contents without tool results and without
# what Deputy wrote.
turn_request <- function(turn) {
  if (!inherits(turn, "ellmer::UserTurn")) {
    return(list())
  }
  Filter(
    function(content) {
      !inherits(content, "ellmer::ContentToolResult") &&
        !is_run_instruction(content)
    },
    turn@contents
  )
}

latest_request <- function(turns) {
  for (turn in rev(turns)) {
    request <- turn_request(turn)
    if (length(request)) {
      return(request)
    }
  }
  list()
}

# The turns that can come first in what is kept: replies of the model that no
# kept tool result needs an earlier call for. The first reply is not one of
# them, since nothing the model did would be removed.
compaction_cuts <- function(turns) {
  replies <- which(vapply(
    turns,
    inherits,
    logical(1),
    what = "ellmer::AssistantTurn"
  ))
  cuts <- replies[-1L]
  asked <- list()
  for (i in seq_along(turns)) {
    for (content in turns[[i]]@contents) {
      if (inherits(content, "ellmer::ContentToolRequest")) {
        asked[[paste0("id:", content@id)]] <- i
      } else if (inherits(content, "ellmer::ContentToolResult")) {
        # The latest call with this ID: some providers use an ID again.
        call <- asked[[paste0("id:", content@request@id)]]
        if (!is.null(call)) {
          cuts <- cuts[cuts <= call | cuts > i]
        }
      }
    }
  }
  cuts
}

# The first turn to keep so that the last `keep_last` turns stay, or NULL when
# there is nothing to remove. A user message that would come first goes into the
# new first message, so what is kept starts after it.
compaction_cut_keeping <- function(turns, keep_last) {
  first <- length(turns) - keep_last + 1L
  cuts <- compaction_cuts(turns)
  if (
    first >= 1L &&
      first <= length(turns) &&
      !has_tool_results(turns[[first]]) &&
      length(turn_request(turns[[first]])) &&
      (first + 1L) %in% cuts
  ) {
    return(as.integer(first + 1L))
  }
  cuts <- cuts[cuts <= first]
  if (length(cuts)) max(cuts)
}

# The first turn to keep so that the kept turns and the `pending` message take
# up at most `target` tokens, by the local estimate. The latest reply is always
# kept. `removed` is the estimate of what would go. NULL when there is nothing
# to remove, or everything fits.
compaction_cut_fitting <- function(turns, target, pending = list()) {
  cuts <- compaction_cuts(turns)
  sizes <- vapply(turns, estimate_content_tokens, numeric(1))
  pending <- estimate_content_tokens(pending)
  if (!length(cuts) || sum(sizes) + pending <= target) {
    return(NULL)
  }
  kept <- rev(cumsum(rev(sizes)))[cuts] + pending
  fitting <- which(kept <= target)
  first <- cuts[[if (length(fitting)) fitting[[1L]] else length(cuts)]]
  removed <- seq_len(first - 1L)
  # The latest request goes with the summary, so it is not saved.
  carried <- estimate_content_tokens(latest_request(turns[removed]))
  list(first = first, removed = sum(sizes[removed]) - carried)
}

# Claude's thinking is signed for the exact conversation before it, and Claude
# refuses it after any other. Other providers either ignore reasoning that no
# longer matches or need it beside its tool call, so theirs stays.
signs_thinking <- function(provider) {
  inherits(
    provider,
    c("ellmer::ProviderAnthropic", "ellmer::ProviderAWSBedrock")
  )
}

is_signed_thinking <- function(content) {
  inherits(content, "ellmer::ContentThinking") &&
    (!is.null(content@extra$signature) ||
      !is.null(content@extra$redacted_data))
}

# `turns` without signed thinking, and what was taken out: for each changed
# turn its index, and the thinking with its place among the turn's contents.
remove_signed_thinking <- function(turns) {
  removed <- list()
  for (i in seq_along(turns)) {
    contents <- turns[[i]]@contents
    signed <- vapply(contents, is_signed_thinking, logical(1))
    if (any(signed)) {
      removed[[as.character(i)]] <- list(
        at = which(signed),
        contents = contents[signed]
      )
      turns[[i]]@contents <- contents[!signed]
    }
  }
  list(turns = turns, removed = removed)
}

# Puts thinking back in its place, for the conversation a host reads.
# `removed` is keyed by the position of the turn in `turns`.
restore_signed_thinking <- function(turns, removed) {
  for (position in names(removed)) {
    i <- as.integer(position)
    entry <- removed[[position]]
    if (i > length(turns) || !inherits(turns[[i]], "ellmer::AssistantTurn")) {
      next
    }
    kept <- turns[[i]]@contents
    contents <- vector("list", length(kept) + length(entry$contents))
    if (max(entry$at) > length(contents)) {
      next
    }
    contents[entry$at] <- entry$contents
    contents[-entry$at] <- kept
    turns[[i]]@contents <- contents
  }
  turns
}
