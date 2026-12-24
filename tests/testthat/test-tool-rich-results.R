test_that("rich results bound images independently and retain offloaded evidence", {
  directory <- withr::local_tempdir()
  image <- ellmer::content_image_url(paste0(
    "data:image/png;base64,",
    jsonlite::base64_enc(as.raw(1:100))
  ))
  value <- ellmer::ContentToolResult(
    value = list(
      ellmer::ContentText("small"),
      image,
      image,
      ellmer::ContentText(strrep("x", 20000))
    ),
    extra = list(display = list(html = "host display"))
  )
  policy <- ContextPolicy(
    max_tool_result_bytes = 1024L,
    max_tool_result_images = 1L,
    offload_dir = directory
  )
  bounded <- bound_rich_tool_result(value, "test", policy, "session", "agent")
  expect_length(
    Filter(
      function(x) inherits(x, "ellmer::ContentImage"),
      bounded$result@value
    ),
    1L
  )
  expect_identical(bounded$result@extra, value@extra)
  expect_match(
    r_session_text(bounded$result),
    "deputy://tool-result/",
    fixed = TRUE
  )
  expect_false(grepl(
    strrep("x", 5000),
    r_session_text(bounded$result),
    fixed = TRUE
  ))
  unlimited <- ContextPolicy(
    max_tool_result_bytes = NULL,
    max_tool_result_image_bytes = NULL,
    max_tool_result_images = NULL,
    offload_dir = directory
  )
  expect_null(bound_rich_tool_result(
    value,
    "test",
    unlimited,
    "session",
    "agent"
  ))
  no_images <- ContextPolicy(
    max_tool_result_image_bytes = 1L,
    offload_dir = directory
  )
  bounded <- bound_rich_tool_result(
    value,
    "test",
    no_images,
    "session",
    "agent"
  )
  expect_length(
    Filter(
      function(x) inherits(x, "ellmer::ContentImage"),
      bounded$result@value
    ),
    0L
  )
  single <- bound_rich_tool_result(
    ellmer::ContentToolResult(value = image),
    "test",
    no_images,
    "session",
    "agent"
  )
  expect_length(
    Filter(
      function(x) inherits(x, "ellmer::ContentImage"),
      single$result@value
    ),
    0L
  )
  many <- ellmer::ContentToolResult(value = rep(list(image), 1000))
  bounded <- bound_rich_tool_result(many, "test", no_images, "session", "agent")
  expect_length(bounded$result@value, 2L)
})

test_that("structured and error rich results retain display when bounded", {
  policy <- ContextPolicy(
    max_tool_result_bytes = 100L,
    offload_dir = withr::local_tempdir()
  )
  for (value in list(
    ellmer::ContentToolResult(
      value = list(text = strrep("x", 1000)),
      extra = list(label = "kept")
    ),
    ellmer::ContentToolResult(
      error = strrep("x", 1000),
      extra = list(label = "kept")
    )
  )) {
    bounded <- bound_rich_tool_result(value, "test", policy, "session", "agent")
    expect_identical(bounded$result@extra, value@extra)
    expect_match(
      bounded$result@error %||% bounded$result@value,
      "deputy://tool-result/",
      fixed = TRUE
    )
  }
})

test_that("inline image text recovery uses descriptors and retains native evidence", {
  uri <- paste0("data:image/png;base64,", jsonlite::base64_enc(as.raw(1:100)))
  image <- ellmer::content_image_url("https://example.com/plot.png")
  image@url <- uri
  expect_match(
    public_content_text(ellmer::content_image_url(uri)),
    "[Inline image: image/png;",
    fixed = TRUE
  )
  policy <- ContextPolicy(
    max_tool_result_image_bytes = 1L,
    offload_dir = withr::local_tempdir()
  )
  bounded <- bound_rich_tool_result(
    ellmer::ContentToolResult(value = list(image)),
    "plot",
    policy,
    "session",
    "agent"
  )
  text <- read_tool_result_chunk(
    bounded$record$uri,
    offset = 0L,
    max_chars = 1000L,
    policy = policy,
    session_id = "session"
  )
  expect_match(text, "[Inline image:", fixed = TRUE)
  expect_false(grepl(uri, text, fixed = TRUE))
  expect_false(grepl("data:", public_content_text(image), fixed = TRUE))
  envelope <- read_tool_result_envelope(bounded$record$uri, policy, "session")
  expect_identical(envelope$value[[1L]]@url, uri)
  expect_identical(
    public_content_text(ellmer::content_image_url(
      "https://example.com/plot.png"
    )),
    "[Image URL: https://example.com/plot.png]"
  )
})

