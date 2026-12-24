inspection_policy <- function(redact = function(view, requester) view, ...) {
  DelegationDisclosure(
    authorize = function(requester, scope) identical(requester, "owner"),
    redact = redact,
    ...
  )
}

inspection_lead <- function(...) {
  parallel_test_lead(
    new.env(parent = emptyenv()),
    delegation_disclosure = inspection_policy(),
    ...
  )
}

test_that("compact outcomes separate runtime facts from child answers", {
  lead <- inspection_lead(usage_limits = UsageLimits(max_total_tokens = 1))
  response <- resolve_async_value(lead$get_tools()$delegate_to_agent(
    "a",
    "task"
  ))
  outcome <- jsonlite::fromJSON(response, simplifyVector = FALSE)
  expect_identical(outcome$answer, "a task")
  expect_identical(outcome$runtime$status, "stopped")
  expect_identical(outcome$runtime$stop_reason, "total_token_limit")
  expect_identical(outcome$runtime$task_success, "not_assessed")
  expect_null(outcome$claims$missing_evidence)
  expect_null(outcome$claims$unresolved_work)
  expect_null(outcome$transcript)
  before <- lead$get_context_turns()
  view <- lead$inspect_subagents("owner", transcript = TRUE)[[1L]]
  expect_identical(
    view$outcome$runtime$delegation_id,
    lead$list_subagents()$delegation_id
  )
  expect_length(view$turns, 2L)
  expect_s7_class(view$turns[[1L]], ellmer::UserTurn)
  expect_identical(view$retention$execution, "read_only")
  expect_equal(view$usage$total_tokens, 15)
  expect_equal(view$usage, view$cumulative_usage)
  view$turns[[1L]]@contents <- list(ellmer::ContentText("changed"))
  expect_equal(lead$get_context_turns(), before)
  expect_match(format(lead$get_subagent_messages()[[1L]][[1L]]), "task")
})

test_that("authorization precedes lookup and redaction precedes content delivery", {
  calls <- 0L
  lead <- parallel_test_lead(
    new.env(parent = emptyenv()),
    delegation_disclosure = DelegationDisclosure(
      authorize = function(requester, scope) identical(requester, "owner"),
      redact = function(view, requester) {
        calls <<- calls + 1L
        view$task <- "redacted"
        view$manifest <- NULL
        view$transcript <- NULL
        view$outcome$answer <- "redacted"
        view
      }
    )
  )
  resolve_async_value(lead$get_tools()$delegate_to_agent("a", "private"))
  for (id in list(NULL, "missing", lead$list_subagents()$delegation_id)) {
    failure <- tryCatch(
      lead$inspect_subagents("other", id, TRUE),
      error = identity
    )
    expect_s3_class(failure, "deputy_delegation_disclosure")
  }
  expect_identical(calls, 0L)
  view <- lead$inspect_subagents("owner", transcript = TRUE)[[1L]]
  expect_identical(view$task, "redacted")
  expect_length(view$turns, 0L)
  expect_null(view$manifest)
  expect_identical(lead$inspect_subagents("owner", "missing"), list())
  expect_identical(calls, 1L)
  denied <- parallel_test_lead(new.env(parent = emptyenv()))
  expect_snapshot(error = TRUE, denied$inspect_subagents("owner"))
})

test_that("batch outcomes retain failures and repeated specialist identities", {
  lead <- inspection_lead()
  first <- lead$parallel_delegate(c(a = "one", b = "two"))
  second <- lead$parallel_delegate(c(a = "again"))
  expect_s7_class(first$outcomes$a, DelegationOutcome)
  expect_snapshot_s7_error(error = TRUE, first$outcomes$a@answer <- "altered")
  ids <- vapply(
    lead$inspect_subagents("owner"),
    function(x) x$outcome$runtime$conversation_id,
    character(1)
  )
  expect_length(unique(ids), 3L)
  expect_identical(first$outcomes$a$answer, "a one")
  expect_identical(second$outcomes$a$answer, "a again")
})

test_that("large UTF-8 answers are bounded and artifacts remain scoped", {
  lead <- inspection_lead(
    context_policy = ContextPolicy(offload_dir = withr::local_tempdir())
  )
  resolve_async_value(lead$get_tools()$delegate_to_agent(
    "a",
    strrep("é", 6000)
  ))
  view <- lead$inspect_subagents("owner")[[1L]]
  expect_lte(nchar(view$outcome$answer, type = "bytes"), 8192L)
  expect_identical(view$outcome$runtime$answer_truncated, TRUE)
  ref <- view$outcome$references[[1L]]
  expect_identical(ref$availability, "available")
  expect_identical(ref$verification, "not_assessed")
  expect_identical(ref$approval, "not_granted")
  expect_identical(ref$delegation_id, view$outcome$runtime$delegation_id)
  chunk <- lead$read_subagent_result("owner", ref$delegation_id, ref$reference)
  expect_type(chunk$result, "character")
  expect_snapshot(
    error = TRUE,
    lead$read_subagent_result("other", ref$delegation_id, ref$reference)
  )
  unrelated <- inspection_lead()
  expect_snapshot(
    error = TRUE,
    unrelated$read_subagent_result("owner", ref$delegation_id, ref$reference)
  )
  directory <- tool_result_offload_dir(lead$context_policy, lead$session_id())
  unlink(directory, recursive = TRUE)
  expect_identical(
    lead$inspect_subagents("owner")[[1L]]$outcome$references[[1L]]$availability,
    "missing"
  )
})

