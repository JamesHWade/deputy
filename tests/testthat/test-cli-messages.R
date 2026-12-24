# cli runs what stands between braces in a message as R code. Text that a
# model, a tool, a file, a provider or an error wrote must be shown, not run.

# R code in the braces cli looks for, which leaves a trace when it runs.
local_cli_trap <- function(.local_envir = parent.frame()) {
  withr::local_options(deputy.cli_trap = NULL, .local_envir = .local_envir)
  list(
    text = "{options(deputy.cli_trap = 'ran')}",
    ran = function() !is.null(getOption("deputy.cli_trap"))
  )
}

# The templates in a package's code ------------------------------------------

template_function_name <- function(f) {
  if (is.symbol(f)) {
    as.character(f)
  } else if (is.call(f) && as.character(f[[1L]])[[1L]] %in% c("::", ":::")) {
    as.character(f[[3L]])
  } else {
    ""
  }
}

# Every call in `code`, with the arguments of the functions around it.
template_walk <- function(code, visit, enclosing = character()) {
  if (is.function(code)) {
    enclosing <- c(enclosing, names(formals(code)))
    template_walk(formals(code), visit, enclosing)
    return(template_walk(body(code), visit, enclosing))
  }
  if (is.call(code) && identical(code[[1L]], quote(`function`))) {
    enclosing <- c(enclosing, names(code[[2L]]))
  }
  if (is.call(code)) {
    visit(code, enclosing)
  }
  if (is.call(code) || is.pairlist(code) || is.expression(code)) {
    for (i in seq_along(code)) {
      if (!identical(code[[i]], quote(expr = ))) {
        template_walk(code[[i]], visit, enclosing)
      }
    }
  }
}

# The functions, methods and class constructors of a namespace.
template_sources <- function(namespace) {
  sources <- list()
  for (name in ls(namespace, all.names = TRUE)) {
    value <- get(name, envir = namespace)
    if (inherits(value, "R6ClassGenerator")) {
      methods <- c(value$public_methods, value$private_methods, value$active)
      names(methods) <- paste0(name, "$", names(methods))
      sources <- c(sources, methods)
    } else if (is.function(value) && !is.primitive(value)) {
      if (inherits(value, "S7_class")) {
        sources[[paste0(name, "@validator")]] <- value@validator
        value <- value@constructor
      }
      sources[[name]] <- value
    }
  }
  sources
}

# Arguments of a cli function that hold a template.
template_cli_arguments <- function() {
  arguments <- c(
    "text",
    "message",
    "msg",
    "msg_done",
    "msg_failed",
    "items",
    "labels",
    "title",
    "left",
    "center",
    "right",
    "format",
    "format_done",
    "format_failed"
  )
  names <- grep(
    "^(cli_|format_(inline|error|warning|message)$|pluralize$)",
    getNamespaceExports("cli"),
    value = TRUE
  )
  templates <- lapply(names, function(name) {
    present <- names(formals(getExportedValue("cli", name)))
    found <- intersect(arguments, present)
    # In these, `...` is the text; in the others it isn't shown.
    if (name %in% c("cli_text", "cli_verbatim", "format_inline", "pluralize")) {
      found <- c(found, "...")
    }
    found
  })
  names(templates) <- names
  Filter(length, templates)
}

# The parts of `call` that `templates` says are read as templates.
template_parts <- function(call, templates, functions) {
  name <- template_function_name(call[[1L]])
  wanted <- templates[[name]]
  if (is.null(wanted)) {
    return(list())
  }
  known <- functions[[name]] %||%
    formals(getExportedValue("cli", name))
  arguments <- as.list(call)[-1L]
  arguments <- arguments[!vapply(arguments, identical, NA, quote(...))]
  labels <- names(arguments) %||% rep("", length(arguments))
  # Match by name, then by position up to `...`.
  open <- setdiff(names(known), labels)
  if ("..." %in% open) {
    open <- open[seq_len(match("...", open))]
  }
  for (i in which(!nzchar(labels))) {
    if (!length(open)) {
      break
    }
    labels[[i]] <- open[[1L]]
    if (open[[1L]] != "...") {
      open <- open[-1L]
    }
  }
  arguments[labels %in% wanted]
}

