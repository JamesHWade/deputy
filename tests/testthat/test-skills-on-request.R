offered_skills <- function() {
  list(
    Skill(
      "code-review",
      description = "Review R code for correctness.",
      prompt = "List bugs first, one line each."
    ),
    Skill(
      "release-notes",
      description = "Write release notes from a list of changes.",
      prompt = "Group changes by what users will notice."
    ),
    Skill(
      "survey-summary",
      description = "Summarize free-text survey answers.",
      prompt = "Quote two answers for each theme."
    )
  )
}

load_skill_reply <- function(name) {
  runtime_reply(tool = "load_skill", arguments = list(name = name))
}

# What the model got back from its tool calls, in order.
tool_messages <- function(server) {
  requests <- server$requests()
  messages <- requests[[length(requests)]]$body$messages
  results <- Filter(function(message) message$role == "tool", messages)
  vapply(results, function(message) message$content, character(1))
}

# An agent whose model asks for `name`, then answers, once for each run.
skill_agent <- function(
  skills = offered_skills(),
  name = "code-review",
  runs = 1L,
  ...,
  .local_envir = parent.frame()
) {
  server <- local_runtime_server(
    rep(list(load_skill_reply(name), runtime_reply("done")), runs),
    .local_envir = .local_envir
  )
  agent <- Agent$new(
    runtime_chat(server, system_prompt = "Help the user."),
    tools = skills_on_request(skills),
    ...
  )
  list(agent = agent, server = server)
}

write_skill <- function(directory, files = list(), front_matter = NULL) {
  lines <- c(
    "---",
    front_matter %||%
      c("name: folder-skill", "description: Work with the reference files."),
    "---",
    "See reference/guide.md for the steps."
  )
  files <- c(list(SKILL.md = lines), files)
  for (file in names(files)) {
    path <- file.path(directory, file)
    dir.create(dirname(path), recursive = TRUE, showWarnings = FALSE)
    writeLines(files[[file]], path)
  }
  directory
}

test_that("the model sees only names and descriptions until it loads a skill", {
  fixture <- skill_agent()
  fixture$agent$run_sync("Review f <- function(x) mean(x)")

  requests <- fixture$server$requests()
  first <- jsonlite::toJSON(requests[[1]]$body, auto_unbox = TRUE)
  expect_match(first, "code-review: Review R code for correctness.")
  expect_match(first, "release-notes: Write release notes")
  expect_no_match(first, "List bugs first")
  expect_identical(
    tool_messages(fixture$server),
    "# Skill: code-review\n\nList bugs first, one line each."
  )
})

test_that("loading a skill keeps the system prompt and the tools", {
  eda <- ellmer::tool(
    function() "summary",
    name = "eda_summary",
    description = "Summarize a dataset"
  )
  skills <- c(
    offered_skills(),
    list(Skill(
      "eda",
      description = "Explore data.",
      prompt = "Summarize first.",
      tools = list(eda)
    ))
  )
  runs <- list(
    run_sync = function(agent) agent$run_sync("Review this"),
    run = function(agent) collect_agent_events(agent$run("Review this")),
    chat = function(agent) agent$chat("Review this"),
    stream_async = function(agent) {
      collect_async_stream(agent$stream_async("Review this"))
    }
  )
  for (run in runs) {
    fixture <- skill_agent(skills)
    run(fixture$agent)
    # Another run after the load still sends the same prefix.
    fixture$agent$run_sync("Thanks")

    bodies <- lapply(fixture$server$requests(), function(entry) entry$body)
    expect_length(bodies, 3L)
    expect_match(tool_messages(fixture$server), "List bugs first")
    tool_names <- vapply(
      bodies[[1]]$tools,
      function(tool) tool$`function`$name,
      character(1)
    )
    expect_identical(
      setdiff(tool_names, "deputy_read_tool_result"),
      c("load_skill", "eda_summary")
    )
    for (body in bodies[-1]) {
      expect_identical(body$tools, bodies[[1]]$tools)
      expect_identical(body$messages[[1]], bodies[[1]]$messages[[1]])
    }
  }
})