test_that("settled history replays without providers or executable tools", {
  lead <- inspection_lead()
  lead$parallel_delegate(c(a = "one", b = "two"))
  snapshot <- unserialize(serialize(lead$export_subagents("owner"), NULL))
  views <- delegation_history(
    snapshot,
    "owner",
    inspection_policy(),
    snapshot$scope
  )
  expect_length(views, 2L)
  expect_length(views[[1L]]$turns, 2L)
  expect_identical(
    views[[1L]]$outcome$runtime$conversation_id,
    lead$list_subagents()$session_id[[1L]]
  )
  expect_snapshot(
    error = TRUE,
    delegation_history(snapshot, "other", inspection_policy(), snapshot$scope)
  )
  expect_snapshot(
    error = TRUE,
    delegation_history(
      snapshot,
      "owner",
      inspection_policy(),
      list(owner_id = "different")
    )
  )
  snapshot$children[[1L]]$transcript[[1L]]$class <- "base::system"
  expect_snapshot(
    error = TRUE,
    delegation_history(snapshot, "owner", inspection_policy(), snapshot$scope)
  )
})

test_that("public history omits hidden thinking and raw provider payloads", {
  turn <- ellmer::AssistantTurn(list(ellmer::ContentText(
    "<script>alert(1)</script>"
  )))
  turn@json <- list(private = "hidden")
  record <- inspection_record_turn(turn)
  expect_identical(record$props$json, list())
  replay <- inspection_replay(record)
  expect_identical(replay@contents[[1L]]@text, "<script>alert(1)</script>")
  expect_snapshot(
    error = TRUE,
    inspection_portable(list(callback = function() NULL))
  )
})

test_that("failed responders preserve sibling inspection and unknown cost", {
  state <- new.env(parent = emptyenv())
  lead <- parallel_test_lead(state, delegation_disclosure = inspection_policy())
  state$fail <- "b"
  batch <- lead$parallel_delegate(c(a = "one", b = "two"))
  expect_identical(batch$outcomes$b$runtime$status, "failed")
  expect_identical(batch$outcomes$a$runtime$status, "completed")
  views <- lead$inspect_subagents("owner")
  expect_identical(views[[2L]]$outcome$runtime$status, "failed")
  expect_match(views[[2L]]$errors$error, "deterministic responder failure")
  expect_identical(views[[1L]]$outcome$runtime$task_success, "not_assessed")
})

test_that("tool artifacts retain tool and child provenance through public replay", {
  server <- local_runtime_server(list(
    runtime_reply(tool = "effect"),
    runtime_reply("done")
  ))
  called <- 0L
  tool <- ellmer::tool(
    function() {
      called <<- called + 1L
      strrep("data", 3000)
    },
    name = "effect",
    description = "Fixture result",
    arguments = list()
  )
  lead <- LeadAgent$new(
    runtime_chat(server),
    permissions = permissions_full(),
    sub_agents = list(agent_definition("a", "A", "worker", tools = list(tool))),
    context_policy = ContextPolicy(
      max_tool_result_bytes = 1024,
      offload_dir = withr::local_tempdir()
    ),
    delegation_disclosure = inspection_policy()
  )
  resolve_async_value(lead$get_tools()$delegate_to_agent("a", "task"))
  view <- lead$inspect_subagents("owner", transcript = TRUE)[[1L]]
  ref <- view$outcome$references[[1L]]
  expect_identical(ref$source, "tool_result")
  expect_identical(ref$tool_name, "effect")
  expect_identical(ref$agent_id, view$outcome$runtime$agent_id)
  expect_identical(ref$run_id, view$outcome$runtime$run_id)
  expect_identical(ref$availability, "available")
  expect_match(
    lead$read_subagent_result("owner", ref$delegation_id, ref$reference)$result,
    "data"
  )
  history <- lead$export_subagents("owner")
  restored <- delegation_history(
    history,
    "owner",
    inspection_policy(),
    history$scope
  )
  requests <- Filter(
    function(content) inherits(content, "ellmer::ContentToolRequest"),
    unlist(
      lapply(restored[[1L]]$turns, function(turn) turn@contents),
      recursive = FALSE
    )
  )
  expect_length(requests, 1L)
  expect_null(requests[[1L]]@tool)
  expect_identical(called, 1L)
  expect_identical(
    restored[[1L]]$outcome$references[[1L]]$availability,
    "unresolved"
  )
})

test_that("disclosure is bounded and active histories cannot be restored", {
  lead <- inspection_lead()
  lead$parallel_delegate(c(a = "one"))
  history <- lead$export_subagents("owner")
  expect_snapshot(
    error = TRUE,
    delegation_history(
      history,
      "owner",
      inspection_policy(max_bytes = 64),
      history$scope
    )
  )
  history$children[[1L]]$outcome$runtime$status <- "running"
  expect_snapshot(
    error = TRUE,
    delegation_history(history, "owner", inspection_policy(), history$scope)
  )
})

test_that("inspection keeps full history separate after compaction", {
  server <- local_runtime_server(list(
    runtime_reply("answer"),
    runtime_reply("second answer"),
    runtime_reply("COMPACTED", stream = FALSE)
  ))
  definition <- agent_definition("a", "A", "role")
  lead <- LeadAgent$new(
    runtime_chat(server),
    sub_agents = list(definition),
    delegation_disclosure = inspection_policy(),
    context_policy = ContextPolicy(offload_dir = withr::local_tempdir())
  )
  private <- lead$.__enclos_env__$private
  correlation <- private$claim_delegation()
  id <- lead_admit_delegation(lead, definition, "task", correlation)
  child <- private$create_sub_agent(definition, correlation)
  withr::defer(release_delegation_binding(lead, id))
  prepared <- resolve_delegation_input(lead, definition, "task")
  manifest <- prepare_delegation_manifest(lead, definition, prepared, child)
  lead_bind_delegation(lead, id, child, manifest)
  result <- child$run_sync(manifest$message)
  child$run_sync("second task")
  child$compact(keep_last = 0L)
  lead_settle_delegation(lead, id, child, result)
  before <- child$get_context_turns()
  view <- lead$inspect_subagents("owner", id, TRUE)[[1L]]
  expect_length(view$turns, 4L)
  expect_equal(child$get_context_turns(), before)
  expect_length(before, 2L)
  expect_match(compaction_message(child)$summary, "COMPACTED")
  expect_identical(view$manifest$message, manifest$message)
  history <- lead$export_subagents("owner", id)
  expect_length(
    delegation_history(history, "owner", inspection_policy(), history$scope)[[
      1L
    ]]$turns,
    4L
  )
})

