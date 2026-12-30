# Turning replies into verdicts. These functions read recorded exchanges and
# make no calls, so the tests can check them with written-out replies.

documented <- function(got) list(verdict = "as documented", got = got)
contradicted <- function(got) list(verdict = "not as documented", got = got)
unclear <- function(got) list(verdict = "inconclusive", got = got)

describe_error <- function(x) {
  sprintf(
    "%s %s: %s",
    x$reply$status,
    x$reply$error$type,
    x$reply$error$message
  )
}

# Why a reply says nothing about the question, or NULL.
trouble <- function(x) {
  reply <- x$reply
  if (reply$ok) {
    return(NULL)
  }
  type <- reply$error$type
  if (type == "harness_limit") {
    return("the cost limit stopped it")
  }
  if (startsWith(type, "harness")) {
    return(paste("the harness stopped it:", reply$error$message))
  }
  if (reply$status == 400) {
    # Gemini answers a bad key with a 400.
    if (
      !grepl(
        "api key|credit balance|billing",
        reply$error$message,
        ignore.case = TRUE
      )
    ) {
      return(NULL)
    }
  }
  paste("no usable reply:", describe_error(x))
}

# Anthropic's page gives this sentence as the one to match on.
is_binding_error <- function(x) {
  x$reply$status == 400 &&
    grepl(
      "bound to a different conversation",
      x$reply$error$message,
      fixed = TRUE
    )
}

# OpenAI's reply says which reasoning the model could use. With only the current
# turn's, an empty report doesn't show that earlier items were kept. Its page
# gives no default for GPT-6.2 Sol.
only_current_turn <- function(x) {
  identical(x$reply$reasoning_context, "current_turn") &&
    !length(x$reply$report)
}
CURRENT_TURN <- "the reply says only the current turn's reasoning was used, so an empty report shows nothing"

listed <- function(x) vapply(x$reply$report, `[[`, "", "where")

# The request was accepted. A 400 answers the question, so it counts.
judge_accepted <- function(x) {
  why <- trouble(x)
  if (!is.null(why)) {
    unclear(why)
  } else if (!x$reply$ok) {
    contradicted(describe_error(x))
  } else {
    documented("accepted")
  }
}

# deputy left the reasoning out, and the provider took the rest.
judge_left_out <- function(provider, x) {
  out <- judge_accepted(x)
  if (out$verdict != "as documented") {
    return(out)
  }
  sent <- length(history(provider, x$body)$marks)
  if (sent) {
    return(unclear(sprintf("deputy still sent %d blocks", sent)))
  }
  if (length(x$reply$report)) {
    return(contradicted(sprintf(
      "accepted, %d blocks listed though none were sent",
      length(x$reply$report)
    )))
  }
  documented("accepted without the earlier blocks")
}

# The request was refused because a block no longer matches.
judge_refused <- function(provider, x, origins) {
  why <- trouble(x)
  if (!is.null(why)) {
    return(unclear(why))
  }
  if (!x$reply$ok) {
    return(
      if (is_binding_error(x)) {
        documented("400, bound to a different conversation")
      } else {
        unclear(describe_error(x))
      }
    )
  }
  blocks <- stale_blocks(provider, x$body, origins)
  if (!any(blocks$stale %in% TRUE)) {
    return(unclear("the request held no block that should fail"))
  }
  contradicted(paste0("accepted, ", count_listed(x, blocks)))
}

count_listed <- function(x, blocks) {
  sprintf("%d of %d blocks listed", length(listed(x)), nrow(blocks))
}

# The blocks the provider reports are the ones the documented rule picks out of
# the request that was sent. `edit` says what the edit should have done to them:
# "all", "some" or "none" stale. If the request doesn't show that, the probe
# didn't test its question.
judge_report <- function(provider, x, origins, edit) {
  why <- trouble(x)
  if (!is.null(why)) {
    return(unclear(why))
  }
  if (!x$reply$ok) {
    # Another 400 is about something else in the request.
    return(
      if (is_binding_error(x)) {
        contradicted(describe_error(x))
      } else {
        unclear(describe_error(x))
      }
    )
  }
  if (provider == "anthropic" && !x$reply$has_report) {
    return(unclear(
      "the reply holds no `input_transformations`, so nothing can be read from it"
    ))
  }
  blocks <- stale_blocks(provider, x$body, origins)
  if (!nrow(blocks)) {
    return(unclear("no signed reasoning was sent"))
  }
  if (anyNA(blocks$stale)) {
    return(unclear("a block was sent that the harness never saw produced"))
  }
  made <- if (all(blocks$stale)) {
    "all"
  } else if (any(blocks$stale)) {
    "some"
  } else {
    "none"
  }
  if (!made %in% edit) {
    return(unclear(sprintf(
      "the edit touched %s of the blocks, not %s",
      made,
      paste(edit, collapse = " or ")
    )))
  }
  if (only_current_turn(x)) {
    return(unclear(CURRENT_TURN))
  }
  got <- count_listed(x, blocks)
  other <- setdiff(
    vapply(x$reply$report, function(r) r$reason %||% "none given", ""),
    c("prefix_binding_mismatch", "prefix_mismatch")
  )
  if (length(other)) {
    return(unclear(sprintf(
      "%s, for another reason: %s",
      got,
      paste(other, collapse = ", ")
    )))
  }
  expected <- blocks$where[blocks$stale]
  if (setequal(listed(x), expected)) {
    documented(got)
  } else {
    contradicted(sprintf("%s, %d expected", got, length(expected)))
  }
}

# Several requests, one question. One contradiction decides it.
combine <- function(...) {
  parts <- list(...)
  verdicts <- vapply(parts, `[[`, "", "verdict")
  got <- paste0(
    names(parts),
    ": ",
    vapply(parts, `[[`, "", "got"),
    collapse = "; "
  )
  if ("not as documented" %in% verdicts) {
    contradicted(got)
  } else if ("inconclusive" %in% verdicts) {
    unclear(got)
  } else {
    documented(got)
  }
}
