test_that("tool metadata retains supplied values and explicit gaps", {
  tool <- ellmer::tool(
    function() "value",
    name = "value",
    description = "A local value."
  )
  metadata <- tool_metadata(tool)
  expect_identical(metadata$source, list(type = "function"))
  expect_identical(metadata$annotations, list())
  expect_identical(
    metadata$missing_annotations,
    names(tool_annotation_defaults)
  )
  expect_identical(metadata$effective_annotations, tool_annotation_defaults)
  packaged <- ellmer::tool(
    base::toupper,
    name = "upper",
    description = "Uppercase text.",
    arguments = list(x = ellmer::type_string())
  )
  expect_identical(
    tool_metadata(packaged)$source,
    list(type = "package", package = "base")
  )
  agent <- Agent$new(chat = create_mock_chat(), tools = list(tool))
  expect_identical(tool_metadata(agent$get_tools()$value), metadata)
  expect_identical(tool_metadata(agent$clone()$get_tools()$value), metadata)
})

test_that("absent MCP metadata is safe in permission contexts", {
  for (context in list(
    list(),
    list(tool_metadata = NULL),
    list(tool_metadata = list(source = NULL))
  )) {
    expect_false(is_mcp_tool_context(context))
    expect_s7_class(
      permissions_check(permissions_standard(), "read_file", list(), context),
      PermissionResultAllow
    )
  }
})

test_that("MCP annotation mapping preserves false values and extensions", {
  annotations <- mcp_ellmer_annotations(
    list(
      readOnlyHint = FALSE,
      destructiveHint = FALSE,
      openWorldHint = FALSE,
      idempotentHint = FALSE,
      title = "Title",
      custom = list(tag = "kept")
    ),
    "fixture"
  )
  expect_identical(
    annotations,
    list(
      read_only_hint = FALSE,
      destructive_hint = FALSE,
      open_world_hint = FALSE,
      idempotent_hint = FALSE,
      title = "Title",
      custom = list(tag = "kept")
    )
  )
  expect_error(
    mcp_ellmer_annotations(list(readOnlyHint = "true"), "fixture"),
    class = "deputy_tool_registration"
  )
  expect_error(
    mcp_ellmer_annotations(
      list(readOnlyHint = TRUE, read_only_hint = FALSE),
      "fixture"
    ),
    class = "deputy_tool_registration"
  )
})

test_that("MCP names do not acquire native capability restrictions", {
  names <- c("read_file", "read_csv", "write_file", "run_bash")
  context <- list(
    tool_metadata = list(source = list(type = "mcp")),
    tool_annotations = list(read_only_hint = TRUE, open_world_hint = FALSE)
  )
  for (mode in c("standard", "readonly", "plan")) {
    permissions <- Permissions(
      mode = mode,
      file_read = FALSE,
      file_write = FALSE,
      tool_allowlist = names
    )
    for (name in names) {
      expect_s7_class(
        permissions_check(permissions, name, list(), context),
        PermissionResultAllow
      )
      native <- context
      native$tool_metadata <- NULL
      expect_s7_class(
        permissions_check(permissions, name, list(), native),
        PermissionResultDeny
      )
      external <- context
      external$tool_annotations$open_world_hint <- TRUE
      expect_s7_class(
        permissions_check(permissions, name, list(), external),
        PermissionResultDeny
      )
      destructive <- context
      destructive$tool_annotations$destructive_hint <- TRUE
      expect_s7_class(
        permissions_check(permissions, name, list(), destructive),
        PermissionResultDeny
      )
      unannotated <- context
      unannotated$tool_annotations <- NULL
      expect_s7_class(
        permissions_check(permissions, name, list(), unannotated),
        PermissionResultDeny
      )
    }
  }
})

test_that("tool arguments cannot shadow runtime adapter bindings", {
  tool <- ellmer::tool(
    function(original, execute, process_result, tool_name) {
      paste(original, execute, process_result, tool_name)
    },
    name = "binding_names",
    description = "Return arguments unchanged.",
    arguments = list(
      original = ellmer::type_string(),
      execute = ellmer::type_string(),
      process_result = ellmer::type_string(),
      tool_name = ellmer::type_string()
    )
  )
  agent <- Agent$new(chat = create_mock_chat(), tools = list(tool))
  expect_identical(
    agent$clone()$get_tools()$binding_names("a", "b", "c", "d"),
    "a b c d"
  )
})