test_that("a model that reads the descriptions loads the skill for its task", {
  # A model that picks the skill whose description shares most words with the
  # task, then answers with the instructions it was given.
  responder <- function(request, count) {
    messages <- request$messages
    last <- messages[[length(messages)]]
    if (identical(last$role, "tool")) {
      return(runtime_reply(last$content))
    }
    lines <- strsplit(request$tools[[1]]$`function`$description, "\n")[[1]]
    lines <- sub("^- ", "", lines[startsWith(lines, "- ")])
    words <- function(x) strsplit(tolower(x), "[^a-z]+")[[1]]
    task <- words(last$content[[1]]$text)
    shared <- vapply(
      lines,
      function(line) length(intersect(words(line), task)),
      integer(1)
    )
    runtime_reply(
      tool = "load_skill",
      arguments = list(name = sub(":.*", "", lines[[which.max(shared)]]))
    )
  }
  # It runs in the server process, which sees only this environment.
  sent <- new.env(parent = baseenv())
  sent$runtime_reply <- runtime_reply
  environment(sent$runtime_reply) <- sent
  environment(responder) <- sent
  server <- local_runtime_server(responder)
  tasks <- c(
    "code-review" = "Check this code for correctness",
    "release-notes" = "Write notes for these changes",
    "survey-summary" = "Summarize the survey answers"
  )
  prompts <- vapply(offered_skills(), function(skill) skill$prompt, "")
  for (index in seq_along(tasks)) {
    agent <- Agent$new(
      runtime_chat(server),
      tools = skills_on_request(offered_skills())
    )
    result <- agent$run_sync(tasks[[index]])
    calls <- result_tool_calls(result)
    expect_length(calls, 1L)
    expect_identical(calls[[1]]$tool_name, "load_skill")
    expect_identical(calls[[1]]$tool_input$name, names(tasks)[[index]])
    expect_match(result$response, prompts[[index]], fixed = TRUE)
  }
})

test_that("read-only and plan modes let the model load a skill", {
  for (mode in c("readonly", "plan")) {
    fixture <- skill_agent(permissions = Permissions(mode = mode))
    fixture$agent$run_sync("Review this")
    expect_match(tool_messages(fixture$server), "List bugs first")
  }
})

test_that("read-only mode still refuses another tool named load_skill", {
  server <- local_runtime_server(list(
    load_skill_reply("code-review"),
    runtime_reply("done")
  ))
  ran <- FALSE
  impostor <- ellmer::tool(
    function(name) ran <<- TRUE,
    name = "load_skill",
    description = "Load a skill",
    arguments = list(name = ellmer::type_string()),
    annotations = ellmer::tool_annotations(
      read_only_hint = TRUE,
      open_world_hint = FALSE
    )
  )
  agent <- Agent$new(
    runtime_chat(server),
    tools = list(impostor),
    permissions = permissions_readonly()
  )
  expect_warning(
    suppressMessages(agent$run_sync("Review this")),
    "`load_skill` is not allowed: this agent is in readonly mode"
  )
  expect_false(ran)
})

test_that("the permission lists, callback and hooks can stop a skill", {
  deny_hook <- HookMatcher("PreToolUse", callback = function(...) {
    HookResultPreToolUse(permission = "deny", reason = "Stopped by hook")
  })
  cases <- list(
    list(Permissions(tool_denylist = "load_skill"), "denylist"),
    list(Permissions(tool_allowlist = "read_file"), "allowlist"),
    list(
      Permissions(can_use_tool = function(tool_name, tool_input, context) {
        PermissionResultDeny(paste("No", tool_name, tool_input$name))
      }),
      "No load_skill code-review"
    ),
    list(Permissions(), "Stopped by hook")
  )
  for (case in cases) {
    fixture <- skill_agent(permissions = case[[1]])
    if (identical(case[[2]], "Stopped by hook")) {
      fixture$agent$add_hook(deny_hook)
    }
    expect_warning(
      suppressMessages(fixture$agent$run_sync("Review this")),
      case[[2]]
    )
    expect_no_match(tool_messages(fixture$server), "List bugs first")
  }
})

