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

say("== A. register_tool() inside a tool, sync chat()")
c1 <- new_claude()
c1$register_tool(tool(function(query) { c1$register_tool(weather); "Loaded: get_weather" },
  "Find tools", arguments = list(query = type_string("q")), name = "tool_search"))
r <- run_mock(c1, list(
  claude_msg(claude_use("t1", "tool_search", list(query = "weather"))),
  claude_msg(claude_use("t2", "get_weather", list(city = "Oslo"))),
  claude_msg(claude_text("done"))))
for (i in seq_along(r$bodies)) say(" request", i, "tools:", paste(tool_names(r$bodies[[i]]), collapse = ", "))
say(" result of loaded tool:", js(r$bodies[[3]]$messages[[5]]$content))

say("== A2. same, search and loaded tool requested in ONE response")
c1 <- new_claude()
c1$register_tool(tool(function(query) { c1$register_tool(weather); "Loaded: get_weather" },
  "Find tools", arguments = list(query = type_string("q")), name = "tool_search"))
r <- suppressWarnings(run_mock(c1, list(
  claude_msg(claude_use("t1", "tool_search", list(query = "weather")), claude_use("t2", "get_weather", list(city = "Oslo"))),
  claude_msg(claude_text("done")))))
say(" ", js(lapply(r$bodies[[2]]$messages[[3]]$content, `[`, c("content", "is_error"))))

say("== B. set_tools() in on_request_start(): reaches the request about to be sent?")
c1 <- new_claude(); k <- 0
base <- tool(function() "ok", "noop", name = "noop"); c1$register_tool(base)
off <- c1$on_request_start(function(turns) { k <<- k + 1; if (k == 2) c1$set_tools(list(base, weather)) })
r <- run_mock(c1, list(claude_msg(claude_use("t1", "noop", list())), claude_msg(claude_text("done"))))
for (i in seq_along(r$bodies)) say(" request", i, "tools:", paste(tool_names(r$bodies[[i]]), collapse = ", "))

say("== C. chat_async(), concurrent tools")
c1 <- new_claude()
c1$register_tool(tool(coro::async(function(query) { c1$register_tool(weather); "Loaded" }),
  "Find tools", arguments = list(query = type_string("q")), name = "tool_search"))
r <- local({
  bodies <- list(); n <- 0
  resp <- list(claude_msg(claude_use("t1", "tool_search", list(query = "weather"))),
    claude_msg(claude_use("t2", "get_weather", list(city = "Oslo"))), claude_msg(claude_text("done")))
  httr2::local_mocked_responses(function(req) { n <<- n + 1; bodies[[n]] <<- req$body$data; resp[[n]] })
  p <- c1$chat_async("hi"); val <- NULL; done <- FALSE
  promises::then(p, function(v) { val <<- v; done <<- TRUE }, function(e) { val <<- e; done <<- TRUE })
  t0 <- Sys.time(); while (!done && Sys.time() - t0 < 15) later::run_now(0.1)
  list(bodies = bodies, val = val)
})
say(" outcome:", if (inherits(r$val, "error")) conditionMessage(r$val) else as.character(r$val))
for (i in seq_along(r$bodies)) say(" request", i, "tools:", paste(tool_names(r$bodies[[i]]), collapse = ", "))

say("== D. dispatch: call_tool(name, arguments) keeps the tool list fixed")
catalog <- list(get_weather = weather)
find <- tool(function(query) as.character(js(lapply(catalog, function(t) list(name = t@name, description = t@description)))),
  "Find", arguments = list(query = type_string("q")), name = "tool_search")
call_tool <- tool(function(name, arguments) {
  t <- catalog[[name]] %||% tool_reject("Unknown tool")
  do.call(t, jsonlite::parse_json(arguments))
}, "Call a found tool", arguments = list(name = type_enum(names(catalog), "Tool"),
  arguments = type_string("JSON object of arguments")), name = "call_tool")