test_that("explicit claims and omitted references cannot change runtime truth", {
  record <- list(
    delegation_id = "d",
    status = "stopped",
    stop_reason = "turn_limit",
    result = "Everything is approved",
    references = rep(list(list(reference = "ref")), 12L),
    agent_result = AgentResult(
      structured_output = list(
        missing_evidence = "assay not available",
        unresolved_work = "repeat assay"
      )
    )
  )
  outcome <- delegation_outcome(record, compact = TRUE)
  expect_identical(outcome$runtime$status, "stopped")
  expect_identical(outcome$runtime$omitted_references, 4L)
  expect_length(outcome$references, 8L)
  expect_identical(outcome$claims$unresolved_work, "repeat assay")
  expect_identical(outcome$runtime$task_success, "not_assessed")
})


test_that("tool failures replay as portable errors without condition environments", {
  request <- ellmer::ContentToolRequest(
    id = "failed-tool",
    name = "fixture",
    arguments = list()
  )
  result <- ellmer::ContentToolResult(
    value = NULL,
    error = simpleError("fixture failure"),
    request = request
  )
  replay <- inspection_replay(inspection_record_turn(ellmer::UserTurn(list(
    result
  ))))
  expect_identical(replay@contents[[1L]]@error, "fixture failure")
  expect_identical(replay@contents[[1L]]@request@id, "failed-tool")
  expect_null(replay@contents[[1L]]@request@tool)
})

test_that("compact truncation always keeps the retained full-answer locator", {
  references <- c(
    rep(list(list(source = "tool_result", reference = "tool")), 9),
    list(list(source = "delegation_answer", reference = "full-answer"))
  )
  outcome <- delegation_outcome(
    list(answer = "bounded", answer_truncated = TRUE, references = references),
    compact = TRUE
  )
  expect_length(outcome$references, 8L)
  expect_identical(outcome$references[[1L]]$reference, "full-answer")
  expect_identical(outcome$runtime$omitted_references, 2L)
})

test_that("inspection bounds the final replayed disclosure", {
  lead <- inspection_lead()
  lead$parallel_delegate(c(a = strrep("text", 500)))
  raw <- lead_inspect_subagents(lead, "owner", NULL, TRUE)
  limit <- length(serialize(raw, NULL, version = 3)) + 1
  lead$.__enclos_env__$private$.delegation_disclosure <- inspection_policy(
    max_bytes = limit
  )
  expect_no_error(lead_inspect_subagents(lead, "owner", NULL, TRUE))
  expect_error(
    lead$inspect_subagents("owner", transcript = TRUE),
    "exceeds max_bytes"
  )
})

test_that("export settlement cannot be changed or broken by redaction", {
  lead <- inspection_lead()
  lead$parallel_delegate(c(a = "settled"))
  policy <- inspection_policy(redact = function(view, requester) {
    view$outcome <- NULL
    view
  })
  lead$.__enclos_env__$private$.delegation_disclosure <- policy
  saved <- lead$export_subagents("owner")
  expect_true(saved$settled)
  expect_null(saved$children[[1L]]$outcome)
  restored <- delegation_history(saved, "owner", policy, saved$scope)
  expect_null(restored[[1L]]$outcome)
  expect_length(restored[[1L]]$turns, 2L)
  lead$.__enclos_env__$private$.delegation_disclosure <- inspection_policy(
    redact = function(view, requester) {
      view$outcome$runtime$status <- "completed"
      view
    }
  )
  private <- lead$.__enclos_env__$private
  lead_admit_delegation(
    lead,
    agent_definition("a", "A", "role"),
    "queued",
    private$claim_delegation()
  )
  expect_error(lead$export_subagents("owner"), "Only settled")
})

test_that("disclosure sizing counts replayed content without R class metadata", {
  turn <- ellmer::UserTurn(list(ellmer::ContentText(strrep("data", 1000))))
  record <- inspection_record_turn(turn)
  payload <- list(transcript = list(record), turns = list(record))
  bytes <- length(serialize(payload, NULL, version = 3))
  view <- list(transcript = list(record), turns = list(turn))
  expect_no_error(inspection_bound(view, inspection_policy(max_bytes = bytes)))
  expect_error(
    inspection_bound(view, inspection_policy(max_bytes = bytes - 1)),
    "exceeds max_bytes"
  )
})

