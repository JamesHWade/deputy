source(file.path(Sys.getenv("RR"),"helpers.R"))
h("batch drops api_args (plain chat, Claude)"); s <- mock(list(list(json=list(id="batch_1",processing_status="in_progress",request_counts=list(processing=1,succeeded=0,errored=0,canceled=0,expired=0)))))
ch <- chat_anthropic(model="claude-opus-5-5",base_url=s$url,api_args=list(metadata=list(user_id="u"),inference_geo="us"),params=params(max_tokens=99)); x <- try_(batch_chat(ch,list("hi"),path=tempfile(fileext=".json"),wait=FALSE)); j(s$reqs()[[1]]$json); s$stop()
h("endings: pause_turn, refusal, schema_enforcement_failed, stop_details")
for (sr in c("pause_turn","refusal","schema_enforcement_failed","model_context_window_exceeded","server_timeout")) { s <- mock(list(list(sse=cl_sse(list(list(type="text",text="part")),sr,extra_delta=list(stop_details=list(category="cyber"),container=list(id="c1")))))); a <- Agent$new(chat=chat_anthropic(model="claude-opus-5-5",base_url=s$url)); r<-suppressWarnings(try_(a$run_sync("x"))); cat(sr,"->",r$stop_reason,class(r$ending)[1]," json kept:",paste(names(a$last_turn()@json),collapse=","),"\n"); s$stop() }
h("clone-form subagent keeps api_args; provider/model form loses them")
s <- mock(list(list(sse=cl_sse(list(list(type="text",text="child"))))))
l <- LeadAgent$new(chat=chat_anthropic(model="claude-opus-5-5",base_url=s$url,api_args=list(metadata=list(user_id="u"),inference_geo="us")), sub_agents=list(agent_definition(name="r1",description="d",prompt="p"))); r <- try_(l$parallel_delegate(c(r1="do"))); j(s$reqs()[[1]]$json[c("metadata","inference_geo","model")]); s$stop()
f <- grep("sub_agent.*chat|create.*chat|build.*chat", ls(asNamespace("deputy")), value=TRUE); print(f)
h("extras kept by a session: thinking signature, citations' encrypted_index in turn json"); 
h("server tool + container: deputy events for citations"); s <- mock(list(list(sse=cl_sse(list(list(type="text",text="abc",citations=list(list(type="char_location",cited_text="abc",document_index=0,document_title="D",start_char_index=0,end_char_index=3))))))))
a <- Agent$new(chat=chat_anthropic(model="claude-opus-5-5",base_url=s$url)); r <- a$run_sync("x"); cat(vapply(r$events,function(e)e$type,""),"\n"); for(e in r$events) if(e$type=="content") cat(class(e$content)[1],"\n"); s$stop()
