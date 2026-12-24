# When a provider cannot count tokens, automatic compaction estimates context
# size locally: the last reported usage plus conservative character counts.

not_found_response <- function() {
  list(
    status = 404L,
    headers = list("Content-Type" = "application/json"),
    body = '{ "statusCode": 404, "message": "Resource not found" }'
  )
}

# ellmer's ProviderOpenAI, whose token counting endpoint is absent here.
gateway_chat <- function(server) {
  ellmer::chat_openai(
    base_url = server$url,
    model = "gpt-4o-mini",
    credentials = function() "fixture",
    echo = "none"
  )
}

estimate_context <- function(agent, messages = list()) {
  agent$.__enclos_env__$private$context_estimate(messages)
}

reported_turn <- function(text = "A", input = NA_real_, output = NA_real_) {
  create_mock_assistant_turn(text, tokens = c(input, output, 0))
}

tool_round <- function(input, output, result) {
  request <- ellmer::ContentToolRequest(
    id = "call_1",
    name = "lookup",
    arguments = list(query = "status")
  )
  list(
    ellmer::AssistantTurn(
      list(request),
      tokens = c(input, output, 0),
      cost = NA_real_
    ),
    ellmer::UserTurn(list(ellmer::ContentToolResult(result, request = request)))
  )
}

compaction_starts <- function(agent) {
  Filter(
    function(event) identical(event$type, "compaction_start"),
    agent$last_run()$events
  )
}

test_that("ContextPolicy selects how context size is estimated", {
  expect_identical(ContextPolicy()$estimator, "auto")
  expect_identical(ContextPolicy(estimator = "provider")$estimator, "provider")
  expect_error(ContextPolicy(estimator = "characters"))
  policy <- ContextPolicy(estimator = "provider")
  expect_identical(
    do.call(ContextPolicy, S7::props(policy))$estimator,
    "provider"
  )
  expect_output(print(policy), "estimator: provider")
})

test_that("a missing token-count endpoint is probed once per base URL", {
  local_ellmer_observations()
  withr::local_options(ellmer_max_tries = 1)
  server <- local_runtime_server(list(not_found_response()))
  chat <- gateway_chat(server)
  chat$set_turns(list(create_mock_user_turn("Q1"), reported_turn("A1", 50, 5)))

  expect_null(chat_token_count(chat, list("hello")))
  expect_length(server$requests(), 1L)
  expect_match(server$requests()[[1]]$path, "responses/input_tokens$")
  expect_true(ellmer_token_count_unsupported(chat))

  agent <- Agent$new(chat = chat)
  estimate <- estimate_context(agent, list("hello"))
  expect_identical(estimate$source, "estimate")
  estimate_context(agent, list("hello"))
  expect_length(server$requests(), 1L)

  # The same provider class at another endpoint may count tokens.
  other <- local_runtime_server(list(not_found_response()))
  other_chat <- gateway_chat(other)
  expect_false(ellmer_token_count_unsupported(other_chat))
  expect_null(chat_token_count(other_chat, list("hello")))
  expect_length(other$requests(), 1L)
})

test_that("other token-count HTTP failures are not cached", {
  local_ellmer_observations()
  withr::local_options(ellmer_max_tries = 1)
  server <- local_runtime_server(list(runtime_failure(500L)))
  chat <- gateway_chat(server)
  expect_null(chat_token_count(chat, list("hello")))
  expect_false(ellmer_token_count_unsupported(chat))
  expect_null(chat_token_count(chat, list("hello")))
  expect_length(server$requests(), 2L)
})

