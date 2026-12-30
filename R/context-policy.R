#' @include value-properties.R run-usage.R
NULL

# Context management policy -------------------------------------------------

#' Configure automatic context management
#'
#' @description
#' Sets when an [Agent] compacts its conversation and when large tool results
#' are moved out of the model context. By default, the agent compacts at the
#' start of a run when the context exceeds about 75,000 tokens, or inside a run
#' when it exceeds about 94,000. It saves tool results larger than 64 KiB to
#' disk, leaving a preview (the beginning and end of a text) and a
#' `deputy://tool-result/...` reference in the context. The model can read the
#' rest with the `deputy_read_tool_result` tool, and you can with
#' [Agent]`$resolve_tool_result()`. An agent with tools of its own has that
#' tool from the start, unless its policy saves no results.
#'
#' @param max_tokens Estimated context size, in tokens, that triggers
#'   compaction. `NULL` turns automatic compaction off. The default is the
#'   same for every model. Lower it to well below the context window of a
#'   model with a small one, such as many local models: Deputy can't look the
#'   window up. Raise it for a large model when fewer compactions, and so more
#'   of the original conversation, matter more to you than cost.
#' @param estimator How to measure the context when the provider can't count
#'   tokens (some gateways answer the counting request with HTTP 404).
#'   `"auto"` (the default) asks the provider first and otherwise estimates:
#'   the usage the provider reported for its latest response, plus an
#'   estimate of what was added since, including a longer system prompt or
#'   new tools. Without reported usage, everything is estimated. Estimates
#'   assume three bytes of text per token, a fixed amount per image and per
#'   document page, so they run high for typical text. `"provider"` uses only
#'   the provider's count, so automatic compaction doesn't run when the
#'   provider can't count.
#' @param max_tokens_in_run Estimated context size, in tokens, above which a
#'   run compacts between a tool call and the request that carries its result.
#'   Below it, compaction waits for the start of the next run, so the model
#'   finishes the task with all of its earlier steps in view and the
#'   provider's prompt cache is not lost. It must be at least
#'   `max_tokens`. `NULL` (the default) uses 1.25 times `max_tokens`. Ignored
#'   when `max_tokens` is `NULL`. Read the policy's `$max_tokens_in_run` for the
#'   value in effect; the property itself keeps `NULL` so the default follows
#'   `max_tokens` when you change it.
#' @param compact_to After compaction, the recent turns that are kept take up
#'   at most about this fraction of `max_tokens`, 0.2 by default. Must be
#'   between 0 and 1. The model's latest reply always stays, whatever its
#'   size. Every later request sends the kept turns again, so a larger
#'   fraction costs more.
#' @param fallback What to do if the model can't write the summary. `"error"`
#'   (the default) stops with an error and leaves the conversation unchanged.
#'   `"text"` uses a plain summary built from the start of each turn instead.
#' @param max_tool_result_bytes Size, in bytes, above which a tool result is
#'   saved to disk and replaced in the model context by a preview and a
#'   reference. Images and files in a result don't count here; they have the
#'   limits below. Compaction applies the same limit to tool results and tool
#'   call arguments in the turns it summarizes, and a subagent answer longer
#'   than 8 KiB is saved the same way. `NULL` turns this off. With it and both
#'   image limits `NULL`, nothing is written to disk: use that when tool
#'   results hold data that must not be stored, and the model gets long
#'   subagent answers cut at 8 KiB.
#' @param max_tool_result_image_bytes Maximum total size of the images, PDFs
#'   and other files kept in one tool result's model context, 2 MiB by
#'   default. They count their encoded size, about a third more than the size
#'   of the file; images given by URL count only the URL. Text files count as
#'   text instead. Images and files over the limit stay in the saved result,
#'   and a note tells the model what was left out. `NULL` removes the limit.
#' @param max_tool_result_images Maximum number of images kept in one tool
#'   result's model context, 4 by default. `0` moves all images out; `NULL`
#'   removes the limit. PDFs and other files don't count as images.
#' @param offload_dir Directory for saved tool results; each session gets its
#'   own subdirectory. A relative path is resolved against the R working
#'   directory when the policy is created. `NULL` uses Deputy's user cache
#'   directory. Saved results are plain files, readable by your user account,
#'   and stay until [Agent]`$clear_tool_results()` deletes them.
#' @param summary_fallback_chats A list of ellmer Chats to try, in order, if
#'   the agent's own Chat fails to write the summary during automatic
#'   compaction with a transient error. Each must have no turns or tools.
#'   They get the excerpt as text, without tools or reasoning, and don't
#'   change the agent's Chat. Manual `$compact()` doesn't use them.
#' @details
#' After a compaction the model gets the same system prompt and tools, then one
#' user message with the summary and the user's latest message from the removed
#' turns, word for word and with its images and files, then the most recent
#' turns as they were. The user's request stays in the context this way however
#' often a run compacts. A tool call is never separated from its result.
#' Claude's thinking is taken out of the turns that stay, because Claude
#' accepts it only after the exact conversation it was written in. The removed
#' turns stay available from [Agent]`$get_turns()` and in saved sessions.
#'
#' Automatic compaction runs at the start of a run. Within a run it runs
#' between rounds of tool calls only when the estimated context has passed
#' `max_tokens_in_run`. It waits while there is less to remove than it would
#' keep, for example when a long system prompt takes up most of the context.
#'
#' The model writes the summary at the end of the conversation, so the provider
#' can read the rest from its prompt cache. That request counts toward the
#' run's [UsageLimits]. It is only made when it leaves the run at least one
#' more request to answer with; otherwise the run goes on without compacting,
#' or uses the plain summary with `fallback = "text"`. If summarizing fails or
#' is cancelled, the conversation is left as it was.
#' [Agent]`$last_compaction()` describes the latest compaction, including every
#' summary attempt.
#'
#' The limits on tool results are the same whether a tool returns an ellmer
#' content object such as [ellmer::content_image_file()], a list of them, or an
#' [ellmer::ContentToolResult]. When some items of a list are over a limit, the
#' model still gets the others, and the whole list is saved. A
#' `ContentToolResult` can also hold image or PDF blocks written in the
#' provider's own format. They count toward the same limits, but the model gets
#' either all of the blocks or only the reference.
#'
#' The `"compaction_start"` run event records `estimate_source`,
#' `"provider"` or `"estimate"`. Usage reported before a compaction or a
#' `$microcompact()`, or saved in a session, isn't reused until the provider
#' reports usage for the smaller context. A token-counting request that fails
#' with HTTP 404, 405 or 501 isn't repeated for the same provider and base URL.
#'
#' The policy is read-only: read fields with `$`, and create a new policy to
#' change one (the example shows how). The Chats in `summary_fallback_chats`
#' are copied, so later changes to your Chat objects don't affect the policy.
#' Saved sessions don't include the policy; `$load_session()` keeps the
#' loading agent's policy.
#' @return A `ContextPolicy` object.
#' @examples
#' policy <- ContextPolicy(max_tokens = 16000, fallback = "text")
#' policy$max_tokens
#' settings <- S7::props(policy)
#' settings$max_tokens <- 24000L
#' do.call(ContextPolicy, settings)
#' @export
ContextPolicy <- S7::new_class(
  "ContextPolicy",
  package = "deputy",
  properties = list(
    max_tokens = readonly_property(
      "max_tokens",
      S7::new_union(NULL, S7::class_integer)
    ),
    max_tokens_in_run = readonly_property(
      "max_tokens_in_run",
      S7::new_union(NULL, S7::class_integer)
    ),
    compact_to = readonly_property("compact_to", S7::class_double),
    fallback = readonly_property("fallback", S7::class_character),
    max_tool_result_bytes = readonly_property(
      "max_tool_result_bytes",
      S7::new_union(NULL, S7::class_integer)
    ),
    max_tool_result_image_bytes = readonly_property(
      "max_tool_result_image_bytes",
      S7::new_union(NULL, S7::class_integer)
    ),
    max_tool_result_images = readonly_property(
      "max_tool_result_images",
      S7::new_union(NULL, S7::class_integer)
    ),
    offload_dir = readonly_property(
      "offload_dir",
      S7::new_union(NULL, S7::class_character)
    ),
    summary_fallback_chats = readonly_property(
      "summary_fallback_chats",
      S7::class_list
    ),
    estimator = readonly_property("estimator", S7::class_character)
  ),
  constructor = function(
    max_tokens = 75000L,
    compact_to = 0.2,
    fallback = c("error", "text"),
    max_tool_result_bytes = 64 * 1024,
    offload_dir = NULL,
    summary_fallback_chats = list(),
    max_tool_result_image_bytes = 2 * 1024 * 1024,
    max_tool_result_images = 4L,
    estimator = c("auto", "provider"),
    max_tokens_in_run = NULL
  ) {
    fallback <- match.arg(fallback)
    estimator <- match.arg(estimator)
    summary_fallback_chats <- normalize_fallback_chats(
      summary_fallback_chats,
      primary = NULL,
      argument = "summary_fallback_chats"
    )
    max_tokens <- context_policy_whole_number(max_tokens, "max_tokens")
    max_tokens_in_run <- context_policy_whole_number(
      max_tokens_in_run,
      "max_tokens_in_run"
    )
    if (
      !is.null(max_tokens_in_run) &&
        !is.null(max_tokens) &&
        max_tokens_in_run < max_tokens
    ) {
      cli_abort(
        "{.arg max_tokens_in_run} must be at least {.arg max_tokens} ({max_tokens})"
      )
    }
    max_tool_result_bytes <- context_policy_whole_number(
      max_tool_result_bytes,
      "max_tool_result_bytes"
    )

    max_tool_result_image_bytes <- context_policy_whole_number(
      max_tool_result_image_bytes,
      "max_tool_result_image_bytes"
    )
    if (!is.null(max_tool_result_images)) {
      max_tool_result_images <- context_policy_nonnegative_whole_number(
        max_tool_result_images,
        "max_tool_result_images"
      )
    }

    if (
      !is.numeric(compact_to) ||
        length(compact_to) != 1L ||
        is.na(compact_to) ||
        compact_to <= 0 ||
        compact_to >= 1
    ) {
      cli_abort("{.arg compact_to} must be one number between 0 and 1")
    }

    if (
      !is.null(offload_dir) &&
        (!is.character(offload_dir) ||
          length(offload_dir) != 1L ||
          is.na(offload_dir) ||
          !nzchar(trimws(offload_dir)))
    ) {
      cli_abort("{.arg offload_dir} must be NULL or one non-empty path")
    }
    if (!is.null(offload_dir)) {
      offload_dir <- path.expand(offload_dir)
      if (!is_absolute_path(offload_dir)) {
        offload_dir <- file.path(getwd(), offload_dir)
      }
      offload_dir <- expand_and_normalize(offload_dir)
      if (is.na(offload_dir)) {
        cli_abort("{.arg offload_dir} could not be resolved")
      }
    }

    value <- S7::new_object(
      S7::S7_object(),
      max_tokens = max_tokens,
      max_tokens_in_run = max_tokens_in_run,
      compact_to = as.numeric(compact_to),
      fallback = fallback,
      max_tool_result_bytes = max_tool_result_bytes,
      offload_dir = offload_dir,
      max_tool_result_image_bytes = max_tool_result_image_bytes,
      max_tool_result_images = max_tool_result_images,
      summary_fallback_chats = summary_fallback_chats,
      estimator = estimator
    )
    freeze_value(value)
  }
)

