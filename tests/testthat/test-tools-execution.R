# How run_r_code and run_bash end, what they return, and what a model sees of
# it through an Agent.

code_agent <- function(
  ...,
  policy = NULL,
  env = parent.frame()
) {
  Agent$new(
    chat = create_mock_chat(),
    tools = tools_code(...),
    permissions = Permissions(r_code = TRUE, bash = TRUE),
    working_dir = withr::local_tempdir(.local_envir = env),
    context_policy = policy %||%
      ContextPolicy(offload_dir = withr::local_tempdir(.local_envir = env))
  )
}

test_that("a command stopped at its time limit returns its output so far", {
  skip_on_os("windows")
  result <- tool_run_bash(
    "echo step 1; echo oops >&2; sleep 20",
    timeout_seconds = 1
  )

  expect_match(result@error, "stopped at its time limit of 1 seconds")
  expect_match(result@error, "set timeout_seconds, up to 600", fixed = TRUE)
  expect_match(result@error, "Output:\nstep 1\n[stderr]\noops", fixed = TRUE)
})

test_that("R code stopped at its time limit returns its output so far", {
  skip_on_cran()
  # Starting R counts, and is slow while the machine is busy.
  result <- tool_run_r_code(
    "print('step 1'); message('note'); Sys.sleep(60)",
    timeout_seconds = 5
  )

  expect_match(result@error, "The R code was stopped at its time limit")
  expect_match(result@error, "step 1", fixed = TRUE)
  expect_match(result@error, "note", fixed = TRUE)
})

test_that("a stopped command leaves nothing running", {
  skip_on_os("windows")
  directory <- withr::local_tempdir()
  run_bash_impl(
    "(sleep 1.5; echo late > child) & sleep 1.5; echo late > parent",
    timeout_seconds = 0.7,
    working_dir = directory
  )
  Sys.sleep(1.5)
  expect_identical(list.files(directory), character())
})

test_that("stopped R code stops a program that hides its environment", {
  skip_on_os("windows")
  pid_file <- withr::local_tempfile()
  # callr finds children by an environment marker, which this child lacks, as
  # Chrome does on macOS. processx also starts it in a process group of its own.
  result <- run_r_code_impl(
    paste0(
      "child <- processx::process$new('sleep', '60', ",
      "env = c(PATH = '/bin:/usr/bin')); ",
      "writeLines(as.character(child$get_pid()), ",
      deparse(pid_file),
      "); Sys.sleep(60)"
    ),
    timeout_seconds = 3
  )
  expect_match(result@error, "stopped at its time limit", fixed = TRUE)

  # No handle means that the program is already gone.
  child <- tryCatch(
    ps::ps_handle(as.integer(readLines(pid_file))),
    no_such_process = function(condition) NULL
  )
  if (!is.null(child)) {
    withr::defer(try(ps::ps_kill(child), silent = TRUE))
    deadline <- Sys.time() + 5
    while (ps::ps_is_running(child) && Sys.time() < deadline) {
      Sys.sleep(0.01)
    }
  }
  expect_false(!is.null(child) && ps::ps_is_running(child))
})

test_that("a command returns while a program it started keeps running", {
  skip_on_os("windows")
  directory <- withr::local_tempdir()
  started <- proc.time()[["elapsed"]]
  result <- run_bash_impl(
    "(sleep 3; echo done > finished) & echo started",
    working_dir = directory
  )
  expect_identical(result, "started")
  expect_false(file.exists(file.path(directory, "finished")))
  expect_lt(proc.time()[["elapsed"]] - started, 3)

  deadline <- proc.time()[["elapsed"]] + 15
  while (
    !file.exists(file.path(directory, "finished")) &&
      proc.time()[["elapsed"]] < deadline
  ) {
    Sys.sleep(0.1)
  }
  expect_true(file.exists(file.path(directory, "finished")))
})

test_that("the host's maximum bounds the time a model asks for", {
  skip_on_os("windows")
  tools <- tools_code(timeout = 0.5, max_timeout = 1)
  slow <- "sleep 20"

  at_default <- tools[[2]](slow)
  expect_match(at_default@error, "limit of 0.5 seconds", fixed = TRUE)
  expect_match(at_default@error, "up to 1.", fixed = TRUE)

  at_most <- tools[[2]](slow, timeout_seconds = 120000)
  expect_match(at_most@error, "limit of 1 seconds", fixed = TRUE)
  expect_match(at_most@error, "the longest allowed", fixed = TRUE)
  for (tool in tools) {
    expect_match(
      tool@arguments@properties$timeout_seconds@description,
      "Default 0.5, at most 1.",
      fixed = TRUE
    )
    expect_error(
      tool("1", timeout_seconds = 0),
      "positive number",
      class = "ellmer_tool_reject"
    )
  }
})