# Whether `part` is only text that stands in the code itself.
template_is_literal <- function(part) {
  if (is.character(part) || is.null(part)) {
    return(TRUE)
  }
  if (!is.call(part)) {
    return(FALSE)
  }
  name <- template_function_name(part[[1L]])
  arguments <- as.list(part)[-1L]
  if (name == "cli_escape") {
    return(TRUE)
  }
  if (name == "if") {
    arguments <- arguments[-1L]
  } else if (
    !name %in% c("c", "paste", "paste0", "{", "(") &&
      !grepl("^(col|bg|style)_", name)
  ) {
    return(FALSE)
  }
  all(vapply(arguments, template_is_literal, NA))
}

# A template may also be an argument of the function around it. That function
# then takes templates itself, and its callers are checked instead.
template_forwarded <- function(part, enclosing) {
  if (is.symbol(part)) {
    return(intersect(as.character(part), enclosing))
  }
  if (is.call(part) && template_function_name(part[[1L]]) == "c") {
    return(unlist(lapply(
      as.list(part)[-1L],
      template_forwarded,
      enclosing = enclosing
    )))
  }
  character()
}

template_problems <- function(sources) {
  # Named functions, with those defined inside others or given as an argument.
  # Functions that share a name are checked as one.
  functions <- list()
  bodies <- list()
  remember <- function(name, value) {
    bodies[[length(bodies) + 1L]] <<- list(name = name, code = value)
    functions[[name]] <<- c(functions[[name]], as.list(value[[2L]]))
  }
  for (name in names(sources)) {
    source <- sources[[name]]
    if (is.null(source)) {
      next
    }
    short <- sub("^.*[$]", "", name)
    remember(
      short,
      call("function", formals(source), body(source))
    )
    template_walk(source, function(call, enclosing) {
      parts <- as.list(call)
      if (
        length(parts) == 3L &&
          template_function_name(call[[1L]]) %in% c("<-", "=", "<<-") &&
          is.symbol(call[[2L]]) &&
          is.call(call[[3L]]) &&
          identical(call[[3L]][[1L]], quote(`function`))
      ) {
        remember(as.character(call[[2L]]), call[[3L]])
      }
      for (i in which(nzchar(names(parts) %||% rep("", length(parts))))) {
        if (
          is.call(parts[[i]]) &&
            identical(parts[[i]][[1L]], quote(`function`))
        ) {
          remember(names(parts)[[i]], parts[[i]])
        }
      }
    })
  }

  templates <- template_cli_arguments()
  repeat {
    before <- templates
    for (entry in bodies) {
      own <- names(entry$code[[2L]])
      template_walk(entry$code[[3L]], function(call, enclosing) {
        for (part in template_parts(call, templates, functions)) {
          found <- setdiff(intersect(template_forwarded(part, own), own), "...")
          templates[[entry$name]] <<- union(templates[[entry$name]], found)
        }
      })
    }
    if (identical(before, templates)) {
      break
    }
  }

  problems <- character()
  for (name in names(sources)) {
    if (is.null(sources[[name]])) {
      next
    }
    template_walk(sources[[name]], function(call, enclosing) {
      for (part in template_parts(call, templates, functions)) {
        checked <- if (
          is.call(part) && template_function_name(part[[1L]]) == "c"
        ) {
          as.list(part)[-1L]
        } else {
          list(part)
        }
        for (each in checked) {
          if (
            !template_is_literal(each) &&
              !length(template_forwarded(each, enclosing))
          ) {
            problems <<- c(
              problems,
              paste0(name, ": ", paste(deparse(each), collapse = " "))
            )
          }
        }
      }
    })
  }
  unique(problems)
}

test_that("every cli message in the package is written in the code", {
  # covr adds its counters to the code that this test reads.
  skip_on_covr()
  problems <- template_problems(template_sources(asNamespace("deputy")))
  # Give the text as a value, "{like_this}", or use cli_escape().
  expect_identical(problems, character())
})

