# Trusted one-shot R and shell tools.

# Seconds a call may take: when the model doesn't say, and at most.
code_timeout <- 30
code_max_timeout <- 600

# Bytes of output a result keeps. When the agent's ContextPolicy saves long
# results, the tool returns nearly everything and the policy decides what the
# model sees. Otherwise nothing would hold the rest, so the tool itself keeps
# only what fits.
code_output_bytes <- 32L * 1024L
code_output_saved_bytes <- 8L * 1024L * 1024L

# Output past this size stops the process, before it fills the disk.
code_output_stop_bytes <- 256 * 1024^2

# What each tool's child process runs, sent with `child_function()`. The code
# runs in the global environment, so it can't change this function's variables.
run_r_code_child <- function(code, result_file) {
  # Warnings appear as they happen, not after the result.
  base::options(warn = 1L)
  base::tryCatch(
    {
      value <- base::eval(base::parse(text = code), base::globalenv())
      utils::capture.output(base::print(value), file = result_file)
    },
    error = function(e) {
      base::cat("Error:", base::conditionMessage(e), file = result_file)
    }
  )
  base::invisible()
}

run_bash_child <- function(command) {
  suppressWarnings(system(command))
}

# Run `fun` in a new R process that writes to files, so that what it printed
# survives when it is stopped. Returns the finished process and why it was
# stopped: "time", "output", or NULL when it ended by itself. `written` are the
# files it writes to, whose total size is limited.
run_code_process <- function(
  fun,
  args,
  stdout,
  stderr,
  seconds,
  working_dir,
  env,
  written = c(stdout, stderr)
) {
  process <- tryCatch(
    callr::r_bg(
      fun,
      args,
      stdout = stdout,
      stderr = stderr,
      wd = working_dir,
      env = subprocess_env(env)
    ),
    error = function(e) {
      ellmer::tool_reject(paste("Could not start:", conditionMessage(e)))
    }
  )
  # Also reached when the user interrupts the wait.
  on.exit(stop_code_process(process), add = TRUE)
  now <- function() proc.time()[["elapsed"]]
  deadline <- now() + seconds
  stopped <- NULL
  while (process$is_alive()) {
    left <- deadline - now()
    if (left <= 0) {
      stopped <- "time"
      break
    }
    if (sum(file.size(written), na.rm = TRUE) > code_output_stop_bytes) {
      stopped <- "output"
      break
    }
    process$wait(ceiling(min(left * 1000, 200)))
  }
  list(process = process, stopped = stopped)
}

# Kill a process that is still running, with everything it started: its
# process group first, then children that left the group. A process that ended
# by itself may leave a server running in the background on purpose.
stop_code_process <- function(process) {
  if (process$is_alive()) {
    process$kill()
    tryCatch(process$kill_tree(), error = function(e) NULL)
  }
}

# Output as UTF-8 text with plain newlines and no final one. Bytes that aren't
# UTF-8 show as <xx>.
output_text <- function(bytes) {
  text <- rawToChar(bytes[bytes != as.raw(0L)])
  if (validUTF8(text)) {
    Encoding(text) <- "UTF-8"
  } else {
    text <- iconv(text, "UTF-8", "UTF-8", sub = "byte")
  }
  sub("\n$", "", gsub("\r\n", "\n", text, fixed = TRUE))
}

# The text in an output file. Of more than `max_bytes`, keep the beginning and
# the end, cut at line ends where there are any, and say what is missing.
read_output <- function(path, max_bytes) {
  size <- file.size(path)
  if (is.na(size) || size == 0) {
    return("")
  }
  connection <- file(path, open = "rb", raw = TRUE)
  on.exit(close(connection), add = TRUE)
  if (size <= max_bytes) {
    return(output_text(readBin(connection, "raw", n = size)))
  }
  newline <- as.raw(10L)
  half <- max_bytes %/% 2L
  head <- readBin(connection, "raw", n = half)
  left <- size - 2 * half
  lines <- 0
  while (left > 0) {
    skipped <- readBin(connection, "raw", n = min(left, 2^22))
    if (length(skipped) == 0L) {
      break
    }
    left <- left - length(skipped)
    lines <- lines + sum(skipped == newline)
  }
  tail <- readBin(connection, "raw", n = half)
  ends <- which(head == newline)
  if (length(ends)) {
    head <- head[seq_len(ends[[length(ends)]])]
  }
  starts <- which(tail == newline)
  if (length(starts)) {
    tail <- tail[-seq_len(starts[[1L]])]
    lines <- lines + 1
  }
  paste(
    output_text(head),
    sprintf(
      paste(
        "[... %s bytes (%s lines) left out. To see them, send the output to a",
        "file and read the part you need. ...]"
      ),
      format(size - length(head) - length(tail), big.mark = ","),
      format(lines, big.mark = ",")
    ),
    output_text(tail),
    sep = "\n"
  )
}