local({
  S7::method(`$`, ContextPolicy) <- function(x, name) {
    if (identical(name, "max_tokens_in_run")) {
      return(context_policy_run_ceiling(x))
    }
    S7::prop(x, name)
  }
})

# The estimated context size above which a run compacts mid-run: the policy's
# `max_tokens_in_run`, or 1.25 times `max_tokens`. NULL when compaction is off.
context_policy_run_ceiling <- function(policy) {
  max_tokens <- S7::prop(policy, "max_tokens")
  if (is.null(max_tokens)) {
    return(NULL)
  }
  explicit <- S7::prop(policy, "max_tokens_in_run")
  if (!is.null(explicit)) {
    return(explicit)
  }
  as.integer(min(ceiling(max_tokens * 1.25), .Machine$integer.max))
}

context_policy_whole_number <- function(value, argument) {
  validate_positive_int(
    value,
    argument,
    allow_null = TRUE,
    call = rlang::current_env()
  )
}

context_policy_nonnegative_whole_number <- function(value, argument) {
  validate_nonnegative_int(value, argument, call = rlang::current_env())
}

normalize_context_policy <- function(policy) {
  if (is.null(policy)) {
    return(ContextPolicy())
  }
  if (!S7::S7_inherits(policy, ContextPolicy)) {
    cli_abort("{.arg context_policy} must be a ContextPolicy object")
  }
  do.call(ContextPolicy, S7::props(policy))
}

