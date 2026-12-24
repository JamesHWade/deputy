# Background tasks: delegations to retained agents whose tool call returns
# before the delegation settles (ADR-0038). A task is an ordinary retained
# continuation; this file only keeps the owner's task registry, decides when
# each tool call resolves, and says what becomes of the tasks when the owner's
# pass ends: an answered run waits for them and gives the model their results
# (background_hand_back()), and any other stops them (background_join()).

# `message` is plain text, not a cli template.
background_abort <- function(message, ...) {
  abort_deputy(
    cli_escape(message),
    class = c("background_task", "conversation"),
    ...
  )
}

#' Create tools for running retained agents in the background
#'
#' Lets `owner`'s model start tasks on retained agents and keep working while
#' they run. The model gets five tools:
#'
#' * `task_start(agent, task)` starts a task and returns a task ID at once.
#' * `task_status(task_ids)` reports each task's state and progress.
#' * `task_wait(task_ids, until)` waits until a task finishes and returns the
#'   finished tasks' outcomes. It makes no model request while it waits.
#' * `task_follow_up(task_id, task)` sends another task to the same agent,
#'   which keeps its conversation.
#' * `task_cancel(task_id, reason)` asks a task to stop.
#'
#' Each task is a call to a retained agent, like `owner$continue_agent()`: the
#' agent keeps its own permissions, each of its tool calls is also checked
#' against the owner's current permissions and tool hooks, and its work can be
#' followed with `owner$observe_subagents()` and `owner$inspect_subagents()`.
#' An agent runs one task at a time, so a task for a busy agent waits its turn.
#'
#' Tasks belong to the run that started them. When the owner's model answers
#' before it has read the result of every task, the run waits for the tasks
#' still open, sends the model all the results it has not read in one message,
#' and lets it go on, with its tools. The result's `response` is its last
#' answer. A task that failed is reported too; a task the model cancelled is
#' not waited for. While the run waits it records a `"background_wait"`
#' [AgentEvent] and calls `Notification` hooks. This makes a run longer, and
#' costs a request that includes the whole conversation.
#'
#' A run that ends in another way (a token or cost limit, any limit with
#' `on_exceed = "stop"`, an error, `owner$interrupt()`, a hook that stops it)
#' cancels its open tasks and waits for them to stop, so its usage includes
#' theirs. Use `owner$background_tasks()` to see every task of the latest run.
#'
#' A run that stops to answer with what it has, because
#' `owner$request_wrap_up()` was called or it reached a request, tool-call or
#' time limit, asks its running tasks to wrap up as well. It waits up to a
#' minute (`options(deputy.wrap_up_grace = )`, in seconds) for their answers and
#' passes them to the model. Tasks still running after that are cancelled, and
#' tasks still waiting for their agent never start.
#'
#' Use [delegation_tool()] instead when the model needs the agent's answer
#' before it can go on, and a [LeadAgent]'s `$parallel_delegate()` for one reply
#' each from several subagents with no tools. See
#' `vignette("background-tasks")`.
#'
#' @section Budgets:
#' Each task's `usage_limits` are set aside from the owner's run when the task
#' starts and returned, less what the task used, when it finishes. That
#' includes one more request, for the task to answer if it reaches its limit,
#' unless its `on_exceed` is `"stop"` or `"error"`: a task limited to 3 requests
#' sets aside 4. The owner's own requests and tool calls can't use what is set aside, so
#' together they stay within the run's request and tool-call limits, plus the
#' owner's own answer request. A task that would leave
#' the owner nothing under one of its run's limits is refused, so give
#' `usage_limits` a value for each limit the owner's run has. Token and cost
#' limits are checked after each response, so the owner and each running task
#' can each overshoot them by one response.
#'
#' @param owner The [Agent] whose model gets the tools. Register them on this
#'   agent only. It can't be a member of, or the owner of, a delegation graph,
#'   and can't have a [TrustedResults] policy.
#' @param agents A named character vector or list of handles from
#'   [adopt_chat()] or `owner$retain_agent()`. The names are what the model
#'   calls the agents.
#' @param usage_limits [UsageLimits] for each task. A task also can't exceed
#'   the agent's remaining budget or the owner run's.
#' @param descriptions Optional named character vector telling the model what
#'   each agent is for.
#' @param max_active Maximum number of tasks waiting or running at once.
#'   Further starts are refused until one finishes.
#' @param max_tasks Maximum number of tasks in one run of `owner`.
#' @return A named list of ellmer tools for `owner$register_tools()`.
#' @examples
#' \dontrun{
#' lead <- Agent$new(ellmer::chat("anthropic/claude-sonnet-5-5"))
#' analyst <- adopt_chat(
#'   ellmer::chat("openai/gpt-6.2-sol"),
#'   owner = lead,
#'   permissions = permissions_readonly(),
#'   usage_limits = UsageLimits(max_requests = 20),
#'   history = "fresh",
#'   callbacks = "replace",
#'   name = "analyst"
#' )
#' lead$register_tools(background_tools(
#'   lead,
#'   agents = c(analyst = analyst),
#'   usage_limits = UsageLimits(max_requests = 5)
#' ))
#' }
#' @export
background_tools <- function(
  owner,
  agents,
  usage_limits,
  descriptions = NULL,
  max_active = 4L,
  max_tasks = 16L
) {
  validated <- background_validate_tools_args(
    owner = owner,
    agents = agents,
    usage_limits = usage_limits,
    descriptions = descriptions,
    max_active = max_active,
    max_tasks = max_tasks
  )
  private <- agent_private(owner)
  state <- new.env(parent = emptyenv())
  state$agents <- validated$agents
  state$limits <- usage_limits
  state$max_active <- validated$max_active
  state$max_tasks <- validated$max_tasks
  state$tasks <- list()
  state$waiters <- list()
  state$settled <- 0L
  private$.background <- state

  background_build_tools(owner, names(validated$agents), descriptions)
}

