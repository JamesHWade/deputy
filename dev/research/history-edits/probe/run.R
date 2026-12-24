# Live probes for deputy's history edits (#318). See README.md.
#
# Rscript run.R --anthropic-key-file F --openai-key-file F --gemini-key-file F
#               [--only C1,C2] [--max-usd 1.50] [--out DIR] [--dry-run]

here <- dirname(normalizePath(sub(
  "^--file=",
  "",
  grep("^--file=", commandArgs(), value = TRUE)[1]
)))
code <- file.path(here, "R")
for (file in list.files(code, "[.]R$", full.names = TRUE)) {
  source(file)
}
forget_keys()

fail <- function(...) {
  message(...)
  quit(status = 2)
}

opts <- list(only = names(PROBES), max_usd = 1.50, dry_run = FALSE, out = NULL)
key_files <- list()
args <- commandArgs(TRUE)
while (length(args)) {
  flag <- args[[1]]
  if (flag == "--dry-run") {
    opts$dry_run <- TRUE
    args <- args[-1]
    next
  }
  if (length(args) < 2) {
    fail("No value for ", flag)
  }
  value <- args[[2]]
  provider <- sub("^--(.*)-key-file$", "\\1", flag)
  if (provider %in% names(KEY_VARS)) {
    key_files[[provider]] <- normalizePath(value, mustWork = FALSE)
  } else if (flag == "--only") {
    opts$only <- toupper(trimws(strsplit(value, ",")[[1]]))
    unknown <- setdiff(opts$only, names(PROBES))
    if (length(unknown)) {
      fail("No probe is called ", paste(unknown, collapse = ", "))
    }
  } else if (flag == "--max-usd") {
    opts$max_usd <- suppressWarnings(as.numeric(value))
    if (is.na(opts$max_usd) || opts$max_usd <= 0) {
      fail("--max-usd needs an amount above zero")
    }
  } else if (flag == "--out") {
    opts$out <- value
  } else {
    fail("Unknown option ", flag)
  }
  args <- args[-(1:2)]
}

ids <- intersect(names(PROBES), opts$only)
root <- normalizePath(file.path(here, "..", "..", "..", ".."))
info <- list(
  date = format(Sys.time(), "%Y-%m-%d %H:%M"),
  dry_run = opts$dry_run,
  ellmer = as.character(utils::packageVersion("ellmer")),
  deputy = tryCatch(
    system2(
      "git",
      c("-C", shQuote(root), "rev-parse", "--short", "HEAD"),
      stdout = TRUE,
      stderr = FALSE
    ),
    error = function(e) "unknown"
  ),
  models = unique(c(unlist(MODELS), "claude-haiku-5-5")),
  prices_checked = PRICES_CHECKED,
  max_usd = opts$max_usd
)

if (opts$dry_run) {
  source(file.path(here, "dry-run.R"))
  quit(status = if (dry_run(code, root, ids, opts, info)) 0 else 1)
}

plan <- plan_run(ids, key_files)
skipped <- plan$skipped
if (length(skipped)) {
  cat(
    "Skipped, no key file: ",
    paste(names(skipped), collapse = ", "),
    "\n",
    sep = ""
  )
}
if (!length(plan$ids)) {
  fail("Nothing to run. Give at least one key file, or --dry-run.")
}
ids <- plan$ids
key_files <- plan$key_files
absent <- Filter(Negate(file.exists), key_files)
if (length(absent)) {
  fail("No such key file: ", paste(unlist(absent), collapse = ", "))
}

out <- opts$out %||%
  file.path(here, "results", format(Sys.time(), "%Y%m%d-%H%M%S"))
cat(sprintf(
  "Running %d probes. The limit is $%.2f.\n",
  length(ids),
  opts$max_usd
))
tryCatch(
  invisible(run_probes(
    code,
    root,
    ids,
    key_files,
    UPSTREAM,
    opts$max_usd,
    finish = function(done) {
      left <- setdiff(ids, names(done$results))
      skipped[left] <- "didn't finish"
      if (!length(done$results)) {
        return()
      }
      files <- write_report(done$results, skipped, done$ledger, info, out)
      cat(sprintf(
        "\n%d calls, about $%.2f, %d more stopped by the limit.\n%s\n",
        done$ledger$calls,
        done$ledger$spent,
        done$ledger$refused,
        paste(files, collapse = "\n")
      ))
    }
  )),
  error = function(e) fail(conditionMessage(e))
)