test_that("the check for cli messages finds text that isn't in the code", {
  problems <- template_problems(list(
    direct = function(x) cli::cli_warn(c("Failed", "x" = conditionMessage(x))),
    pasted = function(x) cli::cli_text("Path: ", basename(x)),
    wrapper = function(message) cli::cli_abort(message),
    caller = function(x) wrapper(paste("No file", x)),
    local = function(x) {
      fail <- function(why) cli::cli_abort(c("Failed", "x" = why))
      fail(sprintf("No file %s", x))
    },
    fine = function(x) {
      if (x) {
        wrapper(cli_escape(x))
      }
      wrapper(c("No {x}", if (x) paste0("a", "b")))
      cli::cli_abort("{x}", class = tolower(x))
    }
  ))
  expect_setequal(
    problems,
    c(
      "direct: conditionMessage(x)",
      "pasted: basename(x)",
      "caller: paste(\"No file\", x)",
      "local: sprintf(\"No file %s\", x)"
    )
  )
})

test_that("cli_escape() keeps text as it is", {
  text <- c("a {b} {{c}} }{", x = "{.val d}")
  shown <- cli::ansi_strip(cli::format_message(cli_escape(text)))
  expect_match(shown, "a {b} {{c}} }{", fixed = TRUE)
  expect_match(shown, "{.val d}", fixed = TRUE)
  expect_named(cli_escape(text), names(text))
})

# Messages that other people's text gets into --------------------------------

test_that("a callback's error can quote what a model sent", {
  trap <- local_cli_trap()
  server <- local_runtime_server(list(
    runtime_tool_calls_reply(list(list(
      id = "call_1",
      name = "look",
      arguments = list(path = trap$text)
    ))),
    runtime_reply("Done.")
  ))
  look <- ellmer::tool(
    function(path) "looked",
    name = "look",
    description = "Looks",
    arguments = list(path = ellmer::type_string("Path")),
    annotations = ellmer::tool_annotations(
      read_only_hint = TRUE,
      open_world_hint = FALSE
    )
  )
  agent <- Agent$new(
    runtime_chat(server),
    tools = list(look),
    permissions = Permissions(
      can_use_tool = function(tool_name, tool_input, context) {
        stop("Bad path: ", tool_input$path)
      }
    )
  )
  expect_warning(
    # ellmer also warns that the call failed.
    expect_warning(agent$run_sync("Go"), "Failed to evaluate 1 tool call"),
    "Bad path: {options(",
    fixed = TRUE
  )
  expect_false(trap$ran())
})

test_that("a checkpoint can refuse a path a model chose", {
  trap <- local_cli_trap()
  store <- FileCheckpointStore$new(withr::local_tempdir())
  store$checkpoint("before")
  expect_error(
    store$before_tool(
      "write_file",
      list(path = file.path("..", trap$text)),
      "call_1"
    ),
    "outside the configured root: ../{options(",
    fixed = TRUE,
    class = "deputy_file_checkpoint_path_error"
  )
  expect_false(trap$ran())
})

test_that("a provider's error is shown when compaction fails", {
  trap <- local_cli_trap()
  expect_error(
    compaction_handle_failure(
      private = NULL,
      turns = list(),
      fallback = "error",
      condition = simpleError(paste("HTTP 400:", trap$text))
    ),
    "HTTP 400: {options(",
    fixed = TRUE
  )
  expect_false(trap$ran())
})

test_that("a skill's file can have braces in its errors", {
  skip_if_not_installed("yaml")
  trap <- local_cli_trap()
  skills <- withr::local_tempdir()
  dir.create(file.path(skills, "broken"))
  # YAML names the key that is there twice.
  key <- paste0("\"", trap$text, "\": 1")
  writeLines(
    c("name: broken", key, key),
    file.path(skills, "broken", "SKILL.yaml")
  )
  expect_warning(skills_list(skills), "{options(", fixed = TRUE)
  expect_false(trap$ran())
})

test_that("the command-line app shows a warning as it is", {
  trap <- local_cli_trap()
  shown <- cli::cli_fmt(cli_render_event(
    AgentEvent("warning", message = trap$text)
  ))
  expect_match(paste(shown, collapse = " "), "{options(", fixed = TRUE)
  expect_false(trap$ran())
})