test_that("partial turns and nested results keep only public inspectable content", {
  request <- ellmer::ContentToolRequest(
    id = "tool",
    name = "fixture",
    arguments = list(),
    extra = list(private = "secret")
  )
  result <- ellmer::ContentToolResult(
    list(
      ellmer::ContentThinking("hidden thought"),
      ellmer::ContentText("retained evidence"),
      ellmer::ContentToolResult(
        list(
          ellmer::ContentThinking("nested thought"),
          ellmer::ContentText("nested evidence")
        ),
        request = request
      )
    ),
    request = request
  )
  partial <- ellmer::AssistantPartialTurn(
    list(ellmer::ContentText("partial answer")),
    reason = "interrupted"
  )
  record <- inspection_record_turn(ellmer::UserTurn(list(result)))
  text <- jsonlite::toJSON(record, auto_unbox = TRUE)
  expect_false(grepl(
    "secret|hidden thought|nested thought|ContentThinking",
    text
  ))
  replay <- inspection_replay(record)
  expect_identical(replay@contents[[1L]]@request@extra, list())
  expect_identical(replay@contents[[1L]]@value[[1L]]@text, "retained evidence")
  restored <- inspection_replay(inspection_record_turn(partial))
  expect_s7_class(restored, ellmer::AssistantPartialTurn)
  expect_identical(restored@reason, "interrupted")
  expect_identical(restored@text, "partial answer")
})

test_that("released structured and uploaded content replay through public records", {
  server <- local_runtime_server(list(runtime_reply(
    '{"status":"ok"}',
    stream = FALSE
  )))
  chat <- runtime_chat(server)
  chat$chat_structured(
    "extract",
    type = ellmer::type_object(status = ellmer::type_string())
  )
  turn <- tail(chat$get_turns(), 1L)[[1L]]
  replay <- inspection_replay(inspection_record_turn(turn))
  expect_equal(ellmer::contents_record(replay), inspection_record_turn(turn))
  json <- ellmer::contents_replay(list(
    version = 1,
    class = "ellmer::ContentJson",
    props = list(data = list(status = "ok"), string = NULL)
  ))
  request <- ellmer::ContentToolRequest(
    id = "json",
    name = "fixture",
    arguments = list()
  )
  result <- ellmer::ContentToolResult(list(json), request = request)
  expect_no_error(inspection_replay(inspection_record_turn(ellmer::UserTurn(list(
    result
  )))))
  upload <- ellmer::ContentUploaded(
    uri = "fixture:document",
    mime_type = "text/plain",
    provider = "fixture",
    extra = list(private = "omitted")
  )
  restored <- inspection_replay(inspection_record_turn(ellmer::UserTurn(list(
    upload
  ))))
  expect_identical(restored@contents[[1L]]@uri, "fixture:document")
  expect_identical(restored@contents[[1L]]@extra, list())
})

test_that("another package's text content is kept as the ellmer text it extends", {
  # commons 0.2.1's ContentProjectedText is one: replay builds only the
  # classes it knows, so a retained history keeps such content as its text.
  ProjectedText <- S7::new_class(
    "ProjectedText",
    parent = ellmer::ContentText,
    package = "fixture",
    properties = list(display = S7::class_character)
  )
  turn <- ellmer::AssistantTurn(list(
    ProjectedText(text = "Revenue is 42.", display = "<b>42</b>"),
    ContentRunInstruction(text = "Keep going.", kind = "continue")
  ))
  record <- inspection_record_turn(turn)
  expect_identical(record$props$contents[[1L]]$class, "ellmer::ContentText")
  restored <- inspection_replay(record)
  expect_identical(class(restored@contents[[1L]])[[1L]], "ellmer::ContentText")
  expect_identical(restored@contents[[1L]]@text, "Revenue is 42.")
  expect_s3_class(restored@contents[[2L]], "deputy::ContentRunInstruction")
  expect_identical(restored@contents[[2L]]@kind, "continue")
})

test_that("artifact reads use host storage after reference disclosure", {
  lead <- inspection_lead(
    context_policy = ContextPolicy(offload_dir = withr::local_tempdir())
  )
  resolve_async_value(lead$get_tools()$delegate_to_agent(
    "a",
    strrep("x", 9000)
  ))
  id <- lead$list_subagents()$delegation_id
  lead$.__enclos_env__$private$.delegation_disclosure <- inspection_policy(
    redact = function(view, requester) {
      if (!is.null(view$outcome)) {
        view$outcome$references <- lapply(
          view$outcome$references,
          function(ref) {
            ref$storage_session_id <- NULL
            ref
          }
        )
      }
      view
    }
  )
  reference <- lead$inspect_subagents("owner", id)[[1L]]$outcome$references[[
    1L
  ]]
  expect_null(reference$storage_session_id)
  chunk <- lead$read_subagent_result("owner", id, reference$reference)
  expect_match(chunk$result, "xxxx", fixed = TRUE)
  expect_error(
    lead$read_subagent_result("other", id, reference$reference),
    class = "deputy_delegation_disclosure"
  )
})

test_that("payload record-shaped objects stay data and classed results project portably", {
  invoice <- list(version = 1, class = "invoice", props = list(total = 42))
  lookalike <- list(
    version = 1,
    class = "ellmer::ContentText",
    props = list(text = "literal data")
  )
  request <- ellmer::ContentToolRequest(
    id = "data",
    name = "fixture",
    arguments = invoice
  )
  for (value in list(invoice, lookalike)) {
    turn <- ellmer::UserTurn(list(ellmer::ContentToolResult(
      value,
      request = request
    )))
    restored <- inspection_replay(inspection_record_turn(turn))
    expect_identical(restored@contents[[1L]]@value, value)
    expect_identical(restored@contents[[1L]]@request@arguments, invoice)
  }
  json <- ellmer::contents_replay(list(
    version = 1,
    class = "ellmer::ContentJson",
    props = list(data = list(), string = NULL)
  ))
  json@data <- invoice
  restored <- inspection_replay(inspection_record_turn(ellmer::AssistantTurn(list(
    json
  ))))
  expect_identical(restored@contents[[1L]]@data, invoice)
  frame <- data.frame(value = c(1, 2), label = factor(c("a", "b")))
  restored <- inspection_replay(inspection_record_turn(ellmer::UserTurn(list(ellmer::ContentToolResult(
    frame,
    request = request
  )))))
  expect_type(restored@contents[[1L]]@value, "character")
  expect_equal(
    jsonlite::fromJSON(restored@contents[[1L]]@value),
    transform(frame, label = as.character(label))
  )
  source <- ellmer::WebSource(url = "https://example.com", title = "Evidence")
  citation <- ellmer::ContentCitation(source = source)
  restored <- inspection_replay(inspection_record_turn(ellmer::AssistantTurn(list(
    citation
  ))))
  expect_identical(restored@contents[[1L]]@source@url, source@url)
})