test_that("hooks receive original rich failures while model errors stay bounded", {
  diagnostic <- strrep("original diagnostic ", 1000L)
  server <- local_runtime_server(list(
    runtime_reply(tool = "source_read"),
    runtime_reply("The tool failed.")
  ))
  tool <- ellmer::tool(
    function() ellmer::ContentToolResult(error = diagnostic),
    name = "source_read",
    description = "Read evidence.",
    annotations = ellmer::tool_annotations(
      read_only_hint = TRUE,
      open_world_hint = FALSE
    )
  )
  agent <- Agent$new(
    chat = runtime_chat(server),
    tools = list(tool),
    context_policy = ContextPolicy(
      max_tool_result_bytes = 100L,
      offload_dir = withr::local_tempdir()
    )
  )
  post <- failure <- NULL
  agent$add_hook(HookMatcher(
    event = "PostToolUse",
    timeout = 0,
    callback = function(tool_name, tool_result, tool_error, context) {
      post <<- list(value = tool_result, error = tool_error)
      NULL
    }
  ))
  agent$add_hook(HookMatcher(
    event = "PostToolUseFailure",
    timeout = 0,
    callback = function(tool_name, tool_result, tool_error, context) {
      failure <<- list(value = tool_result, error = tool_error)
      NULL
    }
  ))
  expect_warning(agent$run_sync("Read."), "Failed to evaluate 1 tool call")
  expect_identical(post, list(value = NULL, error = diagnostic))
  expect_identical(failure, list(value = NULL, error = diagnostic))
  model_error <- agent$get_turns()[[3L]]@contents[[1L]]@error
  expect_match(model_error, "deputy://tool-result/", fixed = TRUE)
  expect_false(grepl(diagnostic, model_error, fixed = TRUE))
  expect_length(agent$.__enclos_env__$private$original_tool_results, 0L)
})

test_that("malformed result callbacks keep the safe hook fallback", {
  for (result in list(
    list(),
    structure(list(), class = "ellmer::ContentToolResult")
  )) {
    agent <- Agent$new(chat = create_mock_chat())
    observed <- NULL
    agent$add_hook(HookMatcher(
      event = "PostToolUse",
      timeout = 0,
      callback = function(tool_name, tool_result, tool_error, context) {
        observed <<- list(value = tool_result, error = tool_error)
        NULL
      }
    ))
    expect_no_error(suppressWarnings(
      agent$.__enclos_env__$private$handle_tool_result(result)
    ))
    expect_identical(observed, list(value = NULL, error = NULL))
  }
})

test_that("native artifact text and original references survive repeated compaction and restore", {
  directory <- withr::local_tempdir()
  payload <- list(
    ellmer::ContentText(strrep("x", 5000)),
    ellmer::ContentText(strrep("recoverable evidence ", 10000)),
    ellmer::content_image_url(paste0(
      "data:image/png;base64,",
      "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
    ))
  )
  server <- local_runtime_server(list(
    runtime_reply(tool = "source_read"),
    runtime_reply("Read."),
    runtime_reply("Summary without a reference.", stream = FALSE),
    runtime_reply("Updated summary without a reference.", stream = FALSE)
  ))
  source <- ellmer::tool(
    function() ellmer::ContentToolResult(value = payload),
    name = "source_read",
    description = "Read evidence.",
    annotations = ellmer::tool_annotations(
      read_only_hint = TRUE,
      open_world_hint = FALSE
    )
  )
  agent <- Agent$new(
    chat = runtime_chat(server),
    tools = list(source),
    context_policy = ContextPolicy(
      max_tool_result_bytes = 8192L,
      offload_dir = directory
    )
  )
  agent$run_sync("Read.")
  reference <- compaction_tool_result_references(r_session_text(agent$get_turns()[[
    3L
  ]]@contents[[1L]]))
  expect_length(reference, 1L)
  expect_identical(agent$resolve_tool_result(reference), payload)
  expect_match(
    agent$get_tools()[["deputy_read_tool_result"]](
      reference,
      offset = 5500L,
      max_chars = 128L
    ),
    "recoverable evidence",
    fixed = TRUE
  )
  summary <- agent$compact(keep_last = 0L)
  expect_match(summary$summary, reference, fixed = TRUE)
  agent$add_turn(
    ellmer::UserTurn("Continue."),
    ellmer::AssistantTurn("Continuing."),
    log_tokens = FALSE
  )
  repeated <- agent$compact(keep_last = 0L)
  expect_match(repeated$summary, reference, fixed = TRUE)
  path <- file.path(directory, "saved.rds")
  suppressMessages(agent$save_session(path))
  restored <- Agent$new(
    chat = runtime_chat(server),
    context_policy = ContextPolicy(
      offload_dir = file.path(directory, "restored")
    )
  )
  suppressMessages(restored$load_session(path))
  expect_identical(restored$resolve_tool_result(reference), payload)
  # Text regeneration uses the versioned public projection, including after restore.
  envelope <- read_tool_result_envelope(
    reference,
    restored$context_policy,
    restored$session_id()
  )
  text_path <- tool_result_text_path(
    tool_result_offload_dir(restored$context_policy, restored$session_id()),
    envelope$id
  )
  unlink(text_path)
  suppressMessages(restored$load_session(path))
  expect_match(
    restored$get_tools()[["deputy_read_tool_result"]](
      reference,
      offset = 5500L,
      max_chars = 128L
    ),
    "recoverable evidence",
    fixed = TRUE
  )
})

