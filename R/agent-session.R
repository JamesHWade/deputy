# Internal R6 methods for agent session.
# R6 binds these methods to the same self/private environments as the facade.
deputy_agent_session_methods <- function(self = NULL, private = NULL) {
  list(
    check_session_restorable = function() {
      check_conversation_lease(self, NULL)
      if (isTRUE(private$run_active)) {
        cli::cli_abort(
          "Cannot load session state while this agent has an active run",
          class = c("deputy_run_active", "deputy_error")
        )
      }
      invisible(NULL)
    },

    build_session_payload = function() {
      snapshot <- private$.conversation_state$snapshot(private$.chat)
      session <- c(
        list(schema_version = 3L),
        snapshot,
        list(
          tool_result_envelopes = collect_tool_result_envelopes(
            private$.context_policy,
            private$.session_id
          ),
          run_context = private$snapshot_run_context(),
          file_checkpoint_state = if (is.null(private$.file_checkpoints)) {
            NULL
          } else {
            private$.file_checkpoints$export_state()
          },
          metadata = list(
            saved_at = Sys.time(),
            deputy_version = as.character(utils::packageVersion("deputy")),
            provider = self$provider(),
            provider_identity = session_provider_identity(
              private$.chat,
              include_account = turns_have_thinking(snapshot$turns) ||
                turns_have_uploads(c(snapshot$turns, snapshot$compacted_turns))
            ),
            session_id = private$.session_id,
            agent_id = private$.agent_id,
            agent_name = private$.agent_name
          )
        )
      )
      # Subagent tool calls shown in the conversation, beside the turns the
      # model reads; a conversation that showed none has no field.
      session$activity <- activity_saved_entries(self)
      session$notes <- overlay_session_entries(private$.note_overlay)
      # Hooks' text no request has carried yet; usually there is none.
      settle_hook_context(self)
      if (length(private$.hook_context)) {
        session$hook_context <- private$.hook_context
      }
      session
    },

    restore_session_payload = function(session, source = NULL) {
      if (!is.list(session)) {
        abort_session_load(
          "Invalid session file - expected a named list",
          path = source
        )
      }

      if (!"schema_version" %in% names(session)) {
        abort_session_load(
          c(
            "Invalid session file - missing required fields",
            "x" = "Missing: schema_version"
          ),
          path = source
        )
      }

      if (!identical(session$schema_version, 3L)) {
        abort_session_load(
          "Unsupported session schema - expected version 3",
          path = source
        )
      }

      # ConversationState$prepare_restore() checks the conversation fields.
      required_fields <- c(
        "tool_result_envelopes",
        "run_context",
        "file_checkpoint_state",
        "metadata"
      )
      missing <- setdiff(required_fields, names(session))
      if (length(missing) > 0) {
        abort_session_load(
          c(
            "Invalid session file - missing required fields",
            "x" = "Missing: {.val {missing}}"
          ),
          path = source
        )
      }

      metadata <- session$metadata
      if (!is.list(metadata)) {
        abort_session_load(
          "Invalid session file - metadata must be a list",
          path = source
        )
      }
      prepared <- private$.conversation_state$prepare_restore(session, source)

      restored_tool_results <- tryCatch(
        validate_tool_result_envelopes(
          session$tool_result_envelopes,
          metadata$session_id
        ),
        error = function(error) {
          abort_session_load(
            c(
              "Invalid session file - saved tool results failed validation",
              "x" = "{conditionMessage(error)}"
            ),
            path = source,
            parent = error
          )
        }
      )

      restored_run_context <- tryCatch(
        {
          saved_context <- normalize_run_context(
            session$run_context,
            argument = "session$run_context"
          )
          merge_run_context(private$.run_context, saved_context)
        },
        deputy_run_context_error = function(error) {
          abort_session_load(
            c(
              "Invalid session file - run_context is unsafe",
              "x" = "{conditionMessage(error)}"
            ),
            path = source,
            parent = error
          )
        }
      )

      restored_hook_context <- session$hook_context %||% character()
      if (
        !is.character(restored_hook_context) || anyNA(restored_hook_context)
      ) {
        abort_session_load(
          "Invalid session file - hook context must be text",
          path = source
        )
      }
      # Checked against the turns being restored, before anything changes.
      restored_activity <- activity_session_overlay(session, source)
      restored_notes <- note_session_overlay(session, source)

      # A session saved on another provider or account (such as after a
      # fallback) can carry reasoning or uploaded-file references the current
      # chat cannot read. Strip those the same way fallback and $set_chat() do.
      provider_match <- session_provider_match(
        metadata,
        prepared$turns,
        prepared$retained_turns,
        private$.chat
      )
      if (!isTRUE(provider_match$same_provider)) {
        offset <- length(prepared$retained_turns) -
          as.integer(
            !is.null(prepared$summary) &&
              length(prepared$turns) > 0L &&
              is_compaction_head(prepared$turns[[1L]])
          )
        portable <- portable_turns(prepared$turns)
        kept <- attr(portable, "kept")
        attr(portable, "kept") <- NULL
        if (length(kept) < length(prepared$turns)) {
          prepared$originals <- remap_cleared_tool_results(
            prepared$originals,
            kept,
            offset
          )
          prepared$thinking <- remap_signed_thinking(
            prepared$thinking,
            kept,
            offset
          )
          restored_activity <- overlay_remap(
            restored_activity,
            kept,
            offset = offset
          )
          restored_notes <- overlay_remap(
            restored_notes,
            kept,
            offset = offset
          )
        }
        prepared$turns <- portable
      }
      if (!isTRUE(provider_match$same_account)) {
        prepared$turns <- replace_uploads(prepared$turns)
        prepared$retained_turns <- replace_uploads(prepared$retained_turns)
        if (!is.null(prepared$head)) {
          prepared$head <- replace_uploads(list(prepared$head))[[1L]]
        }
      }
      # Validate recoverable filesystem state before mutating any conversation
      # state so a rejected cross-root or oversized journal leaves the receiver
      # unchanged.
      restored_checkpoints <- NULL
      if (!is.null(private$.file_checkpoints)) {
        restored_checkpoints <- private$new_file_checkpoint_store()
        if (!is.null(session$file_checkpoint_state)) {
          restored_checkpoints$restore_state(session$file_checkpoint_state)
        }
      }

      previous_tools <- private$.chat$get_tools()
      tool_result_replacement <- NULL
      tryCatch(
        {
          tool_result_replacement <- begin_tool_result_envelope_replacement(
            restored_tool_results,
            policy = private$.context_policy,
            source_session_id = metadata$session_id,
            target_session_id = private$.session_id
          )
          private$.conversation_state$restore(
            private$.chat,
            prepared,
            install = function() {
              private$install_tools(private$.chat$get_tools())
              commit_tool_result_envelope_replacement(
                tool_result_replacement
              )
              invisible(NULL)
            }
          )
        },
        error = function(error) {
          try(private$.chat$set_tools(previous_tools), silent = TRUE)
          if (!is.null(tool_result_replacement)) {
            try(
              rollback_tool_result_envelope_replacement(
                tool_result_replacement
              ),
              silent = TRUE
            )
          }
          abort_session_load(
            c(
              "Failed to restore session conversation state",
              "x" = "{conditionMessage(error)}"
            ),
            path = source,
            parent = error
          )
        }
      )

      # Session data is conversational state, not control-plane authority.
      # Constructor permissions and the workspace root remain immutable even
      # when the payload came from outside the process. Checkpoint state is
      # restored only when the receiver explicitly enabled checkpointing;
      # FileCheckpointStore also requires an exact configured-root match.
      if (!is.null(restored_checkpoints)) {
        private$.file_checkpoints <- restored_checkpoints
      }

      private$.run_context <- restored_run_context
      private$last_run_context <- clone_run_context(restored_run_context)
      private$.hook_context <- restored_hook_context
      # Saved usage describes the saving Agent's prompt, tools and any later
      # rewrite, none of which a load restores, so none of it is reused.
      private$.usage_stale_turns <- length(private$.chat$get_turns())
      private$reset_frame_snapshots()
      # Activity shown for the previous conversation doesn't belong to this
      # one.
      private$.activity_overlay <- restored_activity
      private$.note_overlay <- restored_notes
      activity_reset(self)
    }
  )
}