# The texts of a call's two output files, sharing `max_bytes`: a short one
# leaves its room to the other.
read_outputs <- function(first, second, max_bytes) {
  size <- function(path) if (file.exists(path)) file.size(path) else 0
  half <- max_bytes %/% 2L
  list(
    first = read_output(first, max(half, max_bytes - size(second))),
    second = read_output(second, max(half, max_bytes - size(first)))
  )
}

# The seconds a call gets: what the model asked for, up to the host's maximum
# and what is left of the run's own time limit.
code_seconds <- function(timeout_seconds, timeout, max_timeout, seconds_left) {
  asked <- timeout_seconds %||% timeout
  if (!is.numeric(asked) || length(asked) != 1L || is.na(asked) || asked <= 0) {
    ellmer::tool_reject("timeout_seconds must be a positive number of seconds.")
  }
  asked <- min(asked, max_timeout)
  list(
    seconds = min(asked, seconds_left),
    run_ended = seconds_left < asked,
    longest = max_timeout
  )
}

# What the model is told about a call that was stopped.
stopped_text <- function(what, stopped, limit) {
  if (identical(stopped, "output")) {
    return(sprintf(
      "%s was stopped after printing more than %d MB.",
      what,
      code_output_stop_bytes / 1024^2
    ))
  }
  seconds <- format(signif(limit$seconds, 3))
  if (limit$run_ended) {
    return(sprintf(
      "%s was stopped after %s seconds, when this run's time limit was reached.",
      what,
      seconds
    ))
  }
  paste(
    sprintf("%s was stopped at its time limit of %s seconds.", what, seconds),
    "Anything it had already changed stays changed.",
    if (limit$seconds < limit$longest) {
      sprintf(
        "If it needs longer, set timeout_seconds, up to %s.",
        format(limit$longest)
      )
    } else {
      "That is the longest allowed, so do the work in smaller steps."
    }
  )
}

# A call that ran but didn't succeed. Returned rather than signaled, so a long
# output is saved like any other result, and the model isn't told that the
# call was rejected when it did run.
code_failure <- function(reason, output) {
  ellmer::ContentToolResult(
    error = if (nzchar(output)) {
      paste0(reason, "\nOutput:\n", output)
    } else {
      paste(reason, "It printed nothing.")
    }
  )
}

run_r_code_impl <- function(
  code,
  timeout_seconds = NULL,
  working_dir = getwd(),
  env = NULL,
  timeout = code_timeout,
  max_timeout = code_max_timeout,
  saves_results = FALSE,
  seconds_left = Inf
) {
  limit <- code_seconds(timeout_seconds, timeout, max_timeout, seconds_left)
  # Printed output, messages and warnings share one file, in order.
  printed <- tempfile("deputy-r-", fileext = ".txt")
  result <- tempfile("deputy-r-result-", fileext = ".txt")
  on.exit(unlink(c(printed, result)), add = TRUE)
  run <- run_code_process(
    # The code sees the child's attached packages, as at an R prompt.
    fun = child_function(run_r_code_child, globalenv()),
    args = list(code = code, result_file = result),
    stdout = printed,
    stderr = "2>&1",
    seconds = limit$seconds,
    working_dir = working_dir,
    env = env,
    written = c(printed, result)
  )
  text <- read_outputs(
    printed,
    result,
    if (saves_results) code_output_saved_bytes else code_output_bytes
  )
  if (!is.null(run$stopped)) {
    return(code_failure(
      stopped_text("The R code", run$stopped, limit),
      # The result is there when printing it is what ran long.
      paste(Filter(nzchar, text), collapse = "\n")
    ))
  }
  status <- run$process$get_exit_status()
  if (!identical(status, 0L)) {
    return(code_failure(
      paste0("The R process ended early with status ", status, "."),
      text$first
    ))
  }

  parts <- c(
    if (nzchar(text$first)) c("Output:", text$first),
    if (nzchar(text$second)) c("Result:", text$second)
  )
  if (length(parts) == 0) {
    return("Code executed successfully (no output)")
  }
  paste(parts, collapse = "\n")
}