test_that("canonical result references validate both payload and text digests", {
  policy <- ContextPolicy(
    max_tool_result_bytes = 100L,
    offload_dir = withr::local_tempdir()
  )
  record <- offload_tool_result(
    strrep("evidence ", 100),
    "source",
    policy,
    "session",
    "agent"
  )
  reference <- tool_result_reference_text(record)
  expect_true(is_tool_result_reference_text(reference, policy, "session"))
  wrong_text <- sub(
    "text_sha256=[a-f0-9]{64}",
    paste0("text_sha256=", strrep("0", 64)),
    reference
  )
  expect_false(is_tool_result_reference_text(wrong_text, policy, "session"))
  expect_false(is_tool_result_reference_text(
    reference,
    policy,
    "other-session"
  ))
})

test_that("native artifact integrity ignores formatter caches but detects content edits", {
  content <- local({
    cache <- new.env(parent = emptyenv())
    cache$count <- 0L
    cls <- S7::new_class(
      "CachedNativeText",
      parent = ellmer::ContentText,
      validator = function(self) {
        cache$count
        NULL
      }
    )
    S7::method(format, cls) <- function(x, ...) {
      cache$count <- cache$count + 1L
      x@text
    }
    cls(text = strrep("evidence ", 100L))
  })
  policy <- ContextPolicy(
    max_tool_result_bytes = 100L,
    offload_dir = withr::local_tempdir()
  )
  bounded <- bound_rich_tool_result(
    ellmer::ContentToolResult(value = list(content)),
    "source_read",
    policy,
    "session",
    "agent"
  )
  envelope <- validate_tool_result_envelope(readRDS(bounded$record$path))
  expect_identical(envelope$value[[1L]]@text, content@text)
  envelope$value[[1L]]@text <- "altered evidence"
  expect_error(validate_tool_result_envelope(envelope), "integrity validation")
})

# A file over the 64 KiB text limit that starts like a 640 x 480 PNG, encoded.
large_file_data <- gsub(
  "\n",
  "",
  jsonlite::base64_enc(as.raw(c(
    c(0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a),
    c(0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52),
    c(0, 0, 0x02, 0x80, 0, 0, 0x01, 0xe0),
    rep(1:250, 288L)
  ))),
  fixed = TRUE
)

large_image <- function(data = large_file_data) {
  ellmer::ContentImageInline(type = "image/png", data = data)
}

large_pdf <- function(data = large_file_data) {
  ellmer::ContentPDF(
    type = "application/pdf",
    data = data,
    filename = "report.pdf"
  )
}

fetch_tool <- function(value) {
  ellmer::tool(
    function() value,
    name = "fetch_file",
    description = "Fetch a file.",
    annotations = ellmer::tool_annotations(
      read_only_hint = TRUE,
      open_world_hint = FALSE
    )
  )
}