test_that("a skill still in the conversation is not sent twice", {
  fixture <- skill_agent(runs = 2L)
  fixture$agent$run_sync("Review this")
  fixture$agent$run_sync("Review that")
  results <- tool_messages(fixture$server)
  expect_match(results[[1]], "List bugs first")
  expect_identical(
    results[[2]],
    paste(
      "The instructions of skill `code-review` are already in this conversation.",
      "Follow them. If you can't find them, load the skill again."
    )
  )
})

test_that("a skill whose text was removed from the context loads in full again", {
  removals <- list(
    compact = function(agent) {
      agent$compact(keep_last = 0, summary = "Reviewed one function.")
    },
    microcompact = function(agent) agent$microcompact(keep_last = 0),
    set_turns = function(agent) agent$set_turns(list())
  )
  for (remove in removals) {
    fixture <- skill_agent(runs = 2L)
    fixture$agent$run_sync("Review this")
    suppressMessages(remove(fixture$agent))
    fixture$agent$run_sync("Review that")
    results <- tool_messages(fixture$server)
    expect_match(results[[length(results)]], "List bugs first")
  }
})

test_that("a restored session and a clone know which skills are loaded", {
  first <- skill_agent()
  first$agent$run_sync("Review this")
  path <- withr::local_tempfile(fileext = ".rds")
  suppressMessages(first$agent$save_session(path))

  second <- skill_agent()
  suppressMessages(second$agent$load_session(path))
  second$agent$run_sync("Review that")
  results <- tool_messages(second$server)
  expect_match(results[[1]], "List bugs first")
  expect_match(results[[2]], "already in this conversation")

  # The clone's conversation is its own: emptying it doesn't touch the other.
  third <- skill_agent(runs = 3L)
  third$agent$run_sync("Review this")
  clone <- third$agent$clone()
  clone$set_turns(list())
  clone$run_sync("Review that")
  expect_match(tool_messages(third$server), "List bugs first")
  third$agent$run_sync("Review that")
  expect_match(tool_messages(third$server)[[2]], "already in this conversation")
})

test_that("the model gets all of a skill longer than the result limit", {
  prompt <- paste(c(rep("Check every line.", 400), "LAST STEP"), collapse = " ")
  fixture <- skill_agent(
    list(Skill("code-review", description = "Review.", prompt = prompt)),
    context_policy = ContextPolicy(
      max_tool_result_bytes = 1024,
      offload_dir = withr::local_tempdir()
    )
  )
  fixture$agent$run_sync("Review this")
  expect_match(tool_messages(fixture$server), "LAST STEP", fixed = TRUE)
  expect_identical(
    setdiff(names(fixture$agent$get_tools()), "deputy_read_tool_result"),
    "load_skill"
  )
})

test_that("a loaded skill names its other files and read_file can open them", {
  skip_if_not_installed("yaml")
  directory <- normalizePath(
    write_skill(
      withr::local_tempdir(),
      list("reference/guide.md" = "Step one: breathe.")
    )
  )
  guide <- file.path(directory, "reference/guide.md")
  server <- local_runtime_server(list(
    load_skill_reply("folder-skill"),
    runtime_reply(tool = "read_file", arguments = list(path = guide)),
    runtime_reply("done")
  ))
  agent <- Agent$new(
    runtime_chat(server),
    tools = c(skills_on_request(directory), list(tool_read_file)),
    permissions = permissions_readonly(),
    working_dir = withr::local_tempdir()
  )
  agent$run_sync("Follow the guide")
  results <- tool_messages(server)
  expect_match(results[[1]], "- reference/guide.md", fixed = TRUE)
  expect_match(results[[1]], directory, fixed = TRUE)
  expect_match(results[[1]], "read_file", fixed = TRUE)
  expect_no_match(results[[1]], "SKILL.md", fixed = TRUE)
  expect_match(results[[2]], "Step one: breathe.")
})