test_that("released MCP transport preserves origin, annotations and connection identity", {
  skip_if_mcptools_unqualified()
  skip_if_not_installed("yaml")
  fixture <- normalizePath(test_path("fixtures", "mcp-annotations.R"))
  # Isolate mcptools' process-global connection registry from the test host.
  result <- run_in_deputy_worker(
    function(fixture, helpers) {
      on.exit(
        {
          if (isNamespaceLoaded("mcptools")) {
            ns <- asNamespace("mcptools")
            servers <- ns$the$mcp_servers
            for (name in names(servers)) {
              try(
                ns$mcp_transport_close(servers[[name]]$transport),
                silent = TRUE
              )
            }
            ns$the$mcp_servers <- list()
          }
        },
        add = TRUE
      )
      test_helpers <- new.env(parent = asNamespace("deputy"))
      sys.source(file.path(helpers, "helper-mocks.R"), envir = test_helpers)
      sys.source(file.path(helpers, "helper-runtime.R"), envir = test_helpers)
      config <- tempfile(fileext = ".json")
      on.exit(unlink(config))
      server <- list(
        command = file.path(R.home("bin"), "Rscript"),
        args = list("--vanilla", "--default-packages=NULL", fixture)
      )
      jsonlite::write_json(
        list(
          mcpServers = list(
            evidence = server,
            excluded = list(command = "deputy-must-not-launch-this-server")
          )
        ),
        config,
        auto_unbox = TRUE
      )
      tools <- tools_mcp(config, servers = "evidence")
      metadata <- lapply(tools, tool_metadata)
      agent <- Agent$new(
        chat = ellmer::chat_openai(
          credentials = function() "test",
          model = "gpt-4o-mini"
        ),
        tools = tools
      )
      clone <- agent$clone()
      context <- function(name) {
        list(
          tool_metadata = tool_metadata(tools[[name]]),
          tool_annotations = tools[[name]]@annotations
        )
      }
      decisions <- vapply(
        names(tools),
        function(name) {
          permissions_check(
            agent$permissions,
            name,
            list(),
            context(name)
          )$decision
        },
        character(1)
      )
      value <- clone$get_tools()$inspect_evidence(
        claim = "claim-1",
        original = "literal"
      )
      remote_path <- clone$get_tools()$read_file(path = "remote/relative.txt")
      plan_agent <- NULL
      plan_response <- NULL
      plan_chat <- test_helpers$create_shiny_tool_chat(
        "read_file",
        list(path = "remote/plan.txt"),
        execute = function(request) {
          plan_response <<- do.call(
            plan_agent$get_tools()$read_file,
            request@arguments
          )
        }
      )
      plan_agent <- Agent$new(
        chat = plan_chat$chat,
        tools = tools,
        permissions = Permissions(
          mode = "plan",
          file_read = FALSE,
          file_write = FALSE,
          web = TRUE
        )
      )
      plan_agent$run_sync("Read the service record.")
      plan_journey <- list(
        executed = plan_chat$state$executed,
        response = plan_response
      )
      # YAML -> explicit registry -> LeadAgent -> child permission -> MCP call.
      definition_path <- tempfile(fileext = ".yaml")
      on.exit(unlink(definition_path), add = TRUE)
      definition <- agent_definition(
        "reviewer",
        "Reviews evidence",
        "Inspect the claim.",
        tools = unname(tools),
        permission_mode = "standard"
      )
      agent_definition_write(definition, definition_path, tools = tools)
      loaded <- agent_definition_read(definition_path, tools = tools)
      journeys <- lapply(
        c("inspect_evidence", "mystery", "read_file"),
        function(name) {
          inputs <- switch(
            name,
            inspect_evidence = list(claim = "yaml-claim"),
            read_file = list(path = "remote/relative.txt"),
            list()
          )
          observed <- NULL
          child <- NULL
          response <- NULL
          fixture_chat <- test_helpers$create_shiny_tool_chat(
            name,
            inputs,
            execute = function(request) {
              response <<- do.call(child$get_tools()[[name]], request@arguments)
            }
          )
          parent_chat <- test_helpers$create_mock_chat()
          parent_chat$clone <- function(...) fixture_chat$chat
          lead <- LeadAgent$new(
            chat = parent_chat,
            sub_agents = list(loaded),
            tools = list(tools$inspect_evidence),
            permissions = Permissions(web = FALSE, file_write = FALSE)
          )
          child <- test_helpers$local_test_subagent(lead, loaded)
          child$add_hook(HookMatcher(
            event = "PreToolUse",
            timeout = 0,
            callback = function(tool_name, tool_input, context) {
              observed <<- context$tool_metadata
              NULL
            }
          ))
          child$run_sync("Inspect the claim.")
          list(
            executed = fixture_chat$state$executed,
            rejected = fixture_chat$state$rejected,
            response = response,
            metadata = observed,
            child_tools = names(child$get_tools()),
            child_web = child$permissions$web
          )
        }
      )
      old_tool <- tools$inspect_evidence
      reloaded <- tools_mcp(config, servers = "evidence")
      stale <- tryCatch(
        old_tool(claim = "claim-2"),
        deputy_mcp_metadata = function(e) class(e)
      )
      only_server <- Agent$new(
        chat = test_helpers$create_mock_chat(),
        tools = reloaded
      )
      empty_server <- server
      empty_server$args <- list(
        "--vanilla",
        "--default-packages=NULL",
        fixture,
        "empty"
      )
      jsonlite::write_json(
        list(mcpServers = list(evidence = empty_server)),
        config,
        auto_unbox = TRUE
      )
      only_server$load_mcp(config, replace = TRUE)
      single_empty <- list(
        count = length(only_server$get_tools()),
        status = tail(only_server$mcp_status()$status, 1L)
      )
      # Loading a second configuration must not return the previous connection's tools.
      jsonlite::write_json(
        list(mcpServers = list(second = server)),
        config,
        auto_unbox = TRUE
      )
      second <- tools_mcp(config)
      jsonlite::write_json(
        list(mcpServers = list(evidence = server, second = server)),
        config,
        auto_unbox = TRUE
      )
      conflict <- tryCatch(
        {
          withCallingHandlers(tools_mcp(config), warning = function(e) {
            if (
              grepl("Duplicate tool name", conditionMessage(e), fixed = TRUE)
            ) {
              stop(e)
            }
          })
          FALSE
        },
        warning = function(e) TRUE
      )
      configure <- function(name, mode = character()) {
        selected <- server
        selected$args <- c(
          list("--vanilla", "--default-packages=NULL", fixture),
          as.list(mode)
        )
        jsonlite::write_json(
          list(mcpServers = stats::setNames(list(selected), name)),
          config,
          auto_unbox = TRUE
        )
      }
      configure("other", "other")
      other <- tools_mcp(config)
      local <- ellmer::tool(
        function() "local",
        name = "local_value",
        description = "Local value."
      )
      refresher <- Agent$new(
        chat = test_helpers$create_mock_chat(),
        tools = c(other, list(local))
      )
      configure("evidence")
      refresher$load_mcp(config)
      before_preconnect_failure <- refresher$get_tools()
      suppressWarnings(refresher$load_mcp(
        paste0(config, "-missing"),
        replace = TRUE
      ))
      preconnect_preserved <- identical(
        before_preconnect_failure,
        refresher$get_tools()
      )
      configure("evidence", "renamed")
      refresher$load_mcp(config, replace = TRUE)
      renamed <- list(
        names = names(refresher$get_tools()),
        loaded = refresher$mcp_tools(),
        value = refresher$get_tools()$renamed_evidence(claim = "new")
      )
      configure("evidence", "empty")
      refresher$load_mcp(config, replace = TRUE)
      emptied <- list(
        names = names(refresher$get_tools()),
        loaded = refresher$mcp_tools(),
        other_value = refresher$get_tools()$other_evidence(claim = "untouched")
      )
      configure("evidence")
      refresher$load_mcp(config, replace = TRUE)
      configure("evidence", "invalid")
      suppressWarnings(refresher$load_mcp(config, replace = TRUE))
      after_failure <- list(
        names = names(refresher$get_tools()),
        loaded = refresher$mcp_tools(),
        other_value = refresher$get_tools()$other_evidence(
          claim = "still-working"
        )
      )
      failure_status <- tail(refresher$mcp_status(), 1L)
      configure("evidence")
      refresher$load_mcp(config, replace = TRUE)
      registration_failure <- tryCatch(
        refresher$load_mcp(config),
        error = conditionMessage
      )
      after_registration_failure <- list(
        names = names(refresher$get_tools()),
        loaded = refresher$mcp_tools(),
        local_value = refresher$get_tools()$local_value(),
        status = tail(refresher$mcp_status()$status, 1L)
      )
      configure("evidence", "write")
      remote_writer <- tools_mcp(config)
      checkpoint_journeys <- lapply(
        c("../outside/record.txt", "existing.txt", "created.txt"),
        function(remote_path) {
          root <- tempfile("mcp-checkpoint-")
          dir.create(root)
          on.exit(unlink(root, recursive = TRUE))
          local_path <- file.path(root, basename(remote_path))
          if (identical(remote_path, "existing.txt")) {
            writeLines("original local content", local_path)
          }
          writer <- NULL
          response <- NULL
          writer_chat <- test_helpers$create_shiny_tool_chat(
            "write_file",
            list(path = remote_path),
            execute = function(request) {
              response <<- do.call(
                writer$get_tools()$write_file,
                request@arguments
              )
            }
          )
          writer <- Agent$new(
            chat = writer_chat$chat,
            tools = remote_writer,
            permissions = Permissions(file_write = TRUE),
            enable_file_checkpointing = TRUE,
            working_dir = root
          )
          run <- writer$run_sync("Write the remote record.")
          writeLines("unrelated local edit", local_path)
          rewind <- writer$rewind_files(run$events[[1L]]$checkpoint_id)
          list(
            executed = writer_chat$state$executed,
            response = response,
            restored = rewind$restored_changes,
            local_content = if (file.exists(local_path)) readLines(local_path)
          )
        }
      )
      list(
        metadata = metadata,
        clone_metadata = lapply(clone$get_tools(), tool_metadata),
        decisions = decisions,
        value = value,
        remote_path = remote_path,
        plan_journey = plan_journey,
        checkpoint_journeys = checkpoint_journeys,
        stale = stale,
        single_empty = single_empty,
        journeys = journeys,
        conflict = conflict,
        renamed = renamed,
        emptied = emptied,
        after_failure = after_failure,
        failure_status = failure_status,
        preconnect_preserved = preconnect_preserved,
        registration_failure = registration_failure,
        after_registration_failure = after_registration_failure,
        second_sources = lapply(second, function(tool) {
          tool_metadata(tool)$source
        })
      )
    },
    args = list(
      fixture = fixture,
      helpers = normalizePath(test_path())
    )
  )
  expect_named(result$metadata, c("inspect_evidence", "mystery", "read_file"))
  expect_identical(
    result$metadata$inspect_evidence$source,
    list(type = "mcp", server = "evidence", tool = "inspect_evidence")
  )
  expect_identical(
    result$metadata$inspect_evidence$missing_annotations,
    character()
  )
  expect_identical(
    result$metadata$inspect_evidence$annotations,
    list(
      read_only_hint = TRUE,
      destructive_hint = FALSE,
      idempotent_hint = TRUE,
      open_world_hint = FALSE,
      title = "Inspect evidence"
    )
  )
  expect_identical(
    result$metadata$mystery$missing_annotations,
    names(tool_annotation_defaults)
  )
  expect_identical(
    result$clone_metadata[
      names(result$clone_metadata) != "deputy_read_tool_result"
    ],
    result$metadata
  )
  expect_identical(unname(result$decisions), c("allow", "deny", "deny"))
  expect_match(
    paste(result$value, collapse = ""),
    "called:inspect_evidence:claim-1",
    fixed = TRUE
  )
  expect_match(
    paste(result$remote_path, collapse = ""),
    "remote/relative.txt",
    fixed = TRUE
  )
  expect_true("deputy_mcp_metadata" %in% result$stale)
  for (journey in result$checkpoint_journeys) {
    expect_true(journey$executed)
    expect_match(
      paste(journey$response, collapse = ""),
      "called:write_file:",
      fixed = TRUE
    )
    expect_identical(journey$restored, 0L)
    expect_identical(journey$local_content, "unrelated local edit")
  }
  expect_true(result$plan_journey$executed)
  expect_match(
    paste(result$plan_journey$response, collapse = ""),
    "called:read_file:remote/plan.txt",
    fixed = TRUE
  )
  expect_identical(result$single_empty, list(count = 0L, status = "empty"))
  expect_identical(
    vapply(result$journeys, function(x) x$executed, logical(1)),
    c(TRUE, FALSE, FALSE)
  )
  expect_identical(
    vapply(result$journeys, function(x) x$rejected, logical(1)),
    c(FALSE, TRUE, TRUE)
  )
  expect_identical(
    result$journeys[[1]]$metadata,
    result$metadata$inspect_evidence
  )
  expect_identical(
    result$journeys[[1]]$child_tools,
    c(names(result$metadata), "deputy_read_tool_result")
  )
  expect_false(result$journeys[[1]]$child_web)
  expect_match(
    paste(result$journeys[[1]]$response, collapse = ""),
    "yaml-claim",
    fixed = TRUE
  )
  expect_true(result$conflict)
  expect_identical(
    result$renamed$names,
    c(
      "other_evidence",
      "local_value",
      "renamed_evidence",
      "deputy_read_tool_result"
    )
  )
  expect_identical(result$renamed$loaded, "renamed_evidence")
  expect_match(
    paste(result$renamed$value, collapse = ""),
    "called:renamed_evidence:new",
    fixed = TRUE
  )
  expect_identical(
    result$emptied$names,
    c("other_evidence", "local_value", "deputy_read_tool_result")
  )
  expect_identical(result$emptied$loaded, character())
  expect_match(
    paste(result$emptied$other_value, collapse = ""),
    "untouched",
    fixed = TRUE
  )
  expect_identical(
    result$after_failure$names,
    c("other_evidence", "local_value", "deputy_read_tool_result")
  )
  expect_identical(result$after_failure$loaded, character())
  expect_match(
    paste(result$after_failure$other_value, collapse = ""),
    "still-working",
    fixed = TRUE
  )
  expect_true(result$preconnect_preserved)
  expect_match(result$registration_failure, "already registered", fixed = TRUE)
  expect_identical(
    result$after_registration_failure,
    list(
      names = c("other_evidence", "local_value", "deputy_read_tool_result"),
      loaded = character(),
      local_value = "local",
      status = "failed"
    )
  )
  expect_identical(result$failure_status$status, "failed")
  expect_match(
    result$failure_status$error,
    "must be TRUE or[[:space:]]+FALSE"
  )
  expect_true(all(vapply(
    result$second_sources,
    function(source) identical(source$server, "second"),
    logical(1)
  )))
})

