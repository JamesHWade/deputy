# Offline checks of ellmer's public API. Every response is mocked; no network.
suppressPackageStartupMessages(library(ellmer))
Sys.setenv(ANTHROPIC_API_KEY = "x", OPENAI_API_KEY = "x", GOOGLE_API_KEY = "x")
options(ellmer_echo = "none", lifecycle_verbosity = "quiet")
js <- function(x) jsonlite::toJSON(x, auto_unbox = TRUE, null = "null")
say <- function(...) cat(..., "\n")

claude_msg <- function(...) httr2::response_json(body = list(
  model = "claude-opus-5-5", role = "assistant", stop_reason = "tool_use",
  usage = list(input_tokens = 1, output_tokens = 1), content = list(...)))
claude_text <- function(x) list(type = "text", text = x)
claude_use <- function(id, name, input) list(type = "tool_use", id = id, name = name,
  input = if (length(input)) input else setNames(list(), character()))

run_mock <- function(chat, responses, fun = function() chat$chat("hi", echo = "none")) {
  bodies <- list(); n <- 0
  out <- tryCatch(httr2::with_mocked_responses(function(req) {
    n <<- n + 1; bodies[[n]] <<- req$body$data; responses[[n]]
  }, fun()), error = function(e) e)
  list(bodies = bodies, out = out, chat = chat)
}
tool_names <- function(body) vapply(body$tools, function(t) t$name %||% t$type, "")
`%||%` <- function(a, b) if (is.null(a)) b else a

weather <- tool(function(city) paste("Sunny in", city), "Get weather",
  arguments = list(city = type_string("City")), name = "get_weather")
new_claude <- function(...) chat_anthropic(model = "claude-opus-5-5", echo = "none", ...)

say("== G. a built-in tool object from the exported constructor, edited to a deferred definition")
b <- claude_tool_web_search()
b@name <- "get_weather"
b@json <- list(name = "get_weather", description = "Get weather", defer_loading = TRUE,
  input_schema = list(type = "object", properties = list(city = list(type = "string")), required = list("city")))
c1 <- new_claude(); c1$register_tool(b)
c1$register_tool(tool(function(query) ContentToolResult(value = list(list(type = "tool_reference", tool_name = "get_weather"))),
  "Find", arguments = list(query = type_string("q")), name = "tool_search"))
r <- suppressWarnings(run_mock(c1, list(claude_msg(claude_use("t1", "tool_search", list(query = "w"))),
  claude_msg(claude_use("t2", "get_weather", list(city = "Oslo"))), claude_msg(claude_text("done")))))
say(" wire tools:", js(lapply(r$bodies[[1]]$tools, `[`, c("name", "defer_loading"))))
say(" outcome when Claude calls it:", if (inherits(r$out, "error")) conditionMessage(r$out) else js(r$bodies[[3]]$messages[[5]]$content))

say("== G2. Gemini built-in object keeps only the type")
g <- chat_google_gemini(model = "gemini-4-neon", echo = "none")
b2 <- google_tool_web_search(); b2@json <- list(tool_search = list(execution = "client", name = "find"))
say(" ", js(getFromNamespace("as_json", "ellmer")(g$get_provider(), b2)))

say("== H. api_args$tools")
extra <- list(list(name = "x", description = "x", input_schema = list(type = "object"), defer_loading = TRUE))
c1 <- new_claude(api_args = list(tools = extra)); c1$register_tool(weather)
r <- run_mock(c1, list(claude_msg(claude_text("done"))))
say(" with a registered tool:", paste(tool_names(r$bodies[[1]]), collapse = ", "))
c1 <- new_claude(api_args = list(tools = extra))
r <- run_mock(c1, list(claude_msg(claude_text("done"))))
say(" with none registered:", paste(tool_names(r$bodies[[1]]), collapse = ", "))

say("== I. a skill tool: text as a tool result vs set_system_prompt()")
c1 <- new_claude(system_prompt = "Base.")
c1$register_tool(tool(function(name) "<skill_content name=\"r-tips\">Prefer vapply.</skill_content>", "Load a skill",
  arguments = list(name = type_enum("r-tips", "Skill")), name = "load_skill"))