# Session provider and account identity for safe cross-provider restore (#381).
turns_have_thinking <- function(turns) {
  any(vapply(
    turns,
    function(turn) {
      inherits(turn, "ellmer::AssistantTurn") &&
        any(vapply(
          turn@contents,
          inherits,
          logical(1),
          what = "ellmer::ContentThinking"
        ))
    },
    logical(1)
  ))
}

turns_have_uploads <- function(turns) {
  length(each_upload(turns, attached_file_key)) > 0L
}

session_provider_identity <- function(chat, include_account = FALSE) {
  provider <- tryCatch(chat$get_provider(), error = function(e) NULL)
  if (!inherits(provider, "ellmer::Provider")) {
    return(NULL)
  }
  identity <- list(
    name = provider@name,
    class = class(provider),
    base_url = provider@base_url
  )
  if (isTRUE(include_account)) {
    creds <- tryCatch(
      if (is.function(provider@credentials)) {
        provider@credentials()
      } else {
        provider@credentials
      },
      error = function(e) NULL
    )
    if (!is.null(creds)) {
      identity$account_hash <- digest::digest(
        list(
          class = class(provider),
          base_url = provider@base_url,
          credentials = creds
        ),
        algo = "sha256"
      )
    }
  }
  identity
}

thinking_foreign_to_provider <- function(content, provider) {
  extra <- tryCatch(content@extra, error = function(e) list())
  if (!is.list(extra)) {
    extra <- list()
  }
  if (inherits(provider, "ellmer::ProviderOpenAI")) {
    return(!identical(extra[["type"]], "reasoning"))
  }
  if (
    inherits(
      provider,
      c("ellmer::ProviderAnthropic", "ellmer::ProviderAWSBedrock")
    )
  ) {
    return(
      !is_nonempty_string(extra[["signature"]]) &&
        is.null(extra[["redacted_data"]])
    )
  }
  if (inherits(provider, "ellmer::ProviderGoogleInteractions")) {
    return(!identical(extra[["type"]], "thought"))
  }
  !is.null(extra[["signature"]]) ||
    !is.null(extra[["redacted_data"]]) ||
    identical(extra[["type"]], "reasoning") ||
    identical(extra[["type"]], "thought")
}