test_that("the auto estimate adds later content to the last reported usage", {
  local_ellmer_observations()
  withr::local_options(ellmer_max_tries = 1)
  server <- local_runtime_server(list(not_found_response()))
  chat <- gateway_chat(server)
  result <- strrep("x", 3000)
  chat$set_turns(c(
    list(create_mock_user_turn("Q1")),
    tool_round(input = 5000, output = 200, result = result)
  ))
  agent <- Agent$new(chat = chat)

  estimate <- estimate_context(agent, list("Continue"))
  expect_identical(estimate$source, "estimate")
  # Reported input and output, then at least one token per three characters.
  expect_gte(estimate$tokens, 5200 + 3000 / 3)
  expect_lt(estimate$tokens, 5200 + 3000 / 3 + 100)

  provider_only <- Agent$new(
    chat = chat,
    context_policy = ContextPolicy(estimator = "provider")
  )
  expect_null(estimate_context(provider_only, list("Continue")))
})

test_that("reinitializing with another Chat uses that Chat's reported usage", {
  local_ellmer_observations()
  withr::local_options(ellmer_max_tries = 1)
  server <- local_runtime_server(list(not_found_response()))
  turns <- c(
    list(create_mock_user_turn("Q1")),
    tool_round(input = 5000, output = 200, result = strrep("x", 3000))
  )
  old_chat <- gateway_chat(server)
  old_chat$set_turns(turns)
  agent <- Agent$new(chat = old_chat)
  # Clearing results marks the old Chat's reported usage as stale.
  expect_identical(agent$microcompact(keep_last = 0L)$cleared, 1L)

  new_chat <- gateway_chat(server)
  new_chat$set_turns(turns)
  agent$initialize(new_chat)
  fresh_chat <- gateway_chat(server)
  fresh_chat$set_turns(turns)
  fresh <- Agent$new(chat = fresh_chat)

  estimate <- estimate_context(agent, list("Continue"))
  expect_identical(estimate$source, "estimate")
  expect_gte(estimate$tokens, 5200)
  expect_identical(estimate, estimate_context(fresh, list("Continue")))
})

test_that("auto compaction triggers from reported usage and pending content", {
  run_with <- function(max_tokens, estimator = "auto") {
    chat <- create_mock_chat(list("done"))
    # About 5,000 tokens of question text, which the usage also reports.
    chat$set_turns(list(
      create_mock_user_turn(strrep("q", 15000)),
      reported_turn("A1", input = 5000, output = 50),
      create_mock_user_turn("Q2"),
      reported_turn("A2", input = 5100, output = 100)
    ))
    agent <- Agent$new(
      chat = chat,
      context_policy = ContextPolicy(
        max_tokens = max_tokens,
        fallback = "text",
        estimator = estimator
      )
    )
    suppressWarnings(agent$run_sync(strrep("y", 1500)))
    agent
  }

  below <- run_with(6000)
  expect_null(below$last_compaction())
  expect_length(compaction_starts(below), 0L)

  # 5,200 reported plus 500 pending exceeds 5,600; characters alone do not.
  above <- run_with(5600)
  compaction <- above$last_compaction()
  expect_s7_class(compaction, DeputyCompaction)
  expect_true(compaction$automatic)
  expect_identical(compaction$method, "text")
  expect_gte(compaction$estimated_tokens, 5200 + 500)
  start <- compaction_starts(above)
  expect_length(start, 1L)
  expect_identical(start[[1]]$estimate_source, "estimate")

  # The provider estimator keeps today's behaviour: no count, no compaction.
  provider_only <- run_with(5600, estimator = "provider")
  expect_null(provider_only$last_compaction())
})

test_that("without reported usage the character estimate drives compaction", {
  chat <- create_mock_chat(list("done"))
  chat$set_system_prompt(strrep("s", 300))
  chat$set_turns(list(
    create_mock_user_turn(strrep("q", 30000)),
    reported_turn("A1"),
    create_mock_user_turn("Q2"),
    reported_turn("A2")
  ))
  agent <- Agent$new(
    chat = chat,
    context_policy = ContextPolicy(max_tokens = 5000, fallback = "text")
  )
  estimate <- estimate_context(agent, list("Continue"))
  expect_identical(estimate$source, "estimate")
  expect_gte(estimate$tokens, (300 + 30000) / 3)

  suppressWarnings(agent$run_sync("Continue"))
  compaction <- agent$last_compaction()
  expect_s7_class(compaction, DeputyCompaction)
  expect_gte(compaction$estimated_tokens, 10000)
})