S7::method(print, ContextPolicy) <- function(x, ...) {
  cli::cat_line(cli::cli_format_method({
    cli::cli_text("<ContextPolicy>")
    cli::cli_div(theme = list(div = list("margin-left" = 2)))
    cli::cli_text("compact at: {x$max_tokens %||% 'disabled'} tokens")
    if (!is.null(x$max_tokens_in_run)) {
      cli::cli_text("in a run: {x$max_tokens_in_run} tokens")
    }
    cli::cli_text("compact to: {format(x$compact_to * 100)}%")
    cli::cli_text("estimator: {x$estimator}")
    cli::cli_text("fallback: {x$fallback}")
    cli::cli_text("summary fallback Chats: {length(x$summary_fallback_chats)}")
    cli::cli_text(
      "offload above: {x$max_tool_result_bytes %||% 'disabled'} bytes"
    )
  }))
  invisible(x)
}

#' Create a compaction result
#'
#' @description
#' Describes one compaction. [Agent]`$compact()` and `$last_compaction()`
#' return it; you rarely need to create one yourself. It is read-only; read
#' fields with `$`. `attempts` holds the original error conditions, so pick
#' out the fields you need rather than saving or logging it whole.
#'
#' @param method How the summary was made: `"llm"` (by the model), `"text"`
#'   (the plain fallback), `"custom"` (passed to `$compact()`) or `"hook"`
#'   (from a `PreCompact` hook). `"none"` means there was nothing to compact
#'   and `"cancelled"` means a hook cancelled it.
#' @param automatic Whether a run compacted automatically.
#' @param turns_compacted Number of turns removed from the model context. The
#'   message that held an earlier summary counts as one.
#' @param turns_kept Number of turns kept.
#' @param estimated_tokens Estimated context size before compaction, or `NULL`.
#' @param usage [AgentUsage] of the summary requests, including failed ones.
#' @param summary The summary text, or `NULL` if nothing was replaced.
#' @param attempts List of summary attempts, each with `form`,
#'   `fallback_index`, `provider`, `model`, `usage` and the error `condition`
#'   (or `NULL`). `form` is `"conversation"` when the model was asked at the
#'   end of the conversation, or `"text"` when it was given the older turns as
#'   text.
#' @param run_id ID of the run that compacted, or `NULL` for a manual
#'   compaction.
#' @prop compacted_at When the result was created, as a `POSIXct` value.
#' @return A `DeputyCompaction` object.
#' @examples
#' outcome <- DeputyCompaction("custom", FALSE, 4, 2, summary = "Earlier work")
#' outcome$turns_compacted
#' S7::props(outcome$usage)
#' @export
DeputyCompaction <- S7::new_class(
  "DeputyCompaction",
  package = "deputy",
  properties = list(
    method = readonly_property("method", S7::class_character),
    automatic = readonly_property("automatic", S7::class_logical),
    turns_compacted = readonly_property("turns_compacted", S7::class_integer),
    turns_kept = readonly_property("turns_kept", S7::class_integer),
    estimated_tokens = readonly_property(
      "estimated_tokens",
      S7::new_union(NULL, S7::class_double)
    ),
    usage = readonly_property("usage", AgentUsage),
    summary = readonly_property(
      "summary",
      S7::new_union(NULL, S7::class_character)
    ),
    attempts = readonly_property("attempts", S7::class_list),
    run_id = readonly_property(
      "run_id",
      S7::new_union(NULL, S7::class_character)
    ),
    compacted_at = readonly_property(
      "compacted_at",
      S7::new_S3_class("POSIXct")
    )
  ),
  constructor = function(
    method,
    automatic,
    turns_compacted,
    turns_kept,
    estimated_tokens = NULL,
    usage = AgentUsage(),
    summary = NULL,
    attempts = list(),
    run_id = NULL
  ) {
    method <- match.arg(
      method,
      c("none", "cancelled", "custom", "hook", "llm", "text")
    )
    automatic <- compaction_automatic(automatic)
    fields <- list(summary = summary, run_id = run_id)
    for (field in names(fields)) {
      value <- fields[[field]]
      if (
        !is.null(value) &&
          (!is.character(value) || length(value) != 1L || is.na(value))
      ) {
        cli_abort("{.arg {field}} must be NULL or one string")
      }
    }
    value <- S7::new_object(
      S7::S7_object(),
      method = method,
      automatic = automatic,
      turns_compacted = context_policy_nonnegative_whole_number(
        turns_compacted,
        "turns_compacted"
      ),
      turns_kept = context_policy_nonnegative_whole_number(
        turns_kept,
        "turns_kept"
      ),
      estimated_tokens = validate_usage_limit(
        estimated_tokens,
        "estimated_tokens",
        integer = FALSE
      ),
      usage = usage,
      summary = summary,
      attempts = attempts,
      run_id = run_id,
      compacted_at = Sys.time()
    )
    freeze_value(value)
  }
)

compaction_automatic <- function(value) {
  if (!is.logical(value) || length(value) != 1L || is.na(value)) {
    cli_abort("{.arg automatic} must be TRUE or FALSE")
  }
  value
}

register_dollar_prop(DeputyCompaction)

S7::method(print, DeputyCompaction) <- function(x, ...) {
  cli::cat_line(cli::cli_format_method({
    cli::cli_text("<DeputyCompaction>")
    cli::cli_div(theme = list(div = list("margin-left" = 2)))
    cli::cli_text("method: {x$method}")
    cli::cli_text("automatic: {x$automatic}")
    cli::cli_text("compacted: {x$turns_compacted} turns")
    cli::cli_text("kept: {x$turns_kept} turns")
  }))
  invisible(x)
}
