# Offline check: what can Deputy's mid-run compaction remove from one fresh run?
suppressMessages(pkgload::load_all("./", helpers = FALSE, quiet = TRUE))
big <- paste(rep("result text ", 1500), collapse = "")          # ~18 KB per tool result
fetch <- ellmer::tool(function(i) big, name = "fetch", description = "d",
                      arguments = list(i = ellmer::type_integer("i")))
mk <- function(rounds, before = 0) {
  turns <- list()
  for (k in seq_len(before)) {
    turns <- c(turns, list(ellmer::UserTurn(paste("Earlier question", k, big)),
                           ellmer::AssistantTurn(paste("Earlier answer", k), tokens = c(1, 1, 0))))
  }
  turns <- c(turns, list(ellmer::UserTurn("Do the long task")))
  for (i in seq_len(rounds)) {
    req <- ellmer::ContentToolRequest(id = paste0("c", i), name = "fetch",
                                      arguments = list(i = i), tool = fetch)
    turns <- c(turns, list(ellmer::AssistantTurn(list(req), tokens = c(1, 1, 0))))
    if (i < rounds) turns <- c(turns, list(ellmer::UserTurn(
      list(ellmer::ContentToolResult(value = big, request = req)))))
  }
  turns
}
for (before in c(0, 2)) {
  chat <- ellmer::chat_openai(credentials = function() "x", model = "gpt-6.2-sol", echo = "none")
  chat$set_turns(mk(60, before))
  agent <- Agent$new(chat)
  p <- agent$.__enclos_env__$private
  n <- length(p$.chat$get_turns())
  est <- p$context_estimate(list(), turns = p$.chat$get_turns(), local = TRUE)$tokens
  for (active in c(TRUE, FALSE)) {
    fake <- p$compaction_keep_last
    env <- new.env(parent = environment(fake))
    env$private <- list(.chat = p$.chat, is_human_turn = p$is_human_turn,
                        has_tool_request = p$has_tool_request, run_active = active,
                        context_estimate = p$context_estimate)
    environment(fake) <- env
    keep <- fake(list(), 16000, estimate = TRUE)
    cat(sprintf("earlier exchanges=%d run_active=%s turns=%d estimated tokens=%.0f keep_last=%d removable=%d\n",
                before, active, n, est, keep, n - keep))
  }
}
