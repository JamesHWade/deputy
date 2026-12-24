# The two result files. Everything in them has been through `tidy_message()` or
# is a count, a name or a status.

write_report <- function(results, skipped, ledger, info, dir) {
  dir.create(dir, recursive = TRUE, showWarnings = FALSE)
  json <- file.path(dir, "results.json")
  writeLines(
    jsonlite::toJSON(
      list(
        run = c(
          info,
          list(
            cost_usd = round(ledger$spent, 4),
            calls = ledger$calls,
            skipped = skipped
          )
        ),
        probes = unname(results)
      ),
      auto_unbox = TRUE,
      null = "null",
      pretty = TRUE,
      digits = NA
    ),
    json
  )
  cell <- function(text) {
    gsub("|", "\\|", gsub("[\r\n]+", " ", text), fixed = TRUE)
  }
  rows <- vapply(
    results,
    function(r) {
      sprintf(
        "| %s | %s | [%s](%s) | %s | **%s** | %s |",
        r$id,
        cell(r$question),
        cell(r$expected),
        r$source,
        cell(r$got),
        r$verdict,
        cell(r$means)
      )
    },
    ""
  )
  counts <- table(factor(
    vapply(results, `[[`, "", "verdict"),
    c("as documented", "not as documented", "inconclusive")
  ))
  lines <- c(
    "# History-edit probe results",
    "",
    sprintf(
      "%s. %s.",
      info$date,
      paste(sprintf("%d %s", counts, names(counts)), collapse = ", ")
    ),
    sprintf(
      "%d calls, about $%.2f: the usage the providers reported, with refused requests counted as if billed. ellmer %s, deputy at `%s`.",
      ledger$calls,
      ledger$spent,
      info$ellmer,
      info$deputy
    ),
    if (info$dry_run) {
      c(
        "",
        "**This was a dry run against a local server. It says nothing about the providers.**"
      )
    },
    "",
    "| Probe | Question | Documented | Got | Verdict | What it means for deputy |",
    "|---|---|---|---|---|---|",
    rows,
    "",
    if (length(skipped)) {
      c(
        paste0(
          "Not run: ",
          paste(
            sprintf("%s (%s)", names(skipped), unlist(skipped)),
            collapse = ", "
          ),
          "."
        ),
        ""
      )
    },
    "`results.json` has the evidence for each probe: status, error, `input_transformations`, usage, and the shape of the request without its text."
  )
  writeLines(lines, file.path(dir, "results.md"))
  c(file.path(dir, "results.md"), json)
}