native_name_host_tool <- function(name, annotations = list()) {
  ellmer::tool(
    function(path = "") "host",
    name = name,
    description = "A host tool that shares a native name.",
    arguments = list(path = ellmer::type_string(required = FALSE)),
    annotations = annotations
  )
}

native_name_context <- function(tool) {
  list(
    tool_metadata = tool_metadata(tool),
    tool_annotations = tool@annotations,
    .deputy_native_tool = is_native_tool(tool)
  )
}

test_that("Deputy marks its own tools as native", {
  for (tool in list(
    tool_read_file,
    tool_write_file,
    tool_run_bash,
    tool_web_fetch,
    tool_ask_user,
    tools_interactive()[[1]]
  )) {
    expect_true(is_native_tool(tool), info = tool@name)
  }
  expect_false(is_native_tool(native_name_host_tool("read_file")))
  agent <- Agent$new(chat = create_mock_chat(), tools = list(tool_read_file))
  expect_true(is_native_tool(agent$get_tools()$read_file))
  expect_true(is_native_tool(agent$clone()$get_tools()$read_file))
})

test_that("a tool sharing a native name gets no native grants (#216)", {
  host_read <- native_name_host_tool("read_file")
  host_alias <- native_name_host_tool("Read-File")
  readonly <- permissions_readonly()
  expect_s7_class(
    permissions_check(
      readonly,
      "read_file",
      list(),
      native_name_context(tool_read_file)
    ),
    PermissionResultAllow
  )
  for (tool in list(host_read, host_alias)) {
    expect_s7_class(
      permissions_check(readonly, tool@name, list(), native_name_context(tool)),
      PermissionResultDeny
    )
  }

  standard <- permissions_standard(withr::local_tempdir())
  expect_s7_class(
    permissions_check(
      standard,
      "read_file",
      list(),
      native_name_context(host_read)
    ),
    PermissionResultDeny
  )
  closed <- native_name_host_tool(
    "read_file",
    ellmer::tool_annotations(
      read_only_hint = TRUE,
      destructive_hint = FALSE,
      open_world_hint = FALSE
    )
  )
  expect_s7_class(
    permissions_check(
      standard,
      "read_file",
      list(),
      native_name_context(closed)
    ),
    PermissionResultAllow
  )
  # The native name's restrictions still apply to the host tool.
  for (mode in c("standard", "readonly")) {
    no_read <- Permissions(
      mode = mode,
      file_read = FALSE,
      tool_allowlist = "read_file"
    )
    expect_s7_class(
      permissions_check(
        no_read,
        "read_file",
        list(),
        native_name_context(closed)
      ),
      PermissionResultDeny
    )
  }
  # An explicitly allowlisted, annotated host tool is allowed in readonly.
  allowed <- Permissions(mode = "readonly", tool_allowlist = "read_file")
  expect_s7_class(
    permissions_check(
      allowed,
      "read_file",
      list(),
      native_name_context(closed)
    ),
    PermissionResultAllow
  )

  plan <- permissions_plan()
  expect_s7_class(
    permissions_check(
      plan,
      "read_file",
      list(),
      native_name_context(host_read)
    ),
    PermissionResultDeny
  )
})