test_that("what is kept is measured without the reported usage", {
  chat <- create_mock_chat(list("done"))
  turns <- list(
    create_mock_user_turn(strrep("q", 15000)),
    reported_turn("A1", input = 5000, output = 10),
    create_mock_user_turn("Q2"),
    reported_turn("A2", input = 5020, output = 10)
  )
  chat$set_turns(turns)
  agent <- Agent$new(
    chat = chat,
    context_policy = ContextPolicy(
      max_tokens = 4000,
      compact_to = 0.5,
      fallback = "text"
    )
  )
  expect_gt(estimate_context(agent, list())$tokens, 5000)

  suppressWarnings(agent$run_sync("Continue"))
  compaction <- agent$last_compaction()
  expect_s7_class(compaction, DeputyCompaction)
  expect_identical(compaction$turns_compacted, 3L)
  expect_identical(compaction$turns_kept, 1L)
  expect_identical(compaction_message(agent)$request, turns[[3L]]@contents)
})

test_that("usage reported before compaction is not reused afterwards", {
  chat <- create_mock_chat(list("done"))
  chat$set_turns(list(
    create_mock_user_turn(strrep("q", 15000)),
    reported_turn("A1", input = 5000, output = 10),
    create_mock_user_turn("Q2"),
    reported_turn("A2", input = 5020, output = 10)
  ))
  agent <- Agent$new(
    chat = chat,
    context_policy = ContextPolicy(max_tokens = 4000, fallback = "text")
  )
  suppressWarnings(agent$run_sync("Continue"))
  expect_identical(agent$last_compaction()$turns_kept, 1L)
  expect_length(agent$get_context_turns(), 2L)

  # The kept assistant turn still reports its pre-compaction input.
  after <- estimate_context(agent, list("Continue"))
  expect_identical(after$source, "estimate")
  expect_lt(after$tokens, 4000)

  path <- withr::local_tempfile(fileext = ".rds")
  suppressMessages(agent$save_session(path))
  restored <- Agent$new(
    chat = create_mock_chat(list("done")),
    context_policy = ContextPolicy(max_tokens = 4000, fallback = "text")
  )
  suppressMessages(restored$load_session(path))
  expect_lt(estimate_context(restored, list("Continue"))$tokens, 4000)

  # Host-selected history is trusted again.
  restored$set_turns(agent$get_context_turns())
  expect_gt(estimate_context(restored, list("Continue"))$tokens, 5000)
})

test_that("providers that can count tokens keep their own count", {
  chat <- create_mock_chat(list("done"))
  chat$token_count <- function(..., include = c("new", "complete")) 90
  chat$set_turns(list(
    create_mock_user_turn("Q1"),
    reported_turn("A1", input = 5000, output = 200)
  ))
  agent <- Agent$new(
    chat = chat,
    context_policy = ContextPolicy(max_tokens = 1000, fallback = "text")
  )
  estimate <- estimate_context(agent, list("Continue"))
  expect_identical(estimate, list(tokens = 90, source = "provider"))
  suppressWarnings(agent$run_sync("Continue"))
  expect_null(agent$last_compaction())
})