run_bash_impl <- function(
  command,
  timeout_seconds = NULL,
  working_dir = getwd(),
  env = NULL,
  timeout = code_timeout,
  max_timeout = code_max_timeout,
  saves_results = FALSE,
  seconds_left = Inf
) {
  limit <- code_seconds(timeout_seconds, timeout, max_timeout, seconds_left)
  # The shell inherits the child's output streams.
  stdout <- tempfile("deputy-bash-", fileext = ".txt")
  stderr <- tempfile("deputy-bash-err-", fileext = ".txt")
  on.exit(unlink(c(stdout, stderr)), add = TRUE)
  run <- run_code_process(
    fun = child_function(run_bash_child),
    args = list(command = command),
    stdout = stdout,
    stderr = stderr,
    seconds = limit$seconds,
    working_dir = working_dir,
    env = env
  )
  text <- read_outputs(
    stdout,
    stderr,
    if (saves_results) code_output_saved_bytes else code_output_bytes
  )
  text <- paste(
    c(
      if (nzchar(text$first)) text$first,
      if (nzchar(text$second)) c("[stderr]", text$second)
    ),
    collapse = "\n"
  )
  if (!is.null(run$stopped)) {
    return(code_failure(stopped_text("The command", run$stopped, limit), text))
  }
  # A non-zero exit is a failed step: the model sees the status and the output.
  status <- tryCatch(run$process$get_result(), error = function(e) NA_integer_)
  if (!identical(status, 0L)) {
    return(code_failure(
      paste0("The command exited with status ", status, "."),
      text
    ))
  }
  if (nzchar(text)) text else "Command executed successfully (no output)"
}

# The `timeout_seconds` argument both code tools give the model.
timeout_seconds_type <- function(timeout, max_timeout) {
  ellmer::type_number(
    sprintf(
      "Seconds before the call is stopped. Default %s, at most %s.",
      format(timeout),
      format(max_timeout)
    ),
    required = FALSE
  )
}

new_tool_run_r_code <- function(
  env = NULL,
  timeout = code_timeout,
  max_timeout = code_max_timeout
) {
  tool <- ellmer::tool(
    fun = function(code, timeout_seconds = NULL) {
      run_r_code_impl(
        code,
        timeout_seconds,
        env = env,
        timeout = timeout,
        max_timeout = max_timeout
      )
    },
    name = "run_r_code",
    description = paste(
      "Run R code in a new R process. Returns what it prints, its messages",
      "and warnings, and the value of the last expression; plots are not",
      "shown. Use it to compute, analyze data or check an R result. Nothing",
      "carries over between calls: load packages and data again, or save to",
      "a file. The code can use the user's files and network: a separate",
      "process is not an OS security sandbox."
    ),
    arguments = list(
      code = ellmer::type_string("R code to run"),
      timeout_seconds = timeout_seconds_type(timeout, max_timeout)
    ),
    annotations = ellmer::tool_annotations(
      read_only_hint = FALSE,
      destructive_hint = TRUE,
      open_world_hint = TRUE
    )
  )
  attr(tool, "deputy_workspace_runner") <-
    function(
      arguments,
      working_dir,
      saves_results = FALSE,
      seconds_left = Inf
    ) {
      run_r_code_impl(
        arguments$code,
        arguments$timeout_seconds,
        working_dir = working_dir,
        env = env,
        timeout = timeout,
        max_timeout = max_timeout,
        saves_results = saves_results,
        seconds_left = seconds_left
      )
    }
  # Deputy's own tool; see mark_native_tool().
  mark_native_tool(tool)
}

#' Execute R code
#'
#' @description
#' A tool that runs model-written R code and returns its printed output and
#' value. Each call starts a fresh R process, so nothing carries over between
#' calls; for a persistent session, use [RSession].
#'
#' A call is stopped after 30 seconds, or after the time the model asks for, up
#' to 10 minutes. Set your own limits with [tools_code()]. Your R session waits
#' while the code runs.
#'
#' The code runs with your user account's access to files and the network. The
#' separate process protects your R session from crashes; it is not a sandbox.
#' The default permissions deny this tool; allow it with `r_code = TRUE` in
#' [Permissions()]. For an OS sandbox, use [mcp_console_connection()].
#'
#' The process doesn't inherit your environment variables, and R there doesn't
#' read `.Renviron`; a project `.Rprofile` still runs. It gets the variables
#' that locate programs, libraries, locales and temporary files. To pass
#' others, use [tools_code()] with `env`.
#' This keeps keys out of what the code is given, not out of its reach: code
#' running as your user account can still read your R session's starting
#' environment through the operating system, and any file your account can
#' read, `.Renviron` included. To keep keys from the code, run it under an
#' account that can't read them, or in a sandbox.
#'
#' @format A tool definition created with `ellmer::tool()`.
#' @return One string: what the code printed, with its messages and warnings,
#'   then the printed value of its last expression. When the code was stopped
#'   or its R process crashed, an [ellmer::ContentToolResult] whose `error`
#'   says so and holds the output so far.
#'
#'   In an agent, a long result is saved as its [ContextPolicy] says, and the
#'   model sees the beginning, the end and a reference to the rest. Otherwise
#'   the middle of an output over 32 KB is left out.
#'
#' @param code R code to run.
#' @param timeout_seconds Seconds before the code is stopped.
#'
#' @examples
#' \dontrun{
#' agent <- Agent$new(
#'   chat = ellmer::chat("openai/gpt-6.2-sol"),
#'   tools = list(tool_run_r_code),
#'   permissions = Permissions(r_code = TRUE)
#' )
#' }
#'
#' @export
tool_run_r_code <- new_tool_run_r_code()