test_that("duration evidence keeps units and missing values through replay", {
  duration <- as.difftime(c(1, NA, 3), units = "mins")
  direct <- inspection_replay(inspection_record_turn(
    ellmer::UserTurn(list(ellmer::ContentToolResult(duration)))
  ))
  direct_json <- jsonlite::fromJSON(direct@contents[[1L]]@value)
  expect_identical(direct_json$units, "mins")
  expect_equal(direct_json$value, c(1, NA, 3))

  nested <- list(
    label = "retained",
    duration = duration,
    deeper = list(duration = duration)
  )
  nested_replay <- inspection_replay(inspection_record_turn(
    ellmer::UserTurn(list(ellmer::ContentToolResult(nested)))
  ))
  expect_identical(nested_replay@contents[[1L]]@value$label, "retained")
  expect_equal(
    jsonlite::fromJSON(nested_replay@contents[[1L]]@value$duration)$value,
    c(1, NA, 3)
  )
  expect_identical(
    jsonlite::fromJSON(
      nested_replay@contents[[1L]]@value$deeper$duration
    )$units,
    "mins"
  )

  frame <- data.frame(
    id = 1:3,
    elapsed = duration,
    label = factor(c("a", "b", "c"))
  )
  frame_replay <- inspection_replay(inspection_record_turn(
    ellmer::UserTurn(list(ellmer::ContentToolResult(frame)))
  ))
  frame_json <- jsonlite::fromJSON(frame_replay@contents[[1L]]@value)
  expect_equal(frame_json$elapsed$value, c(1, NA, 3))
  expect_identical(frame_json$elapsed$units, rep("mins", 3))
  expect_equal(frame_json$label, c("a", "b", "c"))
})


test_that("unsupported duration subclasses are explicitly omitted", {
  duration <- structure(
    c(1, NA),
    class = c("application_duration", "difftime"),
    units = "secs"
  )
  record <- inspection_record_turn(ellmer::UserTurn(list(
    ellmer::ContentToolResult(list(
      keep = "sibling",
      duration = duration
    ))
  )))
  value <- inspection_replay(record)@contents[[1L]]@value
  expect_identical(value$keep, "sibling")
  expect_identical(value$duration, inspection_duration_omission)
})


test_that("malformed durations are omitted without method dispatch", {
  values <- list(
    long_units = structure(
      1,
      class = "difftime",
      units = strrep("x", 10000L)
    ),
    nonstandard_units = structure(
      1,
      class = "difftime",
      units = "fortnights"
    ),
    classed_units = structure(
      1,
      class = "difftime",
      units = structure("secs", class = "application_units")
    ),
    nonfinite = structure(
      c(1, Inf, NA_real_),
      class = "difftime",
      units = "secs"
    ),
    named = structure(
      c(1, NA_real_),
      class = "difftime",
      units = "secs",
      names = c("first", "missing")
    )
  )
  value <- inspection_replay(inspection_record_turn(
    ellmer::UserTurn(list(ellmer::ContentToolResult(
      list(before = "keep", values = values)
    )))
  ))@contents[[1L]]@value

  expect_identical(value$before, "keep")
  expect_true(all(vapply(
    value$values,
    identical,
    logical(1),
    inspection_duration_omission
  )))
})


test_that("duration frame projection strips subclasses and preserves list columns", {
  duration <- as.difftime(c(1, NA), units = "mins")
  dim.application_frame <- function(...) {
    stop("data frame subclass dispatch")
  }
  frame <- structure(
    list(
      id = 1:2,
      elapsed = duration,
      nested = structure(
        list(duration, duration),
        class = c("application_list", "AsIs")
      )
    ),
    class = c("application_frame", "data.frame"),
    row.names = c(NA_integer_, -2L)
  )
  value <- jsonlite::fromJSON(
    inspection_duration_json(frame)
  )

  expect_equal(value$id, 1:2)
  expect_equal(value$elapsed$value, c(1, NA))
  expect_identical(value$elapsed$units, rep("mins", 2))
  expect_equal(value$nested$value[[1L]], c(1, NA))
})


test_that("misaligned duration frame columns are omitted per row", {
  frame <- structure(
    list(
      id = 1:3,
      elapsed = as.difftime(1, units = "mins")
    ),
    class = "data.frame",
    row.names = c(NA_integer_, -3L)
  )
  value <- jsonlite::fromJSON(
    inspection_duration_json(frame),
    simplifyVector = FALSE
  )

  expect_length(value, 3L)
  expect_equal(
    vapply(value, function(row) row$id, integer(1)),
    1:3
  )
  expect_true(all(vapply(
    value,
    function(row) identical(row$elapsed, inspection_duration_omission),
    logical(1)
  )))
})