test_that("local estimates count tool arguments, results and images", {
  request <- ellmer::ContentToolRequest(
    id = "call_1",
    name = "lookup",
    arguments = list(query = strrep("a", 300))
  )
  expect_gte(estimate_content_tokens(request), 100)
  structured <- ellmer::ContentToolResult(
    list(rows = strrep("b", 600)),
    request = request
  )
  expect_gte(estimate_content_tokens(structured), 200)
  failed <- ellmer::ContentToolResult(
    error = simpleError(strrep("c", 300)),
    request = request
  )
  expect_gte(estimate_content_tokens(failed), 100)
  image <- ellmer::ContentImageRemote("https://example.invalid/plot.png")
  expect_identical(
    estimate_content_tokens(image),
    context_estimate_image_tokens
  )
  native <- ellmer::ContentToolResult(list(image, image), request = request)
  expect_identical(
    estimate_content_tokens(native),
    2 * context_estimate_image_tokens + context_estimate_tool_call_tokens
  )
  expect_identical(estimate_content_tokens(list("abc", "def")), 2)
})

test_that("text is estimated from UTF-8 bytes, so CJK and emoji are not under-counted", {
  expect_identical(estimate_text_tokens(strrep("x", 900)), 300)
  # One CJK character can be a whole token; three bytes each keeps the
  # estimate at one token per character or more.
  expect_gte(estimate_text_tokens(strrep("漢", 900)), 900)
  expect_gte(estimate_text_tokens(strrep("\U0001F600", 300)), 300)
})

test_that("prompt and tool growth after a reported response is added to its usage", {
  local_ellmer_observations()
  withr::local_options(ellmer_max_tries = 1)
  server <- local_runtime_server(list(
    not_found_response(),
    not_found_response()
  ))
  chat <- gateway_chat(server)
  chat$set_turns(list(
    create_mock_user_turn("Q1"),
    reported_turn("A1", input = 5000, output = 100)
  ))
  agent <- Agent$new(chat = chat)
  # The estimate before the next request records the prompt and tools it
  # will carry.
  before <- estimate_context(agent, list("Q2"))
  expect_identical(before$source, "estimate")
  # That request completes with usage covering the prompt as it was.
  chat$add_turn(
    create_mock_user_turn("Q2"),
    reported_turn("A2", input = 5200, output = 100)
  )
  steady <- estimate_context(agent, list("Q3"))
  expect_lt(steady$tokens, 5300 + 100)

  # The host then enlarges the system prompt and adds a tool.
  chat$set_system_prompt(strrep("Always cite sources. ", 300))
  chat$register_tool(ellmer::tool(
    function(query) query,
    name = "wide_search",
    description = strrep("Search everything. ", 100),
    arguments = list(query = ellmer::type_string("Query"))
  ))
  grown <- estimate_context(agent, list("Q3"))
  growth <- estimate_text_tokens(strrep("Always cite sources. ", 300))
  expect_gte(grown$tokens - steady$tokens, growth)
})

test_that("growth before the first estimate of a preloaded conversation counts", {
  local_ellmer_observations()
  withr::local_options(ellmer_max_tries = 1)
  server <- local_runtime_server(list(
    not_found_response(),
    not_found_response()
  ))
  chat <- gateway_chat(server)
  chat$set_turns(list(
    create_mock_user_turn("Q1"),
    reported_turn("A1", input = 5000, output = 100)
  ))
  agent <- Agent$new(chat = chat)
  # The host enlarges the prompt before any estimate has run.
  prompt <- strrep("Always cite sources. ", 300)
  chat$set_system_prompt(prompt)
  estimate <- estimate_context(agent, list("Q2"))
  expect_gte(estimate$tokens, 5100 + estimate_text_tokens(prompt))
})

test_that("a replaced conversation measures growth from the frame at replacement", {
  local_ellmer_observations()
  withr::local_options(ellmer_max_tries = 1)
  server <- local_runtime_server(list(
    not_found_response(),
    not_found_response()
  ))
  chat <- gateway_chat(server)
  chat$set_turns(list(
    create_mock_user_turn("Q1"),
    reported_turn("A1", input = 5000, output = 100)
  ))
  agent <- Agent$new(chat = chat)
  estimate_context(agent, list("Q2"))
  private <- agent$.__enclos_env__$private
  agent$set_turns(chat$get_turns())
  # Earlier records are dropped; only the frame at replacement remains.
  expect_length(private$.frame_snapshots, 1L)
  prompt <- strrep("Always cite sources. ", 300)
  chat$set_system_prompt(prompt)
  estimate <- estimate_context(agent, list("Q2"))
  expect_gte(estimate$tokens, 5100 + estimate_text_tokens(prompt))
})

