# Checks for the harness itself: Rscript tests.R [name of one group]
# Made-up keys and local servers only. `--dry-run` checks the rules; this checks
# the keys, the cost limit and what happens when a provider misbehaves.

here <- dirname(normalizePath(sub(
  "^--file=",
  "",
  grep("^--file=", commandArgs(), value = TRUE)[1]
)))
code <- file.path(here, "R")
root <- normalizePath(file.path(here, "..", "..", "..", ".."))
for (file in list.files(code, "[.]R$", full.names = TRUE)) {
  source(file)
}
source(file.path(here, "dry-run.R"))
library(testthat, warn.conflicts = FALSE)
forget_keys()

keys_folder <- tempfile("keys-")
key_files <- fake_keys(keys_folder)
keys <- lapply(key_files, read_key)
info <- list(date = "today", dry_run = TRUE, ellmer = "0", deputy = "0")

# Run probes against one variant and keep all there is to read: what was
# printed, the report, and every file any process had written by the end.
attempt <- function(ids, variant, ...) {
  printed <- character()
  files <- NULL
  out <- tempfile("report-")
  done <- run_fake(
    code,
    root,
    ids,
    variant,
    key_files,
    ...,
    say = function(..., sep = " ") {
      printed <<- c(printed, paste(..., sep = sep))
    },
    finish = function(done) {
      write_report(done$results, list(), done$ledger, info, out)
      paths <- list.files(
        tempdir(),
        recursive = TRUE,
        full.names = TRUE,
        all.files = TRUE
      )
      paths <- paths[!startsWith(paths, keys_folder)]
      files <<- lapply(stats::setNames(paths, paths), function(path) {
        readBin(path, "raw", file.size(path))
      })
    }
  )
  done$everything <- c(
    files,
    list(printed = charToRaw(paste(printed, collapse = "")))
  )
  done$verdicts <- vapply(done$results, `[[`, "", "verdict")
  done
}

# Any eight characters in a row from a key. The first 13 are the same for every
# key of a provider, so they are left out.
holds_key <- function(bytes, key) {
  secret <- substring(key, 14)
  starts <- seq_len(nchar(secret) - 7)
  any(vapply(
    substring(secret, starts, starts + 7),
    function(piece) {
      length(grepRaw(piece, bytes, fixed = TRUE)) > 0
    },
    NA
  ))
}
expect_no_keys <- function(done) {
  # Files saved by R are compressed.
  open <- function(bytes) {
    tryCatch(memDecompress(bytes, "gzip"), error = function(e) bytes)
  }
  found <- Filter(
    function(name) {
      bytes <- open(done$everything[[name]])
      any(vapply(keys, function(key) holds_key(bytes, key), NA))
    },
    names(done$everything)
  )
  expect_identical(found, character())
}