test_that("nested data frames and POSIXlt columns retain row layout", {
  frame <- data.frame(id = 1:2)
  frame$nested <- data.frame(x = 3:4, y = 5:6)
  frame$when <- as.POSIXlt(
    as.POSIXct(c("2024-01-01", "2024-01-02"), tz = "UTC")
  )
  value <- jsonlite::fromJSON(
    inspection_duration_json(frame),
    simplifyVector = FALSE
  )

  expect_equal(value[[1L]]$nested$x, 3L)
  expect_equal(value[[1L]]$nested$y, 5L)
  expect_equal(value[[2L]]$nested$x, 4L)
  expect_equal(value[[2L]]$nested$y, 6L)
  expect_identical(value[[1L]]$when, "2024-01-01")
  expect_identical(value[[2L]]$when, "2024-01-02")
  frame$when <- I(frame$when)
  wrapped <- jsonlite::fromJSON(
    inspection_duration_json(frame),
    simplifyVector = FALSE
  )
  expect_identical(wrapped, value)
  expect_identical(
    inspection_duration_projection(list(when = frame$when))$when,
    frame$when
  )
})


test_that("compact duration frame rows are bounded before expansion", {
  frame <- structure(
    list(
      elapsed = as.difftime(1, units = "mins"),
      nested = structure(list(list(value = 1)), class = "AsIs")
    ),
    class = "data.frame",
    row.names = c(NA_integer_, -1000000L)
  )

  expect_identical(
    inspection_duration_json(frame),
    inspection_duration_omission
  )

  many_durations <- rep(
    list(as.difftime(1, units = "mins")),
    20L
  )
  names(many_durations) <- paste0("elapsed", seq_along(many_durations))
  wide <- structure(
    many_durations,
    class = "data.frame",
    row.names = c(NA_integer_, -25000L)
  )
  expect_identical(
    inspection_duration_json(wide),
    inspection_duration_omission
  )
  nested <- structure(
    many_durations[1:4],
    class = "data.frame",
    row.names = c(NA_integer_, -25000L)
  )
  siblings <- structure(
    list(a = nested, b = nested, c = nested, d = nested),
    class = "data.frame",
    row.names = c(NA_integer_, -25000L)
  )
  expect_identical(
    inspection_duration_json(siblings),
    inspection_duration_omission
  )
})


test_that("projection preflight rejects application methods without dispatch", {
  called <- FALSE
  rlang::local_bindings(
    length.inspection_projection_hostile = function(...) {
      called <<- TRUE
      stop("application length method")
    },
    .env = globalenv()
  )
  frame <- structure(
    list(value = structure(1, class = "inspection_projection_hostile")),
    class = "data.frame",
    row.names = c(NA_integer_, -1L)
  )
  expect_identical(
    inspection_duration_json(frame),
    inspection_duration_omission
  )
  expect_false(called)
})


test_that("ordinary bounded list columns keep their duration projection", {
  frame <- data.frame(id = seq_len(5000L))
  frame$values <- I(as.list(seq_len(5000L)))

  restored <- inspection_replay(inspection_record_turn(
    ellmer::UserTurn(list(ellmer::ContentToolResult(frame)))
  ))@contents[[1L]]@value
  value <- jsonlite::fromJSON(restored, simplifyVector = FALSE)

  expect_length(value, 5000L)
  expect_identical(value[[5000L]]$id, 5000L)
  expect_identical(value[[5000L]]$values, 5000L)
})


test_that("supported classed containers retain typed content through replay", {
  image <- ellmer::ContentImageRemote(
    url = "https://example.com/evidence.png"
  )
  text <- ellmer::ContentText("wrapped typed")
  frame <- data.frame(
    ordinary = 1L,
    attachment = I(list(image))
  )
  value <- list(
    frame = frame,
    wrapped = I(list(text)),
    ordinary = list(
      version = 1,
      class = "invoice",
      props = list(total = 42)
    )
  )
  record <- inspection_record_turn(ellmer::UserTurn(list(
    ellmer::ContentToolResult(value)
  )))
  result_record <- record$props$contents[[1L]]

  expect_identical(result_record$deputy_value_kind, "marked")
  expect_length(result_record$deputy_content_paths, 2L)

  restored <- inspection_replay(record)@contents[[1L]]@value
  expect_identical(restored$frame$ordinary, 1L)
  expect_s7_class(restored$frame$attachment[[1L]], ellmer::ContentImageRemote)
  expect_identical(restored$frame$attachment[[1L]]@url, image@url)
  expect_s7_class(restored$wrapped[[1L]], ellmer::ContentText)
  expect_identical(restored$wrapped[[1L]]@text, text@text)
  expect_identical(restored$ordinary, value$ordinary)
})


test_that("mixed tool payloads retain typed content and literal record-shaped data", {
  lookalike <- list(
    version = 1,
    class = "ellmer::ContentText",
    props = list(text = "ordinary metadata")
  )
  value <- list(
    image = ellmer::ContentImageRemote(
      url = "https://example.com/evidence.png"
    ),
    caption = "Evidence",
    metadata = lookalike,
    nested = list(NULL, ellmer::ContentText("typed note"), lookalike)
  )
  result <- ellmer::ContentToolResult(value)
  restored <- inspection_replay(inspection_record_turn(ellmer::UserTurn(list(
    result
  ))))
  actual <- restored@contents[[1L]]@value
  expect_s7_class(actual$image, ellmer::ContentImageRemote)
  expect_identical(actual$image@url, value$image@url)
  expect_identical(actual$caption, "Evidence")
  expect_identical(actual$metadata, lookalike)
  expect_identical(actual$nested[[1L]], NULL)
  expect_identical(actual$nested[[2L]]@text, "typed note")
  expect_identical(actual$nested[[3L]], lookalike)
})