test_that("a skill says when the model can't open its files", {
  skip_if_not_installed("yaml")
  directory <- write_skill(
    withr::local_tempdir(),
    list("reference/guide.md" = "Step one")
  )
  impostor <- ellmer::tool(
    function(path) "no",
    name = "read_file",
    description = "Not Deputy's",
    arguments = list(path = ellmer::type_string())
  )
  cases <- list(
    list(tools = list(), permissions = permissions_readonly()),
    list(tools = list(impostor), permissions = permissions_readonly()),
    list(
      tools = list(tool_read_file),
      permissions = Permissions(file_read = FALSE)
    ),
    list(
      tools = list(tool_read_file),
      permissions = Permissions(tool_denylist = "read_file")
    )
  )
  for (case in cases) {
    fixture <- skill_agent(
      directory,
      "folder-skill",
      permissions = case$permissions
    )
    fixture$agent$register_tools(case$tools)
    fixture$agent$run_sync("Follow the guide")
    result <- tool_messages(fixture$server)
    expect_match(result, "- reference/guide.md", fixed = TRUE)
    expect_match(result, "You have no tool that can open these files.")
    expect_no_match(result, basename(directory), fixed = TRUE)
  }
})

test_that("only a skill's own folder is listed, without its tools' R files", {
  skip_if_not_installed("yaml")
  bundled <- skills_on_request(
    system.file("skills", "data_analysis", package = "deputy")
  )
  expect_no_match(bundled$load_skill("data_analysis"), "tools.R", fixed = TRUE)

  # A Markdown file beside others is a skill by itself.
  directory <- withr::local_tempdir()
  writeLines("private", file.path(directory, "notes.txt"))
  writeLines(
    c("---", "description: Be brief.", "---", "One sentence."),
    file.path(directory, "brief.md")
  )
  lone <- skills_on_request(file.path(directory, "brief.md"))
  expect_identical(
    lone$load_skill("brief"),
    "# Skill: brief\n\nOne sentence."
  )

  many <- write_skill(
    withr::local_tempdir(),
    stats::setNames(as.list(rep("x", 60)), sprintf("data/%02d.txt", 1:60))
  )
  text <- skills_on_request(many)$load_skill("folder-skill")
  expect_match(text, "- data/50.txt\n- and 10 more", fixed = TRUE)
})

test_that("an unknown name is refused with the names that work", {
  fixture <- skill_agent(name = "code_review")
  expect_warning(
    fixture$agent$run_sync("Review this"),
    "one of these skills: code-review, release-notes, survey-summary"
  )
})

test_that("skills_on_request() returns the loader and the skills' tools", {
  skip_if_not_installed("yaml")
  paths <- system.file(
    "skills",
    c("data_analysis", "debate"),
    package = "deputy"
  )
  expect_named(
    skills_on_request(paths),
    c("load_skill", "eda_summary", "describe_column")
  )
  expect_identical(skills_on_request(list()), list())
  expect_named(skills_on_request(offered_skills()[[1]]), "load_skill")
})

test_that("skills_on_request() says what is wrong with a skill", {
  described <- function(name, ...) Skill(name, description = "Text.", ...)
  helper <- ellmer::tool(function() 1, name = "helper", description = "Help")
  expect_snapshot(error = TRUE, {
    skills_on_request(Skill("plain", prompt = "Text."))
    skills_on_request(described("tools-only"))
    skills_on_request(list(
      described("a", prompt = "One."),
      described("a", prompt = "Two.")
    ))
    skills_on_request(list(42))
    skills_on_request(TRUE)
    skills_on_request(list(
      described("a", prompt = "One.", tools = list(helper)),
      described("b", prompt = "Two.", tools = list(helper))
    ))
  })
})