fetch_agent <- function(
  value,
  ...,
  policy = ContextPolicy(...),
  replies = list(runtime_reply("Seen.")),
  before = list(),
  .local_envir = parent.frame()
) {
  server <- local_runtime_server(
    c(before, list(runtime_reply(tool = "fetch_file")), replies),
    .local_envir = .local_envir
  )
  agent <- Agent$new(
    chat = runtime_chat(server),
    tools = list(fetch_tool(value)),
    context_policy = policy
  )
  list(agent = agent, server = server)
}

request_text <- function(server, index = length(server$requests())) {
  as.character(jsonlite::toJSON(
    server$requests()[[index]]$body,
    auto_unbox = TRUE,
    null = "null"
  ))
}

# How many times `data` was sent to the model in a request.
times_sent <- function(text, data = large_file_data) {
  lengths(regmatches(text, gregexpr(data, text, fixed = TRUE)))
}

test_that("the model gets a tool's images and PDFs however the tool returns them", {
  path <- withr::local_tempfile(fileext = ".png")
  writeBin(jsonlite::base64_dec(large_file_data), path)
  text <- ellmer::ContentText("The plot:")
  shapes <- list(
    image = large_image(),
    image_file = ellmer::content_image_file(path, resize = "none"),
    pdf = large_pdf(),
    text_and_image = list(text, large_image()),
    named = list(caption = text, plot = large_image()),
    result = ellmer::ContentToolResult(value = large_image()),
    result_list = ellmer::ContentToolResult(value = list(text, large_pdf()))
  )
  for (shape in names(shapes)) {
    directory <- withr::local_tempdir()
    run <- fetch_agent(shapes[[shape]], offload_dir = directory)
    result <- run$agent$run_sync("Look.")
    sent <- request_text(run$server)
    expect_identical(times_sent(sent), 1L, info = shape)
    expect_no_match(sent, "deputy://tool-result/", fixed = TRUE)
    expect_length(list.files(directory, recursive = TRUE), 0L)
    expect_match(result$response, "Seen.", fixed = TRUE)
  }
})

test_that("a tool's image reaches Claude, OpenAI and Gemini as an image", {
  run <- fetch_agent(
    list(ellmer::ContentText("The plot:"), large_image()),
    offload_dir = withr::local_tempdir()
  )
  run$agent$run_sync("Look.")
  turns <- run$agent$get_context_turns()
  providers <- list(
    claude = function(url) {
      ellmer::chat_anthropic(
        base_url = url,
        model = "claude-opus-5-5",
        credentials = function() "fixture",
        echo = "none"
      )
    },
    openai = function(url) {
      ellmer::chat_openai(
        base_url = url,
        model = "gpt-6.2-sol",
        credentials = function() "fixture",
        echo = "none"
      )
    },
    gemini = function(url) {
      ellmer::chat_google_gemini(
        base_url = paste0(url, "/"),
        model = "gemini-4-neon",
        credentials = function() "fixture",
        echo = "none"
      )
    }
  )
  images <- c(
    claude = paste0(
      '"type":"image","source":{"type":"base64","media_type":"image/png",',
      '"data":"',
      large_file_data
    ),
    openai = paste0(
      '"type":"input_image","image_url":"data:image/png;base64,',
      large_file_data
    ),
    gemini = paste0('"type":"image","data":"', large_file_data)
  )
  for (name in names(providers)) {
    # Only the request matters here, so the reply is a refusal.
    server <- local_runtime_server(list(runtime_failure(401L)))
    chat <- providers[[name]](server$url)
    chat$set_turns(turns)
    expect_error(chat$chat("What does it show?"))
    expect_true(
      grepl(images[[name]], request_text(server, 1L), fixed = TRUE),
      info = name
    )
  }
})

test_that("chats, streams, retained agents and saved sessions keep a tool's image", {
  value <- list(ellmer::ContentText("The plot:"), large_image())
  directory <- withr::local_tempdir()
  policy <- ContextPolicy(offload_dir = directory)

  run <- fetch_agent(value, policy = policy)
  run$agent$chat("Look.")
  expect_identical(times_sent(request_text(run$server)), 1L)

  run <- fetch_agent(value, policy = policy)
  collect_async_stream(run$agent$stream_async("Look."))
  expect_identical(times_sent(request_text(run$server)), 1L)
  events <- runtime_events(run$agent, "tool_end")
  expect_identical(events[[1L]]$tool_result, value)

  path <- file.path(directory, "session.rds")
  suppressMessages(run$agent$save_session(path))
  server <- local_runtime_server(list(runtime_reply("Still there.")))
  restored <- Agent$new(chat = runtime_chat(server), context_policy = policy)
  suppressMessages(restored$load_session(path))
  restored$run_sync("Look again.")
  expect_identical(times_sent(request_text(server)), 1L)

  run <- fetch_agent(value, policy = policy)
  owner <- owned_test_owner()
  handle <- owner$retain_agent(run$agent, UsageLimits(max_requests = 4L))
  reply <- owner$continue_agent(handle, "Look.", UsageLimits(max_requests = 2L))
  expect_match(reply$response, "Seen.", fixed = TRUE)
  expect_identical(times_sent(request_text(run$server)), 1L)
  view <- owner$inspect_subagents(
    "owner",
    reply$delegation_id,
    transcript = TRUE
  )[[1L]]
  expect_identical(times_sent(jsonlite::toJSON(view$transcript)), 1L)
})