background_validate_tools_args <- function(
  owner,
  agents,
  usage_limits,
  descriptions,
  max_active,
  max_tasks
) {
  if (!inherits(owner, "Agent")) {
    background_abort("owner must be an Agent.")
  }
  private <- agent_private(owner)
  background_check_owner(owner)
  agents <- unlist(as.list(agents))
  names <- names(agents)
  if (
    !is.character(agents) ||
      !length(agents) ||
      is.null(names) ||
      anyNA(names) ||
      !all(nzchar(trimws(names))) ||
      anyDuplicated(names) ||
      anyDuplicated(unname(agents))
  ) {
    background_abort(
      "agents must name each retained agent's handle once, with unique names."
    )
  }
  for (handle in agents) {
    conversation_entry(owner, handle)
  }
  if (!is.null(descriptions)) {
    if (
      !is.character(descriptions) ||
        anyNA(descriptions) ||
        is.null(names(descriptions)) ||
        !all(names(descriptions) %in% names)
    ) {
      background_abort(
        "descriptions must be a character vector named after agents."
      )
    }
  }
  if (!S7::S7_inherits(usage_limits, UsageLimits)) {
    background_abort("usage_limits must be created with UsageLimits().")
  }
  max_active <- validate_positive_int(max_active, "max_active")
  max_tasks <- validate_positive_int(max_tasks, "max_tasks")
  if (
    is.null(max_active) ||
      is.null(max_tasks) ||
      max_active < 1L ||
      max_tasks < 1L
  ) {
    background_abort("max_active and max_tasks must be finite and positive.")
  }
  current <- private$.background
  if (!is.null(current) && background_unsettled(current)) {
    background_abort(
      "Wait for this agent's background tasks before replacing its tools."
    )
  }
  list(agents = agents, max_active = max_active, max_tasks = max_tasks)
}

background_build_tools <- function(owner, names, descriptions) {
  roster <- vapply(
    names,
    function(name) {
      text <- if (name %in% names(descriptions)) descriptions[[name]] else NULL
      if (is.null(text)) name else paste0(name, ": ", text)
    },
    character(1)
  )
  tools <- list(
    background_tool(
      owner,
      "task_start",
      paste0(
        "Start a task for a specialist and get a task_id back at once. The ",
        "specialist works in the background, so this is worth using when you ",
        "have other work to do meanwhile or several tasks that can run side by ",
        "side. A specialist runs one task at a time and remembers its earlier ",
        "ones; a task for a busy specialist waits its turn. task_wait returns ",
        "results. If you answer while tasks are unfinished, their results are ",
        "sent to you when they are done, and you can answer again. ",
        "Specialists: ",
        paste(roster, collapse = "; "),
        "."
      ),
      list(
        agent = ellmer::type_enum(
          unname(names),
          "Name of the specialist"
        ),
        task = ellmer::type_string("The brief for this task")
      ),
      invoke = function(arguments, correlation) {
        background_start(owner, arguments$agent, arguments$task, correlation)
      }
    ),
    background_tool(
      owner,
      "task_follow_up",
      paste0(
        "Send another task to the specialist that ran task_id, which ",
        "remembers that task. Worth using to build on a result or to ask about ",
        "it. Returns a new task_id at once. If the specialist is busy, the new ",
        "task waits its turn."
      ),
      list(
        task_id = ellmer::type_string("A task_id from task_start"),
        task = ellmer::type_string("The follow-up brief")
      ),
      invoke = function(arguments, correlation) {
        task <- background_lookup(owner, arguments$task_id)
        background_start(
          owner,
          task$agent,
          arguments$task,
          correlation,
          previous = task$task_id
        )
      }
    ),
    background_tool(
      owner,
      "task_status",
      paste0(
        "Report the state and progress of background tasks, without their ",
        "results and without waiting. Worth using to decide whether to go on ",
        "with a task. task_wait is the way to wait for one."
      ),
      list(
        task_ids = ellmer::type_array(
          ellmer::type_string(),
          "Tasks to report; omit for all tasks of this run",
          required = FALSE
        )
      ),
      control = function(arguments) {
        background_status(owner, arguments$task_ids)
      },
      read_only = TRUE,
      polling = TRUE
    ),
    background_tool(
      owner,
      "task_wait",
      paste0(
        "Wait for background tasks and return the results of those that have ",
        "finished. Worth using when you need a result before you can go on. ",
        "With until = 'any' (the default) it returns as soon as one of the ",
        "tasks has finished; with 'all', once all have. Returns at once if ",
        "nothing is pending."
      ),
      list(
        task_ids = ellmer::type_array(
          ellmer::type_string(),
          "Tasks to wait for; omit for every task not yet collected",
          required = FALSE
        ),
        until = ellmer::type_enum(
          c("any", "all"),
          "Return after any task or all tasks finish",
          required = FALSE
        )
      ),
      control = function(arguments) {
        background_wait(owner, arguments$task_ids, arguments$until)
      },
      read_only = TRUE
    ),
    background_tool(
      owner,
      "task_cancel",
      paste0(
        "Ask a background task to stop. Worth using when you no longer need ",
        "its result: a cancelled task is not waited for when you answer, and ",
        "its result is not sent to you. It stops after the step it is in. A ",
        "task that already finished is left as it is."
      ),
      list(
        task_id = ellmer::type_string("The task to cancel"),
        reason = ellmer::type_string(
          "Why the task is no longer needed",
          required = FALSE
        )
      ),
      control = function(arguments) {
        background_cancel(owner, arguments$task_id, arguments$reason)
      }
    )
  )
  stats::setNames(tools, vapply(tools, function(tool) tool@name, character(1)))
}

