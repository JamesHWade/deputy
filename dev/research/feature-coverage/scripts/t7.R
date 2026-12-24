source(file.path(Sys.getenv("RR"),"helpers.R"))
h("Claude cost: speed fast, inference_geo us")
c1 <- chat_anthropic(model="claude-opus-5-5"); vt <- function(ch,res) ell("value_turn")(ch$get_provider(), ch$get_model_object(), res)
mk <- function(...) list(model="claude-opus-5-5", stop_reason="end_turn", usage=c(list(input_tokens=1e6,output_tokens=0),list(...)), content=list(list(type="text",text="a")))
print(c(std=unclass(vt(c1,mk())@cost), fast=unclass(vt(c1,mk(speed="fast"))@cost), us=unclass(vt(c1,mk(inference_geo="us"))@cost), search10=unclass(vt(c1,mk(server_tool_use=list(web_search_requests=10)))@cost)))
h("OpenAI cost by tier"); p <- ell("the")$prices %||% NULL; e <- getNamespace("ellmer"); pr <- get0("prices", e); if(!is.null(pr)) { print(names(pr)); print(table(pr$variant[pr$provider=="OpenAI"])); print(unique(pr$model[pr$provider=="OpenAI" & grepl("gpt-(5.6|6)",pr$model)])); print(unique(pr$model[grepl("gemini-(3|4)",pr$model)])) }
o <- chat_openai(model="gpt-5.6-sol"); for (t in c("default","priority","fast","flex","ultrafast","scale")) { r <- list(status="completed",service_tier=t,usage=list(input_tokens=1e5,input_tokens_details=list(cached_tokens=0),output_tokens=0),output=list(oa_msg("a"))); cat(t, format(unclass(vt(o,r)@cost)),"\n") }
try_(chat_openai(model="gpt-6.2-sol",service_tier="fast"))
h("default offload limit"); print(ContextPolicy()$max_tool_result_bytes); print(ContextPolicy()$max_tool_result_image_bytes); 
mkt <- function(v,n) tool(function() v, "d", name=n, annotations=tool_annotations(read_only_hint=TRUE))
big <- strrep("A", 4e5)
s <- mock(list(list(sse=cl_sse(lapply(c("ri","ci"), function(n) list(type="tool_use",id=paste0("tu_",n),name=n,input=setNames(list(),character()))),"tool_use")), list(sse=cl_sse(list(list(type="text",text="done"))))))
dir <- tempfile(); dir.create(dir)
a <- Agent$new(chat=chat_anthropic(model="claude-opus-5-5", base_url=s$url), tools=list(mkt(ContentToolResult(value=list(list(type="image",source=list(type="base64",media_type="image/png",data=big)))),"ri"), mkt(ContentImageInline(type="image/png",data=big),"ci")), permissions=permissions_full(), context_policy=ContextPolicy(max_tool_result_bytes=50000L, offload_dir=dir))
r <- try_(a$run_sync("go")); q <- s$reqs(); for (m in q[[length(q)]]$json$messages) if (m$role=="user") for (cc in m$content) j(cc, 500); s$stop()