test_that("inline PDFs and documents count per page, not by their descriptor", {
  pdf_pages <- function(n) {
    pages <- paste(
      sprintf(
        "%d 0 obj << /Type /Page /Parent 2 0 R >> endobj",
        seq_len(n) + 2L
      ),
      collapse = "\n"
    )
    paste0(
      "%PDF-1.4\n1 0 obj << /Type /Catalog /Pages 2 0 R >> endobj\n",
      "2 0 obj << /Type /Pages /Count ",
      n,
      " >> endobj\n",
      pages,
      "\n%%EOF"
    )
  }
  encode <- function(text) jsonlite::base64_enc(charToRaw(text))
  pdf <- ellmer::ContentPDF(
    type = "application/pdf",
    data = encode(pdf_pages(4)),
    filename = "report.pdf"
  )
  expect_gte(estimate_content_tokens(pdf), 4 * context_estimate_page_tokens)
  expect_gt(
    estimate_content_tokens(ellmer::ContentPDF(
      type = "application/pdf",
      data = encode(pdf_pages(8)),
      filename = "report.pdf"
    )),
    estimate_content_tokens(pdf)
  )
  # A document ellmer sends inline counts its payload at least.
  text <- strrep("Quarterly revenue by segment. ", 2000)
  document <- ellmer::ContentDocument(
    mime_type = "text/plain",
    data = encode(text),
    filename = "notes.txt"
  )
  expect_gte(estimate_content_tokens(document), estimate_text_tokens(text))
  expect_gte(
    estimate_content_tokens(ellmer::UserTurn(list(pdf))),
    4 * context_estimate_page_tokens
  )
})

test_that("an uploaded file counts by its type and size", {
  upload <- function(mime_type, size_bytes = NULL) {
    estimate_content_tokens(ellmer::ContentUploaded(
      "file_1",
      mime_type,
      extra = list(size_bytes = size_bytes)
    ))
  }
  expect_identical(upload("text/plain", 44000), 14667)
  expect_identical(upload("application/pdf", 1200000), 72000)
  # Ten minutes of sound at 128 kbit/s is about 19,000 tokens on Gemini.
  expect_gt(upload("audio/mpeg", 9600000), 19000)
  expect_lt(upload("audio/mpeg", 9600000), 40000)
  expect_identical(upload("image/png", 5e6), context_estimate_image_tokens)
  # Nothing known: enough to matter, and less than the default limit.
  for (size in list(NULL, NA_real_, "large")) {
    expect_identical(upload("application/pdf", size), 30000)
  }
})

test_that("usage reported before microcompaction is not reused afterwards", {
  local_ellmer_observations()
  withr::local_options(ellmer_max_tries = 1)
  server <- local_runtime_server(list(
    not_found_response(),
    not_found_response()
  ))
  chat <- gateway_chat(server)
  chat$set_turns(c(
    list(create_mock_user_turn("Q1")),
    tool_round(1000, 50, strrep("row ", 40000)),
    list(reported_turn("A1", input = 60000, output = 100))
  ))
  agent <- Agent$new(chat = chat)
  expect_gte(estimate_context(agent, list("Q2"))$tokens, 60000)
  expect_identical(agent$microcompact(keep_last = 1L)$cleared, 1L)
  # The old count described the result before it was cleared.
  expect_lt(estimate_context(agent, list("Q2"))$tokens, 10000)

  # A saved session keeps that: the restored usage is not reused either.
  path <- withr::local_tempfile(fileext = ".rds")
  suppressMessages(agent$save_session(path))
  restored <- Agent$new(chat = create_mock_chat(list("done")))
  suppressMessages(restored$load_session(path))
  expect_lt(estimate_context(restored, list("Q2"))$tokens, 10000)
})