background_check_owner <- function(owner) {
  private <- owner$.__enclos_env__$private
  if (!is.null(private$.delegation_tree)) {
    background_abort(
      "Background tasks are not available to an agent in a delegation graph."
    )
  }
  if (!is.null(private$.conversation_owner)) {
    background_abort("A retained agent cannot start background tasks.")
  }
  invisible(NULL)
}

# All five tools are composition tools of `owner`: they run only as the
# owner's governed tool call and are refused on any other agent. Only the two
# that start a delegation claim a delegation ID (`invoke`); the others are
# controls on the owner's task registry.
background_tool <- function(
  owner,
  name,
  description,
  arguments,
  invoke = NULL,
  control = NULL,
  read_only = FALSE,
  polling = FALSE
) {
  # Called directly, outside the owner's governed tool call, the tool refuses.
  formals <- rep(list(NULL), length(arguments))
  names(formals) <- names(arguments)
  for (argument in names(arguments)) {
    if (isTRUE(arguments[[argument]]@required)) {
      formals[argument] <- list(rlang::missing_arg())
    }
  }
  tool <- ellmer::tool(
    rlang::new_function(
      formals,
      quote(background_abort(
        "Background task tools require their owner's active governed run."
      )),
      environment()
    ),
    name = name,
    description = description,
    arguments = arguments,
    annotations = rlang::inject(ellmer::tool_annotations(
      read_only_hint = read_only,
      destructive_hint = FALSE,
      open_world_hint = FALSE,
      idempotent_hint = FALSE,
      !!!if (polling) list(polling_hint = TRUE)
    ))
  )
  attr(tool, "deputy_composition_owner") <- owner
  attr(tool, "deputy_internal_tool") <- deputy_composition_tool_marker
  if (is.function(invoke)) {
    attr(tool, "deputy_background_invoke") <- invoke
  } else {
    attr(tool, "deputy_background_control") <- control
  }
  tool
}

# Whether a composition tool starts a delegation, and so needs an ID for one.
composition_tool_delegates <- function(tool) {
  if (is.null(tool)) {
    return(FALSE)
  }
  source <- runtime_source_tool(tool)
  !is.null(attr(source, "deputy_composition_owner", exact = TRUE)) &&
    is.null(attr(source, "deputy_background_control", exact = TRUE))
}

# Whether it starts one that runs in the background, within `background_tools()`
# limits of its own.
composition_tool_starts_background <- function(tool) {
  source <- runtime_source_tool(tool)
  !is.null(attr(source, "deputy_background_invoke", exact = TRUE))
}

background_state <- function(owner) {
  state <- owner$.__enclos_env__$private$.background
  if (is.null(state)) {
    background_abort("This agent has no background task tools.")
  }
  state
}

background_unsettled <- function(state) {
  any(vapply(state$tasks, function(task) !task$settled, logical(1)))
}