groups <- list(
  keys = function() {
    test_that("a provider that repeats the key doesn't get it into any output", {
      done <- attempt(c("C1", "O1", "G2"), "leaky")
      expect_true(all(done$verdicts == "inconclusive"))
      text <- to_json(done$results)
      expect_match(text, "Incorrect API key provided: \\[key\\]")
      expect_no_match(text, "a1a1a1|example.org|sk-ant-ap|\\*\\*\\*\\*")
      expect_no_keys(done)
    })

    test_that("the search for leaked keys finds one", {
      leaked <- list(
        everything = list(
          a = charToRaw(paste("x", substr(keys$openai, 20, 30)))
        )
      )
      expect_failure(expect_no_keys(leaked))
    })

    test_that("a key file that can't be used is named and never quoted", {
      file <- tempfile()
      writeLines("not a key at all, hunter2", file)
      expect_error(read_key(file), "doesn't hold a key")
      expect_no_match(
        tryCatch(read_key(file), error = conditionMessage),
        "hunter2"
      )
      expect_error(read_key(tempfile()), "Can't read the key file")
      # The same through the gateway, whose error crosses two processes.
      message <- tryCatch(
        run_probes(
          code,
          root,
          "C1",
          list(anthropic = file),
          UPSTREAM["none"],
          1,
          TRUE
        ),
        error = conditionMessage
      )
      expect_match(message, "doesn't hold a key")
      expect_no_match(message, "hunter2")
    })

    test_that("a key is read as a plain line or as NAME=key", {
      file <- tempfile()
      for (line in c(
        "abcdefgh12345678",
        "OPENAI_API_KEY=abcdefgh12345678",
        "export K='abcdefgh12345678'"
      )) {
        writeLines(c("", line), file)
        expect_identical(read_key(file), "abcdefgh12345678")
      }
    })

    test_that("probes without a key file are skipped and listed", {
      plan <- plan_run(c("C1", "O1", "G1"), key_files["openai"])
      expect_identical(plan$ids, "O1")
      expect_identical(names(plan$skipped), c("C1", "G1"))
      run <- function(...) {
        suppressWarnings(system2(
          file.path(R.home("bin"), "Rscript"),
          c(shQuote(file.path(here, "run.R")), ...),
          stdout = TRUE,
          stderr = TRUE
        ))
      }
      out <- run("--only", "C1", "--openai-key-file", shQuote(key_files$openai))
      expect_match(out[[1]], "Skipped, no key file: C1", fixed = TRUE)
      expect_identical(attr(out, "status"), 2L)
    })
  },

  limit = function() {
    test_that("the limit stops a call that could pass it", {
      done <- attempt(c("C1", "C2"), "documented", max_usd = 0.1)
      expect_gt(done$ledger$refused, 0)
      expect_lte(done$ledger$spent, 0.1)
      expect_true(all(done$verdicts == "inconclusive"))
      expect_match(done$results$C2$got, "the cost limit stopped it")
    })

    test_that("the ledger counts calls that are still open", {
      ledger <- start_ledger(1)
      expect_true(hold(ledger, 0.6))
      expect_false(hold(ledger, 0.6))
      settle(ledger, 0.6, 0.1)
      expect_true(hold(ledger, 0.6))
      expect_equal(ledger$spent, 0.1)
    })

    test_that("a call costs at most what was held for it", {
      body <- list(model = "claude-opus-5-6", max_tokens = 1024)
      # 100 bytes and 1,000 tokens of tool instructions as a cache write.
      expect_equal(cost_bound(body, 100), (1100 * 5 + 1024 * 20) / 1e6)
      worst <- list(input = 0, write = 1100, cached = 0, output = 1024)
      expect_equal(cost_reported(body$model, worst), cost_bound(body, 100))
      usage <- list(input = 1e6, write = 0, cached = 1e6, output = 1e6)
      expect_equal(cost_reported("gpt-6.2-sol", usage), 12.1)
    })
  },

  providers = function() {
    test_that("replies without signed reasoning are recorded again, then given up", {
      done <- attempt(c("O2", "O9"), "no_thinking")
      expect_true(all(done$verdicts == "inconclusive"))
      expect_match(done$results$O2$got, "no signed reasoning")
      # Three tries of three calls and three of two.
      expect_equal(done$ledger$calls, 15)
    })

    test_that("a busy provider is no verdict, and one refusal is only a delay", {
      done <- attempt("O1", "busy")
      expect_identical(done$verdicts[["O1"]], "inconclusive")
      expect_match(done$results$O1$got, "529")
      done <- attempt("O1", "once_busy")
      expect_identical(done$verdicts[["O1"]], "as documented")
    })

    test_that("a reply that is cut off is no verdict and counts in full", {
      done <- attempt("C1", "broken")
      expect_identical(done$verdicts[["C1"]], "inconclusive")
      expect_equal(done$ledger$spent, done$ledger$bound)
    })

    test_that("a provider that can't be reached is no verdict", {
      closed <- sprintf("http://127.0.0.1:%d", httpuv::randomPort())
      done <- run_probes(
        code,
        root,
        "G2",
        key_files["gemini"],
        c(gemini = closed),
        1,
        TRUE,
        say = function(...) NULL
      )
      expect_identical(done$results$G2$verdict, "inconclusive")
      expect_match(done$results$G2$got, "no_reply")
    })
  },

  rules = function() {
    text <- function(role, text) {
      list(role = role, content = list(list(type = "text", text = text)))
    }
    ask <- function(...) {
      list(
        model = "claude-opus-5-6",
        system = "S",
        tools = list(list(name = "t")),
        messages = list(...)
      )
    }
    think <- function(signature) {
      list(type = "thinking", thinking = "...", signature = signature)
    }
    answer <- function(...) {
      list(
        role = "assistant",
        content = c(list(...), list(list(type = "text", text = "A")))
      )
    }
    reply <- function(..., report = list(), context = NULL) {
      signatures <- c(...)
      list(
        status = 200,
        ok = TRUE,
        signatures = signatures,
        ahead = rep(0, length(signatures)),
        report = report,
        has_report = TRUE,
        reasoning_context = context
      )
    }
    one <- list(body = ask(text("user", "Q1")), reply = reply("s1"))
    two <- list(
      body = ask(text("user", "Q1"), answer(think("s1")), text("user", "Q2")),
      reply = reply("s2")
    )
    third <- ask(
      text("user", "Q1"),
      answer(think("s1")),
      text("user", "Q2"),
      answer(think("s2")),
      text("user", "Q3")
    )
    stale <- function(body) stale_blocks("anthropic", body, list(one, two))

    test_that("the documented rule picks the blocks after an edit", {
      expect_identical(
        stale(third)$where,
        c("messages.1.content.0", "messages.3.content.0")
      )
      expect_identical(stale(third)$stale, c(FALSE, FALSE))
      edited <- third
      edited$system <- "S2"
      expect_identical(stale(edited)$why, c("system", "system"))
      edited <- third
      edited$tools <- NULL
      expect_identical(stale(edited)$stale, c(TRUE, TRUE))
      edited <- third
      edited$messages[[3]] <- text("user", "Other")
      expect_identical(stale(edited)$stale, c(FALSE, TRUE))
      # Leaving out a block breaks the run for the next one.
      edited <- third
      edited$messages <- edited$messages[-(1:2)]
      expect_identical(stale(edited)$why, "history")
      # Settings that Claude doesn't compare.
      edited <- third
      edited$tool_choice <- list(type = "none")
      edited$output_config <- list(format = list(type = "json_schema"))
      edited$messages[[5]]$content[[1]]$cache_control <- list(
        type = "ephemeral"
      )
      expect_identical(stale(edited)$stale, c(FALSE, FALSE))
    })

    judge <- function(report, edit = "none", body = third, ...) {
      x <- list(body = body, reply = reply("s3", report = report, ...))
      judge_report("anthropic", x, list(one, two), edit)$verdict
    }
    entry <- function(where, reason = "prefix_binding_mismatch") {
      list(where = where, type = "thinking_dropped", reason = reason)
    }

    test_that("a report is compared block by block", {
      expect_identical(judge(list()), "as documented")
      expect_identical(
        judge(list(entry("messages.1.content.0"))),
        "not as documented"
      )
      cleared <- third
      cleared$messages[[3]] <- text("user", "Other")
      expect_identical(
        judge(list(entry("messages.3.content.0")), "some", cleared),
        "as documented"
      )
      # The right number of blocks, but the wrong one.
      expect_identical(
        judge(list(entry("messages.1.content.0")), "some", cleared),
        "not as documented"
      )
    })

    test_that("what doesn't test the question gives no verdict", {
      # The edit didn't happen.
      expect_identical(judge(list(), "all"), "inconclusive")
      # Dropped for a reason that has nothing to do with the edit.
      expect_identical(
        judge(list(entry("messages.1.content.0", "model_binding_mismatch"))),
        "inconclusive"
      )
      # No reasoning was sent, or a block of unknown origin was.
      expect_identical(
        judge(list(), body = ask(text("user", "Q"))),
        "inconclusive"
      )
      expect_identical(
        judge(list(), body = ask(text("user", "Q"), answer(think("s9")))),
        "inconclusive"
      )
      expect_identical(judge(list(), context = "current_turn"), "inconclusive")
    })

    test_that("only a refusal about the question counts", {
      refused <- function(status, type, message) {
        list(
          body = third,
          reply = list(
            status = status,
            ok = FALSE,
            error = list(type = type, message = message)
          )
        )
      }
      bound <- refused(
        400,
        "invalid_request_error",
        "x. The block is bound to a different conversation. y"
      )
      other <- refused(400, "invalid_request_error", "max_tokens: too large")
      changed <- third
      changed$tools <- NULL
      bound$body <- changed
      expect_identical(
        judge_refused("anthropic", bound, list(one, two))$verdict,
        "as documented"
      )
      expect_identical(
        judge_refused("anthropic", other, list(one, two))$verdict,
        "inconclusive"
      )
      expect_identical(judge_accepted(other)$verdict, "not as documented")
      for (x in list(
        refused(401, "authentication_error", "bad key"),
        refused(400, "invalid_request", "API key not valid."),
        refused(400, "invalid_request_error", "Your credit balance is too low"),
        refused(529, "overloaded_error", "busy"),
        refused(0, "harness_limit", "")
      )) {
        expect_identical(judge_accepted(x)$verdict, "inconclusive")
      }
    })

    test_that("deputy must repeat a recorded request for the recording to answer", {
      served <- gateway("t", list(), character(), 1)
      post <- function(path, bytes) {
        served$call(list(
          PATH_INFO = path,
          rook.input = list(read = function(...) bytes)
        ))
      }
      post(
        "/t/control/open/a",
        serialize(
          list(provider = "anthropic", replay = list(list(lane = "b", n = 1))),
          NULL
        )
      )
      got <- post("/t/a/anthropic/v1/messages", charToRaw(to_json(third)))
      expect_match(got$body, "harness_diverged")
      expect_identical(
        post("/wrong/a/anthropic/v1/messages", raw())$status,
        404L
      )
    })
  }
)

chosen <- commandArgs(TRUE)
if (!length(chosen)) {
  chosen <- names(groups)
}
for (group in groups[chosen]) {
  group()
}
unlink(keys_folder, recursive = TRUE)