test_that("provider-native tools are estimated from their JSON", {
  tool <- ellmer::openai_tool_web_search()
  expect_gt(estimate_tool_tokens(list(tool)), 0)
})

test_that("large inline images count by their size", {
  png_path <- withr::local_tempfile(fileext = ".png")
  grDevices::png(png_path, width = 2000, height = 1500)
  graphics::plot(1)
  grDevices::dev.off()
  jpeg_path <- withr::local_tempfile(fileext = ".jpg")
  grDevices::jpeg(jpeg_path, width = 3000, height = 2000)
  graphics::plot(1)
  grDevices::dev.off()

  expect_identical(
    estimate_image_tokens(ellmer::content_image_file(
      png_path,
      resize = "none"
    )),
    4000
  )
  expect_identical(
    estimate_image_tokens(ellmer::content_image_file(
      jpeg_path,
      resize = "none"
    )),
    8000
  )
  expect_identical(
    estimate_image_tokens(ellmer::content_image_url(
      "https://example.org/a.png"
    )),
    context_estimate_image_tokens
  )
})

test_that("each turn and tool call carries a framing allowance", {
  request <- ellmer::ContentToolRequest(
    id = "a",
    name = "t",
    arguments = list()
  )
  result <- ellmer::ContentToolResult(value = "", request = request)
  expect_gte(
    estimate_content_tokens(ellmer::UserTurn(list())),
    context_estimate_turn_tokens
  )
  expect_gte(
    estimate_content_tokens(request),
    context_estimate_tool_call_tokens
  )
  expect_gte(estimate_content_tokens(result), context_estimate_tool_call_tokens)
})

test_that("usage saved in a session is not reused after loading", {
  chat <- create_mock_chat(list("done"))
  chat$set_turns(list(
    create_mock_user_turn("Q1"),
    reported_turn("A1", input = 100, output = 10)
  ))
  agent <- Agent$new(chat = chat)
  path <- withr::local_tempfile(fileext = ".rds")
  suppressMessages(agent$save_session(path))

  # The receiving Agent's tools are larger than those the saved usage counted.
  big <- ellmer::tool(
    function(x) x,
    strrep("A long tool description. ", 4000),
    arguments = list(x = ellmer::type_string()),
    name = "big_tool",
    annotations = ellmer::tool_annotations(read_only_hint = TRUE)
  )
  restored <- Agent$new(
    chat = create_mock_chat(list("done")),
    tools = list(big)
  )
  suppressMessages(restored$load_session(path))
  expect_gte(
    estimate_context(restored, list("Q2"))$tokens,
    estimate_tool_tokens(list(big))
  )
})

test_that("usage from before a model change is not reused", {
  chat <- create_mock_chat(list("done"))
  chat$set_model <- function(model) invisible(NULL)
  chat$set_turns(list(
    create_mock_user_turn("Q1"),
    reported_turn("A1", input = 60000, output = 10)
  ))
  agent <- Agent$new(chat = chat)
  expect_gte(estimate_context(agent, list("Q2"))$tokens, 60000)

  agent$set_model("another-model")
  expect_lt(estimate_context(agent, list("Q2"))$tokens, 1000)
})