test_that("only the images over the limits leave a list, and the model is told", {
  images <- lapply(1:6, function(i) large_image(strrep(letters[[i]], 8000L)))
  value <- c(list(ellmer::ContentText("Six plots.")), images)
  run <- fetch_agent(value, offload_dir = withr::local_tempdir())
  hooked <- NULL
  run$agent$add_hook(HookMatcher(
    event = "PostToolUse",
    timeout = 0,
    callback = function(tool_name, tool_result, tool_error, context) {
      hooked <<- tool_result
      NULL
    }
  ))
  run$agent$run_sync("Look.")
  sent <- request_text(run$server)
  counts <- vapply(images, function(x) times_sent(sent, x@data), integer(1))
  expect_identical(counts, c(1L, 1L, 1L, 1L, 0L, 0L))
  expect_match(sent, "Six plots.", fixed = TRUE)
  expect_match(sent, "2 images. You can't view", fixed = TRUE)
  expect_match(sent, "images: 4; ", fixed = TRUE)

  # Your code still gets everything the tool returned.
  expect_identical(hooked, value)
  content <- run$agent$get_turns()[[3L]]@contents[[1L]]
  reference <- tool_result_reference(content)
  expect_identical(run$agent$resolve_tool_result(reference), value)
  expect_identical(run$agent$restore_tool_result(content)@value, value)
})

test_that("images saved by an earlier version can still be read back", {
  policy <- ContextPolicy(offload_dir = withr::local_tempdir())
  agent <- Agent$new(create_mock_chat(), context_policy = policy)
  images <- list(large_image(), ellmer::ContentText("Two plots."))
  record <- offload_tool_result(
    list(kind = "deputy_native_content", content = images),
    "fetch",
    policy,
    agent$session_id(),
    agent$agent_id,
    force = TRUE,
    public_content = TRUE
  )
  shown <- ellmer::ContentText(tool_result_reference_text(record))
  content <- ellmer::ContentToolResult(value = list(shown))

  expect_identical(agent$resolve_tool_result(record$uri), images)
  expect_identical(agent$restore_tool_result(content)@value, images)
})

test_that("an image or PDF over the size limit is left out, with what to do next", {
  for (file in list(large_image(), large_pdf())) {
    run <- fetch_agent(
      file,
      max_tool_result_image_bytes = 50000,
      offload_dir = withr::local_tempdir()
    )
    run$agent$run_sync("Look.")
    sent <- request_text(run$server)
    expect_identical(times_sent(sent), 0L)
    expect_match(sent, "over its limits: 1 (image|PDF)\\.")
    expect_match(sent, "images and files: 48.8 KiB", fixed = TRUE)
    content <- run$agent$get_turns()[[3L]]@contents[[1L]]
    expect_identical(run$agent$restore_tool_result(content)@value, file)
  }
})

test_that("PDFs share the size limit with images but don't count as images", {
  bounded <- function(items, ...) {
    result <- bound_rich_tool_result(
      items,
      "fetch_file",
      ContextPolicy(..., offload_dir = withr::local_tempdir()),
      "session",
      "agent"
    )
    kept <- if (is.null(result)) items else result$result
    vapply(kept, function(x) class(x)[[1L]], character(1))
  }
  pdf <- "ellmer::ContentPDF"
  image <- "ellmer::ContentImageInline"
  text <- "ellmer::ContentText"
  expect_identical(bounded(rep(list(large_pdf()), 6)), rep(pdf, 6))
  expect_identical(
    bounded(
      list(large_pdf(), large_image(), large_pdf()),
      max_tool_result_images = 0
    ),
    c(pdf, text, pdf, text)
  )
  expect_identical(
    bounded(
      list(large_image(), large_pdf()),
      max_tool_result_image_bytes = 150000
    ),
    c(image, text, text)
  )
  # A text file is text to the model.
  csv <- ellmer::ContentDocument(
    mime_type = "text/csv",
    data = large_file_data,
    filename = "rows.csv"
  )
  expect_identical(bounded(list(large_image(), csv)), c(image, text, text))
})

