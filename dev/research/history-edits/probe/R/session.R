# Starting the processes, waiting for them and collecting what they found.

# A port that nothing uses, and a token other programs can't guess.
new_address <- function() {
  token <- paste(sample(c(letters, 0:9), 24, TRUE), collapse = "")
  list(port = httpuv::randomPort(), token = token)
}

# Which probes can run with the key files given, and why the others can't.
plan_run <- function(ids, key_files) {
  provider <- vapply(PROBES[ids], `[[`, "", "provider")
  able <- provider %in% names(key_files)
  list(
    ids = ids[able],
    skipped = as.list(stats::setNames(
      sprintf("no %s key file", provider[!able]),
      ids[!able]
    )),
    key_files = key_files[intersect(names(key_files), provider)]
  )
}

start <- function(run, args, folder, name) {
  callr::r_bg(
    run,
    args,
    stdout = file.path(folder, paste0(name, ".out")),
    stderr = file.path(folder, paste0(name, ".err")),
    cleanup = TRUE
  )
}

await_server <- function(process, port) {
  for (i in 1:150) {
    if (!process$is_alive()) {
      error <- tryCatch(process$get_result(), error = function(e) {
        e$parent %||% e
      })
      why <- if (inherits(error, "condition")) {
        conditionMessage(error)
      } else {
        "it ended early"
      }
      stop("A local server didn't start: ", tidy_message(why), call. = FALSE)
    }
    open <- suppressWarnings(tryCatch(
      socketConnection("127.0.0.1", port, open = "r+", timeout = 1),
      error = function(e) NULL
    ))
    if (!is.null(open)) {
      close(open)
      return(invisible(TRUE))
    }
    Sys.sleep(0.2)
  }
  stop("A local server didn't start in 30 seconds.", call. = FALSE)
}

# Run probes against `upstream`. Returns what finished, also when a worker
# fails or the run is interrupted. `finish` gets the same list on the way out.
run_probes <- function(
  code,
  root,
  ids,
  key_files,
  upstream,
  max_usd,
  dry_run = FALSE,
  say = cat,
  finish = identity
) {
  folder <- tempfile("probe-")
  dir.create(folder)
  address <- new_address()
  results <- list()
  ledger <- start_ledger(max_usd)
  base <- sprintf("http://127.0.0.1:%d/%s", address$port, address$token)
  read_ledger <- function() {
    tryCatch(
      unserialize(httr2::resp_body_raw(httr2::req_perform(httr2::request(paste0(
        base,
        "/control/ledger"
      ))))),
      error = function(e) as.list(ledger)
    )
  }
  collect <- function() {
    files <- list.files(folder, "[.]rds$", full.names = TRUE)
    found <- unlist(lapply(files, readRDS), recursive = FALSE)
    found[intersect(ids, names(found))]
  }

  server <- start(
    gateway_process,
    list(
      code,
      address$port,
      address$token,
      key_files,
      upstream,
      max_usd,
      dry_run
    ),
    folder,
    "gateway"
  )
  workers <- list()
  on.exit({
    out <- list(results = collect(), ledger = read_ledger())
    for (process in c(workers, list(server))) {
      process$kill()
    }
    finish(out)
    unlink(folder, recursive = TRUE)
  })
  await_server(server, address$port)

  providers <- unique(vapply(PROBES[ids], `[[`, "", "provider"))
  for (provider in providers) {
    mine <- Filter(function(id) PROBES[[id]]$provider == provider, ids)
    out <- file.path(folder, paste0(provider, ".rds"))
    workers[[provider]] <- start(
      worker_process,
      list(code, root, provider, mine, base, out),
      folder,
      provider
    )
  }
  shown <- stats::setNames(integer(length(workers)), names(workers))
  repeat {
    alive <- vapply(workers, function(process) process$is_alive(), NA)
    for (provider in names(workers)) {
      lines <- readLines(
        file.path(folder, paste0(provider, ".out")),
        warn = FALSE
      )
      new <- utils::tail(lines, length(lines) - shown[[provider]])
      if (length(new)) {
        say(paste0(new, "\n"), sep = "")
      }
      shown[[provider]] <- length(lines)
    }
    if (!any(alive)) {
      break
    }
    if (!server$is_alive()) {
      say("The local gateway stopped, so the run ends here.\n")
      break
    }
    Sys.sleep(0.2)
  }
  for (provider in names(workers)) {
    error <- tryCatch(
      {
        if (!workers[[provider]]$is_alive()) {
          workers[[provider]]$get_result()
        }
        NULL
      },
      error = function(e) conditionMessage(e$parent %||% e)
    )
    if (!is.null(error)) {
      say(sprintf("The %s probes stopped: %s\n", provider, tidy_message(error)))
    }
  }
  list(results = collect(), ledger = read_ledger())
}
