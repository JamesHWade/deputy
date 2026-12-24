source(file.path(Sys.getenv("RR"), "common.R"))
f <- getFromNamespace("chat_request", "ellmer")
body <- function(ch) f(ch$get_provider(), ch$get_model_object(), stream = FALSE, turns = ch$get_turns(include_system_prompt = TRUE), tools = ch$get_tools())$body$data
turns <- list(ellmer::UserTurn("one"), ellmer::AssistantTurn("ok"), ellmer::SystemTurn("NEW RULE"), ellmer::UserTurn("two"))
for (w in c("claude", "openai")) { ch <- chat_for(w, "x"); r <- tryCatch({ ch$set_turns(turns); b <- body(ch); canon(strip(b$messages %||% b$input)) }, error = function(e) paste("ERROR", conditionMessage(e))); cat(w, "SystemTurn mid-history:", r, "\n\n") }
ch <- ellmer::chat_google_gemini(model = "gemini-4-neon", credentials = function() "k", echo = "none", system_prompt = "Base."); ch$set_turns(turns)
cat("gemini:", canon(body(ch)[c("system_instruction", "input")]), "\n\n")
ch <- chat_for("claude", "x"); r <- tryCatch({ ch$set_model(ch$get_model_object()); "accepted" }, error = function(e) conditionMessage(e)); cat("set_model(Model):", r, "\n")
# deputy's own setter with a mid-history system turn
a <- Agent$new(chat = chat_for("openai", "x")); r <- tryCatch({ a$set_turns(turns); canon(strip(body(a$.__enclos_env__$private$.chat)$input)) }, error = function(e) conditionMessage(e)); cat("Agent$set_turns:", r, "\n")
server$kill()
