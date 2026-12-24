source(file.path(Sys.getenv("RR"),"helpers.R"))
t1 <- tool(function(x) x, "d", arguments=list(x=type_string()), name="t1")
h("Claude api_args through Agent clone")
c1 <- chat_anthropic(model="claude-opus-5-5", api_args=list(metadata=list(user_id="u"), inference_geo="us", speed="fast", service_tier="standard_only", container=list(skills=list(list(type="anthropic",skill_id="xlsx",version="latest"))), diagnostics=list(previous_message_id="m"), cache_control=list(type="ephemeral")), beta_headers="zz")
a <- Agent$new(chat=c1, tools=list(t1))
b <- body_of(pchat(a)); j(b[setdiff(names(b),c("messages","system","tools"))]); cat("tools:", length(b$tools),"\n")
cl <- a$clone(); b2 <- body_of(pchat(cl)); cat("clone same: ", identical(b[names(b)!="tools"],b2[names(b2)!="tools"]),"\n")
h("OpenAI api_args through Agent")
o1 <- chat_openai(model="gpt-6.2-sol", service_tier="flex", params=params(log_probs=TRUE, top_logprobs=3), api_args=list(metadata=list(k="v"), safety_identifier="s", background=TRUE, store=TRUE, moderation=list(model="omni-moderation-latest"), max_tool_calls=3, parallel_tool_calls=FALSE, truncation="auto", conversation="conv_1", prompt=list(id="p"), prompt_cache_options=list(mode="explicit"), stream_options=list(include_obfuscation=FALSE), access_programs=list(cyber="daybreak_blue")))
ao <- Agent$new(chat=o1, tools=list(t1)); b <- body_of(pchat(ao)); j(b[setdiff(names(b),c("input","tools"))])
h("Gemini api_args through Agent")
g1 <- chat_google_gemini(model="gemini-4-neon", params=params(max_tokens=100000), api_args=list(safety_settings=list(list(type="harassment",threshold="block_low_and_above")), service_tier="flex", background=TRUE, store=TRUE, cache_control=list(ttl="3600s"), user_metadata=list(k="v"), webhook_config=list(uris=list("u")), generation_config=list(seed=1)))
ag <- Agent$new(chat=g1, tools=list(t1)); b <- body_of(pchat(ag)); j(b[setdiff(names(b),c("input","tools"))])
h("api_args tools: before and after deputy registers a tool")
for (nm in c("claude","openai","gemini")) {
 mk <- switch(nm, claude=function() chat_anthropic(model="claude-opus-5-5",api_args=list(tools=list(list(type="code_execution_20250825",name="code_execution")))),
   openai=function() chat_openai(model="gpt-6.2-sol",api_args=list(tools=list(list(type="shell",environment=list(type="container_auto"))))),
   gemini=function() chat_google_gemini(model="gemini-4-neon",api_args=list(tools=list(list(type="code_execution")))))
 x <- try_(Agent$new(chat=mk(), permissions=permissions_readonly())); cat(nm," readonly agent, no tools: "); j(body_of(pchat(x))$tools)
 y <- try_(Agent$new(chat=mk(), tools=list(t1))); cat(nm," one tool registered: "); j(body_of(pchat(y))$tools, 300)
}
h("ToolBuiltIn rejection")
bi <- function(name, json) ell("ToolBuiltIn")(name=name, json=json)
perm <- Permissions(web=TRUE, tool_allowlist=c("web_search","web_fetch","code_execution","memory","bash","computer","image_generation","file_search","mcp"))
for (n in c("code_execution","memory","bash","str_replace_based_edit_tool","computer","image_generation","file_search","mcp","google_maps","web_search")) { cat(n,": "); x <- try_(Agent$new(chat=chat_anthropic(model="claude-opus-5-5"), tools=list(bi(n,list(type=n,name=n))), permissions=perm)); if(!is.null(x)) cat("accepted\n") }
h("Agent has file methods / batch"); print(grep("file|batch|parallel|token", names(a), value=TRUE)); print(inherits(a,"Chat")); print(class(a))