test_that("bundles and presets pass time limits to the code tools", {
  limits <- function(tools) {
    limited <- lapply(tools, function(tool) {
      tool@arguments@properties$timeout_seconds
    })
    vapply(
      unname(Filter(Negate(is.null), limited)),
      function(argument) argument@description,
      character(1)
    )
  }
  documented <- "Seconds before the call is stopped. Default 30, at most 600."
  short <- "Seconds before the call is stopped. Default 10, at most 10."

  expect_identical(limits(list(tool_run_r_code)), documented)
  expect_identical(limits(tools_code()), rep(documented, 2))
  # A maximum below the default lowers the default too.
  expect_identical(limits(tools_code(max_timeout = 10)), rep(short, 2))
  expect_identical(limits(tools_all(max_timeout = 10)), rep(short, 2))
  expect_identical(limits(tools_preset("dev", max_timeout = 10)), rep(short, 2))
  expect_identical(
    limits(tools_preset("full", max_timeout = 10)),
    rep(short, 2)
  )
  expect_identical(limits(tools_preset("data", max_timeout = 10)), short)

  expect_error(
    tools_code(timeout = 900),
    "must not be more than",
    class = "deputy_error"
  )
  expect_error(tools_code(max_timeout = Inf), "positive and finite")
})

test_that("run_bash reports a failed command with its status and output", {
  skip_on_os("windows")
  result <- run_bash_impl("echo partial; echo broken >&2; exit 3")

  expect_identical(
    result@error,
    "The command exited with status 3.\nOutput:\npartial\n[stderr]\nbroken"
  )
  expect_identical(
    run_bash_impl("false")@error,
    "The command exited with status 1. It printed nothing."
  )
  missing <- run_bash_impl("nonexistent_command_xyz123")
  expect_match(missing@error, "status 127", fixed = TRUE)
  expect_match(missing@error, "nonexistent_command_xyz123", fixed = TRUE)
})

test_that("run_bash keeps standard error from a successful command", {
  skip_on_os("windows")
  expect_identical(
    run_bash_impl("echo done; echo note >&2"),
    "done\n[stderr]\nnote"
  )
  expect_identical(
    run_bash_impl("true"),
    "Command executed successfully (no output)"
  )
})

test_that("run_r_code returns output, messages, warnings and the last value", {
  skip_on_cran()
  result <- tool_run_r_code(
    "cat('one\\n'); message('two'); x <- as.integer('three'); cat('four\\n'); x"
  )

  expect_match(
    result,
    "^Output:\none\ntwo\nWarning.*NAs introduced by coercion.*\nfour\nResult:\n\\[1\\] NA$"
  )
})

test_that("run_r_code survives code that uses its variable names", {
  skip_on_cran()
  directory <- withr::local_tempdir()
  result <- run_r_code_impl(
    "result_file <- 'mine.txt'; code <- 1; value <- 2; code + value",
    working_dir = directory
  )

  expect_identical(result, "Result:\n[1] 3")
  expect_identical(list.files(directory), character())
})

test_that("run_r_code says when its process ended early", {
  skip_on_cran()
  result <- tool_run_r_code("cat('before\\n'); quit(status = 4)")

  expect_identical(
    result@error,
    "The R process ended early with status 4.\nOutput:\nbefore"
  )
})

test_that("a tool called on its own cuts the middle of a long output", {
  skip_on_os("windows")
  result <- run_bash_impl("seq 1 40000; echo last >&2")
  lines <- strsplit(result, "\n", fixed = TRUE)[[1]]
  marker <- grep("left out", lines)

  expect_lt(nchar(result), 33000)
  expect_identical(lines[[1]], "1")
  expect_identical(utils::tail(lines, 3), c("40000", "[stderr]", "last"))
  # Whole lines on both sides, and a true count of the ones between.
  before <- as.integer(lines[[marker - 1]])
  after <- as.integer(lines[[marker + 1]])
  counted <- regmatches(
    lines[[marker]],
    regexec("\\(([0-9,]+) lines", lines[[marker]])
  )
  expect_identical(
    as.integer(gsub(",", "", counted[[1]][[2]])),
    after - before - 1L
  )
})

test_that("output that isn't text can still be sent to a model", {
  skip_on_os("windows")
  result <- run_bash_impl("printf 'caf\\351 a\\000b\\r\\nend'")

  expect_identical(result, "caf<e9> ab\nend")
})

test_that("a command that floods its output is stopped", {
  skip_on_os("windows")
  local_mocked_bindings(code_output_stop_bytes = 1024^2)

  result <- run_bash_impl("yes")

  expect_match(result@error, "stopped after printing more than 1 MB")
  expect_lt(nchar(result@error), 33000)
})

test_that("R code whose result never stops printing is stopped", {
  local_mocked_bindings(code_output_stop_bytes = 1024^2)

  result <- run_r_code_impl(
    paste(
      "print.endless <- function(x, ...) repeat cat('more\\n')",
      "structure(1, class = 'endless')",
      sep = "\n"
    ),
    timeout_seconds = 20
  )

  expect_match(result@error, "stopped after printing more than 1 MB")
  expect_match(result@error, "Output:\nmore\nmore\n", fixed = TRUE)
  expect_lt(nchar(result@error), 33000)
})

