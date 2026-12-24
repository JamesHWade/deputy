source(file.path(Sys.getenv("RR"),"helpers.R"))
up <- function(id,mt) ContentUploaded(uri=id, mime_type=mt)
gsse <- function(steps, status="completed", ...) { ev <- list(list(event_type="interaction.created",interaction=list(id="i",status="in_progress",model="gemini-4-neon")))
 for(i in seq_along(steps)){ st<-steps[[i]]; ev <- c(ev, list(list(event_type="step.start",index=i-1L,step=st), list(event_type="step.stop",index=i-1L))) }
 c(ev, list(list(event_type="interaction.completed",interaction=c(list(id="i",status=status,model="gemini-4-neon",usage=list(total_input_tokens=10,total_output_tokens=5,total_thought_tokens=0,total_cached_tokens=0,total_tool_use_tokens=0,total_tokens=15)),list(...))))) }
gm <- function(url, ...) chat_google_gemini(model="gemini-4-neon", base_url=paste0(url,"/v1beta/"), ...)
txt <- function(t, ...) list(type="model_output",content=list(list(type="text",text=t,...)))
run1 <- function(steps, ..., tools=list()) { s <- mock(list(list(sse=gsse(steps,...)))); on.exit(s$stop()); a <- Agent$new(chat=gm(s$url), permissions=permissions_full(), tools=tools); r <- try_(a$run_sync("x")); if(!is.null(r)) cat("stop:",r$stop_reason," ending:",class(r$ending)[1]," fr:",format(a$last_turn()@finish_reason)," contents:",vapply(a$last_turn()@contents,function(z)class(z)[1],""),"\n"); invisible(a) }
h("inputs through agent$chat, session, replay"); s <- mock(list(list(sse=gsse(list(txt("ok"))))))
a <- Agent$new(chat=gm(s$url)); r <- try_(a$chat(up("u1","audio/mpeg"),up("u2","video/mp4"),up("u3","application/pdf"),up("u4","image/png"),ContentPDF(type="application/pdf",data="AAAA",filename="a.pdf"),"hi",echo="none")); q <- s$reqs(); cat(q[[1]]$path,"\n"); j(q[[1]]$json$input,900); s$stop()
png <- "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="
h("image output"); run1(list(list(type="model_output",content=list(list(type="image",data=png,mime_type="image/png")))))
h("audio output"); run1(list(list(type="model_output",content=list(list(type="audio",data="AAAA",mime_type="audio/wav")))))
h("requires_continuation"); run1(list(txt("part")), status="requires_continuation", continuation_token="ct")
h("incomplete"); run1(list(txt("part")), status="incomplete")
h("budget/failed"); run1(list(txt("part")), status="failed")
h("citations: url + file + place"); a <- run1(list(txt("abcdef",annotations=list(list(type="url_citation",url="https://e",title="T",start_index=0,end_index=2),list(type="file_citation",file_name="f",start_index=0,end_index=2),list(type="place_citation",name="p",start_index=0,end_index=2)))))
for (ty in c("code_execution_call","file_search_call","google_maps_call","computer_use_call")) { cat(ty,": "); run1(list(list(type=ty,id="1",arguments=list()),txt("t"))) }
h("safety 400"); s <- mock(list(list(status=400L,json=list(error=list(code="safety",message="blocked"))))); a <- Agent$new(chat=gm(s$url)); r <- try_(a$run_sync("x")); if(!is.null(r)) cat(r$stop_reason,"\n"); s$stop()
h("native tool result list"); mk <- function(v,n) tool(function() v, "d", name=n, annotations=tool_annotations(read_only_hint=TRUE))
s <- mock(list(list(sse=gsse(list(list(type="function_call",id="f1",name="ri",arguments=setNames(list(),character())),list(type="function_call",id="f2",name="ci",arguments=setNames(list(),character())))) ), list(sse=gsse(list(txt("ok"))))))
a <- Agent$new(chat=gm(s$url),tools=list(mk(ContentToolResult(value=list(list(type="image",data=png,mime_type="image/png"))),"ri"),mk(ContentImageInline(type="image/png",data=png),"ci")),permissions=permissions_full()); r <- try_(a$run_sync("x")); q<-s$reqs(); j(q[[length(q)]]$json$input,1200); s$stop()
h("api_args response_format audio/image"); a <- Agent$new(chat=gm("http://x",api_args=list(response_format=list(type="audio"),generation_config=list(media_resolution="low")))); j(body_of(pchat(a)))