test_that("long text beside an image is saved on its own and can be read back", {
  rows <- strrep("row of text\n", 9000L)
  report <- paste0(rows, "MIDDLE-ROW\n", rows)
  value <- list(ellmer::ContentText(report), large_image())
  run <- fetch_agent(value, offload_dir = withr::local_tempdir())
  run$agent$run_sync("Look.")
  sent <- request_text(run$server)
  expect_identical(times_sent(sent), 1L)
  expect_match(sent, "row of text", fixed = TRUE)
  expect_no_match(sent, "MIDDLE-ROW", fixed = TRUE)
  expect_match(sent, "1 text item. Read the text", fixed = TRUE)
  reference <- tool_result_reference(
    run$agent$get_turns()[[3L]]@contents[[1L]]
  )
  chunk <- run$agent$get_tools()[["deputy_read_tool_result"]](
    reference,
    offset = nchar(rows) - 12L
  )
  expect_match(chunk, "row of text\nMIDDLE-ROW\nrow of text", fixed = TRUE)

  # Text alone is replaced by the reference, as a long string is.
  run <- fetch_agent(
    ellmer::ContentText(report),
    offload_dir = withr::local_tempdir()
  )
  run$agent$run_sync("Look.")
  content <- run$agent$get_turns()[[3L]]@contents[[1L]]
  expect_match(content@value, "^\\[Tool result offloaded by Deputy\\]")
})

test_that("a list of many short items is not taken for a large result", {
  rows <- lapply(1:20, function(i) ellmer::ContentText(paste("row", i)))
  run <- fetch_agent(rows, offload_dir = withr::local_tempdir())
  run$agent$run_sync("Look.")
  expect_identical(run$agent$get_turns()[[3L]]@contents[[1L]]@value, rows)
})

test_that("nothing a tool returns is written to disk with every limit off", {
  directory <- withr::local_tempdir()
  policy <- ContextPolicy(
    max_tool_result_bytes = NULL,
    max_tool_result_image_bytes = NULL,
    max_tool_result_images = NULL,
    offload_dir = directory
  )
  huge <- strrep(large_file_data, 25L)
  for (value in list(
    large_image(huge),
    large_pdf(huge),
    rep(list(large_image("AAAA")), 9),
    list(ellmer::ContentText(huge), large_image()),
    ellmer::ContentToolResult(
      value = list(list(type = "image", data = huge, mime_type = "image/png"))
    )
  )) {
    run <- fetch_agent(value, policy = policy)
    run$agent$run_sync("Look.")
    expect_no_match(
      request_text(run$server),
      "deputy://tool-result/",
      fixed = TRUE
    )
  }
  expect_length(list.files(directory, recursive = TRUE), 0L)
})

