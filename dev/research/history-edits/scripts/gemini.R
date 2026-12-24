source(file.path(Sys.getenv("RR"), "common.R"))
server$kill()
f <- getFromNamespace("chat_request", "ellmer")
ch <- ellmer::chat_google_gemini(model = "gemini-4-neon", credentials = function() "k", echo = "none", system_prompt = "Base prompt.")
a <- Agent$new(chat = ch, tools = list(echo_tool()))
p <- a$.__enclos_env__$private
rq <- ellmer::ContentToolRequest(id = "c1", name = "look", arguments = list(q = "x"))
th <- function(n) ellmer::ContentThinking("t", extra = list(type = "thought", signature = paste0("SIG-", n), summary = list()))
a$set_turns(list(ellmer::UserTurn("one"), ellmer::AssistantTurn(list(th(1), rq)), ellmer::UserTurn(list(ellmer::ContentToolResult(value = "small result", request = rq))), ellmer::AssistantTurn(list(th(2), ellmer::ContentText("ok"))), ellmer::UserTurn("two"), ellmer::AssistantTurn(list(th(3), ellmer::ContentText("ok")))))
show <- function(l) { b <- f(p$.chat$get_provider(), p$.chat$get_model_object(), stream = FALSE, turns = p$.chat$get_turns(include_system_prompt = TRUE), tools = p$.chat$get_tools())$body$data
  cat("\n--", l, "\nsystem:", encodeString(substr(b$system_instruction, 1, 60)), "| tools:", vapply(b$tools, `[[`, "", "name"), "\ninput:", canon(b$input), "\n") }
show("before"); a$microcompact(); show("after microcompact"); a$compact(keep_last = 2, summary = "SUMMARY"); show("after compact")
# Does ellmer keep the providers' reports of dropped reasoning?
pr <- chat_for("claude", "x")$get_provider(); g <- getFromNamespace("stream_merge_chunks", "ellmer"); v <- getFromNamespace("value_turn", "ellmer")
m <- g(pr, NULL, list(type = "message_start", message = list(content = list(), usage = list(input_tokens = 1), input_transformations = list(list(type = "thinking_dropped", reason = "prefix_binding_mismatch")))))
m <- g(pr, m, list(type = "message_delta", delta = list(stop_reason = "end_turn"), usage = list(output_tokens = 1)))
t <- v(pr, chat_for("claude", "x")$get_model_object(), m); cat("\nclaude turn@json$input_transformations:", canon(t@json$input_transformations), "\n")
pr <- chat_for("openai", "x")$get_provider()
m <- g(pr, NULL, list(type = "response.completed", response = list(status = "completed", output = list(list(type="message", content=list(list(type="output_text", text="ok")))), usage = list(), input_transformations = list(list(type = "reasoning", reason = "prefix_mismatch")))))
t <- v(pr, chat_for("openai", "x")$get_model_object(), m); cat("openai turn@json$input_transformations:", canon(t@json$input_transformations), "\n")
