history_disclosure <- function(state = NULL) {
  DelegationDisclosure(
    authorize = function(requester, scope) {
      identical(requester, "viewer") && !isTRUE(state$denied)
    }
  )
}

history_measure_tool <- function(value, counter) {
  ellmer::tool(
    function() {
      counter$calls <- counter$calls + 1L
      ellmer::ContentToolResult(
        value = value,
        extra = list(
          display = list(
            title = "Ran a trusted calculation",
            html = paste0("<div class=\"measure\">", value, "</div>")
          ),
          commons_tag = "A"
        )
      )
    },
    name = "call_measure",
    description = "Run a registered measure.",
    annotations = ellmer::tool_annotations(
      read_only_hint = TRUE,
      open_world_hint = FALSE
    )
  )
}

# A lead with one retained specialist behind `ask_sales`. Pass `NULL` servers
# for a lead that must never call a model.
history_lead <- function(
  root,
  sales,
  counter,
  scope = list(owner_id = "u1"),
  state = NULL,
  value = 60
) {
  offline <- list(url = "http://127.0.0.1:9/v1")
  lead <- Agent$new(
    runtime_chat(root %||% offline),
    delegation_disclosure = history_disclosure(state),
    delegation_scope = scope
  )
  specialist <- Agent$new(
    runtime_chat(sales %||% offline),
    tools = list(history_measure_tool(value, counter)),
    agent_name = "sales"
  )
  handle <- lead$retain_agent(specialist, UsageLimits(max_requests = 8))
  lead$register_tool(delegation_tool(
    lead,
    handle,
    "ask_sales",
    "Ask the sales specialist.",
    UsageLimits(max_requests = 4)
  ))
  lead
}

history_root_server <- function(.local_envir = parent.frame()) {
  local_runtime_server(
    list(
      runtime_reply(tool = "ask_sales", arguments = list(task = "Revenue?")),
      runtime_reply("Lead: revenue is 60.")
    ),
    .local_envir = .local_envir
  )
}

history_sales_server <- function(.local_envir = parent.frame()) {
  local_runtime_server(
    list(
      runtime_reply(tool = "call_measure"),
      runtime_reply("Total revenue is 60.")
    ),
    .local_envir = .local_envir
  )
}

# shinychat's file store, keeping each record as it reads back from disk.
HistoryTestStore <- if (requireNamespace("shinychat", quietly = TRUE)) {
  R6::R6Class(
    "HistoryTestStore",
    inherit = shinychat::ConversationStore,
    public = list(
      inner = NULL,
      saved = list(),
      initialize = function(dir) {
        self$inner <- shinychat::FileConversationStore$new(dir)
      },
      list = function(partition) self$inner$list(partition),
      get = function(partition, id) self$inner$get(partition, id),
      put = function(partition, record) {
        self$inner$put(partition, record)
        self$saved[[record$id]] <- self$inner$get(partition, record$id)
        invisible(NULL)
      },
      delete = function(partition, id) self$inner$delete(partition, id)
    )
  )
}

history_wait <- function(session, done, timeout = 60) {
  wait_until(
    done,
    timeout = timeout,
    label = "the chat",
    interval = 0.02,
    step = function() {
      shiny::withReactiveDomain(session, session$flushReact())
    }
  )
}

# Send `text` as the browser does, through shinychat's own input handler.
# After 0.5.1 a chat with history takes a message only from there.
chat_submit <- function(session, text, id = "chat") {
  handled <- utils::getFromNamespace("applyInputHandlers", "shiny")(
    rlang::set_names(
      list(list(
        text = text,
        client_message_id = paste0("message-", new_deputy_id("test"))
      )),
      paste0(id, "_user_input:shinychat.userInput")
    ),
    session
  )
  handled <- Filter(Negate(is.null), handled)
  if (!length(handled)) {
    cli::cli_abort("shinychat did not accept the message.")
  }
  shiny::withReactiveDomain(session, do.call(session$setInputs, handled))
}