test_that("a provider's own image and PDF blocks have the limits of images", {
  uri <- function(type, data) paste0("data:", type, ";base64,", data)
  blocks <- list(
    claude = function(data) {
      list(
        type = "image",
        source = list(type = "base64", media_type = "image/png", data = data)
      )
    },
    claude_pdf = function(data) {
      list(
        type = "document",
        source = list(
          type = "base64",
          media_type = "application/pdf",
          data = data
        )
      )
    },
    openai = function(data) {
      list(type = "input_image", image_url = uri("image/png", data))
    },
    openai_pdf = function(data) {
      list(
        type = "input_file",
        filename = "report.pdf",
        file_data = uri("application/pdf", data)
      )
    },
    gemini = function(data) {
      list(type = "image", data = data, mime_type = "image/png")
    }
  )
  for (name in names(blocks)) {
    value <- list(blocks[[name]](large_file_data))
    bound <- function(value, ...) {
      bound_rich_tool_result(
        ellmer::ContentToolResult(value = value),
        "fetch_file",
        ContextPolicy(..., offload_dir = withr::local_tempdir()),
        "session",
        "agent"
      )
    }
    expect_null(bound(value), info = name)
    # Over a limit the whole result is saved, since Deputy can't add a note
    # to blocks in a provider's format.
    over <- bound(value, max_tool_result_image_bytes = 50000)
    expect_match(over$result@value, "deputy://tool-result/", fixed = TRUE)
    # Kept in context, it counts as an image or a page when the provider can't
    # count tokens, so the run doesn't compact before the model sees it.
    run <- fetch_agent(
      ellmer::ContentToolResult(value = value),
      offload_dir = withr::local_tempdir(),
      before = list(runtime_reply("Hello."))
    )
    run$agent$run_sync("Hello.")
    run$agent$run_sync("Look.")
    expect_null(run$agent$last_compaction())
    expect_length(run$server$requests(), 3L)
    expect_identical(times_sent(request_text(run$server)), 1L, info = name)
  }
  # A long text block still counts as text, and so does a link to an image.
  long <- list(
    blocks$claude("AAAA"),
    list(type = "text", text = strrep("x", 70000L))
  )
  expect_match(bound(long)$result@value, "deputy://tool-result/", fixed = TRUE)
  link <- list(type = "input_image", image_url = "https://example.com/a.png")
  expect_null(bound(rep(list(link), 5)))
})

test_that("compaction and microcompact work on results with images left out", {
  value <- lapply(1:5, function(i) large_image(strrep(letters[[i]], 8000L)))
  run <- fetch_agent(value, offload_dir = withr::local_tempdir())
  run$agent$run_sync("Look.")
  content <- run$agent$get_turns()[[3L]]@contents[[1L]]
  reference <- tool_result_reference(content)

  run$agent$microcompact(keep_last = 0L)
  cleared <- run$agent$get_context_turns()[[3L]]@contents[[1L]]@value
  expect_match(cleared, "Old tool result cleared", fixed = TRUE)
  expect_identical(run$agent$get_turns()[[3L]]@contents[[1L]], content)

  run <- fetch_agent(
    value,
    offload_dir = withr::local_tempdir(),
    replies = list(
      runtime_reply("Seen."),
      runtime_reply("Five plots were compared.", stream = FALSE)
    )
  )
  run$agent$run_sync("Look.")
  summary <- run$agent$compact(keep_last = 0L)
  # The summary request goes on with the conversation, so it has the four images
  # the model has seen and not the one that was left out.
  prompt <- request_text(run$server)
  expect_match(prompt, "[Inline image: image/png", fixed = TRUE)
  sent <- vapply(value, function(x) times_sent(prompt, x@data), integer(1))
  expect_identical(sent, c(1L, 1L, 1L, 1L, 0L))
  expect_match(summary$summary, reference, fixed = TRUE)
  expect_identical(run$agent$resolve_tool_result(reference), value)
})

test_that("text inside ContentToolResult uses the full max_tool_result_bytes limit (#360)", {
  policy <- ContextPolicy(
    max_tool_result_bytes = 65536L,
    offload_dir = withr::local_tempdir()
  )

  for (size in c(9000L, 12000L, 60000L)) {
    text <- strrep("a", size)
    expect_null(
      bound_rich_tool_result(
        ellmer::ContentToolResult(value = text),
        "read_text",
        policy,
        "session",
        "agent"
      ),
      info = paste("value size", size)
    )
    expect_null(
      bound_rich_tool_result(
        ellmer::ContentToolResult(error = text),
        "read_text",
        policy,
        "session",
        "agent"
      ),
      info = paste("error size", size)
    )
  }

  over <- bound_rich_tool_result(
    ellmer::ContentToolResult(value = strrep("a", 70000L)),
    "read_text",
    policy,
    "session",
    "agent"
  )
  expect_match(over$result@value, "deputy://tool-result/", fixed = TRUE)

  over_error <- bound_rich_tool_result(
    ellmer::ContentToolResult(error = strrep("a", 70000L)),
    "read_text",
    policy,
    "session",
    "agent"
  )
  expect_match(over_error$result@error, "deputy://tool-result/", fixed = TRUE)

  # Repeated character elements sharing CHARSXP storage still count in full.
  shared <- bound_rich_tool_result(
    ellmer::ContentToolResult(value = rep(strrep("a", 1000L), 100L)),
    "read_text",
    policy,
    "session",
    "agent"
  )
  expect_match(shared$result@value, "deputy://tool-result/", fixed = TRUE)
})
