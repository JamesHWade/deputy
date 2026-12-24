# Offline checks of deputy (read-only load of the checkout). A local scripted
# OpenAI-compatible server on 127.0.0.1 answers; no provider is called.
repo <- commandArgs(TRUE)[[1]]
suppressMessages(pkgload::load_all(repo, quiet = TRUE, export_all = TRUE, helpers = FALSE, attach_testthat = FALSE))
Sys.setenv(ANTHROPIC_API_KEY = "x"); options(lifecycle_verbosity = "quiet")
shared <- new.env(); sys.source(file.path(repo, "inst/examples/_local-openai-fixture.R"), envir = shared)
js <- function(x) jsonlite::toJSON(x, auto_unbox = TRUE, null = "null"); say <- function(...) cat(..., "\n")
clean <- function(x) cli::ansi_strip(gsub("\n", " ", x))
scripts <- list(
  search = list(list(name = "tool_search", arguments = list(query = "w")), list(name = "get_weather", arguments = list(city = "Oslo"))),
  dispatch = list(list(name = "call_tool", arguments = list(name = "get_weather", arguments = "{\"city\":\"Oslo\"}"))),
  skill = list(list(name = "load_skill", arguments = list(name = "r-tips"))),
  one = list(list(name = "tool_search", arguments = list(query = "w"))))
handler <- function(request, count, directory, args) {
  n <- sum(vapply(request$messages, function(m) identical(m$role, "assistant"), NA))
  script <- args$scripts[[request$model]]
  local_openai_sse_response(local_openai_sse(paste0("r", count), request$model,
    text = "done", calls = if (n < length(script)) script[n + 1L] else list()))
}
srv <- shared$start_local_openai_fixture("ts-check-", handler, args = list(scripts = scripts))
on_quit <- function() srv$close()
chat <- function(model, ...) ellmer::chat_openai_compatible(base_url = srv$url, credentials = function() "k", model = model, echo = "none", ...)
ro <- ellmer::tool_annotations(read_only_hint = TRUE, open_world_hint = FALSE)
q <- list(query = ellmer::type_string("q"))
mk <- function(fun, name, args) ellmer::tool(fun, name, arguments = args, name = name, annotations = ro)
wx <- mk(function(city) paste("Sunny in", city), "get_weather", list(city = ellmer::type_string("City")))
go <- function(agent) { before <- length(srv$requests())
  out <- tryCatch(suppressMessages(suppressWarnings(agent$run_sync("hi"))), error = identity)
  b <- lapply(srv$requests(), `[[`, "body"); b <- b[seq_along(b) > before]
  if (inherits(out, "error")) say(" run error:", clean(conditionMessage(out)))
  list(bodies = b, out = out) }
tn <- function(b) paste(vapply(b$tools, function(t) t[["function"]]$name, ""), collapse = ", ")
last <- function(b) { m <- b$messages[[length(b$messages)]]; js(m$content) }
only <- function(name) Permissions(can_use_tool = function(tool_name, tool_input, context) {
  seen <<- c(seen, tool_name); if (tool_name == name) PermissionResultDeny("not today") else PermissionResultAllow() })

tryCatch({
say("== M. Agent$register_tool() from a tool, during a run"); a <- NULL; seen <- character()
a <- Agent$new(chat = chat("search"), permissions = only("get_weather"),
  tools = list(mk(function(query) { a$register_tool(wx); "Loaded get_weather" }, "tool_search", q)))
r <- go(a); for (i in seq_along(r$bodies)) say(" request", i, "tools:", tn(r$bodies[[i]]))
say(" permission callback saw:", paste(seen, collapse = ", ")); say(" loaded tool's result:", last(r$bodies[[3]]))

say("== N. TrustedResults checks the registry when a tool is added mid-run"); err <- NULL
remote <- ellmer::tool(function(city) "x", "Remote", arguments = list(city = ellmer::type_string("c")), name = "remote_tool")
a <- Agent$new(chat = chat("one"), trusted_results = TrustedResults(weather = "get_weather"), tools = list(wx,
  mk(function(query) { err <<- tryCatch({ a$register_tool(remote); "added" }, error = conditionMessage); "ok" }, "tool_search", q)))
r <- go(a); say(" adding an unannotated tool:", clean(err)); say(" request 2 tools:", tn(r$bodies[[2]]))

say("== O. a trusted tool called from inside a dispatch tool"); got <- 0
disp <- function() mk(function(name, arguments) do.call(a$get_tools()[[name]], jsonlite::parse_json(arguments)), "call_tool",
  list(name = ellmer::type_string("n"), arguments = ellmer::type_string("JSON")))
a <- Agent$new(chat = chat("dispatch"), tools = list(disp(), wx), trusted_results = TrustedResults(weather = "get_weather", on_result = function(event) got <<- got + 1))
r <- go(a); say(" result:", last(r$bodies[[2]]), "| on_result calls:", got)

say("== P. a naive dispatch tool: what the permission callback sees"); seen <- character()
a <- Agent$new(chat = chat("dispatch"), tools = list(disp(), wx), permissions = only("get_weather"))
r <- go(a); say(" callback saw:", paste(seen, collapse = ", "), "| result:", last(r$bodies[[2]]))

say("== Q. a provider built-in other than web search/fetch")
b <- ellmer::claude_tool_web_search(); b@name <- "tool_search_tool_bm25"; b@json <- list(type = "tool_search_tool_bm25_20251119", name = "tool_search_tool_bm25")
say(" ", tryCatch({ Agent$new(chat = ellmer::chat_anthropic(model = "claude-opus-5-5"), tools = list(b), permissions = Permissions(web = TRUE, tool_allowlist = "tool_search_tool_bm25")); "accepted" }, error = function(e) clean(conditionMessage(e))))

say("== R. a tool returning a list of tool_reference blocks, through deputy's wrapper")
a <- Agent$new(chat = chat("one"), tools = list(wx, mk(function(query) ellmer::ContentToolResult(value = list(list(type = "tool_reference", tool_name = "get_weather"))), "tool_search", q)))
r <- go(a); say(" on the wire:", last(r$bodies[[2]]))

say("== S. load_skill() from a tool, during a run")
sk <- skill_create("r-tips", "R tips", "Prefer vapply.", tools = list(wx))
a <- Agent$new(chat = chat("skill", system_prompt = "Base."), tools = list(mk(function(name) { a$load_skill(sk); "Loaded" }, "load_skill", list(name = ellmer::type_enum("r-tips", "s")))))
r <- go(a); for (i in seq_along(r$bodies)) say(" request", i, "tools:", tn(r$bodies[[i]]), "| system:", js(r$bodies[[i]]$messages[[1]]$content))

say("== T. size of tool definitions deputy sends today (Claude JSON, characters)")
p <- ellmer::chat_anthropic(model = "claude-opus-5-5")$get_provider(); aj <- getFromNamespace("as_json", "ellmer")
for (nm in c("minimal", "standard", "dev", "data", "full")) { t <- tools_preset(nm); say(" ", nm, length(t), "tools", sum(vapply(t, function(x) nchar(js(aj(p, x))), 1L)), "chars") }
for (d in c("data_analysis", "debate")) { s <- suppressWarnings(skill_load(file.path(repo, "inst/skills", d), check_requirements = FALSE)); say("  skill", s$name, "prompt", nchar(s$prompt), "chars,", length(s$tools), "tools; description:", s$description) }
}, finally = on_quit())