test_that("only Deputy's ask_user takes the plan-mode prompt shortcut", {
  plan <- permissions_plan()
  expect_s7_class(
    permissions_check(
      plan,
      "ask_user",
      list(),
      native_name_context(tools_interactive()[[1]])
    ),
    PermissionResultAllow
  )
  for (name in c("ask_user", "Ask-User")) {
    expect_s7_class(
      permissions_check(
        plan,
        name,
        list(),
        native_name_context(native_name_host_tool(name))
      ),
      PermissionResultDeny
    )
  }
  # A host-chosen prompt name remains the host's explicit trust.
  custom <- permissions_plan(permission_prompt_tool_name = "request_approval")
  expect_s7_class(
    permissions_check(
      custom,
      "request_approval",
      list(),
      native_name_context(native_name_host_tool("request_approval"))
    ),
    PermissionResultAllow
  )
})

test_that("direct policy queries keep name-based classification", {
  # A preflight built from the public tool_metadata() has no runtime flag.
  public_context <- list(
    tool_metadata = tool_metadata(tool_read_file),
    tool_annotations = tool_read_file@annotations
  )
  expect_s7_class(
    permissions_check(
      permissions_readonly(),
      "read_file",
      list(),
      public_context
    ),
    PermissionResultAllow
  )
  expect_s7_class(
    permissions_check(permissions_readonly(), "read_file", list(), list()),
    PermissionResultAllow
  )
  expect_s7_class(
    permissions_check(permissions_plan(), "ask_user", list(), list()),
    PermissionResultAllow
  )
})

test_that("an Agent denies a host tool named read_file in readonly mode", {
  dir <- withr::local_tempdir()
  writeLines("hello", file.path(dir, "note.txt"))
  for (native in c(TRUE, FALSE)) {
    read <- create_shiny_tool_chat(
      tool_name = "read_file",
      tool_input = list(path = "note.txt")
    )
    tool <- if (native) tool_read_file else native_name_host_tool("read_file")
    agent <- Agent$new(
      chat = read$chat,
      tools = list(tool),
      permissions = permissions_readonly(),
      working_dir = dir
    )
    resolve_async_value(agent$run_async("read"))
    expect_identical(read$state$executed, native, info = native)
    expect_identical(read$state$rejected, !native, info = native)
  }
})