# Tasks of the owner's current run. The model can name no others.
background_run_tasks <- function(owner) {
  private <- owner$.__enclos_env__$private
  state <- background_state(owner)
  if (!isTRUE(private$run_active)) {
    return(list())
  }
  Filter(
    function(task) identical(task$run_id, private$current_run_id),
    state$tasks
  )
}

background_lookup <- function(owner, task_id) {
  if (!is_nonempty_string(task_id)) {
    ellmer::tool_reject("task_id must be one task ID from task_start.")
  }
  for (task in background_run_tasks(owner)) {
    if (identical(task$task_id, task_id)) {
      return(task)
    }
  }
  ellmer::tool_reject(paste0(
    "Unknown task: ",
    inspection_text(task_id, 128L),
    ". Only tasks started in this run can be used."
  ))
}

background_ids <- function(owner, task_ids) {
  ids <- unlist(task_ids, use.names = FALSE)
  if (is.null(ids) || !length(ids)) {
    return(NULL)
  }
  if (!is.character(ids) || anyNA(ids)) {
    ellmer::tool_reject("task_ids must be task IDs from task_start.")
  }
  lapply(unique(ids), function(id) background_lookup(owner, id))
}

# Refuse a reservation that would leave the owner nothing under a limit of its
# run: the owner could neither collect the task nor answer.
background_admission <- function(owner) {
  function(limits) {
    private <- owner$.__enclos_env__$private
    run_limits <- private$current_usage_limits %||% owner$usage_limits
    remaining <- usage_limits_remaining(
      run_limits,
      private$current_run_usage(),
      private$reserved_delegation_usage()
    )
    for (field in usage_limit_fields()) {
      left <- remaining[[field]]
      if (is.null(left) || is.na(left)) {
        next
      }
      asked <- if (identical(field, "max_requests")) {
        delegation_request_allowance(limits)
      } else {
        S7::prop(limits, field)
      }
      asked <- asked %||% left
      if (left - asked <= 0) {
        background_abort(paste0(
          "This task would set aside all that is left of the run's ",
          field,
          " (",
          format(left),
          "), leaving the lead none. Give background tasks a smaller ",
          field,
          " or wait for a task to finish."
        ))
      }
    }
    invisible(NULL)
  }
}

background_start <- function(
  owner,
  agent,
  brief,
  correlation,
  previous = NULL
) {
  private <- owner$.__enclos_env__$private
  state <- background_state(owner)
  reject <- function(error) {
    ellmer::tool_reject(paste0(
      "The task was not started: ",
      inspection_text(conditionMessage(error), 1024L)
    ))
  }
  tryCatch(background_check_owner(owner), deputy_error = reject)
  if (!is_nonempty_string(agent) || !agent %in% names(state$agents)) {
    ellmer::tool_reject(paste0(
      "Unknown specialist. Available: ",
      paste(names(state$agents), collapse = ", "),
      "."
    ))
  }
  tasks <- background_run_tasks(owner)
  if (length(tasks) >= state$max_tasks) {
    ellmer::tool_reject(paste0(
      "This run has reached its limit of ",
      state$max_tasks,
      " background tasks."
    ))
  }
  unsettled <- sum(vapply(tasks, function(task) !task$settled, logical(1)))
  if (unsettled >= state$max_active) {
    ellmer::tool_reject(paste0(
      "There are already ",
      unsettled,
      " background tasks waiting or running, the most allowed at once. ",
      "Wait for one with task_wait, or cancel one."
    ))
  }
  handle <- state$agents[[agent]]
  task <- new.env(parent = emptyenv())
  task$task_id <- new_deputy_id("task_")
  task$agent <- agent
  task$handle <- handle
  task$delegation_id <- correlation$delegation_id
  task$tool_call_id <- correlation$tool_call_id
  task$run_id <- private$current_run_id
  task$previous_task_id <- previous
  task$created_at <- Sys.time()
  task$settled <- FALSE
  task$settled_at <- as.POSIXct(NA_real_, origin = "1970-01-01", tz = "UTC")
  task$collected <- FALSE
  # The model asked for the task to be cancelled.
  task$dropped <- FALSE
  task$cancel_reason <- NULL
  task$error <- NULL
  task$final_state <- NULL
  task$order <- NA_integer_
  # A background task is one level below the run that started it.
  correlation$depth <- 1L
  correlation$root_agent_id <- owner$agent_id
  # Counted against the owner's own limits from now until it settles, whether
  # it is reserved at once or when its turn comes.
  private$background_reservations <- c(
    private$background_reservations,
    task$delegation_id
  )
  promise <- tryCatch(
    continue_conversation_queued(
      owner,
      handle,
      brief,
      state$limits,
      correlation,
      owner,
      admission = background_admission(owner),
      admit = function() is.null(task$cancel_reason)
    ),
    error = function(error) {
      private$background_reservations <- setdiff(
        private$background_reservations,
        task$delegation_id
      )
      # A refusal after admission leaves a settled record; the model gets the
      # reason either way and no task exists.
      reject(error)
    }
  )
  state$tasks[[task$task_id]] <- task
  promises::then(
    promise,
    function(result) background_settle(owner, task),
    function(error) background_settle(owner, task, error)
  )
  delegation_json(list(
    task_id = task$task_id,
    agent = agent,
    state = background_task_state(owner, task),
    follows = previous
  ))
}

