# Replies in the wire formats of Claude and OpenAI, for tests of requests that
# move between providers. `runtime_reply()` covers OpenAI-compatible servers.

# A Claude reply, as a stream.
claude_reply <- function(text = "done", tool = NULL, arguments = list()) {
  block <- if (is.null(tool)) {
    list(type = "text", text = "")
  } else {
    list(
      type = "tool_use",
      id = "toolu_fixture",
      name = tool,
      input = structure(list(), names = character())
    )
  }
  delta <- if (is.null(tool)) {
    list(type = "text_delta", text = text)
  } else {
    list(
      type = "input_json_delta",
      partial_json = as.character(jsonlite::toJSON(
        arguments,
        auto_unbox = TRUE
      ))
    )
  }
  usage <- list(input_tokens = 10, output_tokens = 5)
  events <- list(
    list(
      type = "message_start",
      message = list(
        id = "msg_fixture",
        type = "message",
        role = "assistant",
        model = "claude-test",
        content = list(),
        usage = usage
      )
    ),
    list(type = "content_block_start", index = 0L, content_block = block),
    list(type = "content_block_delta", index = 0L, delta = delta),
    list(type = "content_block_stop", index = 0L),
    list(
      type = "message_delta",
      delta = list(
        stop_reason = if (is.null(tool)) "end_turn" else "tool_use"
      ),
      usage = usage
    ),
    list(type = "message_stop")
  )
  lines <- vapply(
    events,
    function(event) {
      json <- jsonlite::toJSON(event, auto_unbox = TRUE, null = "null")
      paste0("event: ", event$type, "\ndata: ", json, "\n\n")
    },
    character(1)
  )
  list(
    status = 200L,
    headers = list("Content-Type" = "text/event-stream"),
    body = paste0(lines, collapse = "")
  )
}

claude_chat <- function(server, ...) {
  ellmer::chat_anthropic(
    base_url = server$url,
    credentials = function() "host-key",
    model = "claude-lead",
    echo = "none",
    ...
  )
}

# The model requests a server received, without token counts.
model_requests <- function(server, model) {
  Filter(
    function(request) {
      isTRUE(request$body$stream) && identical(request$body$model, model)
    },
    server$requests()
  )
}

# An OpenAI Responses reply, as a stream.
openai_reply <- function(text = "done") {
  output <- list(list(
    type = "message",
    id = "msg_fixture",
    role = "assistant",
    status = "completed",
    content = list(list(type = "output_text", text = text))
  ))
  events <- list(
    list(
      type = "response.output_text.delta",
      item_id = "msg_fixture",
      delta = text
    ),
    list(
      type = "response.completed",
      response = list(
        id = "resp_fixture",
        object = "response",
        status = "completed",
        model = "gpt-test",
        output = output,
        usage = list(
          input_tokens = 10,
          input_tokens_details = list(cached_tokens = 0),
          output_tokens = 5
        )
      )
    )
  )
  lines <- vapply(
    events,
    function(event) {
      json <- jsonlite::toJSON(event, auto_unbox = TRUE, null = "null")
      paste0("event: ", event$type, "\ndata: ", json, "\n\n")
    },
    character(1)
  )
  list(
    status = 200L,
    headers = list("Content-Type" = "text/event-stream"),
    body = paste0(lines, collapse = "")
  )
}