r <- run_mock(c1, list(claude_msg(claude_use("t1", "load_skill", list(name = "r-tips"))), claude_msg(claude_text("done"))))
say(" tool result: system unchanged:", identical(r$bodies[[1]]$system[[1]]$text, r$bodies[[2]]$system[[1]]$text),
  "| skill text in message", which(vapply(r$bodies[[2]]$messages, function(m) grepl("vapply", js(m)), NA)), "role", r$bodies[[2]]$messages[[3]]$role)
c1 <- new_claude(system_prompt = "Base.")
c1$register_tool(tool(function(name) { c1$set_system_prompt("Base.\n\nPrefer vapply."); "Loaded" }, "Load a skill",
  arguments = list(name = type_enum("r-tips", "Skill")), name = "load_skill"))
r <- run_mock(c1, list(claude_msg(claude_use("t1", "load_skill", list(name = "r-tips"))), claude_msg(claude_text("done"))))
say(" set_system_prompt() mid-run: request 2 system:", js(r$bodies[[2]]$system[[1]]$text))

say("== J. tools and turns after the run")
c1 <- new_claude()
c1$register_tool(tool(function(query) { c1$register_tool(weather); "Loaded" }, "Find", arguments = list(query = type_string("q")), name = "tool_search"))
r <- run_mock(c1, list(claude_msg(claude_use("t1", "tool_search", list(query = "w"))), claude_msg(claude_text("done"))))
say(" registered after run:", paste(names(c1$get_tools()), collapse = ", "))
c2 <- c1$clone(); say(" clone carries them:", paste(names(c2$get_tools()), collapse = ", "))
c1$set_turns(list()); say(" after set_turns(list()):", paste(names(c1$get_tools()), collapse = ", "))

say("== K. replay after a mid-run tool change keeps signed thinking when its text is not empty")
c1 <- new_claude()
c1$register_tool(tool(function(query) { c1$register_tool(weather); "Loaded" }, "Find", arguments = list(query = type_string("q")), name = "tool_search"))
for (txt in c("", "short summary")) {
  c1$set_turns(list()); c1$set_tools(c1$get_tools()["tool_search"])
  r <- run_mock(c1, list(claude_msg(list(type = "thinking", thinking = txt, signature = "SIG"), claude_use("t1", "tool_search", list(query = "w"))), claude_msg(claude_text("done"))))
  say(sprintf(" thinking text %s: blocks replayed in request 2: %s; tools %d -> %d", dQuote(txt, FALSE),
    paste(vapply(r$bodies[[2]]$messages[[2]]$content, `[[`, "", "type"), collapse = ", "), length(r$bodies[[1]]$tools), length(r$bodies[[2]]$tools)))
}

say("== L. Chat Completions providers: same loop")
v <- chat_openai_compatible(base_url = "http://localhost:9/v1", model = "m", credentials = function() "k", echo = "none")
v$register_tool(tool(function(query) { v$register_tool(weather); "Loaded" }, "Find", arguments = list(query = type_string("q")), name = "tool_search"))
cc <- function(msg) httr2::response_json(body = list(id = "r", model = "m", choices = list(list(index = 0, finish_reason = "stop", message = msg)), usage = list(prompt_tokens = 1, completion_tokens = 1)))
tc <- function(id, name, args) list(role = "assistant", content = NULL, tool_calls = list(list(id = id, type = "function", `function` = list(name = name, arguments = args))))
r <- run_mock(v, list(cc(tc("a", "tool_search", "{\"query\":\"w\"}")), cc(tc("b", "get_weather", "{\"city\":\"Oslo\"}")), cc(list(role = "assistant", content = "done"))), function() v$chat("hi", echo = "none"))
if (inherits(r$out, "error")) say(" error:", conditionMessage(r$out))
for (i in seq_along(r$bodies)) say(" request", i, "tools:", paste(vapply(r$bodies[[i]]$tools, function(t) t[["function"]]$name, ""), collapse = ", "))