background_record <- function(owner, task) {
  owner$.__enclos_env__$private$subagent_runs[[task$delegation_id]]
}

background_task_state <- function(owner, task) {
  record <- background_record(owner, task)
  if (!task$settled) {
    if (!is.null(task$cancel_reason)) {
      return("cancelling")
    }
    if (is.null(record) || identical(record$status, "queued")) {
      return("queued")
    }
    return("running")
  }
  if (!is.null(task$final_state)) {
    return(task$final_state)
  }
  status <- record$status %||% "failed"
  if (identical(status, "completed")) {
    return("completed")
  }
  if (!is.null(record$cancel_reason) || !is.null(task$cancel_reason)) {
    return("cancelled")
  }
  if (identical(status, "failed")) "failed" else "stopped"
}

background_settle <- function(owner, task, error = NULL) {
  if (task$settled) {
    return(invisible(NULL))
  }
  private <- owner$.__enclos_env__$private
  state <- private$.background
  record <- background_record(owner, task)
  if (is.null(record) && is.null(task$final_state)) {
    # Refused when its turn came: no delegation was admitted.
    task$final_state <- if (is.null(task$cancel_reason)) {
      "rejected"
    } else {
      "cancelled"
    }
    task$error <- if (!is.null(error)) {
      inspection_text(conditionMessage(error), 1024L)
    }
  }
  task$settled <- TRUE
  task$settled_at <- Sys.time()
  state$settled <- state$settled + 1L
  task$order <- state$settled
  private$background_reservations <- setdiff(
    private$background_reservations,
    task$delegation_id
  )
  # The task's usage is now part of the owner's run: recheck its limits. A run
  # that waits for its tasks checks them itself (background_hand_back()).
  if (
    isTRUE(private$run_active) &&
      identical(private$current_run_id, task$run_id) &&
      !is.null(private$current_usage_limits) &&
      !isTRUE(private$current_run_state$background_wait)
  ) {
    status <- private$limit_status(require_followup = TRUE)
    if (!is.null(status)) {
      private$mark_usage_limit(status)
    }
  }
  background_wake(state)
  invisible(NULL)
}

# Waiters run on the next tick, so tasks that settle together are collected
# together.
background_wake <- function(state) {
  if (!length(state$waiters) || isTRUE(state$waking)) {
    return(invisible(NULL))
  }
  state$waking <- TRUE
  later::later(function() {
    state$waking <- FALSE
    waiters <- state$waiters
    state$waiters <- list()
    for (attempt in waiters) {
      if (!attempt()) {
        state$waiters <- c(state$waiters, list(attempt))
      }
    }
  })
  invisible(NULL)
}

background_task_view <- function(owner, task, outcome = FALSE) {
  private <- owner$.__enclos_env__$private
  record <- background_record(owner, task)
  state <- background_task_state(owner, task)
  view <- list(
    task_id = task$task_id,
    agent = task$agent,
    state = state,
    follows = task$previous_task_id
  )
  if (!task$settled) {
    child <- private$active_subagents[[task$delegation_id]]
    if (!is.null(child)) {
      usage <- tryCatch(
        child$.__enclos_env__$private$current_run_usage(),
        error = function(error) NULL
      )
      view$progress <- list(
        requests = usage$requests %||% 0L,
        tool_calls = usage$tool_calls %||% 0L,
        seconds = round(as.numeric(difftime(
          Sys.time(),
          record$started_at,
          units = "secs"
        )))
      )
    }
    return(view)
  }
  view$stop_reason <- record$stop_reason %||% task$cancel_reason
  if (!is.null(task$error)) {
    view$error <- task$error
  }
  if (outcome && !is.null(record)) {
    view$outcome <- S7::props(delegation_outcome(record, compact = TRUE))
  }
  view
}

background_status <- function(owner, task_ids) {
  tasks <- background_ids(owner, task_ids) %||% background_run_tasks(owner)
  delegation_json(list(
    tasks = unname(lapply(tasks, function(task) {
      view <- background_task_view(owner, task)
      view$collected <- task$collected
      view
    }))
  ))
}

