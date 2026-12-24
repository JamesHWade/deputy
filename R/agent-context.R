#' @include compaction-evidence.R
NULL

clone_compaction_chat <- function(chat) {
  summary_chat <- clone_governed_chat(chat)
  if (identical(summary_chat, chat)) {
    cli::cli_abort("Chat cloning returned the original mutable object")
  }
  validate_chat(summary_chat)

  callback_names <- c(
    "callback_on_tool_request",
    "callback_on_tool_result",
    "callback_on_request_start",
    "callback_on_request_end"
  )
  live_private <- chat$.__enclos_env__$private
  summary_private <- summary_chat$.__enclos_env__$private

  callback_names <- Filter(
    function(name) {
      !is.null(summary_private[[name]]) || startsWith(name, "callback_on_tool")
    },
    callback_names
  )
  for (callback_name in callback_names) {
    live_manager <- live_private[[callback_name]]
    summary_manager <- summary_private[[callback_name]]
    if (is.null(summary_manager) || !is.function(summary_manager$clear)) {
      cli::cli_abort(
        "The summary chat does not expose an isolated {callback_name} manager"
      )
    }
    if (identical(summary_manager, live_manager)) {
      cli::cli_abort(
        "The summary chat shares its {callback_name} manager with the live chat"
      )
    }
  }

  for (callback_name in callback_names) {
    summary_private[[callback_name]]$clear()
  }
  summary_chat$set_turns(list())
  summary_chat$set_system_prompt(NULL)
  summary_chat$set_tools(list())

  summary_chat
}