test_that("a provider count still records the frame for later estimates", {
  counting <- TRUE
  chat <- create_mock_chat(list("done"))
  chat$token_count <- function(..., include = c("new", "complete")) {
    if (counting) 90 else NULL
  }
  big <- ellmer::tool(
    function(x) x,
    strrep("A long tool description. ", 4000),
    arguments = list(x = ellmer::type_string()),
    name = "big_tool",
    annotations = ellmer::tool_annotations(read_only_hint = TRUE)
  )
  agent <- Agent$new(chat = chat, tools = list(big))
  agent$set_tools(list())
  chat$set_turns(list(create_mock_user_turn("Q1")))
  # The provider counts this request, made with no tools.
  expect_identical(estimate_context(agent, list("Q1"))$source, "provider")
  # Its response reports usage for that small frame.
  chat$set_turns(c(
    chat$get_turns(),
    list(reported_turn("A1", input = 100, output = 10))
  ))

  agent$register_tool(big)
  counting <- FALSE
  estimate <- estimate_context(agent, list("Q2"))
  expect_identical(estimate$source, "estimate")
  expect_gte(estimate$tokens, estimate_tool_tokens(list(big)))
})

test_that("dense ASCII is estimated at under two characters per token", {
  set.seed(1)
  base64 <- paste(
    sample(c(LETTERS, letters, 0:9, "+", "/"), 60000, replace = TRUE),
    collapse = ""
  )
  hex <- paste(
    sample(c(0:9, letters[1:6]), 6400, replace = TRUE),
    collapse = ""
  )
  prose <- strrep("The quick brown fox jumps over the lazy dog. ", 100)

  expect_gt(estimate_text_tokens(base64), 32000)
  expect_gt(estimate_text_tokens(hex), 3200)
  expect_equal(
    estimate_text_tokens(prose),
    ceiling(nchar(prose) / context_estimate_bytes_per_token)
  )
})

test_that("long single-case runs are estimated as dense data", {
  set.seed(2)
  base32 <- paste(sample(c(LETTERS, 2:7), 60000, replace = TRUE), collapse = "")
  upper <- paste(sample(LETTERS, 60000, replace = TRUE), collapse = "")
  expect_gt(estimate_text_tokens(upper), 32000)
  expect_gt(estimate_text_tokens(base32), 32000)
  expect_equal(
    estimate_text_tokens("Donaudampfschiff"),
    ceiling(nchar("Donaudampfschiff") / 3)
  )
})

test_that("a local full estimate selects kept turns without provider counts", {
  counted <- 0L
  local_mocked_bindings(chat_token_count = function(chat, messages) {
    counted <<- counted + 1L
    NULL
  })
  chat <- create_mock_chat(list("done"))
  turns <- list()
  for (i in 1:10) {
    turns <- c(
      turns,
      list(create_mock_user_turn(strrep("q", 3000))),
      list(reported_turn(paste0("A", i), input = 1000 * i, output = 50))
    )
  }
  chat$set_turns(turns)
  agent <- Agent$new(
    chat = chat,
    context_policy = ContextPolicy(max_tokens = 5000, fallback = "text")
  )
  suppressWarnings(agent$run_sync("next"))
  expect_s7_class(agent$last_compaction(), DeputyCompaction)
  expect_lte(counted, 3L)
})

test_that("merged frame records never under-count growth", {
  chat <- create_mock_chat()
  chat$set_turns(rep(list(create_mock_user_turn("Q")), 9))
  agent <- Agent$new(chat = chat)
  private <- agent$.__enclos_env__$private
  private$.frame_snapshots <- lapply(1:8, function(i) {
    list(turns = i, frame = if (i == 3L) 10 else 1000)
  })
  estimate_context(agent, list("Q"))
  snapshots <- private$.frame_snapshots
  expect_length(snapshots, 8L)
  # The small frame at turn 3 survives, now covering turns 2 and 3.
  expect_equal(snapshots[[2]], list(turns = 2L, frame = 10))
  expect_equal(frame_growth(500, snapshots, 3L), 490)
})

test_that("two-byte scripts count a token per character", {
  cyrillic <- strrep("Привет ", 8000)
  greek <- strrep("αβγδ", 5000)
  expect_gte(estimate_text_tokens(cyrillic), 40000)
  expect_gte(estimate_text_tokens(greek), 20000)
  expect_equal(estimate_text_tokens(strrep("中", 300)), 300)
})