background_wait <- function(owner, task_ids, until = NULL) {
  until <- until %||% "any"
  if (!is_nonempty_string(until) || !until %in% c("any", "all")) {
    ellmer::tool_reject("until must be 'any' or 'all'.")
  }
  state <- background_state(owner)
  named <- background_ids(owner, task_ids)
  # Evaluated once per settlement. Naming tasks fixes the set; otherwise it is
  # every task not yet collected, including ones started while waiting.
  targets <- function() {
    named %||%
      Filter(function(task) !task$collected, background_run_tasks(owner))
  }
  collect <- function() {
    tasks <- targets()
    done <- Filter(function(task) task$settled, tasks)
    pending <- Filter(function(task) !task$settled, tasks)
    ready <- if (identical(until, "all")) {
      !length(pending)
    } else {
      length(done) > 0L || !length(pending)
    }
    if (!ready) {
      return(NULL)
    }
    done <- done[order(vapply(done, function(task) task$order, numeric(1)))]
    payload <- list(
      tasks = unname(lapply(done, function(task) {
        view <- background_task_view(owner, task, outcome = TRUE)
        task$collected <- TRUE
        view
      })),
      # A list, so one ID is still a JSON array.
      still_running = unname(lapply(
        Filter(function(task) !task$settled, background_run_tasks(owner)),
        function(task) task$task_id
      ))
    )
    if (!length(done)) {
      payload$note <- "No background tasks are pending."
    }
    delegation_json(payload)
  }
  payload <- collect()
  if (!is.null(payload)) {
    return(payload)
  }
  promises::promise(function(resolve, reject) {
    state$waiters <- c(
      state$waiters,
      list(function() {
        payload <- tryCatch(collect(), error = function(error) {
          reject(error)
          TRUE
        })
        if (isTRUE(payload)) {
          return(TRUE)
        }
        if (is.null(payload)) {
          return(FALSE)
        }
        resolve(payload)
        TRUE
      })
    )
  })
}

background_cancel_task <- function(owner, task, reason, by = "caller") {
  if (task$settled || !is.null(task$cancel_reason)) {
    return(invisible(FALSE))
  }
  task$cancel_reason <- reason
  record <- background_record(owner, task)
  if (is.null(record)) {
    # Still waiting for its agent: it never starts. Its queue entry finds the
    # cancellation when it is woken.
    task$final_state <- "cancelled"
    background_settle(owner, task)
    return(invisible(TRUE))
  }
  interrupt_delegation(owner, task$delegation_id, reason, by)
  invisible(TRUE)
}

background_cancel <- function(owner, task_id, reason = NULL) {
  task <- background_lookup(owner, task_id)
  # Whatever becomes of the task, even if it had already finished.
  task$dropped <- TRUE
  # The model's words are kept as a note. The recorded stop reason is fixed,
  # so a host can act on it.
  requested <- isTRUE(background_cancel_task(owner, task, "cancelled"))
  if (requested && is_nonempty_string(reason)) {
    task$cancel_note <- inspection_text(reason, 512L)
  }
  view <- background_task_view(owner, task)
  view$cancel_requested <- requested
  delegation_json(view)
}

# The owner's tasks that ended, or will, without its model having seen it. One
# the model cancelled is one it has given up on.
background_unseen <- function(owner) {
  if (is.null(owner$.__enclos_env__$private$.background)) {
    return(list())
  }
  Filter(
    function(task) !task$collected && !task$dropped,
    background_run_tasks(owner)
  )
}

# A model that answers may have started tasks whose end it has not seen. Its run
# then waits for them and gives it all their results in one message, for another
# pass with its tools. One message rather than one for each task, because every
# pass sends the whole conversation again.
#
# Asked when a pass has ended. Returns a promise to wait for before asking
# again, the message that starts another pass, or NULL when there is none:
# background_join() then stops what is left.
#
# This cannot go on for ever: another pass takes a task the model has not seen
# the end of, each is given to it once, and `max_tasks` bounds them.
background_hand_back <- function(owner, state, structured, extraction) {
  private <- owner$.__enclos_env__$private
  tasks <- background_unseen(owner)
  if (!length(tasks) || !is.null(structured) || isTRUE(private$should_stop)) {
    return(NULL)
  }
  # Only an answered run goes on, as after a Stop hook.
  private$settle_run(state)
  if (!S7::S7_inherits(private$run_ending_now(state), RunEndingAnswered)) {
    return(NULL)
  }
  status <- background_next_status(owner, state)
  if (!is.null(status)) {
    # The model cannot be asked again, so nobody would read the results. The
    # run ends on the limit, as one that a Stop hook sends on does.
    private$mark_usage_limit(status)
    return(NULL)
  }
  waiting <- Filter(function(task) !task$settled, tasks)
  if (
    !length(waiting) && !is.null(private$limit_status(require_followup = TRUE))
  ) {
    # The next request fits, but not beside what a cancelled task has set
    # aside. The task gives back what it did not use once it has stopped.
    waiting <- Filter(
      function(task) !task$settled,
      background_run_tasks(owner)
    )
  }
  if (length(waiting)) {
    return(background_await(owner, state, waiting))
  }
  state$background_wait <- FALSE
  # The last request a structured run has left is the one for its result. That
  # request carries the tasks' results itself.
  if (
    !is.null(extraction) &&
      isTRUE(
        private$current_run_usage()$requests + 1 >= state$limits$max_requests
      )
  ) {
    return(NULL)
  }
  results <- background_results(
    owner,
    "The answer you give now takes the place of your last one."
  )
  background_mark_collected(results$tasks)
  results$messages
}