# Internal R6 methods for agent context.
# R6 binds these methods to the same self/private environments as the facade.
deputy_agent_context_methods <- function(self = NULL, private = NULL) {
  list(
    begin_compaction_artifacts = function() {
      transaction <- new.env(parent = emptyenv())
      transaction$ids <- character()
      transaction$installed <- FALSE
      private$.compaction_artifacts <- transaction
      registry <- private$.compaction_catalog_registry
      registry$transactions <- c(registry$transactions, list(transaction))
      transaction
    },

    track_compaction_artifact = function(record) {
      transaction <- private$.compaction_artifacts
      if (!is.null(transaction) && !is.null(record)) {
        transaction$ids <- unique(c(transaction$ids, record$id))
        if (isTRUE(record$created)) {
          private$.compaction_catalog_registry$provisional[[
            record$id
          ]] <- record
        }
      }
      invisible(NULL)
    },

    finish_compaction_artifacts = function(transaction) {
      if (identical(private$.compaction_artifacts, transaction)) {
        private$.compaction_artifacts <- NULL
      }
      registry <- private$.compaction_catalog_registry
      registry$transactions <- Filter(
        function(other) {
          !identical(other, transaction)
        },
        registry$transactions
      )
      if (isTRUE(transaction$installed)) {
        registry$provisional[transaction$ids] <- NULL
      }
      pending <- unlist(lapply(registry$transactions, function(other) {
        other$ids
      }))
      # A sibling transaction may still be using the same content-addressed
      # artifact. Its eventual install or abort decides that artifact's fate.
      for (id in setdiff(names(registry$provisional), pending)) {
        record <- registry$provisional[[id]]
        paths <- file.path(
          dirname(record$path),
          paste0(record$id, c(".rds", ".txt", ".meta.rds"))
        )
        if (unlink(paths) != 0L) {
          cli_warn("Could not remove an aborted compaction artifact.")
        } else {
          registry$provisional[[id]] <- NULL
        }
      }
      invisible(NULL)
    },

    context_token_count = function(messages, turns = NULL) {
      chat <- private$.chat
      if (!is.null(turns)) {
        chat <- tryCatch(clone_governed_chat(chat), error = function(e) NULL)
        if (is.null(chat) || identical(chat, private$.chat)) {
          return(NULL)
        }
        turns_set <- tryCatch(
          {
            chat$set_turns(turns)
            TRUE
          },
          error = function(e) FALSE
        )
        if (!isTRUE(turns_set)) {
          return(NULL)
        }
      }

      # ellmer's complete count is the last response's reported tokens plus
      # the new messages. Content kept after that response, such as a tool
      # result whose request was never sent, is in neither, so it is counted
      # with the new messages. ellmer 0.5.0 failed on such a history instead.
      count <- NULL
      if (
        is_ellmer_token_count(chat) && !ellmer_token_count_unsupported(chat)
      ) {
        count <- context_count_after_unpaired_result(chat, messages)
      }
      if (is.null(count)) {
        count <- chat_token_count(chat, messages)
        if (is.null(count) && !ellmer_token_count_unsupported(chat)) {
          count <- context_count_after_unpaired_result(chat, messages)
        }
      }
      if (!is.numeric(count) || length(count) == 0L || anyNA(count)) {
        return(NULL)
      }
      as.numeric(sum(count))
    },

    # The context size for automatic compaction, with its source: the
    # provider's count, or (for the "auto" estimator) a local estimate. A
    # subset of `turns` is estimated by characters: reported usage covers
    # the turns it omits.
    context_estimate = function(messages, turns = NULL, local = FALSE) {
      policy <- private$.context_policy
      count <- if (
        !isTRUE(local) &&
          (is.null(turns) || !ellmer_token_count_unsupported(private$.chat))
      ) {
        private$context_token_count(messages, turns = turns)
      }
      estimate_locally <- is.null(count) && identical(policy$estimator, "auto")
      if (is.null(count) && !estimate_locally) {
        return(NULL)
      }
      # A subset needs no frame record.
      if (!is.null(count) && !is.null(turns)) {
        return(list(tokens = count, source = "provider"))
      }
      tools <- tryCatch(private$.chat$get_tools(), error = function(e) list())
      system_prompt <- private$.chat$get_system_prompt()
      current <- turns %||% private$.chat$get_turns()
      tokens <- if (estimate_locally) {
        local_context_estimate(
          system_prompt = system_prompt,
          tools = tools,
          turns = current,
          messages = messages,
          use_usage = is.null(turns),
          usage_after = private$.usage_stale_turns,
          frame_snapshots = private$.frame_snapshots
        )
      }
      if (is.null(turns)) {
        # The frame the upcoming request carries, recorded whether the
        # provider counted or not; a later local estimate compares the
        # current frame with it (see frame_growth()).
        snapshots <- c(
          private$.frame_snapshots,
          list(list(
            turns = length(current),
            frame = estimate_frame_tokens(system_prompt, tools)
          ))
        )
        # Keep the oldest record (the baseline for installed turns) and
        # merge the next two when there are too many. The merged record
        # covers both ranges with the smaller frame, so growth measured
        # against it can only be over-estimated.
        while (length(snapshots) > 8L) {
          merged <- list(
            turns = snapshots[[2L]]$turns,
            frame = min(snapshots[[2L]]$frame, snapshots[[3L]]$frame)
          )
          snapshots <- c(snapshots[1L], list(merged), snapshots[-(1:3)])
        }
        private$.frame_snapshots <- snapshots
      }
      if (!is.null(count)) {
        return(list(tokens = count, source = "provider"))
      }
      list(tokens = as.numeric(tokens), source = "estimate")
    },

    # Usage reported by another model or provider counts tokens differently,
    # so none of it is reused after the model or Chat changes.
    mark_usage_stale = function() {
      private$.usage_stale_turns <- length(private$.chat$get_turns())
      private$reset_frame_snapshots()
      invisible(NULL)
    },

    # Forget frame records when turns are installed wholesale (creation,
    # replacement, load, compaction), keeping the frame as it is now as the
    # baseline for them: their reported usage was produced elsewhere, so the
    # nearest known frame is the current one, and growth from here counts.
    reset_frame_snapshots = function() {
      frame <- tryCatch(
        estimate_frame_tokens(
          private$.chat$get_system_prompt(),
          private$.chat$get_tools()
        ),
        error = function(error) NULL
      )
      private$.frame_snapshots <- if (is.null(frame)) {
        list()
      } else {
        list(list(turns = 0L, frame = frame))
      }
      invisible(NULL)
    },

    is_human_turn = function(turn) {
      if (!inherits(turn, "ellmer::UserTurn")) {
        return(FALSE)
      }
      contents <- tryCatch(turn@contents, error = function(e) list())
      # Hook context belongs to the round of tool calls it follows.
      from_hook <- vapply(
        contents,
        is_run_instruction,
        logical(1),
        kind = "hook_context"
      )
      if (length(contents) && all(from_hook)) {
        return(FALSE)
      }
      !any(vapply(
        contents,
        inherits,
        logical(1),
        what = "ellmer::ContentToolResult"
      ))
    },

    has_tool_request = function(turn) {
      if (!inherits(turn, "ellmer::AssistantTurn")) {
        return(FALSE)
      }
      contents <- tryCatch(turn@contents, error = function(e) list())
      any(vapply(
        contents,
        inherits,
        logical(1),
        what = "ellmer::ContentToolRequest"
      ))
    },

    compaction_keep_last = function(
      messages,
      target_tokens,
      estimate = FALSE
    ) {
      turns <- private$.chat$get_turns()
      if (length(turns) == 0L) {
        return(0L)
      }

      starts <- which(vapply(turns, private$is_human_turn, logical(1)))
      minimum_keep <- 0L
      if (
        isTRUE(private$run_active) &&
          private$has_tool_request(tail(turns, 1L)[[1L]])
      ) {
        recent_human <- tail(starts, 1L)
        minimum_keep <- if (length(recent_human) == 0L) {
          1L
        } else {
          length(turns) - recent_human + 1L
        }
      }
      candidates <- unique(c(starts, length(turns) + 1L))
      for (start in candidates) {
        kept <- if (start > length(turns)) {
          list()
        } else {
          turns[start:length(turns)]
        }
        if (length(kept) < minimum_keep) {
          next
        }
        count <- if (estimate) {
          # The full estimate was already local; asking the provider again
          # for each candidate would repeat a failing request.
          private$context_estimate(messages, turns = kept, local = TRUE)$tokens
        } else {
          private$context_token_count(messages, turns = kept)
        }
        if (!is.null(count) && count <= target_tokens) {
          return(as.integer(length(kept)))
        }
      }

      # A conservative fallback for providers that cannot estimate cloned
      # contexts. Keep a complete recent user/assistant exchange when possible.
      recent <- tail(starts, 1L)
      if (length(recent) == 0L) {
        return(as.integer(minimum_keep))
      }
      as.integer(max(minimum_keep, length(turns) - recent + 1L))
    },

    maybe_auto_compact = function(messages, mid_run = FALSE) {
      governed_compaction(self, messages, mid_run = mid_run)
    },

    prepare_compaction = function(
      keep_last,
      summary,
      fallback,
      automatic,
      estimated_tokens,
      wait = FALSE
    ) {
      automatic <- compaction_automatic(automatic)
      estimated_tokens <- validate_usage_limit(
        estimated_tokens,
        "estimated_tokens",
        integer = FALSE
      )
      fallback <- match.arg(fallback, c("error", "text"))
      turns <- private$.chat$get_turns()

      if (is.null(keep_last)) {
        max_tokens <- self$context_policy$max_tokens
        keep_last <- if (is.null(max_tokens)) {
          min(4L, length(turns))
        } else {
          private$compaction_keep_last(
            messages = list(),
            target_tokens = floor(
              max_tokens * self$context_policy$compact_to
            )
          )
        }
      }
      # Capture the complete conversational replacement before hooks run.
      # Hooks may inspect or append state, but automatic compaction must only
      # install this coherent plan if the selected Chat is still unchanged.
      plan <- private$.conversation_state$prepare_compaction(
        private$.chat,
        keep_last
      )
      if (!length(plan$turns_to_compact)) {
        result <- DeputyCompaction(
          method = "none",
          automatic = automatic,
          turns_compacted = 0L,
          turns_kept = length(turns),
          run_id = private$active_run_id(),
          estimated_tokens = estimated_tokens
        )
        private$.last_compaction <- result
        return(list(result = result))
      }

      compact_count <- length(plan$turns_to_compact)

      # Fire PreCompact hook
      hook_result <- private$fire_hook(
        "PreCompact",
        turns_to_compact = plan$turns_to_compact,
        turns_to_keep = plan$turns_to_keep,
        context = private$hook_context(
          total_turns = length(plan$turns),
          compact_count = compact_count
        )
      )

      planned <- function(hook_result) {
        # Check if hook wants to cancel compaction
        if (!is.null(hook_result) && isFALSE(hook_result$continue)) {
          result <- DeputyCompaction(
            method = "cancelled",
            automatic = automatic,
            turns_compacted = 0L,
            turns_kept = length(plan$turns),
            run_id = private$active_run_id(),
            estimated_tokens = estimated_tokens
          )
          private$.last_compaction <- result
          return(list(result = result))
        }

        plan$summary <- summary %||% hook_result$summary
        plan$method <- if (!is.null(summary)) "custom" else "hook"
        plan$automatic <- automatic
        plan$estimated_tokens <- estimated_tokens
        plan
      }
      # Only governed_compaction_async() can wait for a promise. Every other
      # caller, including compact() whatever its `automatic`, gets no answer.
      if (isTRUE(wait)) {
        hook_then(hook_result, planned)
      } else {
        planned(hook_unawaited(hook_result))
      }
    },

    install_compaction = function(
      plan,
      summary,
      method,
      summary_usage,
      attempts = list(),
      wait = FALSE
    ) {
      # Reject a stale automatic plan before writing any catalog or artifact.
      private$.conversation_state$check_plan(private$.chat, plan)
      summary <- paste(as.character(summary), collapse = "\n")
      catalogs <- character()
      needs_reader <- FALSE
      if (method %in% c("llm", "text")) {
        # The summary provider may omit every reference. Preserve the handles
        # from both newly compacted evidence and the prior accepted summary.
        original_references <- compaction_embedded_references(
          lapply(plan$turns_to_compact, function(turn) turn@contents),
          public_only = TRUE
        )
        references <- unique(c(
          compaction_tool_result_references(c(
            plan$previous_summary,
            vapply(
              plan$turns_to_compact,
              private$compaction_turn_text,
              character(1)
            )
          )),
          original_references
        ))
        if (length(references)) {
          handles <- compaction_reference_handles(
            references,
            private$.context_policy,
            private$.session_id,
            private$.agent_id
          )
          catalogs <- handles$catalogs
          private$track_compaction_artifact(handles$record)
          needs_reader <- TRUE
          summary <- trimws(gsub(
            compaction_tool_result_reference_pattern,
            "",
            summary
          ))
          summary <- paste(
            summary,
            "Recoverable tool results:",
            handles$text,
            sep = "\n\n"
          )
        }
      }
      retire_catalogs <- function(prompt, turns) {
        if (!length(catalogs)) {
          return(invisible(NULL))
        }
        references <- unique(c(
          compaction_tool_result_references(prompt),
          compaction_embedded_references(lapply(turns, function(turn) {
            turn@contents
          }))
        ))
        retire_compaction_catalogs(
          catalogs,
          references,
          private$.context_policy,
          private$.session_id,
          private$.compaction_catalog_registry
        )
      }

      usage <- if (isTRUE(private$run_active)) private$current_run_usage()
      old_prompt <- private$.chat$get_system_prompt()
      old_turns <- private$.chat$get_turns()
      old_tools <- if (needs_reader) private$.chat$get_tools()
      install <- function() {
        if (!needs_reader) {
          return(invisible(NULL))
        }
        tryCatch(
          private$install_tools(old_tools),
          error = function(error) {
            try(private$.chat$set_tools(old_tools), silent = TRUE)
            rlang::cnd_signal(error)
          }
        )
        invisible(NULL)
      }
      tryCatch(
        private$.conversation_state$compact(
          private$.chat,
          plan,
          summary,
          install = install
        ),
        error = function(error) {
          # ConversationState has already restored the Chat and owned fields;
          # retire provisional catalogs against the pre-install conversation
          # before re-signalling the original installation error.
          retire_catalogs(old_prompt, old_turns)
          rlang::cnd_signal(error)
        }
      )
      # Retained turns report usage for the context before compaction.
      private$.usage_stale_turns <- length(plan$turns_to_keep)
      private$reset_frame_snapshots()
      if (!is.null(private$.compaction_artifacts)) {
        private$.compaction_artifacts$installed <- TRUE
      }
      retire_catalogs(
        private$.chat$get_system_prompt(),
        private$.chat$get_turns()
      )
      if (!is.null(usage)) {
        preserve_run_usage(self, usage)
        state <- private$current_run_state
        state$turns_before <- max(
          0L,
          state$turns_before - length(plan$turns_to_compact)
        )
        if (!isTRUE(state$response_seen) && private$current_tool_calls == 0L) {
          state$dispatch_turns <- private$.chat$get_turns()
          state$request_turns_before <- length(state$dispatch_turns)
        }
      }

      result <- DeputyCompaction(
        method = method,
        automatic = plan$automatic,
        turns_compacted = length(plan$turns_to_compact),
        turns_kept = length(plan$turns_to_keep),
        estimated_tokens = plan$estimated_tokens,
        usage = summary_usage,
        attempts = attempts,
        run_id = private$active_run_id(),
        summary = summary
      )
      private$.last_compaction <- result
      private$record_run_event(private$agent_event(
        "compaction",
        method = method,
        automatic = plan$automatic,
        turns_compacted = length(plan$turns_to_compact),
        turns_kept = length(plan$turns_to_keep),
        usage = summary_usage,
        attempts = attempts
      ))
      fired <- private$fire_hook(
        "PostCompact",
        result = result,
        context = private$hook_context(
          total_turns = length(plan$turns),
          compact_count = length(plan$turns_to_compact),
          automatic = isTRUE(plan$automatic)
        )
      )
      if (isTRUE(wait)) {
        return(hook_then(fired, function(ignored) result))
      }
      result
    },

    compaction_evidence_record = function(value, tool_name) {
      record <- offload_tool_result(
        value = value,
        tool_name = tool_name,
        policy = private$.context_policy,
        session_id = private$.session_id,
        agent_id = private$.agent_id,
        force = compaction_evidence_exceeds_limit(
          value,
          private$.context_policy$max_tool_result_bytes
        )
      )
      private$track_compaction_artifact(record)
      record
    },

    compaction_content_text = function(content) {
      if (inherits(content, "ellmer::ContentToolRequest")) {
        record <- private$compaction_evidence_record(
          list(arguments = content@arguments),
          paste0(content@name, " arguments")
        )
        if (!is.null(record)) {
          return(paste(
            paste0("Tool request: ", content@name, " (", content@id, ")"),
            tool_result_reference_text(record),
            sep = "\n"
          ))
        }
      }
      if (!inherits(content, "ellmer::ContentToolResult")) {
        return(public_content_text(content))
      }
      # Keep ordinary structured results intact. Project Content objects through
      # their public formatter, including inside named/nested payloads, without
      # including tool-result display `extra`.
      project_content <- function(value, for_json = FALSE) {
        project_tool_content(value, for_json, private$compaction_content_text)
      }
      # Serialize public evidence, not S7 class environments: those can be
      # large and their bytes need not survive a save/load round trip.
      is_error <- !is.null(content@error)
      diagnostic <- if (is_error) {
        if (inherits(content@error, "condition")) {
          conditionMessage(content@error)
        } else {
          content@error
        }
      }
      value <- if (is_error) {
        list(error = diagnostic)
      } else {
        project_content(content@value)
      }
      header <- format(content, show = "header")
      if (is_error) {
        header <- paste(header, "Error:")
      }
      if (
        is_tool_result_reference_text(
          if (is_error) diagnostic else content@value,
          private$.context_policy,
          private$.session_id
        )
      ) {
        return(paste(
          header,
          if (is_error) diagnostic else content@value,
          sep = "\n"
        ))
      }
      # Results supplied as ContentToolResult, including restored turns, can
      # bypass runtime offloading. Bound them before paste/JSON allocates the
      # summary evidence, while keeping public evidence recoverable.
      record <- private$compaction_evidence_record(
        value = value,
        tool_name = if (is.null(content@request)) {
          "compaction_evidence"
        } else {
          on_request_view_past(content@request)@name
        }
      )
      if (!is.null(record)) {
        return(paste(
          header,
          tool_result_reference_text(record),
          sep = "\n"
        ))
      }
      if (is_error) {
        return(paste(header, paste(diagnostic, collapse = "\n")))
      }
      text <- public_tool_value_text(
        value,
        native = is_native_content_list(content@value)
      )
      paste(format(content, show = "header"), text, sep = "\n")
    },

    compaction_turn_text = function(turn) {
      # `turn@text` intentionally omits tool content. Model and degraded text
      # summaries use the same public evidence projection.
      cli::ansi_strip(paste(
        vapply(
          turn@contents,
          private$compaction_content_text,
          character(1)
        ),
        collapse = "\n"
      ))
    },

    # Generate a summary of turns using the LLM
    compaction_summary_prompt = function(turns) {
      # Format turns for compaction
      turn_texts <- vapply(
        turns,
        function(turn) {
          role <- compaction_turn_role(turn, "compaction summary")
          text <- private$compaction_turn_text(turn)
          paste0(role, ": ", text)
        },
        character(1)
      )

      conversation_text <- paste(turn_texts, collapse = "\n\n")
      prior_summary <- private$.conversation_state$summary()
      prior_summary_text <- if (is.null(prior_summary)) {
        ""
      } else {
        paste0(
          "Existing summary from earlier compactions:\n",
          prior_summary,
          "\n\n"
        )
      }

      # Create the compaction prompt
      paste0(
        "Summarize the following conversation excerpt concisely. ",
        "Focus on:\n",
        "1. Key decisions made\n",
        "2. Important findings or results\n",
        "3. Files created, modified, or discussed\n",
        "4. Any errors encountered and how they were resolved\n",
        "5. Current state/progress of the task\n\n",
        "Keep the summary under 500 words. Be factual and specific.\n\n",
        prior_summary_text,
        "Conversation excerpt to merge into the summary:\n",
        "---\n",
        conversation_text,
        "\n---\n\n",
        "Summary:"
      )
    },

    generate_compaction_summary = function(turns, fallback = "error") {
      fallback <- match.arg(fallback, c("error", "text"))
      compaction_prompt <- private$compaction_summary_prompt(turns)
      temp_chat <- tryCatch(
        {
          chat <- clone_compaction_chat(private$.chat)
          # The clone carries the host's conversation id. A summary request
          # is not part of that conversation: filed under it, it would be the
          # latest model span a trajectory reader keeps.
          chat$conversation_id <- private$.session_id
          chat
        },
        error = function(e) e
      )
      response <- if (inherits(temp_chat, "error")) {
        temp_chat
      } else {
        tryCatch(
          temp_chat$chat(compaction_prompt, echo = "none"),
          error = function(e) e
        )
      }

      if (!inherits(response, "error")) {
        apply_model_price(temp_chat, private$.prices)
        return(list(
          summary = response,
          method = "llm",
          usage = agent_usage_snapshot(temp_chat)
        ))
      }

      compaction_handle_failure(
        private = private,
        turns = turns,
        fallback = fallback,
        condition = response
      )
    },

    # Fallback summary when LLM is unavailable
    generate_fallback_summary = function(turns) {
      summary_parts <- vapply(
        turns,
        function(turn) {
          role <- compaction_turn_role(turn, "fallback summary")
          text <- private$compaction_turn_text(turn)
          if (nchar(text) > 200) {
            references <- compaction_tool_result_references(text)
            text <- paste(
              c(paste0(substr(text, 1, 197), "..."), references),
              collapse = "\n"
            )
          }
          paste0(role, ": ", text)
        },
        character(1)
      )

      excerpt_summary <- paste0(
        "[Compacted ",
        length(turns),
        " earlier turns - LLM summary unavailable]\n\n",
        paste(summary_parts, collapse = "\n\n")
      )
      prior_summary <- private$.conversation_state$summary()
      if (is.null(prior_summary)) {
        return(excerpt_summary)
      }
      paste0(
        "[Prior compacted conversation]\n",
        prior_summary,
        "\n\n",
        excerpt_summary
      )
    }
  )
}

# Agent$set_context_policy(): thresholds and bounds may change between runs.
# The offload directory may not, because saved tool results and compaction
# records are read back from where they were written.
replace_context_policy <- function(agent, policy) {
  private <- agent$.__enclos_env__$private
  if (isTRUE(private$run_active)) {
    conversation_abort(
      "Wait for the active run before changing the context policy."
    )
  }
  check_conversation_lease(agent, NULL)
  policy <- normalize_context_policy(policy)
  if (
    !identical(
      tool_result_offload_dir(policy, private$.session_id),
      tool_result_offload_dir(private$.context_policy, private$.session_id)
    )
  ) {
    abort_deputy(c(
      "The new context policy must keep the same {.arg offload_dir}.",
      "i" = "Saved tool results stay where they were written."
    ))
  }
  private$.context_policy <- policy
  private$install_tools(private$.chat$get_tools())
  invisible(agent)
}