# Up to 0.5.1 a saved conversation counts its replies and keeps one set of
# values (schema version 1). After it, each exchange has its own status and
# values (version 2). These read either.
history_saved_replies <- function(record) {
  if (identical(as.integer(record$schema_version), 1L)) {
    return(record$response_count)
  }
  sum(vapply(
    record$nodes,
    function(node) identical(node$status, "ok"),
    logical(1)
  ))
}

history_saved_values <- function(record) {
  if (identical(as.integer(record$schema_version), 1L)) {
    return(record$values)
  }
  record$nodes[[record$active_leaf]]$state[["shinychat:values"]]$data
}

# The record inside a saved envelope.
history_saved_record <- function(saved) {
  history_parse(history_decompress(saved$data, Inf))
}

# An envelope as versions 1 and 2 saved it, with the JSON text itself.
history_plain_envelope <- function(record, version) {
  list(
    format = "deputy_conversation_subagents",
    version = version,
    codec = "deputy_portable_json",
    conversation_id = record$conversation_id,
    data = history_json(record)
  )
}

history_submit <- function(session, chat, store, text) {
  before <- shiny::isolate(chat$history$conversation_id())
  count <- if (is.null(before)) {
    0L
  } else {
    history_saved_replies(store$saved[[before]])
  }
  chat_submit(session, text)
  history_wait(session, function() {
    id <- shiny::isolate(chat$history$conversation_id())
    !is.null(id) &&
      history_saved_replies(store$saved[[id]]) > count &&
      identical(shiny::isolate(chat$status()), "idle")
  })
  shiny::isolate(chat$history$conversation_id())
}

# Open a saved conversation. After 0.5.1 shinychat calls `on_restore` once the
# flush is over, so what a callback changes shows after the next one.
history_select <- function(session, id) {
  session$setInputs(chat_history_select = list(id = id))
  session$flushReact()
}

# Edit the message at `index`, which starts another version of the reply. Up to
# 0.5.1 shinychat goes back to before the message and the browser sends the new
# text; after it, one request does both.
history_edit <- function(session, chat, store, index, text) {
  record <- store$saved[[shiny::isolate(chat$history$conversation_id())]]
  count <- history_saved_replies(record)
  session$setInputs(
    chat_message_edit = list(
      index = index,
      content = text,
      requestId = new_deputy_id("test")
    )
  )
  if (identical(as.integer(record$schema_version), 1L)) {
    return(history_submit(session, chat, store, text))
  }
  history_wait(session, function() {
    history_saved_replies(store$saved[[record$id]]) > count &&
      identical(shiny::isolate(chat$status()), "idle")
  })
  record$id
}

# Show the previous or next version of the message at `index`.
history_navigate <- function(session, index, direction) {
  session$setInputs(
    chat_message_navigate = list(
      index = index,
      direction = direction,
      requestId = new_deputy_id("test")
    )
  )
  session$flushReact()
}

# Run `body(session, chat, saver)` in a Shiny session whose chat runs `lead`
# with history kept in `store`.
history_session <- function(lead, store, body, panel = FALSE) {
  skip_if_not_installed("shiny")
  skip_if_not_installed("shinychat", "0.5.0")
  skip_if_not_installed("bslib")
  skip_if_not_installed("commonmark")
  skip_if_not_installed("xml2")
  shiny::testServer(
    function(input, output, session) {
      chat <- shinychat::chat_server(
        "chat",
        lead,
        history = shinychat::history_options(
          restore_mode = "none",
          store = store,
          scope = "test",
          title = NULL
        )
      )
      subagent_chat_activity(chat, lead, function() "viewer")
      saver <- subagent_chat_history(chat, lead, function() "viewer")
      session$userData$chat <- chat
      session$userData$saver <- saver
      if (panel) {
        session$userData$panel <- subagent_chat_server(
          "panel",
          lead,
          function() "viewer",
          conversation = saver,
          poll_interval = 100L
        )
      }
    },
    {
      session$flushReact()
      body(session, session$userData$chat, session$userData$saver)
    }
  )
}

history_results <- function(turns) {
  contents <- unlist(lapply(turns, function(turn) turn@contents))
  Filter(function(x) inherits(x, "ellmer::ContentToolResult"), contents)
}