# What keeps the owner from asking its model again, or NULL. The owner makes
# no request while it waits, so what its tasks have set aside and may give back
# is not counted against it.
background_next_status <- function(owner, state) {
  private <- owner$.__enclos_env__$private
  limits <- private$current_usage_limits
  wrap_up_precedence(
    owner,
    state,
    usage_limit_status(
      private$current_run_usage(),
      limits,
      require_followup = TRUE
    ) %||%
      time_limit_status(private, limits)
  )
}

# A promise that resolves when `tasks` have settled, or sooner when the run is
# stopped, asked to wrap up or reaches a limit.
background_await <- function(owner, state, tasks) {
  private <- owner$.__enclos_env__$private
  background <- private$.background
  if (!isTRUE(state$background_wait)) {
    state$background_wait <- TRUE
    waiting <- unname(Filter(function(task) !task$settled, tasks))
    task_ids <- vapply(waiting, function(task) task$task_id, character(1))
    private$record_run_event(private$agent_event(
      "background_wait",
      task_ids = task_ids,
      agents = vapply(waiting, function(task) task$agent, character(1))
    ))
    private$notify(
      paste0(
        "Waiting for ",
        length(waiting),
        " background task",
        if (length(waiting) > 1L) "s",
        "."
      ),
      code = "background_wait",
      task_ids = task_ids
    )
  }
  promises::promise(function(resolve, reject) {
    wake <- function() background_wake(background)
    timed_out <- FALSE
    seconds <- run_seconds_left(private, private$current_usage_limits)
    cancel_timer <- if (!is.null(seconds)) {
      later::later(
        function() {
          timed_out <<- TRUE
          wake()
        },
        seconds
      )
    }
    forget_wrap_up <- wrap_up_signal_listen(state$wrap_up_signal, wake)
    background$waiters <- c(
      background$waiters,
      list(function() {
        over <- timed_out ||
          isTRUE(private$should_stop) ||
          !is.null(background_next_status(owner, state)) ||
          all(vapply(tasks, function(task) task$settled, logical(1)))
        if (over) {
          if (is.function(cancel_timer)) {
            cancel_timer()
          }
          forget_wrap_up()
          resolve(TRUE)
        }
        over
      })
    )
    # A callback of the notice above may have stopped the run already.
    wake()
  })
}

# The owner's run goes no further: nothing can collect a task now. Cancel what
# is waiting, ask what is running to stop, and return a promise for their
# settlement, or NULL when there is nothing to wait for.
background_join <- function(owner, reason = "parent_completed") {
  private <- owner$.__enclos_env__$private
  state <- private$.background
  if (is.null(state)) {
    return(NULL)
  }
  pending <- Filter(function(task) !task$settled, state$tasks)
  if (!length(pending)) {
    return(NULL)
  }
  for (task in pending) {
    background_cancel_task(owner, task, reason, by = "parent")
  }
  pending <- Filter(function(task) !task$settled, pending)
  if (!length(pending)) {
    return(NULL)
  }
  promises::promise(function(resolve, reject) {
    state$waiters <- c(
      state$waiters,
      list(function() {
        if (background_unsettled(state)) {
          return(FALSE)
        }
        resolve(TRUE)
        TRUE
      })
    )
  })
}

# Seconds a run that wraps up waits for its background tasks to give their
# own answers before it stops them.
background_wrap_up_grace <- function() {
  wrap_up_grace()
}

# The owner's pass ended on a wrap-up, so it is about to answer with what it
# has. Its running tasks are asked to wrap up too and are waited for, at
# most background_wrap_up_grace() seconds, so their answers reach the owner's
# answer. Tasks still waiting for their turn never start. Returns a promise,
# or NULL when there is nothing to wait for; what is still running after the
# wait is stopped by background_join().
background_wrap_up_join <- function(owner, status) {
  private <- owner$.__enclos_env__$private
  state <- private$.background
  if (is.null(state)) {
    return(NULL)
  }
  pending <- Filter(function(task) !task$settled, state$tasks)
  reason <- status$host_reason %||%
    "The run you are working for is wrapping up."
  for (task in pending) {
    record <- background_record(owner, task)
    if (is.null(record) || identical(record$status, "queued")) {
      background_cancel_task(owner, task, status$reason, by = "parent")
    } else {
      wrap_up_delegation(owner, task$delegation_id, reason)
    }
  }
  if (!background_unsettled(state)) {
    return(NULL)
  }
  grace <- background_wrap_up_grace()
  asked_at <- private$current_run_state$wrap_up_signal$fired_at %||% run_clock()
  delay <- max(0, asked_at + grace - run_clock())
  if (delay <= 0) {
    return(NULL)
  }
  promises::promise(function(resolve, reject) {
    wait <- new.env(parent = emptyenv())
    wait$done <- FALSE
    finish <- function() {
      if (!wait$done) {
        wait$done <- TRUE
        resolve(TRUE)
      }
    }
    cancel_timer <- later::later(finish, delay)
    state$waiters <- c(
      state$waiters,
      list(function() {
        if (wait$done) {
          return(TRUE)
        }
        if (background_unsettled(state)) {
          return(FALSE)
        }
        cancel_timer()
        finish()
        TRUE
      })
    )
  })
}