turns_have_foreign_thinking <- function(turns, provider) {
  for (turn in turns) {
    if (!inherits(turn, "ellmer::AssistantTurn")) {
      next
    }
    for (content in turn@contents) {
      if (
        inherits(content, "ellmer::ContentThinking") &&
          thinking_foreign_to_provider(content, provider)
      ) {
        return(TRUE)
      }
    }
  }
  FALSE
}

session_provider_match <- function(metadata, turns, retained_turns, chat) {
  current_provider <- tryCatch(chat$get_provider(), error = function(e) NULL)
  if (!inherits(current_provider, "ellmer::Provider")) {
    return(list(same_provider = TRUE, same_account = TRUE))
  }
  has_thinking <- turns_have_thinking(turns)
  has_uploads <- turns_have_uploads(c(turns, retained_turns))
  saved <- metadata$provider_identity
  if (
    is.list(saved) &&
      is_nonempty_string(saved$name) &&
      is.character(saved$class)
  ) {
    same_api <- identical(saved$name, current_provider@name) &&
      identical(saved$class, class(current_provider))
    same_endpoint <- identical(saved$base_url, current_provider@base_url)
    if (!same_api || !same_endpoint) {
      return(list(same_provider = FALSE, same_account = FALSE))
    }
    if (!has_thinking && !has_uploads) {
      return(list(same_provider = TRUE, same_account = TRUE))
    }
    current <- session_provider_identity(chat, include_account = TRUE)
    if (!is.null(saved$account_hash) && !is.null(current$account_hash)) {
      same_acct <- identical(saved$account_hash, current$account_hash)
      return(list(same_provider = same_acct, same_account = same_acct))
    }
    # Without verifiable account hashes, fail closed for uploads (as
    # shares_uploads() does) and inspect thinking for foreign markers.
    same_provider <- !turns_have_foreign_thinking(turns, current_provider)
    return(list(
      same_provider = same_provider,
      same_account = !has_uploads && same_provider
    ))
  }

  # Legacy session without provider_identity metadata.
  saved_name <- if (is.list(metadata$provider)) metadata$provider$name else NULL
  if (
    is_nonempty_string(saved_name) &&
      !identical(saved_name, current_provider@name)
  ) {
    return(list(same_provider = FALSE, same_account = FALSE))
  }
  if (has_thinking && turns_have_foreign_thinking(turns, current_provider)) {
    return(list(same_provider = FALSE, same_account = FALSE))
  }
  list(same_provider = TRUE, same_account = !has_uploads)
}

# Executable ToolDefs can close over processes and host resources. Saved turns
# retain the request as evidence; hosts rebuild the executable registry.
portable_session_turns <- function(turns) {
  strip_tool <- function(content) {
    if (inherits(content, "ellmer::ContentToolRequest")) {
      content <- on_request_note(content)
      content@tool <- NULL
    } else if (inherits(content, "ellmer::ContentToolResult")) {
      if (!is.null(content@request)) {
        content@request <- strip_tool(content@request)
      }
    }
    content
  }
  lapply(turns, function(turn) {
    turn@contents <- lapply(turn@contents, strip_tool)
    turn
  })
}

# Classes a plain tool error keeps: the base ones, whose message is the
# `message` field; ellmer's tool rejection; and Shiny's custom errors, which
# shinychat shows even when Shiny sanitizes error messages.
portable_error_classes <- c(
  "ellmer_tool_reject",
  "shiny.custom.error",
  "error",
  "warning",
  "message",
  "condition"
)

# An error with only its message, or another one, and the classes above.
plain_condition <- function(error, message = conditionMessage(error)) {
  structure(
    list(message = message, call = NULL),
    class = union(intersect(class(error), portable_error_classes), "condition")
  )
}

# Tool errors as plain conditions with their message. An error raised inside
# Shiny carries its call stacks as attributes, and rlang errors carry a
# backtrace; chat history stores turns as JSON and can't read those calls back,
# so a reopened conversation would lose the whole turn. Other classes go too,
# since their message methods may read fields a plain condition doesn't have.
portable_tool_errors <- function(turns) {
  carries <- function(content) {
    inherits(content, "ellmer::ContentToolResult") &&
      inherits(content@error, "condition")
  }
  plain <- function(content) {
    content@error <- plain_condition(content@error)
    content
  }
  lapply(turns, function(turn) {
    if (!inherits(turn, "ellmer::Turn")) {
      return(turn)
    }
    # Setting a turn's contents validates all of them, and a stream reads its
    # subagents' turns at each step: only a turn with an error to change is set.
    contents <- turn@contents
    changed <- vapply(contents, carries, logical(1))
    if (any(changed)) {
      contents[changed] <- lapply(contents[changed], plain)
      turn@contents <- contents
    }
    turn
  })
}