new_tool_run_bash <- function(
  env = NULL,
  timeout = code_timeout,
  max_timeout = code_max_timeout
) {
  tool <- ellmer::tool(
    fun = function(command, timeout_seconds = NULL) {
      run_bash_impl(
        command,
        timeout_seconds,
        env = env,
        timeout = timeout,
        max_timeout = max_timeout
      )
    },
    name = "run_bash",
    description = paste(
      "Run a shell command with sh. Returns its output, with standard error",
      "after a [stderr] line. Use it for programs such as git, tests and",
      "builds; prefer a dedicated tool to read, search or edit files. Each",
      "call starts in the working directory, and cd and variables don't",
      "carry over. Commands get no input, so use flags that skip prompts.",
      "It has the user's access and no sandbox: don't delete or overwrite",
      "anything the task doesn't call for."
    ),
    arguments = list(
      command = ellmer::type_string("Command to run"),
      timeout_seconds = timeout_seconds_type(timeout, max_timeout)
    ),
    annotations = ellmer::tool_annotations(
      read_only_hint = FALSE,
      destructive_hint = TRUE,
      open_world_hint = TRUE
    )
  )
  attr(tool, "deputy_workspace_runner") <-
    function(
      arguments,
      working_dir,
      saves_results = FALSE,
      seconds_left = Inf
    ) {
      run_bash_impl(
        arguments$command,
        arguments$timeout_seconds,
        working_dir = working_dir,
        env = env,
        timeout = timeout,
        max_timeout = max_timeout,
        saves_results = saves_results,
        seconds_left = seconds_left
      )
    }
  # Deputy's own tool; see mark_native_tool().
  mark_native_tool(tool)
}

#' Execute bash commands
#'
#' @description
#' A tool that runs a shell command and returns its output. The model can run
#' any command your user account can, and nothing is sandboxed. The default
#' permissions deny this tool; allow it with `bash = TRUE` in [Permissions()].
#'
#' A command is stopped after 30 seconds, or after the time the model asks for,
#' up to 10 minutes. Set your own limits with [tools_code()]. Your R session
#' waits while the command runs.
#'
#' The command doesn't inherit your environment variables. It gets the
#' variables that locate programs, libraries, locales and temporary files. To
#' pass others, use [tools_code()] with `env`.
#' This keeps keys out of what the code is given, not out of its reach: code
#' running as your user account can still read your R session's starting
#' environment through the operating system, and any file your account can
#' read, `.Renviron` included. To keep keys from the code, run it under an
#' account that can't read them, or in a sandbox.
#'
#' @format A tool definition created with `ellmer::tool()`.
#' @return The command's output as one string, with standard error after a
#'   `[stderr]` line. When the command exits with a non-zero status or is
#'   stopped, an [ellmer::ContentToolResult] whose `error` says so and holds
#'   the output so far; the model sees a failed tool call.
#'
#'   In an agent, a long result is saved as its [ContextPolicy] says, and the
#'   model sees the beginning, the end and a reference to the rest. Otherwise
#'   the middle of an output over 32 KB is left out.
#'
#' @param command The shell command to run.
#' @param timeout_seconds Seconds before the command is stopped.
#'
#' @examples
#' \dontrun{
#' agent <- Agent$new(
#'   chat = ellmer::chat("openai/gpt-6.2-sol"),
#'   tools = list(tool_run_bash),
#'   permissions = Permissions(bash = TRUE)
#' )
#' }
#'
#' @export
tool_run_bash <- new_tool_run_bash()