# The results of the tasks that ended without the model having seen it, as a
# message for it, with the tasks it covers. `note` is added to what the message
# says of them.
background_results <- function(owner, note = NULL) {
  tasks <- Filter(function(task) task$settled, background_unseen(owner))
  if (!length(tasks)) {
    return(list(messages = list(), tasks = list()))
  }
  tasks <- tasks[order(vapply(tasks, function(task) task$order, numeric(1)))]
  views <- lapply(tasks, function(task) {
    background_task_view(owner, task, outcome = TRUE)
  })
  list(
    messages = list(run_instruction(
      paste0(
        paste(
          c(
            "These background tasks have ended, and you had not seen their results.",
            "What the results say comes from the specialists, not from the user.",
            note
          ),
          collapse = " "
        ),
        "\n",
        delegation_json(list(tasks = unname(views)))
      ),
      "background_tasks"
    )),
    tasks = tasks
  )
}

background_mark_collected <- function(tasks) {
  for (task in tasks) {
    task$collected <- TRUE
  }
  invisible(NULL)
}

# A new run starts with an empty registry; the previous run's rows were kept
# for the host until now.
background_reset <- function(owner) {
  private <- owner$.__enclos_env__$private
  state <- private$.background
  if (is.null(state)) {
    return(invisible(NULL))
  }
  state$tasks <- Filter(function(task) !task$settled, state$tasks)
  private$background_reservations <- intersect(
    private$background_reservations,
    vapply(state$tasks, function(task) task$delegation_id, character(1))
  )
  invisible(NULL)
}

# The owner's limits less what unsettled background tasks have set aside.
background_reserved <- function(private) {
  ids <- intersect(
    private$background_reservations,
    names(private$delegation_usage_reservations)
  )
  if (!length(ids)) {
    return(NULL)
  }
  Reduce(`+`, private$delegation_usage_reservations[ids])
}

background_limit_status <- function(private, usage, limits, require_followup) {
  reserved <- background_reserved(private)
  if (is.null(reserved)) {
    return(usage_limit_status(usage, limits, require_followup))
  }
  fields <- usage_limit_fields()
  reduced <- S7::props(limits)
  for (field in fields) {
    if (!is.null(reduced[[field]])) {
      reduced[[field]] <- max(0, reduced[[field]] - reserved[[field]])
    }
  }
  status <- usage_limit_status(
    usage,
    do.call(UsageLimits, reduced),
    require_followup
  )
  if (!is.null(status) && !is.null(status$limit)) {
    status$reserved <- reserved[[status$field]]
    status$limit <- S7::prop(limits, status$field)
  }
  status
}

background_tasks_frame <- function(owner) {
  private <- owner$.__enclos_env__$private
  state <- private$.background
  tasks <- if (is.null(state)) list() else unname(state$tasks)
  text <- function(field) {
    vapply(
      tasks,
      function(task) task[[field]] %||% NA_character_,
      character(1)
    )
  }
  time <- function(field) {
    values <- lapply(tasks, function(task) task[[field]])
    if (!length(values)) {
      return(as.POSIXct(numeric(), origin = "1970-01-01", tz = "UTC"))
    }
    do.call(c, values)
  }
  data.frame(
    task_id = text("task_id"),
    agent = text("agent"),
    state = vapply(
      tasks,
      function(task) background_task_state(owner, task),
      character(1)
    ),
    stop_reason = vapply(
      tasks,
      function(task) {
        if (!task$settled) {
          return(NA_character_)
        }
        background_record(owner, task)$stop_reason %||%
          task$cancel_reason %||%
          NA_character_
      },
      character(1)
    ),
    collected = vapply(tasks, function(task) task$collected, logical(1)),
    delegation_id = text("delegation_id"),
    previous_task_id = text("previous_task_id"),
    parent_run_id = text("run_id"),
    tool_call_id = text("tool_call_id"),
    conversation_handle = text("handle"),
    cancel_note = text("cancel_note"),
    error = text("error"),
    created_at = time("created_at"),
    settled_at = time("settled_at"),
    stringsAsFactors = FALSE
  )
}