test_that("history redaction has the final say on artifact availability", {
  lead <- inspection_lead()
  lead$parallel_delegate(c(a = "one"))
  history <- lead$export_subagents("owner")
  history$children[[1L]]$outcome$references <- list(list(
    reference = "fixture",
    availability = "available"
  ))
  policy <- inspection_policy(redact = function(view, requester) {
    expect_identical(view$outcome$references[[1L]]$availability, "unresolved")
    view$outcome$references[[1L]]$availability <- NULL
    view
  })
  restored <- delegation_history(history, "owner", policy, history$scope)
  expect_null(restored[[1L]]$outcome$references[[1L]]$availability)
  expect_identical(restored[[1L]]$outcome$references[[1L]]$reference, "fixture")
})


test_that("UTF-8 answer truncation claims artifacts independently of compaction", {
  lead <- inspection_lead(
    context_policy = ContextPolicy(offload_dir = withr::local_tempdir())
  )
  lead$parallel_delegate(c(a = "one"))
  id <- lead$list_subagents()$delegation_id
  text <- iconv(strrep("é", 4100), from = "UTF-8", to = "latin1")
  expect_lt(nchar(text, type = "bytes"), 8192)
  expect_gt(nchar(enc2utf8(text), type = "bytes"), 8192)
  private <- lead$.__enclos_env__$private
  transaction <- private$begin_compaction_artifacts()
  artifact <- offload_tool_result(
    enc2utf8(text),
    "delegate_to_agent",
    lead$context_policy,
    lead$session_id(),
    lead$agent_id,
    force = TRUE
  )
  private$track_compaction_artifact(artifact)
  expect_length(private$.compaction_catalog_registry$provisional, 1L)
  private$subagent_runs[[id]]$result <- text
  lead_prepare_outcome(lead, id)
  expect_true(private$subagent_runs[[id]]$answer_truncated)
  expect_lte(nchar(private$subagent_runs[[id]]$answer, type = "bytes"), 8192)
  expect_length(private$.compaction_catalog_registry$provisional, 0L)
  private$finish_compaction_artifacts(transaction)
  expect_identical(lead$resolve_tool_result(artifact$uri), enc2utf8(text))
})

test_that("unsupported S7 payloads do not hide sibling histories", {
  lead <- inspection_lead()
  lead$parallel_delegate(c(a = "one", b = "two"))
  id <- lead$list_subagents()$delegation_id[[1L]]
  Payload <- S7::new_class(
    "PrivateFixturePayload",
    properties = list(secret = S7::class_character)
  )
  private <- lead$.__enclos_env__$private
  private$subagent_runs[[
    id
  ]]$turns <- list(ellmer::UserTurn(list(ellmer::ContentToolResult(Payload(
    secret = "private fixture"
  )))))
  views <- lead$inspect_subagents("owner", transcript = TRUE)
  expect_length(views, 2L)
  expect_match(
    views[[1L]]$turns[[1L]]@contents[[1L]]@value,
    "Unsupported tool payload omitted",
    fixed = TRUE
  )
  expect_false(grepl(
    "private fixture",
    jsonlite::toJSON(lead$export_subagents("owner"), auto_unbox = TRUE),
    fixed = TRUE
  ))
  expect_length(views[[2L]]$turns, 2L)
})


test_that("completed tool artifacts can be inspected before child settlement", {
  lead <- inspection_lead(
    context_policy = ContextPolicy(offload_dir = withr::local_tempdir())
  )
  child <- local_test_subagent(lead, agent_definition("a", "A", "role"))
  id <- lead$list_subagents()$delegation_id[[1L]]
  artifact <- offload_tool_result(
    "live evidence",
    "fixture",
    lead$context_policy,
    child$session_id(),
    child$agent_id,
    force = TRUE
  )
  child$.__enclos_env__$private$delegation_artifacts <- list(list(
    reference = artifact$uri,
    storage_session_id = child$session_id(),
    source = "tool_result",
    delegation_id = id
  ))
  lead$.__enclos_env__$private$active_subagents[[id]] <- child
  view <- lead$inspect_subagents("owner", id)[[1L]]
  expect_identical(view$outcome$references[[1L]]$reference, artifact$uri)
  expect_match(
    lead$read_subagent_result("owner", id, artifact$uri)$result,
    "live evidence",
    fixed = TRUE
  )
})


test_that("compact references exclude host scope and storage routing", {
  scope <- list(
    owner_id = strrep("o", 1024^2),
    conversation_id = strrep("c", 1024^2)
  )
  ref <- list(
    reference = "artifact://fixture",
    scope = scope,
    storage_session_id = "host"
  )
  record <- list(answer = "bounded", references = rep(list(ref), 8L))
  compact <- delegation_outcome(record, compact = TRUE)
  expect_lt(nchar(jsonlite::toJSON(S7::props(compact)), type = "bytes"), 8192L)
  expect_identical(compact$references[[1L]]$reference, ref$reference)
  expect_null(compact$references[[1L]]$scope)
  expect_null(compact$references[[1L]]$storage_session_id)
  expect_identical(delegation_outcome(record)$references[[1L]], ref)
})


test_that("compact runtime metadata cannot grow with host labels and correlations", {
  record <- list(
    answer = "",
    agent_name = strrep("a", 100000),
    tool_call_id = strrep("t", 100000),
    references = list(list(
      reference = "artifact://fixture",
      tool_call_id = strrep("t", 100000)
    ))
  )
  outcome <- delegation_outcome(record, compact = TRUE)
  expect_identical(outcome$runtime$agent_name, strrep("a", 512L))
  expect_null(outcome$runtime$tool_call_id)
  expect_null(outcome$references[[1L]]$tool_call_id)
  expect_identical(outcome$references[[1L]]$reference, "artifact://fixture")
  expect_identical(outcome$runtime$omitted_fields, "tool_call_id")
  expect_lt(nchar(jsonlite::toJSON(S7::props(outcome)), type = "bytes"), 2048L)
  expect_identical(
    delegation_outcome(record)$runtime$agent_name,
    record$agent_name
  )
  expect_identical(
    delegation_outcome(record)$runtime$tool_call_id,
    record$tool_call_id
  )
})