c1 <- new_claude(); c1$register_tools(list(find, call_tool))
r <- run_mock(c1, list(
  claude_msg(claude_use("t1", "tool_search", list(query = "weather"))),
  claude_msg(claude_use("t2", "call_tool", list(name = "get_weather", arguments = "{\"city\":\"Oslo\"}"))),
  claude_msg(claude_text("done"))))
say(" tools identical in every request:", length(unique(vapply(r$bodies, function(b) js(b$tools), ""))) == 1)
say(" result:", r$bodies[[3]]$messages[[5]]$content[[1]]$content)
say(" request recorded in turns under:", c1$get_turns()[[4]]@contents[[1]]@name)
o <- chat_openai(model = "gpt-6.2-sol", echo = "none")
aj <- getFromNamespace("as_json", "ellmer")
say(" OpenAI wire (JSON string arg):", js(aj(o$get_provider(), call_tool)))
free <- tool(function(name, arguments) 1, "x", arguments = list(name = type_string(), arguments = type_object(.additional_properties = TRUE)), name = "call_tool")
say(" OpenAI wire (open object arg):", js(tryCatch(aj(o$get_provider(), free), error = conditionMessage)))

say("== E. tool_reference blocks from a tool, via ContentToolResult(value = <list>)")
c1 <- new_claude()
c1$register_tool(weather)
c1$register_tool(tool(function(query) ContentToolResult(value = list(list(type = "tool_reference", tool_name = "get_weather"))),
  "Find", arguments = list(query = type_string("q")), name = "tool_search"))
r <- run_mock(c1, list(claude_msg(claude_use("t1", "tool_search", list(query = "w"))), claude_msg(claude_text("done"))))
if (inherits(r$out, "error")) say(" error:", conditionMessage(r$out)) else {
  say(" tool_result on the wire:", js(r$bodies[[2]]$messages[[3]]$content))
  say(" get_weather definition:", js(Filter(function(t) t$name == "get_weather", r$bodies[[2]]$tools)[[1]]))
}

say("== F. provider tool-search blocks in a response")
c1 <- new_claude(); c1$register_tool(weather)
r <- run_mock(c1, list(claude_msg(
  list(type = "server_tool_use", id = "srvtoolu_1", name = "tool_search_tool_bm25", input = list(query = "weather")),
  list(type = "tool_search_tool_result", tool_use_id = "srvtoolu_1", content = list(type = "tool_search_tool_search_result",
    tool_references = list(list(type = "tool_reference", tool_name = "get_weather")))),
  claude_use("t2", "get_weather", list(city = "Oslo")))))
say(" Claude:", if (inherits(r$out, "error")) conditionMessage(r$out) else r$out, "| turns kept:", length(c1$get_turns()))
o <- chat_openai(model = "gpt-6.2-sol", echo = "none"); o$register_tool(weather)
oresp <- function(...) httr2::response_json(body = list(id = "r", model = "gpt-6.2-sol", status = "completed", output = list(...),
  usage = list(input_tokens = 1, output_tokens = 1, input_tokens_details = list(cached_tokens = 0))))
for (ex in c("server", "client")) {
  r <- run_mock(o, list(oresp(list(type = "tool_search_call", id = "ts", execution = ex, arguments = list(query = "w")))), function() o$chat("hi", echo = "none"))
  say(" OpenAI", ex, ":", if (inherits(r$out, "error")) conditionMessage(r$out) else r$out)
}
g <- chat_google_gemini(model = "gemini-4-neon", echo = "none"); g$register_tool(weather)
gs <- httr2::response_json(body = list(id = "i", model = "gemini-4-neon", status = "completed",
  steps = list(list(type = "tool_search_call", arguments = list(function_names = list("get_weather")), signature = "S")),
  usage = list(total_input_tokens = 1, total_output_tokens = 1)))
r <- run_mock(g, list(gs), function() g$chat("hi", echo = "none"))
say(" Gemini:", if (inherits(r$out, "error")) conditionMessage(r$out) else r$out)
req <- getFromNamespace("chat_request", "ellmer")(g$get_provider(), g$get_model_object(), stream = FALSE, turns = list(UserTurn("x")), tools = list())
say(" Gemini URL:", req$url)