test_that("an Agent's model sees both ends of a long result and can read it", {
  skip_on_os("windows")
  agent <- code_agent()

  ok <- agent$get_tools()$run_bash("seq 1 40000; echo FAILED")
  expect_match(ok, "preview:\n1\n2\n", fixed = TRUE)
  expect_match(ok, "40000\nFAILED\nCall deputy_read", fixed = TRUE)

  # A failure is saved like any other long result: a test run that fails with
  # a long log mustn't fill the context.
  failed <- agent$get_tools()$run_bash("seq 1 40000; echo FAILED; exit 1")
  expect_lt(nchar(failed@error), 5000)
  expect_match(
    failed@error,
    "exited with status 1.\nOutput:\n1\n2\n",
    fixed = TRUE
  )
  expect_match(failed@error, "40000\nFAILED\nCall deputy_read", fixed = TRUE)

  offset <- as.integer(sub(
    ".*from offset ([0-9]+) .*",
    "\\1",
    gsub("\n", " ", failed@error, fixed = TRUE)
  ))
  chunk <- agent$get_tools()$deputy_read_tool_result(
    tool_result_reference(failed),
    offset = offset,
    max_chars = 200
  )
  # The text as the command printed it, from where the preview stopped.
  expect_match(chunk, "content:\n[0-9]+\n[0-9]+\n")
  restored <- agent$restore_tool_result(failed)
  expect_match(restored@error, "39999\n40000\nFAILED$")
})

test_that("an Agent that saves no results still gets a bounded one", {
  skip_on_os("windows")
  agent <- code_agent(
    policy = ContextPolicy(
      max_tool_result_bytes = NULL,
      max_tool_result_images = NULL,
      max_tool_result_image_bytes = NULL
    )
  )

  result <- agent$get_tools()$run_bash("seq 1 40000")

  expect_lt(nchar(result), 33000)
  expect_match(result, "left out. To see them, send the output to a file")
})

# Runs one tool call through a real request loop and returns what the model
# received for it, with the Agent's own view of the run.
run_tool_call <- function(
  tool,
  arguments,
  via = c("run_sync", "stream_async"),
  limits = UsageLimits(),
  env = parent.frame()
) {
  via <- match.arg(via)
  server <- local_runtime_server(
    list(runtime_reply(tool = tool, arguments = arguments), runtime_reply()),
    .local_envir = env
  )
  agent <- Agent$new(
    chat = runtime_chat(server),
    tools = tools_all(),
    permissions = permissions_full(),
    usage_limits = limits,
    working_dir = withr::local_tempdir(.local_envir = env),
    context_policy = ContextPolicy(
      offload_dir = withr::local_tempdir(.local_envir = env)
    )
  )
  # ellmer warns the host about every failed call.
  expect_warning(
    if (identical(via, "run_sync")) {
      agent$run_sync("work")
    } else {
      drain_async(agent$stream_async("work"))
    },
    "Failed to evaluate 1 tool call"
  )
  sent <- server$requests()
  messages <- if (length(sent) > 1L) sent[[2L]]$body$messages
  list(
    result = agent$last_run(),
    text = if (length(messages)) messages[[length(messages)]]$content
  )
}

drain_async <- function(stream) {
  finished <- FALSE
  failure <- NULL
  promises::then(
    coro::async(function() {
      for (chunk in coro::await_each(stream)) {
        NULL
      }
    })(),
    function(value) finished <<- TRUE,
    function(error) {
      failure <<- error
      finished <<- TRUE
    }
  )
  deadline <- proc.time()[["elapsed"]] + 60
  while (!finished && proc.time()[["elapsed"]] < deadline) {
    later::run_now(0.05)
  }
  if (!is.null(failure)) {
    stop(failure)
  }
}

test_that("a model learns that its command ran, failed and what it printed", {
  skip_on_os("windows")
  for (via in c("run_sync", "stream_async")) {
    run <- run_tool_call(
      "run_bash",
      list(command = "echo begun; sleep 20", timeout_seconds = 1),
      via = via
    )
    expect_match(run$text, "stopped at its time limit of 1 seconds")
    expect_match(run$text, "Output:\nbegun", fixed = TRUE)
    # "Rejected" would say that nothing ran.
    expect_no_match(run$text, "rejected")
    ends <- Filter(function(e) identical(e$type, "tool_end"), run$result$events)
    expect_match(ends[[1L]]$tool_error, "stopped at its time limit")
  }
})

test_that("a call can't outlast the run's own time limit", {
  skip_on_os("windows")
  started <- proc.time()[["elapsed"]]

  run <- run_tool_call(
    "run_bash",
    list(command = "echo begun; sleep 40", timeout_seconds = 40),
    limits = UsageLimits(max_seconds = 3)
  )

  expect_lt(proc.time()[["elapsed"]] - started, 25)
  expect_identical(run$result$stop_reason, "time_limit")
  ends <- Filter(function(e) identical(e$type, "tool_end"), run$result$events)
  expect_match(ends[[1L]]$tool_error, "when this run's time limit was reached")
  expect_match(ends[[1L]]$tool_error, "begun", fixed = TRUE)
})