history_state <- function(lead, conversation_id, requester = "viewer") {
  chat <- new.env()
  chat$client <- lead
  chat$history <- new.env()
  chat$history$conversation_id <- function() conversation_id
  state <- new.env()
  state$chat <- chat
  state$lead <- lead
  state$requester <- function() requester
  state$max_bytes <- 16 * 1024^2
  state$conversation_id <- NULL
  state$record <- NULL
  state$envelope <- NULL
  state$kept <- NULL
  state$error <- NULL
  state
}

history_template_cache <- new.env(parent = emptyenv())

# One real HTTP + Shiny saved conversation per testthat worker, copied into a
# fresh tempdir for read-only restore/continuation tests.
history_saved_store_copy <- function(.local_envir = parent.frame()) {
  if (is.null(history_template_cache$saved_dir)) {
    template_dir <- tempfile("deputy-history-template-")
    dir.create(template_dir, recursive = TRUE)
    withr::defer(
      unlink(template_dir, recursive = TRUE),
      envir = testthat::teardown_env()
    )
    counter <- new.env()
    counter$calls <- 0L
    store <- HistoryTestStore$new(template_dir)
    root <- history_root_server(.local_envir = testthat::teardown_env())
    sales <- history_sales_server(.local_envir = testthat::teardown_env())
    lead <- history_lead(root, sales, counter)
    conversation <- NULL
    history_session(lead, store, function(session, chat, saver) {
      conversation <<- history_submit(session, chat, store, "Revenue?")
    })
    history_template_cache$saved_dir <- template_dir
    history_template_cache$conversation <- conversation
    history_template_cache$saved_record <- store$saved[[conversation]]
    history_template_cache$delegation_id <-
      lead$inspect_subagents("viewer")[[1L]]$outcome$runtime$delegation_id
  }
  copy_dir <- withr::local_tempdir(.local_envir = .local_envir)
  entries <- list.files(
    history_template_cache$saved_dir,
    all.files = TRUE,
    no.. = TRUE,
    full.names = TRUE
  )
  file.copy(entries, copy_dir, recursive = TRUE)
  store <- HistoryTestStore$new(copy_dir)
  conversation <- history_template_cache$conversation
  store$saved[[conversation]] <- history_template_cache$saved_record
  list(
    store = store,
    conversation = conversation,
    delegation_id = history_template_cache$delegation_id
  )
}

# A settled delegation started while `lead` answered in `conversation_id`.
history_settled_lead <- function(
  conversation_id,
  counter,
  .local_envir = parent.frame()
) {
  if (identical(conversation_id, "conv-a")) {
    if (is.null(history_template_cache$settled)) {
      tmpl_counter <- new.env()
      tmpl_counter$calls <- 0L
      tmpl <- history_lead(
        history_root_server(.local_envir = testthat::teardown_env()),
        history_sales_server(.local_envir = testthat::teardown_env()),
        tmpl_counter
      )
      tmpl$conversation_id <- "conv-a"
      tmpl$run_sync("Revenue?")
      tp <- tmpl$.__enclos_env__$private
      entry <- tp$owned_conversations[[1L]]
      history_template_cache$settled <- list(
        subagent_runs = tp$subagent_runs,
        turns = tmpl$get_turns(),
        entry_ids = entry$ids,
        entry_usage = entry$usage
      )
    }
    tmpl <- history_template_cache$settled
    lead <- history_lead(NULL, NULL, counter)
    lead$conversation_id <- conversation_id
    lead$set_turns(tmpl$turns)
    lp <- lead$.__enclos_env__$private
    lp$subagent_runs <- tmpl$subagent_runs
    lp$owned_conversations[[1L]]$ids <- tmpl$entry_ids
    lp$owned_conversations[[1L]]$usage <- tmpl$entry_usage
    counter$calls <- counter$calls + 1L
    return(lead)
  }
  lead <- history_lead(
    history_root_server(.local_envir),
    history_sales_server(.local_envir),
    counter
  )
  lead$conversation_id <- conversation_id
  lead$run_sync("Revenue?")
  lead
}
