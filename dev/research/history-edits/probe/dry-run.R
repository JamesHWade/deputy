# --dry-run: every probe against a local server that plays the providers, once
# behaving as documented and once doing the opposite. The rules are right if
# they notice. A third pass checks that a bad baseline makes the rest unclear.
# Uses made-up keys and makes no outside request.

expected_verdict <- function(id, pass) {
  # A baseline probe has no edit, so "opposite" has nothing to turn around.
  baseline <- id %in% c("C1", "O1")
  switch(
    pass,
    documented = "as documented",
    opposite = if (baseline) "as documented" else "not as documented",
    dirty = if (baseline) "not as documented" else "inconclusive"
  )
}

fake_keys <- function(folder) {
  dir.create(folder, showWarnings = FALSE)
  prefix <- c(
    anthropic = "sk-ant-api03-",
    openai = "sk-proj-",
    gemini = "AIzaSy"
  )
  lapply(stats::setNames(names(KEY_VARS), names(KEY_VARS)), function(provider) {
    file <- file.path(folder, provider)
    writeLines(
      paste0(
        prefix[[provider]],
        paste(sample(c(letters, LETTERS, 0:9), 40, TRUE), collapse = "")
      ),
      file
    )
    file
  })
}

# Run `ids` against one variant of the fake providers.
run_fake <- function(
  code,
  root,
  ids,
  variant,
  key_files,
  max_usd = 5,
  say = cat,
  ...
) {
  port <- httpuv::randomPort()
  folder <- tempfile("fake-")
  dir.create(folder)
  server <- start(fake_process, list(code, port), folder, "fake")
  on.exit({
    server$kill()
    unlink(folder, recursive = TRUE)
  })
  await_server(server, port)
  upstream <- sprintf(
    "http://127.0.0.1:%d/%s/%s",
    port,
    variant,
    names(KEY_VARS)
  )
  names(upstream) <- names(KEY_VARS)
  run_probes(
    code,
    root,
    ids,
    key_files,
    upstream,
    max_usd,
    dry_run = TRUE,
    say = say,
    ...
  )
}

dry_run <- function(code, root, ids, opts, info) {
  keys <- tempfile("keys-")
  key_files <- fake_keys(keys)
  on.exit(unlink(keys, recursive = TRUE))
  right <- TRUE
  for (pass in c("documented", "opposite", "dirty")) {
    run <- if (pass == "dirty") {
      intersect(ids, c("C1", "C2", "O1", "O2"))
    } else {
      ids
    }
    if (!length(run)) {
      next
    }
    cat(sprintf("\n== The fake providers: %s\n", pass))
    done <- run_fake(code, root, run, pass, key_files)
    wrong <- Filter(
      function(id) {
        !identical(done$results[[id]]$verdict, expected_verdict(id, pass))
      },
      run
    )
    cat(sprintf(
      "%d of %d verdicts right\n",
      length(run) - length(wrong),
      length(run)
    ))
    if (length(wrong)) {
      cat("WRONG: ", paste(wrong, collapse = ", "), "\n", sep = "")
      right <- FALSE
    }
    if (pass == "documented") {
      out <- opts$out %||%
        file.path(dirname(tempdir()), paste0("probe-dry-run-", Sys.getpid()))
      files <- write_report(done$results, list(), done$ledger, info, out)
      ledger <- done$ledger
    }
  }
  cat(sprintf(
    "\nA live run of these probes makes about %d calls and costs about $%.2f.\nIf every reply ran to its cap, about $%.2f. --max-usd stops it either way.\n",
    ledger$calls,
    ledger$guess,
    ledger$bound
  ))
  cat("Sample report: ", normalizePath(files[[1]]), "\n", sep = "")
  right
}
