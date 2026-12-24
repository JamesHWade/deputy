source(file.path(Sys.getenv("RR"),"helpers.R"))
opts <- list(metadata=list(user_id="u"),inference_geo="us")
show <- function(s) for (x in s$reqs()) {cat(x$path,": "); j(x$json[intersect(names(x$json),c("metadata","inference_geo","model"))])}
for (m in c("inherit","claude-haiku-5-5")) { h("clone form, model=",m); s <- mock(list(list(sse=cl_sse(list(list(type="text",text="child"))))))
l <- LeadAgent$new(chat=chat_anthropic(model="claude-opus-5-5",base_url=s$url,api_args=opts), sub_agents=list(agent_definition(name="r1",description="d",prompt="p",model=m))); r <- try_(l$parallel_delegate(c(r1="do"))); show(s); s$stop() }
h("provider/model form: built chat's extra args"); l <- LeadAgent$new(chat=chat_anthropic(model="claude-opus-5-5",api_args=opts)); d <- agent_definition(name="r2",description="d",prompt="p",model="anthropic/claude-opus-5-5")
c2 <- lead_build_subagent_chat(l, l$.__enclos_env__$private, d, list()); j(body_of(c2)[c("metadata","inference_geo")])
h("agent set_model keeps extra args?"); a <- Agent$new(chat=chat_anthropic(model="claude-opus-5-5",api_args=opts,params=params(max_tokens=77))); a$set_model("claude-opus-5-6"); b <- body_of(pchat(a)); j(b[intersect(names(b),c("metadata","inference_geo","model","max_tokens"))])
h("token counting request includes api_args / uploads?"); 