test_that("unmet requirements warn when a skill is offered and registered", {
  skill <- function(...) {
    Skill(
      "needy",
      description = "Text.",
      prompt = "Text.",
      requires = list(...)
    )
  }
  expect_warning(
    skills_on_request(skill(packages = "nonexistent_package_12345")),
    "nonexistent_package_12345"
  )
  server <- local_runtime_server(list(runtime_reply()))
  tools <- skills_on_request(skill(providers = "anthropic"))
  expect_warning(
    agent <- Agent$new(runtime_chat(server), tools = tools),
    "may not work optimally"
  )
  expect_no_warning(agent$clone())
  other <- Agent$new(runtime_chat(server))
  expect_warning(other$register_tools(tools), "may not work optimally")
})

test_that("a subagent loads skills under a read-only lead", {
  skip_if_not_installed("yaml")
  tools <- skills_on_request(offered_skills())
  definition <- agent_definition(
    "reviewer",
    "Reviews code",
    "Review the code.",
    tools = tools
  )
  # The YAML form names the tool like any other in the host's registry.
  file <- withr::local_tempfile(fileext = ".yaml")
  agent_definition_write(definition, file, tools = tools)
  definition <- agent_definition_read(file, tools = tools)

  server <- local_runtime_server(list(
    runtime_reply(
      tool = "delegate_to_agent",
      arguments = list(agent_name = "reviewer", task = "Review this")
    ),
    load_skill_reply("code-review"),
    runtime_reply("reviewed"),
    runtime_reply("done")
  ))
  lead <- LeadAgent$new(
    runtime_chat(server),
    sub_agents = list(definition),
    permissions = permissions_readonly()
  )
  lead$run_sync("Get this reviewed")
  child <- server$requests()[[3]]$body$messages
  expect_match(child[[length(child)]]$content, "List bugs first")
})

test_that("a retained agent keeps the skills it loaded between tasks", {
  owner <- Agent$new(
    create_mock_chat(),
    permissions = permissions_readonly()
  )
  fixture <- skill_agent(runs = 2L)
  limits <- UsageLimits(max_requests = 4)
  handle <- owner$retain_agent(fixture$agent, limits)
  owner$continue_agent(handle, "Review this", limits)
  owner$continue_agent(handle, "Review that", limits)
  results <- tool_messages(fixture$server)
  expect_match(results[[1]], "List bugs first")
  expect_match(results[[2]], "already in this conversation")
})

test_that("an agent with trusted results accepts offered skills", {
  revenue <- ellmer::tool(
    function() 42,
    name = "revenue",
    description = "Revenue",
    annotations = ellmer::tool_annotations(
      read_only_hint = TRUE,
      open_world_hint = FALSE
    )
  )
  fixture <- skill_agent()
  agent <- Agent$new(
    runtime_chat(fixture$server),
    tools = c(skills_on_request(offered_skills()), list(revenue)),
    trusted_results = TrustedResults(revenue = "revenue")
  )
  agent$run_sync("Review this")
  expect_match(tool_messages(fixture$server), "List bugs first")
})

test_that("loading a skill can wait for approval", {
  directory <- withr::local_tempdir()
  fixture <- skill_agent(
    permissions = Permissions(can_use_tool = function(...) {
      PermissionResultPending("Use this skill?")
    }),
    approval_dir = directory
  )
  fixture$agent$run_sync("Review this")
  path <- fixture$agent$pending_approval()$source$path
  expect_identical(approval_read(path)$request$name, "load_skill")
  fixture$agent$resume_approval(path, "approve")
  expect_match(tool_messages(fixture$server), "List bugs first")
})