test_that("stop hooks retain and can read full-answer artifacts", {
  state <- new.env(parent = emptyenv())
  lead <- parallel_test_lead(
    state,
    delegation_disclosure = inspection_policy(),
    context_policy = ContextPolicy(offload_dir = withr::local_tempdir())
  )
  state$responder <- function(...) strrep("x", 10000)
  observed <- NULL
  lead$add_hook(HookMatcher("SubagentStop", callback = function(context, ...) {
    view <- lead$inspect_subagents("owner", context$delegation_id)[[1L]]
    reference <- view$outcome$references[[1L]]$reference
    observed <<- lead$read_subagent_result(
      "owner",
      context$delegation_id,
      reference
    )$result
    NULL
  }))
  resolve_async_value(lead$get_tools()$delegate_to_agent("a", "short task"))
  expect_type(observed, "character")
  expect_match(observed, strrep("x", 100), fixed = TRUE)
  expect_true(is.na(lead$list_subagents()$hook_error[[1L]]))
})

test_that("failure wrappers keep large errors out of model context", {
  state <- new.env(parent = emptyenv())
  lead <- parallel_test_lead(state, delegation_disclosure = inspection_policy())
  state$responder <- function(...) {
    stop(simpleError(strrep("failure", 100000)))
  }
  failure <- tryCatch(
    resolve_async_value(lead$get_tools()$delegate_to_agent("a", "task")),
    error = identity
  )
  expect_s3_class(failure, "error")
  expect_lt(nchar(conditionMessage(failure), type = "bytes"), 8192L)
  expect_match(conditionMessage(failure), "failure", fixed = TRUE)
  expect_gt(nchar(lead$inspect_subagents("owner")[[1L]]$errors$error), 100000L)
})


test_that("unsupported S3 payloads omit only their own values", {
  lead <- inspection_lead()
  lead$parallel_delegate(c(a = "one", b = "two"))
  id <- lead$list_subagents()$delegation_id[[1L]]
  value <- structure(list(private = "not portable"), class = "report")
  lead$.__enclos_env__$private$subagent_runs[[
    id
  ]]$turns <- list(ellmer::UserTurn(list(
    ellmer::ContentToolResult(value),
    ellmer::ContentToolResult(list(nested = value, retained = "evidence"))
  )))
  views <- lead$inspect_subagents("owner", transcript = TRUE)
  expect_length(views, 2L)
  expect_match(
    views[[1L]]$turns[[1L]]@contents[[1L]]@value,
    "Unsupported tool payload omitted"
  )
  expect_identical(
    views[[1L]]$turns[[1L]]@contents[[2L]]@value$retained,
    "evidence"
  )
  saved <- lead$export_subagents("owner")
  expect_no_error(delegation_history(
    saved,
    "owner",
    inspection_policy(),
    saved$scope
  ))
  expect_length(views[[2L]]$turns, 2L)
})


test_that("structured claim omissions are explicit for models and hosts", {
  record <- list(
    agent_result = AgentResult(
      structured_output = list(
        missing_evidence = strrep("é", 2048L),
        unresolved_work = c(rep("done", 16L), "review still pending")
      )
    )
  )
  for (compact in c(FALSE, TRUE)) {
    outcome <- delegation_outcome(record, compact = compact)
    expect_equal(nchar(outcome$claims$missing_evidence, type = "bytes"), 2048L)
    expect_identical(
      outcome$runtime$claim_omissions$missing_evidence,
      list(omitted_entries = 0L, text_truncated = TRUE)
    )
    expect_identical(
      outcome$runtime$claim_omissions$unresolved_work,
      list(omitted_entries = 1L, text_truncated = FALSE)
    )
  }
})

test_that("a delegation outcome says when the specialist's answer was cut off", {
  server <- local_runtime_server(list(
    runtime_reply(
      tool = "delegate_to_agent",
      arguments = list(agent_name = "worker", task = "write at length")
    ),
    runtime_reply(text = "half an answ", finish = "length"),
    runtime_reply(
      tool = "delegate_to_agent",
      arguments = list(agent_name = "worker", task = "say it briefly")
    ),
    runtime_reply(text = "a whole answer"),
    runtime_reply(text = "lead is done")
  ))
  lead <- LeadAgent$new(
    runtime_chat(server),
    sub_agents = list(agent_definition("worker", "Worker", "Answer tasks.")),
    permissions = permissions_full()
  )

  suppressWarnings(lead$run_sync("Delegate twice"))

  outcomes <- lapply(
    Filter(
      function(event) identical(event$tool_name, "delegate_to_agent"),
      Filter(
        function(event) identical(event$type, "tool_end"),
        lead$last_run()$events
      )
    ),
    function(event) {
      jsonlite::fromJSON(event$tool_result, simplifyVector = FALSE)
    }
  )
  expect_length(outcomes, 2L)
  expect_identical(outcomes[[1]]$runtime$finish_reason, "max_tokens")
  expect_true(outcomes[[1]]$runtime$cut_off)
  # The status and stop reason keep their meaning.
  expect_identical(outcomes[[1]]$runtime$status, "completed")
  expect_identical(outcomes[[1]]$runtime$stop_reason, "complete")
  expect_identical(outcomes[[2]]$runtime$finish_reason, "success")
  expect_false(outcomes[[2]]$runtime$cut_off)
})
