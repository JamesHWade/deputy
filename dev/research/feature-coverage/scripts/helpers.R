suppressPackageStartupMessages(library(ellmer))
Sys.setenv(ANTHROPIC_API_KEY="x",OPENAI_API_KEY="x",GOOGLE_API_KEY="x",GEMINI_API_KEY="x")
suppressMessages(pkgload::load_all(".", quiet = TRUE))
ell <- function(x) getFromNamespace(x,"ellmer")
j <- function(x, n=1500) cat(substr(as.character(jsonlite::toJSON(x,auto_unbox=TRUE,null="null",force=TRUE)),1,n),"\n")
pchat <- function(agent) agent$.__enclos_env__$private$.chat
body_of <- function(chat, turns=list(UserTurn(list(ContentText("hi")))), type=NULL, stream=FALSE)
  ell("chat_request")(chat$get_provider(), chat$get_model_object(), stream=stream, turns=turns, tools=chat$get_tools(), type=type)$body$data
try_ <- function(e) tryCatch(withCallingHandlers(e, warning=function(w){cat("WARN:",substr(conditionMessage(w),1,300),"\n"); invokeRestart("muffleWarning")}, message=function(m){cat("MSG:",conditionMessage(m));invokeRestart("muffleMessage")}), error=function(e) {cat("ERROR:",class(e)[1],substr(conditionMessage(e),1,400),"\n"); invisible(NULL)})
h <- function(...) cat("\n=== ",...,"\n",sep="")
# scripted server: responses is a list; element = list(json=) or list(sse=list(events))
mock <- function(responses) {
  dir <- tempfile("mock"); dir.create(dir)
  port <- httpuv::randomPort()
  p <- callr::r_bg(function(responses, dir, port) {
    n <- 0L
    `%||%` <- function(a,b) if (is.null(a)) b else a
    s <- httpuv::startServer("127.0.0.1", port, list(call=function(req) {
      n <<- n + 1L
      raw <- req$rook.input$read()
      saveRDS(list(path=req$PATH_INFO, method=req$REQUEST_METHOD, headers=as.list(req$HEADERS), body=rawToChar(raw[raw!=as.raw(0)])), file.path(dir, sprintf("%03d.rds", n)))
      r <- responses[[min(n, length(responses))]]
      if (!is.null(r$sse)) {
        b <- paste0(vapply(r$sse, function(e) paste0("event: ", e$type %||% e$event_type, "\ndata: ", jsonlite::toJSON(e,auto_unbox=TRUE,null="null",force=TRUE), "\n\n"), ""), collapse="")
        list(status=200L, headers=list("Content-Type"="text/event-stream"), body=b)
      } else list(status=r$status %||% 200L, headers=list("Content-Type"="application/json"), body=as.character(jsonlite::toJSON(r$json,auto_unbox=TRUE,null="null",force=TRUE)))
    }))
    file.create(file.path(dir,"ready"))
    while (TRUE) httpuv::service(100)
  }, list(responses, dir, port))
  while(!file.exists(file.path(dir,"ready"))) { if(!p$is_alive()) stop(p$read_error()); Sys.sleep(.05) }
  list(url=paste0("http://127.0.0.1:",port), stop=function() p$kill(),
    reqs=function() lapply(list.files(dir,"rds$",full.names=TRUE), function(f){x<-readRDS(f); x$json <- tryCatch(jsonlite::fromJSON(x$body,simplifyVector=FALSE),error=function(e)NULL); x}))
}
# SSE builders
cl_sse <- function(content, stop_reason="end_turn", extra_delta=list(), usage=list(input_tokens=10,output_tokens=5), model="claude-opus-5-5") {
  ev <- list(list(type="message_start",message=list(id="m",type="message",role="assistant",model=model,content=list(),usage=usage)))
  for (i in seq_along(content)) {
    b <- content[[i]]; start <- b; ds <- list()
    if (b$type=="text") { start <- list(type="text",text=""); ds <- list(list(type="text_delta",text=b$text)); for (ct in b$citations) ds <- c(ds, list(list(type="citations_delta",citation=ct))) }
    if (b$type %in% c("tool_use","server_tool_use")) { start$input <- setNames(list(),character()); ds <- list(list(type="input_json_delta",partial_json=as.character(jsonlite::toJSON(b$input,auto_unbox=TRUE)))) }
    ev <- c(ev, list(list(type="content_block_start",index=i-1L,content_block=start)), lapply(ds,function(d) list(type="content_block_delta",index=i-1L,delta=d)), list(list(type="content_block_stop",index=i-1L)))
  }
  c(ev, list(list(type="message_delta",delta=c(list(stop_reason=stop_reason),extra_delta),usage=usage), list(type="message_stop")))
}
oa_resp <- function(output, status="completed", ...) c(list(id="r",object="response",status=status,model="gpt-6.2-sol",service_tier="default",usage=list(input_tokens=10,input_tokens_details=list(cached_tokens=0),output_tokens=5),output=output), list(...))
oa_msg <- function(text, ...) list(type="message",id="msg",role="assistant",status="completed",content=list(c(list(type="output_text",text=text),list(...))))
oa_sse <- function(output, ...) { r <- oa_resp(output, ...); d <- list(); for (o in output) if (identical(o$type,"message")) d <- c(d, list(list(type="response.output_text.delta",item_id="msg",delta=o$content[[1]]$text))); c(d, list(list(type="response.completed",response=r))) }
