# Changelog

## deputy (development version)

- On macOS, a `run_r_code` or `run_bash` call that is stopped, for
  example at its time limit, no longer leaves headless Chrome or other
  programs it started running.

- deputy now requires R 4.2.0, because the current S7 release does, and
  ps 1.8.0.

- `RSession` no longer leaves headless Chrome running on macOS after it
  captures a preview of an interactive result. The preview’s browser now
  closes after each capture. `$close()`, a timeout or a reset now also
  stops browsers and other child processes that hide their environment.

- `fallback_chats` now get earlier reasoning only when the provider API,
  address and credentials match. Compaction leaves reasoning out of text
  excerpts, including those sent to `summary_fallback_chats`
  ([\#323](https://github.com/JamesHWade/deputy/issues/323)).

- With thinking summaries on, Claude no longer gets its earlier thinking
  in a request that goes without the agent’s tools, which newer models
  can refuse. This covers structured output (`type =`) and the last
  request of a run that reached its limit. The next request has that
  thinking again, but not the thinking from the reply made without tools
  ([\#321](https://github.com/JamesHWade/deputy/issues/321)).

- A hard stop (from a limit with `on_exceed = "stop"`, a hook, or
  `$interrupt()`) now stops and waits for a `LeadAgent`’s active
  subagents to settle before `Stop` and `SessionEnd` hooks run, includes
  their usage in the result, and leaves the lead ready for its next run
  ([\#380](https://github.com/JamesHWade/deputy/issues/380)).

- Parallel tool calls that share a provider ID (as
  `chat_google_vertex()` uses the tool name for every call) now keep
  distinct Deputy call IDs and records, fixing event ordering,
  `PostToolUse` hooks on large results, parallel
  [`delegation_tool()`](https://jameshwade.github.io/deputy/reference/delegation_tool.md)
  and `task_start` calls, shared subagent budgets, and durable approvals
  ([\#382](https://github.com/JamesHWade/deputy/issues/382)).

- A denied tool call now records a single `tool_start` and `tool_end`
  event instead of a second unmatched `tool_start`
  ([\#357](https://github.com/JamesHWade/deputy/issues/357)).

- `$load_session()` now records and checks the saving chat’s provider
  and account identity, stripping incompatible reasoning content and
  unusable upload references when a session saved after a fallback is
  loaded back onto another provider
  ([\#381](https://github.com/JamesHWade/deputy/issues/381)).

- `fallback_chats` now work when `max_cost_usd` is set and the primary
  provider refuses a request outright (HTTP 408/429/5xx before any
  output), counting that unbilled refusal as zero cost while keeping
  dropped connections with unknown cost fail-closed
  ([\#359](https://github.com/JamesHWade/deputy/issues/359)).

- `$initialize()` now resets the fallback chat position, and `LeadAgent`
  subagents with a bare model name fall back to the lead’s current model
  with a warning after the lead switches to another provider
  ([\#363](https://github.com/JamesHWade/deputy/issues/363)).

- Text-mode `$stream()` now takes the run’s final `response` and
  `text_complete` event from the assistant’s text contents rather than
  including streamed thinking text
  ([\#358](https://github.com/JamesHWade/deputy/issues/358)).

- [`shinychat::contents_shinychat()`](https://posit-dev.github.io/shinychat/r/reference/contents_shinychat.html)
  now omits `ContentRunInstruction` values and instruction-only user
  turns on an `Agent`, so Deputy’s internal instructions no longer
  appear as user messages in reopened chats
  ([\#365](https://github.com/JamesHWade/deputy/issues/365)).

- Structured output runs with `additional_properties = TRUE` now fail
  before the first request on OpenAI, Gemini, Vertex, Ollama,
  Cloudflare, and strict OpenAI-compatible providers, while leaving
  non-strict OpenAI-compatible servers working
  ([\#347](https://github.com/JamesHWade/deputy/issues/347)).

- Text returned inside a `ContentToolResult` (value or error) now uses
  the full `max_tool_result_bytes` limit (64 KiB by default) instead of
  being offloaded early around 11 KB
  ([\#360](https://github.com/JamesHWade/deputy/issues/360)).

- The CLI (`--save-session`) now saves the session before reporting
  failure when a task stops at a usage limit or other non-complete stop
  reason ([\#361](https://github.com/JamesHWade/deputy/issues/361)).

- [`skill_load()`](https://jameshwade.github.io/deputy/reference/skill_load.md)
  now handles frontmatter-only `SKILL.md` files (empty prompt) and
  unquoted numeric `version` fields in YAML (such as `version: 1.0`)
  ([\#356](https://github.com/JamesHWade/deputy/issues/356)).

- Security fix: text in braces is no longer run as R code when it is
  part of an error or warning. With file checkpointing on, a model could
  run code in your R session by putting it in the `path` of `write_file`
  or `edit_file`, even with `r_code = FALSE` and `bash = FALSE`. Errors
  from a `can_use_tool` callback that quote a tool’s arguments, and from
  providers, MCP servers and skill files, had the same problem. Update
  if you use any of these.

- `write_file` keeps the line endings a model sends on Windows. It used
  to turn each one into a Windows line ending, and damaged those that
  already were. Text is always saved as UTF-8.

- Security fix:
  [`tool_write_file()`](https://jameshwade.github.io/deputy/reference/tool_write_file.md)
  with `append = TRUE` no longer runs a `path` that starts with `|` as a
  shell command. This affected calls made directly or from a plain
  ellmer chat. An `Agent` was not affected.

- A run stopped after a round of tool calls keeps each result with its
  call when calls share an ID, as all calls of one tool do with
  `chat_google_vertex()`. Every call was given the last result.

- `LeadAgent$new()` without `system_prompt` keeps the system prompt of
  its Chat and adds the list of subagents to it, as `Agent$new()` keeps
  it. The Chat’s prompt was dropped without a warning. A lead with no
  prompt and no subagents no longer sends an empty system prompt
  ([\#376](https://github.com/JamesHWade/deputy/issues/376)).

- [`subagent_chat_history()`](https://jameshwade.github.io/deputy/reference/subagent_chat_history.md)
  compresses the subagent records it saves, so they take much less of
  the chat’s history. `max_bytes` still counts them before compression.
  Records saved earlier still open, and are compressed the next time
  their conversation is saved. An older version of deputy keeps
  compressed records but can’t show them
  ([\#303](https://github.com/JamesHWade/deputy/issues/303)).

- [`subagent_chat_history()`](https://jameshwade.github.io/deputy/reference/subagent_chat_history.md)
  now needs `chat`, the value returned by
  [`shinychat::chat_server()`](https://posit-dev.github.io/shinychat/r/reference/chat_app.html),
  and saves subagent records only in the history that chat keeps. Its
  `conversation_id` argument and the `on_save` and `on_restore`
  functions it returned without `chat` are gone: shinychat after 0.5.1
  no longer lets an app with its own chat loop attach history. To save
  subagent records from such an app, run its chat with
  [`chat_server()`](https://posit-dev.github.io/shinychat/r/reference/chat_app.html).
  [`subagent_chat_activity()`](https://jameshwade.github.io/deputy/reference/subagent_chat_activity.md)
  still works without `chat`
  ([\#303](https://github.com/JamesHWade/deputy/issues/303)).

- Sandboxed R and Python code in MCP Console can call tools you choose:
  `mcp_console_connection(agent, tools = "fetch_orders")`. The tool runs
  in your R session, with the agent’s permissions, hooks and limits, and
  its result becomes a variable in the sandbox. This needs a development
  build of MCP Console, because no release has the feature yet. See
  [`vignette("code-execution")`](https://jameshwade.github.io/deputy/articles/code-execution.md)
  ([\#187](https://github.com/JamesHWade/deputy/issues/187)).

- [`mcp_console_checkpoint()`](https://jameshwade.github.io/deputy/reference/mcp_console_checkpoint.md)
  saves chosen variables of a sandboxed MCP Console session, and
  [`mcp_console_restore()`](https://jameshwade.github.io/deputy/reference/mcp_console_checkpoint.md)
  puts them into a new session after a crash or restart, without running
  any code again. Turn it on with
  `mcp_console_connection(checkpoint_dir = , checkpoint_owner_id = )`.
  This needs a development build of MCP Console, as `tools` does
  ([\#188](https://github.com/JamesHWade/deputy/issues/188)).

- [`tools_on_request()`](https://jameshwade.github.io/deputy/reference/tools_on_request.md)
  keeps a long list of tools, such as an MCP server’s, out of every
  model request. The model gets `search_tools` and `call_tool`, and
  looks a tool up when it needs one. Deputy checks the arguments and
  treats the call as the tool it names, so permissions, hooks, limits,
  tool cards and events see the real tool. See
  [`vignette("tools")`](https://jameshwade.github.io/deputy/articles/tools.md)
  ([\#327](https://github.com/JamesHWade/deputy/issues/327)).

- A stream that shows its subagents’ tool calls reads the subagents’
  turns about five times faster: a turn is rewritten only when it holds
  an error that needs it. The turns are read at each step of the stream,
  so with several long-running subagents this held the R process for
  seconds in all.

- A run stopped while its subagents work, with their tool calls shown in
  the lead’s stream, ends that stream without an error. The stream’s
  last step then gives coro’s end marker instead of a promise, and the
  reply failed with “Don’t know how to convert object of class name into
  a promise”.

- Subagent tool cards send a title that has no markup as plain text
  instead of wrapping it in a `<span>`. shinychat after 0.5.1 also shows
  a card’s title as text, for each call in a group, where the wrapper
  would have appeared as raw HTML.

- The subagent panel and the example apps that run their own chat loop
  pass `history = FALSE` to
  [`shinychat::chat_ui()`](https://posit-dev.github.io/shinychat/r/reference/chat_ui.html).
  shinychat after 0.5.1 otherwise keeps the message box locked in an app
  without
  [`chat_server()`](https://posit-dev.github.io/shinychat/r/reference/chat_app.html).
  If you wrote such an app from the “Trusted mini-agents” article, add
  `history = FALSE` too.

- `deputy_read_tool_result` now reads the results a subagent’s report
  cites. A subagent keeps its offloaded results under its own session,
  so its caller’s reader could not find them, and the caller had to ask
  the subagent again to copy them out. The caller’s reader now also
  looks in the stores of the subagents that caller ran itself, routed by
  Deputy’s delegation records and never by the reference, so it reads no
  other session’s results. The reader also takes a reference without its
  `?text_sha256=` query, which models often drop when they copy one; it
  still checks the stored text against its manifest, and answers with
  the full reference.

- A retained delegation history keeps another package’s text content,
  such as commons 0.2.1’s projected text, as the ellmer text it extends.
  Its replay refused the class, so inspecting a subagent run that used
  commons failed with “Unsupported inspection content class”.

- `Agent` can upload files to its provider and manage them, with the new
  `$file_upload()`, `$file_list()`, `$file_get()` and `$file_delete()`.
  `$run()`, `$run_sync()` and `$run_async()` accept a list as `task`, so
  one message can hold a file and a question. “Files and images” in
  [`vignette("conversations")`](https://jameshwade.github.io/deputy/articles/conversations.md)
  says how long uploads last and what each provider reads
  ([\#337](https://github.com/JamesHWade/deputy/issues/337)).

- Files attached to a conversation are no longer lost without a word
  ([\#337](https://github.com/JamesHWade/deputy/issues/337)). After
  compaction the model gets a list of the files it can no longer open.
  [`fork_agent()`](https://jameshwade.github.io/deputy/reference/fork_agent.md)
  keeps an uploaded file of its owner’s conversation when the new agent
  uses the same provider, address and credentials. A fallback Chat or
  `$set_chat()` on another account gets a note that names the file,
  where the request used to fail, and the `"fallback"` event has
  `files_left_out`. An uploaded file now counts by its size when Deputy
  estimates the context; it counted as 15 tokens, so a conversation
  about a large file might never compact. Compaction also gets past an
  uploaded file that has expired.

- `Agent$snapshot_session()` returns the conversation as a value in
  memory, and `Agent$restore_session()` puts it back. They hold and
  check the same things as `$save_session()` and `$load_session()`,
  without a file. A host that answers several conversations with one
  agent can now keep one snapshot per conversation and restore it before
  each run. `$save_session()` and `$load_session()` now use them and
  work as before.

- ellmer’s `parallel_chat()` and `batch_chat()` functions, including the
  `_text()`, `_structured()` and `_completed()` ones, now give an error
  when you pass them an agent. They used to run outside it: a tool the
  agent’s permissions deny ran anyway, no hook was called, and no usage
  was counted. Use one agent per prompt with `$run_async()`, or
  `$parallel_delegate()` on a `LeadAgent`. If you don’t need the agent’s
  permissions, pass a separate ellmer Chat
  ([\#335](https://github.com/JamesHWade/deputy/issues/335)).

- An agent’s tools no longer run for a model the agent isn’t talking to,
  for example when you give `agent$get_tools()` to another Chat, or pass
  the Chat you made the agent from to `parallel_chat()`. That model is
  told the call was refused. Calling a tool from your own code still
  works ([\#335](https://github.com/JamesHWade/deputy/issues/335)).

- `Agent$compaction_summary()` returns the summary of the turns that
  compaction removed from the model’s context, or `NULL` if there is
  none.

- The usage summary Deputy caches on a Chat no longer crashes R. The
  cache kept the Chat’s turns in a list attribute of the Chat, and a
  tool error raised in a promise chain under Shiny keeps calls that can
  hold the Chat. R’s cycle check before an assignment then walked from
  the turns to the error, to the Chat and back to the turns until the C
  stack overflowed (“segfault from C stack overflow”). The cache now
  lives in an environment.

- `Agent$stream_async()` and `Agent$stream()` with `stream = "content"`
  now give a stopped run’s tool results that the stream had not given
  yet. A stop that came after a call’s result had left ellmer, but
  before the stream passed it on, dropped it from the stream although
  the conversation kept it, so a host that shows tool cards showed the
  call with no result. After the stop the stream yields the result kept
  for each call whose request it showed and gave no result for, once,
  including the “Not finished” result of a call that never returned, as
  the same object the conversation keeps, and asks the model nothing
  more. Text streams are unchanged.

- A run stopped while its model request was streaming (by
  `$interrupt()`, a caller’s cancelled controller, or its lead at the
  end of a wrap-up) now closes that request’s stream as it stops. ellmer
  then ends the request at once: its connection, its partial turn and
  its trace spans (the `chat` span marked interrupted). They used to end
  only when R collected the stream, which could be after the lead had
  answered, so a trace reader that keeps a conversation’s latest model
  span (such as
  [`commons::trajectory_read()`](https://posit-dev.github.io/commons/r/reference/trajectory_read.html))
  showed a stopped specialist’s request in place of the lead’s answer.

- `Agent$request_wrap_up()` asks a running run to stop working and
  answer with what it has. Tool calls already running finish, calls not
  yet started and calls held by a `PreToolUse` or `PermissionRequest`
  hook are refused with the reason, and the model gets one more request
  to answer. Subagents and background tasks working for the run wrap up
  first, and the run ends with `stop_reason = "wrap_up_requested"`. It
  wins over request, tool-call and time limits whatever `on_exceed`
  says; token and cost limits stay hard. `$interrupt()` still stops at
  once with no answer.

- The answer request a limit or a wrap-up leaves
  (`on_exceed = "wrap_up"`) answers each of the model’s last calls once.
  When some of those calls had results, they were sent twice: first as
  ellmer’s “Chat ended before the tool could be invoked”, then with the
  real result or refusal. The model could read calls that ran as never
  run, and the conversation kept the duplicates for later runs.

- [`ContentRunInstruction()`](https://jameshwade.github.io/deputy/reference/ContentRunInstruction.md),
  a subclass of
  [`ellmer::ContentText`](https://ellmer.tidyverse.org/reference/Content.html)
  with a `kind`, is what Deputy now sends for the user messages it
  writes itself: the wrap-up instruction (`"wrap_up"`), the background
  tasks it carries (`"background_tasks"`), a Stop hook’s message
  (`"stop_hook"`) and structured-output extraction and corrections.
  Providers send the same text as before, and recorded and saved
  conversations keep the class, so a host can tell these messages from a
  person’s without matching their words.

- A subagent’s tool card for a call that never returned to it (“Not
  completed: …”, “Not shown: …”) is now an error result with
  `extra$deputy_interrupted = TRUE`, so a host can show it as
  interrupted rather than failed; the “Not shown” cards used to be plain
  values that read as successes. The mark is not a display field, which
  shinychat would warn about. A host’s own `extra$display$interrupted`
  flag now survives subagent inspection (saved tool displays carrying it
  are version 3). Calls a run refuses without running them (while it
  wraps up, at a time or budget limit, or once it was stopped or had
  ended) get the same mark, as they stream, in the turns the run keeps,
  and on their subagent cards, so they no longer read as failed tools.

- The answer request after `Agent$request_wrap_up()` or a limit with
  `on_exceed = "wrap_up"` gives the model, in place, the full text of
  the run’s tool results a `ContextPolicy` kept outside the conversation
  and the model had not read, including a subagent’s answer cut short in
  its outcome. It used to see only their previews, with no tool to read
  the rest. The latest come first, up to four times
  `max_tool_result_bytes` (at least 64 KiB) and within the policy’s
  `max_tokens`, and the model is told which were shortened. The full
  texts stay in the conversation afterwards.

- A run that wraps up now waits at most a minute for the tool calls
  already running, as it does for background tasks;
  `options(deputy.wrap_up_grace = )` sets both, in seconds. A call still
  running after that is reported to the model as not finished (marked
  `deputy_interrupted`), and its late result is dropped. Every wait is
  measured from the wrap-up request, and subagents wait at the same time
  as their lead: when the grace period ends, the lead stops each
  subagent that has not started its answer request (it makes none) and
  gives one already answering one more grace period, so its subagents
  are back within one grace period, or two, before it makes its own
  answer request. Only asynchronous tools can be left behind. A subagent
  stopped before it answered, or part way through its answer, no longer
  hands its lead nothing: `AgentResult` gains `gathered`, what the run
  had gathered (its notes, then its finished tool results, the latest
  first, labelled with tool and arguments, offloaded results as text),
  within the wrap-up results bound, and a delegation outcome gives it as
  its `answer` with `runtime$handed_back = TRUE`. A run stopped while
  its calls ran now keeps the results that had come, answering the rest
  as not finished, so a subagent’s finished calls show as finished on
  its cards and are not sent again as never run.

- [`UsageLimits()`](https://jameshwade.github.io/deputy/reference/UsageLimits.md)
  gains `max_seconds`, a time limit for one run, checked before each
  model request and tool call and ending the run with `"time_limit"`.
  With `on_exceed = "wrap_up"` running tools finish and the model gets
  one more request to answer. A subagent gets what is left of its lead’s
  time; time waiting on hooks and people counts.

- [`UsageLimits()`](https://jameshwade.github.io/deputy/reference/UsageLimits.md)
  now defaults to `on_exceed = "wrap_up"`. A run that reaches its
  request, tool-call or time limit makes one more request, so the model
  answers from the work it has done; it used to end with no answer.
  `stop_reason` is still the limit’s, `ending$wrapped_up` is `TRUE`, and
  the run records a `"limit_wrap_up"` event. A run limited to 5 requests
  can therefore make 6. Set `on_exceed = "stop"` for a hard stop; token
  and cost limits still stop hard. A lead keeps a request back for its
  own answer when it delegates, and a background task sets aside one
  more request. A graph’s `on_exceed = "stop"` applies to its routes
  ([\#332](https://github.com/JamesHWade/deputy/issues/332)).

- A model that repeats a tool call and keeps getting the same result is
  now told so in the third and fourth results, and the run ends with
  `"tool_loop"` at the fifth; it used to end at the third without a word
  to the model. Identical calls in one response count once. A tool that
  polls can opt out with
  `ellmer::tool_annotations(polling_hint = TRUE)`, as Deputy’s
  `task_status` does
  ([\#332](https://github.com/JamesHWade/deputy/issues/332)).

- With `UsageLimits(on_exceed = "wrap_up")` a run stopped for repeating
  the same tool call (`"tool_loop"`) now gets the answer request as
  well; it used to end with no answer. Background tasks are asked to
  wrap up and waited for, up to a minute, where they were cancelled.

- `PreToolUse` and `PermissionRequest` hook contexts gain
  `on_wrap_up(callback)`, so a hook that is asking a person can take its
  question down when the run wraps up.

- `Agent$extend_agent()` raises the limits of a retained agent’s running
  task within its owner’s remaining room. A task can now start with a
  small allowance and be given more on request, where every possible
  extension had to be reserved when it started, which left nothing for a
  second agent started beside it.

- `Agent$stream()` and `Agent$stream_async()` stop the run, and the
  specialists and tools below it, when the `controller` they were given
  is cancelled. Until now a cancelled controller only ended the lead’s
  own model stream: ellmer does not read it while it waits for tool
  results, and a specialist runs under a controller of its own, so a
  Stop pressed in shinychat while a specialist worked let the specialist
  run to its end. The cancellation is noticed within a quarter of a
  second and recorded as a stop by the caller. Calls already in flight
  still finish.

- `tools_commons(commons)` wraps the public `$search()` and `$measure()`
  methods of a model-free
  [`commons::commons()`](https://posit-dev.github.io/commons/r/reference/commons.html)
  object (**commons** \>= 0.2.0) as `commons_search` and
  `commons_measure` without exposing arbitrary SQL or R execution or
  mutating tool metadata. Construct the bundle once and share it across
  a lead agent and specialists under
  `TrustedResults(measure = tools$commons_measure)`. Public Commons
  methods return R values rather than native
  [`commons::agent()`](https://posit-dev.github.io/commons/r/reference/agent.html)
  query evidence (`commons_tag`, SQL, bindings), so Deputy records
  bounded displays and receipts without fabricating query metadata while
  preserving existing saved records. The `commons-subagents` example now
  uses the released Commons 0.2.0 API and exercises unsupported
  questions and saved receipt links
  ([\#270](https://github.com/JamesHWade/deputy/issues/270)).

- [`mcp_console_connection()`](https://jameshwade.github.io/deputy/reference/mcp_console_connection.md)
  now targets
  [posit-dev/mcp-console](https://github.com/posit-dev/mcp-console)
  0.4.0, accepting its `session` and `note` fields,
  `sandbox.profile=workspace|read_only` overrides, `--no-project-config`
  isolation, resolver-sandbox dependency controls, and updated recording
  paths;
  [`mcp_console_control()`](https://jameshwade.github.io/deputy/reference/mcp_console_control.md)
  accepts an optional `session` argument. The superseded `mcp-repl`
  functions (`mcp_repl_connection()`, `mcp_repl_control()`, and
  `tools_mcp_repl()`) have been removed
  ([\#267](https://github.com/JamesHWade/deputy/issues/267)).

- Deputy now requires `ellmer` (\>= 0.5.2). Examples and documentation
  have been refreshed for current Anthropic (`claude-sonnet-5-5`,
  `claude-opus-5-5`), OpenAI (`gpt-6.2-sol`), and Google Gemini
  (`gemini-4-neon`) models, and the CLI’s OpenAI default is now
  `gpt-6.2-sol`. Cost limits (`max_cost_usd` / `--max-cost`) still stop
  with `"cost_unavailable"` when a model is not in ellmer’s local price
  table; run
  [`ellmer::models_update_prices()`](https://ellmer.tidyverse.org/reference/models_update_prices.html)
  to refresh prices for models newer than ellmer’s bundled table
  ([\#228](https://github.com/JamesHWade/deputy/issues/228)).

- Web searches and page fetches that the provider runs now count toward
  `max_tool_calls` and `usage$tool_calls`, and each is recorded as a
  `"provider_tool_call"` event with its query or URL. A run that stayed
  under its limit before can now end with `"tool_call_limit"`; raise the
  limit, or cap the searches with
  `ellmer::claude_tool_web_search(max_uses = )`. The agent sees these
  calls only after they ran, so hooks can’t stop them
  ([\#326](https://github.com/JamesHWade/deputy/issues/326)).

- `Agent` now checks what a provider’s tool is, not just its name, and
  accepts only web search and web fetch. Code execution named
  `"web_search"` is an error, and so are newer Claude search and fetch
  tools that the provider’s code can call, unless `allowed_callers` is
  `list("direct")`. A Chat that carries its own provider tools in
  `api_args` or
  [`ellmer::params()`](https://ellmer.tidyverse.org/reference/params.html)
  (`tools`, `mcp_servers`, `container` and similar fields) is also an
  error, wherever an agent takes a Chat; use `tools = tools_web(chat)`
  for the provider’s web search instead
  ([\#326](https://github.com/JamesHWade/deputy/issues/326)).

- Deputy temporarily uses development httr2 and its curl dependency so
  `Agent$stream_async()` and `Agent$chat_async()` can keep the R event
  loop responsive while waiting for a delayed response body. Waiting for
  response headers can still block
  ([\#200](https://github.com/JamesHWade/deputy/issues/200)).

- `Agent` no longer compacts between a tool call and the request that
  carries its result unless the estimated context has passed the new
  `ContextPolicy(max_tokens_in_run =)`, which defaults to 1.25 times
  `max_tokens`. Below it, compaction waits for the start of the next
  run, so a run keeps the turns the model was working from and the
  provider’s prompt cache. Compaction at the start of a run is
  unchanged.

- `AgentResult` has new `finish_reason` and `cut_off` properties, and
  `DelegationOutcome` runtime fields `finish_reason` and `cut_off`, so a
  caller or a lead agent can tell an answer the provider cut short (the
  output token limit, the context window or a content filter) from a
  finished one. `stop_reason` stays `"complete"` for these runs. The
  run’s trace span now has `deputy.finish_reason` and `deputy.cut_off`
  attributes; its status is unchanged.

- The `deputy_read_tool_result` tool now says what to do when a
  reference matches no saved tool result, and signals a
  `deputy_tool_result_not_found` error, instead of reporting a missing
  manifest.

- `RSession` can store interactive htmlwidgets and rich tables as
  host-owned HTML artifacts. Tool results retain the artifact reference,
  text summary and any static preview. `$artifact_frame()` verifies and
  reopens the document in a sandboxed iframe for the same owner, Agent
  and session
  ([\#144](https://github.com/JamesHWade/deputy/issues/144)).

- `RSession$checkpoint()` saves selected R data to a host-owned
  directory. `$restore_checkpoint()` verifies the artifact and imports
  its bindings into a fresh worker for the same owner, Agent and
  conversation. Recovery runs no historical code and repeats no tool
  calls ([\#263](https://github.com/JamesHWade/deputy/issues/263)).

- `RSession` retries transient mailbox metadata, open, and read failures
  during an active call. Host deadline results include the last I/O
  error; malformed or oversized requests are not retried
  ([\#261](https://github.com/JamesHWade/deputy/issues/261)).

- Context size estimates count a tool result that hasn’t been sent to
  the model yet with ellmer 0.5.1 and later. ellmer’s own count leaves
  such a result out, so automatic compaction could start later than
  configured.

- New
  [`background_tools()`](https://jameshwade.github.io/deputy/reference/background_tools.md)
  lets an agent’s model run retained agents in the background. It
  returns five tools: `task_start` starts a task and returns a task ID
  at once, so the model can keep working; `task_wait` returns the
  outcomes of whichever tasks have finished, without a model request
  while it waits; `task_follow_up` sends the same agent another task in
  the same conversation; `task_cancel` asks a task to stop; and
  `task_status` reports progress. Each task’s `usage_limits` are set
  aside from the run while it is pending, so the lead and its tasks
  together stay within the run’s request and tool-call limits. Tasks end
  with the run that started them. `Agent$background_tasks()` lists a
  run’s tasks, and `$inspect_subagents()` and `$observe_subagents()`
  show their conversations and activity. Not available to an agent with
  a delegation graph or a
  [`TrustedResults()`](https://jameshwade.github.io/deputy/reference/TrustedResults.md)
  policy. See
  [`vignette("background-tasks")`](https://jameshwade.github.io/deputy/articles/background-tasks.md)
  and the `background-tasks` example.

- A lead whose model answers while its background tasks are running no
  longer loses their results. The run waits for the tasks, gives the
  model every result it has not read in one message, and lets it go on;
  the result’s `response` is its last answer. Tasks the model cancelled
  with `task_cancel` are not waited for. Such a run takes longer and
  makes at least one more request, within its limits. At a request or
  time limit the tasks are asked to wrap up, and the run’s last request
  has their results. `$interrupt()`, errors, and token and cost limits
  still cancel the tasks. A new `"background_wait"` event, and a
  `Notification` hook with that code, say which tasks a run is waiting
  for ([\#331](https://github.com/JamesHWade/deputy/issues/331)).

- `Agent$add_note()` adds a note to a turn of the conversation: content
  such as a label saying whether an answer’s citations were found in its
  sources. Notes are part of the conversation `$get_turns()` returns,
  after their turn’s other contents, so shinychat’s history saves and
  restores them, but they are never sent to the model or counted in its
  context. Give the Agent a `notes` function that recognizes your notes
  (`Agent$new(notes = )`, also on `LeadAgent`): `$set_turns()` and
  `$add_turn()` use it to keep the notes in the turns you give them,
  such as a restored conversation, out of the model’s context. A note
  can go on a turn that compaction removed from the context. Saved
  sessions keep notes, and moving to another Chat keeps each on its
  turn.

- `Agent$clear_tool_results()` deletes the tool results an agent, and
  the agents it retains, saved outside the model context, for example
  when a conversation ends. Nothing deleted them before, and
  [`ContextPolicy()`](https://jameshwade.github.io/deputy/reference/ContextPolicy.md)’s
  default `offload_dir` is the user cache, so they stayed on disk.

- A
  [`ContextPolicy()`](https://jameshwade.github.io/deputy/reference/ContextPolicy.md)
  with `max_tool_result_bytes = NULL` and both image limits `NULL`
  writes nothing to disk. A subagent answer longer than 8 KiB used to be
  saved there regardless; it now reaches the lead cut at 8 KiB, without
  a reference to the rest.

- The model now sees images and PDFs that a tool returns directly, as an
  ellmer content object or a list of them. Above 64 KiB it used to get
  only a text reference.
  [`ContextPolicy()`](https://jameshwade.github.io/deputy/reference/ContextPolicy.md)’s
  image limits, 2 MiB and 4 images for each result, now apply however a
  tool returns its images, and PDFs and other files count toward the 2
  MiB. Over a limit, a note tells the model what was left out. A PDF
  inside an
  [`ellmer::ContentToolResult()`](https://ellmer.tidyverse.org/reference/Content.html)
  had no limit before: raise `max_tool_result_image_bytes` if your tools
  return larger ones
  ([\#329](https://github.com/JamesHWade/deputy/issues/329)).

- `Agent$resolve_tool_result()` returns content objects as the tool
  returned them, not inside a list with `kind` and `content`
  ([\#329](https://github.com/JamesHWade/deputy/issues/329)).

- `Agent$continue_agent()` and `$continue_agent_async()` gain `queue`: a
  task sent to a retained agent that is busy waits for the tasks already
  sent instead of failing with “The conversation is busy”. Waiting tasks
  are sent in order, each checked as if it were sent then.
  [`delegation_tool()`](https://jameshwade.github.io/deputy/reference/delegation_tool.md)
  queues, so a model that asks one specialist for two things in one
  response gets both answers, one after the other; it used to get an
  error for the second. Routes between the agents of a
  `retain_agent_graph()` still refuse a busy agent.

- `Agent$initialize()` starts a new configuration on success and clears
  the loaded-skill registry. The supplied Chat’s existing prompt and
  tools are ordinary configuration, with `system_prompt` replacing its
  prompt when supplied; load needed skills after initialization. A
  failed reinitialization restores the existing Agent, Chat, prompt,
  tools and conversation
  ([\#256](https://github.com/JamesHWade/deputy/issues/256)).

- [`skills_on_request()`](https://jameshwade.github.io/deputy/reference/skills_on_request.md)
  lets the model load a skill when a task needs it. Register the tools
  it returns: each request then carries only the skills’ names and
  descriptions, and the model calls `load_skill` to get one skill’s
  text. The system prompt and the tools stay the same when it does, so
  the prompt cache and the model’s earlier reasoning keep working. It
  also works for subagents and in read-only mode. `agent$load_skill()`
  still puts a skill’s text in the system prompt, for skills that apply
  to every task
  ([\#328](https://github.com/JamesHWade/deputy/issues/328)).

- An agent without a system prompt no longer sends an empty one after
  `$set_turns()`, which shinychat calls when it reopens a conversation
  ([\#355](https://github.com/JamesHWade/deputy/issues/355)).

- The `additional_context` of a `PreToolUse` or `PostToolUse` hook now
  goes to the model as a message after the tool results. It used to be
  added to the system prompt. Current Claude and GPT models tie their
  reasoning to the system prompt, so changing it during a task could
  fail the request or lose the reasoning, and it always lost the prompt
  cache. The message is a
  [`ContentRunInstruction()`](https://jameshwade.github.io/deputy/reference/ContentRunInstruction.md)
  of kind `"hook_context"`. The same text is sent once, and again if
  compaction removed it. Text from a hook that stopped the run goes with
  the next message, also after `$save_session()` and `$load_session()`.
  Sessions saved by this version don’t load in earlier ones
  ([\#319](https://github.com/JamesHWade/deputy/issues/319)).

- An agent with tools now has the `deputy_read_tool_result` tool from
  the start, and `$get_tools()` lists it last. It used to appear after
  the first large tool result, which changed the tools in the middle of
  a task and could fail the request or lose the model’s reasoning. It
  costs about 200 tokens per request. Agents without tools don’t have
  it, nor do agents whose
  [`ContextPolicy()`](https://jameshwade.github.io/deputy/reference/ContextPolicy.md)
  sets `max_tool_result_bytes`, `max_tool_result_image_bytes` and
  `max_tool_result_images` to `NULL`. You can pass one agent’s
  `$get_tools()` to another, which gets a reader for its own results
  ([\#319](https://github.com/JamesHWade/deputy/issues/319)).

- A run that wraps up, with `on_exceed = "wrap_up"` or
  `$request_wrap_up()`, asks for its answer without taking the model’s
  tools away. Taking them away could fail the request, and lost the
  model’s reasoning and the prompt cache. A tool call the model still
  makes is refused and it is asked once more; if it asks again, it gets
  a last request without tools. So a run can now make up to three
  requests more than `max_requests`, though one is usual. A provider’s
  own tools, such as web search, may run in those requests. Large tool
  results given in full for the answer now stay in the conversation;
  those of earlier rounds come at its end, as `ContentRunInstruction`
  messages of the new kind `"full_results"`
  ([\#319](https://github.com/JamesHWade/deputy/issues/319)).

- Compaction no longer changes the system prompt. The summary now comes
  in a user message, together with the user’s latest message from the
  removed turns, word for word and with its images and files. The most
  recent turns follow. A long run can now compact between any two rounds
  of tool calls and as often as it needs to; before, everything after
  the user’s message stayed until the provider rejected the prompt.
  `$compact(keep_last = )` can keep more turns than you ask for, so a
  tool call stays with its result. For Claude, compaction takes the
  thinking out of the turns the model still sees; `$get_turns()` keeps
  it. `$set_system_prompt()` doesn’t affect the summary and has no
  `keep_summary` argument. Saved sessions still load
  ([\#320](https://github.com/JamesHWade/deputy/issues/320)).

- [`ContextPolicy()`](https://jameshwade.github.io/deputy/reference/ContextPolicy.md)
  compacts later and keeps less. `max_tokens` is now 75,000, up from
  32,000, and `compact_to` is 0.2, down from 0.5. With a small local
  model, set `max_tokens` lower. The summary request now goes on with
  the conversation, so the provider can read most of it from its prompt
  cache. Deputy asks once more, with the turns as text, when the reply
  is a tool call, empty or cut off, and no longer accepts such a reply
  as the summary. It also no longer spends a run’s last request on a
  summary ([\#320](https://github.com/JamesHWade/deputy/issues/320)).

- [`subagent_activity_info()`](https://jameshwade.github.io/deputy/reference/subagent_activity_info.md)
  says which subagent call a tool card shown by
  [`subagent_chat_activity()`](https://jameshwade.github.io/deputy/reference/subagent_chat_activity.md)
  is, including `root_tool_call_id`, the lead’s tool call that delegated
  the work.
  [`tool_result_reference()`](https://jameshwade.github.io/deputy/reference/tool_result_reference.md)
  finds a tool result that a `ContextPolicy` saved outside the model
  context, whether it held a value, an error or a list of content
  objects, and the new `Agent$restore_tool_result()` puts back what the
  tool returned. With them, code that checks an answer against its
  tools’ results needn’t depend on how either is marked or stored.

- `Agent$get_turns()` gains `activity` and `notes`, which leave out the
  subagent tool calls shown in the conversation and the notes added with
  `$add_note()`. Code that checks an answer against the tool results the
  model was given can read the conversation without them.

- A subagent’s runs, and the tasks a retained agent is sent with
  `$continue_agent()`, are traced under the conversation of the run that
  delegated them (`gen_ai.conversation.id`), so a trace reader files
  them with the conversation the user sees. They used to carry the
  subagent’s own session ID. A `conversation_id` the host sets on the
  retained agent itself still wins.

- A run is traced under the host’s conversation. When the host sets
  `Agent$conversation_id` (shinychat’s
  [`chat_server()`](https://posit-dev.github.io/shinychat/r/reference/chat_app.html)
  does before each reply), the `deputy.run` span and the run’s model
  spans carry it as `gen_ai.conversation.id`, so a trace reader files
  the run with the conversation the user sees. Before, they carried the
  Agent’s session ID, which every conversation answered by the same
  Agent shares, so a reader that keeps one trajectory per ID merged
  them. Without a host ID the session ID is used, as before;
  `deputy.run` now also carries it as `deputy.session.id`. A run keeps
  the ID it started with, even if the host clears it mid-run and a
  fallback provider takes over. Compaction summary requests, in a run or
  from `$compact()`, stay under the session ID, and a clone (`$clone()`)
  starts without the host’s ID.

- `Agent$set_system_prompt()` keeps the prompts of skills loaded with
  `$load_skill()`. It used to replace them along with the rest of the
  prompt, while `$skills()` still listed the skills as loaded. A skill
  prompt that the new value already contains is not added twice. A skill
  that is loaded again moves to the end, so `$skills()` lists skills in
  the order they were last loaded.

- `LeadAgent$set_system_prompt()` keeps the generated subagent routing
  section when replacing the base prompt. Loaded skill prompts follow
  `Agent$set_system_prompt()` behavior
  ([\#256](https://github.com/JamesHWade/deputy/issues/256)).

- The tool descriptions, instructions and refusals Deputy sends to a
  model are plainer and say more of what it needs. A lead is told when
  delegating is worth it, that a subagent sees only its own instructions
  and its task, and that several tasks can run at the same time. A
  refused call says that it did not run, why, and what to do instead
  when there is something. `PermissionResultDeny` reasons changed too,
  so update code that matches their text
  ([\#333](https://github.com/JamesHWade/deputy/issues/333)).

- Several tasks that a lead’s model sends in one turn now share what is
  left of the lead’s limits. Before, the first task got all of it unless
  its definition set `max_requests`, and the others came back empty with
  `"request_limit"`. The same goes for
  [`delegation_tool()`](https://jameshwade.github.io/deputy/reference/delegation_tool.md)
  and graph routes. Background tasks started in the same turn keep room
  for their own limits, and the rest goes to the tasks the lead waits
  for ([\#364](https://github.com/JamesHWade/deputy/issues/364)).

- Finish pending approvals and queued jobs before you upgrade. A saved
  approval or job only resumes with the tools it was saved with, and the
  definitions of most of Deputy’s tools changed: `delegate_to_agent`,
  [`delegation_tool()`](https://jameshwade.github.io/deputy/reference/delegation_tool.md),
  `ask_user`, `deputy_read_tool_result` and the built-in file and code
  tools ([\#330](https://github.com/JamesHWade/deputy/issues/330),
  [\#333](https://github.com/JamesHWade/deputy/issues/333)). A queued
  job also fails unless its agents are built with `on_exceed = "stop"`
  ([\#332](https://github.com/JamesHWade/deputy/issues/332)).

- [`subagent_chat_activity()`](https://jameshwade.github.io/deputy/reference/subagent_chat_activity.md)
  works in apps that run the lead’s replies themselves instead of
  through
  [`shinychat::chat_server()`](https://posit-dev.github.io/shinychat/r/reference/chat_app.html).
  Leave out `chat`: subagent tool calls then appear in the lead’s
  `$stream_async()` stream that the app appends to its chat
  ([\#252](https://github.com/JamesHWade/deputy/issues/252)).

- `Agent$set_turns(list())` sets `conversation_id` back to `NULL`, since
  an emptied conversation is a new one. shinychat’s “new chat” does
  this, so an app with its own loop no longer shows, or saves new
  subagents under, the conversation it just left.

- [`DelegationPolicy()`](https://jameshwade.github.io/deputy/reference/DelegationPolicy.md)
  gains `chat`, a function that builds each subagent’s chat, so a host
  can choose a subagent’s provider, credentials and request parameters,
  for example a lower reasoning effort than the lead’s on its own
  gateway client. It builds `$parallel_delegate()` responders’ chats too
  ([\#237](https://github.com/JamesHWade/deputy/issues/237)).

- A subagent whose `model` is a `"provider/model"` on the lead’s
  provider now keeps the lead’s endpoint, credentials and headers. It
  also keeps account settings such as data residency, user identifiers
  and service tier. Before, it went to the provider’s public address
  with none of them. A `"provider/model"` on another provider is now an
  error when the lead’s chat uses a gateway, a cloud account, a regional
  or local endpoint, or a data residency setting. Build that chat with
  `DelegationPolicy(chat = )` instead. Other settings a subagent runs
  without are named in a warning, once, and in
  `$get_subagent_contexts()`
  ([\#336](https://github.com/JamesHWade/deputy/issues/336)).

- `fallback_chats` on another provider no longer get the first
  provider’s web tools and reasoning, which could make the provider
  refuse the request. A plain web search or fetch tool is replaced by
  the new provider’s own. A tool with settings such as
  `allowed_domains`, or with no match, is left out. A warning and the
  `"fallback"` event’s `tools_left_out` name it
  ([\#323](https://github.com/JamesHWade/deputy/issues/323)).

- [`agent_definition()`](https://jameshwade.github.io/deputy/reference/agent_definition.md)
  gains `params`, request parameters made with
  [`ellmer::params()`](https://ellmer.tidyverse.org/reference/params.html).
  They apply to `"provider/model"` models and are saved in definition
  files. A definition with `params` whose model copies the lead’s chat
  needs a `DelegationPolicy(chat = )` function
  ([\#237](https://github.com/JamesHWade/deputy/issues/237)).

- `DelegationManifest` records the `provider` and `params` each subagent
  started with, beside its model, and moves to schema version 2.

- `ask_user` takes its questions as a typed array, not as JSON text; a
  string goes back to the model with a request to send the array.
  Questions are checked before anyone is asked: 1 to 4 questions with
  different texts, 2 to 4 options with different labels, a header of at
  most 12 characters, and every text a non-empty string. A question that
  breaks a rule goes back to the model with what to fix, rather than
  failing with an R error. A handler returns a named list keyed by each
  question’s exact text, each value a character vector holding the
  chosen labels and at most one answer the person typed; an ordinary
  question takes one of these. The model receives, for each question in
  order, `selected` (an array of the chosen labels) and `other_text`
  (what the person typed, or `null`), and a tool called from R returns
  that JSON text. Answers in any other shape are a handler error. At the
  console, option numbers that don’t match an option, such as `1.5` or
  `9`, are asked for again
  ([\#218](https://github.com/JamesHWade/deputy/issues/218)).

- `LeadAgent$register_sub_agent(replace = TRUE)` no longer adds a
  newline to the lead’s system prompt each time it’s called. Replacing a
  definition with an identical one leaves the prompt unchanged, so the
  provider’s prompt cache stays valid
  ([\#236](https://github.com/JamesHWade/deputy/issues/236)).

- `multi_edit` takes `edits` as an array of objects with `old_text`,
  `new_text` and an optional `replace_all`. It no longer accepts a JSON
  string or the `old_string`, `new_string` and `replaceAll` names.
  Parsing that string with
  [`jsonlite::fromJSON()`](https://rdrr.io/pkg/jsonlite/man/fromJSON.html)
  read a string that wasn’t JSON as a file path or URL, so a model could
  make the tool read a local file or fetch a URL. The `RSession` tool
  bridge now reads its messages as JSON text only.

- The built-in file and code tools say what they left out and how to get
  it. `read_file` numbers lines, reads a range with `start_line` and
  `max_lines`, returns at most 2,000 lines or 32 KB, and refuses binary
  files. `list_files`, `glob_files` and `grep_files` say when they were
  cut and how to narrow the call. `run_bash` and `run_r_code` let the
  model set `timeout_seconds`, up to a `max_timeout` you choose in
  [`tools_code()`](https://jameshwade.github.io/deputy/reference/tools_code.md),
  [`tools_all()`](https://jameshwade.github.io/deputy/reference/tools_all.md)
  or
  [`tools_preset()`](https://jameshwade.github.io/deputy/reference/tools_preset.md);
  a stopped or failed call returns the output so far, and `run_r_code`
  also returns messages and warnings. The preview of a saved result
  shows its end as well as its beginning
  ([\#330](https://github.com/JamesHWade/deputy/issues/330)).

- `glob_files` finds files at every level when a pattern has `**/`:
  `"**/*.R"` used to miss `a.R` in the directory itself. `glob_files`
  and `grep_files` leave out `.git`, which can hold credentials, unless
  the call names it. `write_file` no longer adds a second newline to
  text that already ends with one
  ([\#330](https://github.com/JamesHWade/deputy/issues/330)).

- Code that calls these tools directly needs changes.
  [`tool_read_file()`](https://jameshwade.github.io/deputy/reference/tool_read_file.md)
  returns numbered lines, and one string for a PDF instead of a list.
  [`tool_run_bash()`](https://jameshwade.github.io/deputy/reference/tool_run_bash.md)
  and
  [`tool_run_r_code()`](https://jameshwade.github.io/deputy/reference/tool_run_r_code.md)
  return an
  [`ellmer::ContentToolResult`](https://ellmer.tidyverse.org/reference/Content.html)
  with an `error` when the code fails or is stopped, instead of
  signaling an error
  ([\#330](https://github.com/JamesHWade/deputy/issues/330)).

- `AgentResult` has an `ending`: a `RunEnding` value that says how the
  run ended and holds only what that ending has.
  [`RunEndingAnswered()`](https://jameshwade.github.io/deputy/reference/RunEnding.md),
  [`RunEndingStopped()`](https://jameshwade.github.io/deputy/reference/RunEnding.md)
  (who stopped it and the reason they gave),
  [`RunEndingLimit()`](https://jameshwade.github.io/deputy/reference/RunEnding.md)
  (which limit and its figures),
  [`RunEndingCutOff()`](https://jameshwade.github.io/deputy/reference/RunEnding.md)
  (the provider’s finish reason) and
  [`RunEndingFailed()`](https://jameshwade.github.io/deputy/reference/RunEnding.md)
  (the error and where it came from). Every stop reason maps to exactly
  one of them, so a host no longer parses `stop_reason`. An answer the
  provider cut short keeps `stop_reason` `"complete"`; its ending is
  where that shows. The `"stop"` event carries the ending too.

- [`RunEndingCutOff()`](https://jameshwade.github.io/deputy/reference/RunEnding.md)
  takes any finish reason, and a run now has that ending whenever the
  provider ended the response early. Before, only `"max_tokens"`,
  `"context_window"` and `"content_filter"` counted, so a turn Claude
  paused (`"pause_turn"`), output that failed its schema
  (`"schema_enforcement_failed"`), a response Gemini left unfinished and
  any reason Deputy didn’t know looked like finished answers.
  [`?RunEnding`](https://jameshwade.github.io/deputy/reference/RunEnding.md)
  lists the reasons and what to do about each. A missing finish reason
  still counts as an answer. A refusal has the finish reason
  `"content_filter"` from every provider, and its words, if there are
  any, are in `result$ending$refusal`; an OpenAI refusal used to look
  like an empty answer
  ([\#324](https://github.com/JamesHWade/deputy/issues/324)).

- [`result_is_success()`](https://jameshwade.github.io/deputy/reference/result_is_success.md)
  is now `FALSE` when the provider refused the answer or cut it off. It
  was `TRUE` for any run that Deputy itself didn’t stop, so an empty or
  half-written answer passed the check
  ([\#324](https://github.com/JamesHWade/deputy/issues/324)).

- Deputy no longer runs the tool calls in a response that was refused or
  that failed its schema. With `type`, it no longer extracts data from
  an answer that was cut off, including one that reached the token
  limit, so check that `structured_output` isn’t `NULL`. If the response
  had no text, the result’s `gathered` holds what the run had found. A
  lead’s model is told when its subagent’s answer isn’t complete, a
  job’s `result` has `finish_reason`, `cut_off` and `refusal`, and the
  command line shows the refusal instead of “Completed”
  ([\#324](https://github.com/JamesHWade/deputy/issues/324)).

- Hook callbacks may return a promise of their result. Deputy waits for
  it, up to the hook’s new `promise_timeout` (60 seconds by default). A
  promise that rejects or doesn’t settle in time is recorded as a hook
  error and counts as no answer, which for `PreToolUse` denies the call.
  A hook that returns a plain value behaves as before. `Notification`
  and `ConfigChange` hooks, and `$compact()`, don’t wait. An
  `$interrupt()` that arrives while a hook’s promise is pending takes
  effect when the promise settles.

- A run that has been stopped starts no more tools. A `PreToolUse`,
  `PermissionRequest` or permission callback that calls `$interrupt()`
  itself now stops the tool call it was asked about, a tool call that
  comes in after a stop is refused, and a `SessionStart` callback that
  interrupts keeps `UserPromptSubmit` from firing. The run was stopped
  before, but the tool still ran. A hook’s own “stop after this tool”
  still lets that tool run.

- A `Stop` hook may return `HookResultStop(message)` to send an answered
  run on: the model is asked again with `message` in the same run, with
  the same run ID, limits, usage and stream. `Stop` now fires at each
  stop of a run, with `context$stop_hook_active` set once a hook has
  sent the run on, and `SessionEnd` fires once, when the run has ended.
  Both contexts carry the run’s `ending`. The result’s `response` is the
  last pass’s text, or the answer before it if a limit left no request
  for that pass.
  [`approval_review_server()`](https://jameshwade.github.io/deputy/reference/approval_review_ui.md)
  now refreshes on `SessionEnd`.

- New hook event `PostModelRequest`, fired after each model request of a
  run with the run’s usage so far (`context$usage`,
  `context$usage_limits`, `context$request_number`), so a host can show
  what a run is spending while it runs, tools or no tools. Structured
  requests and the summary requests of automatic compaction count.

- `$stream()` and `$stream_async()` take `usage_limits` for one run,
  merged over the agent’s limits as `$run_async()` merges them.

- [`UsageLimits()`](https://jameshwade.github.io/deputy/reference/UsageLimits.md)
  gains `on_unknown_cost`. `"continue"` lets a run with `max_cost_usd`
  go on when the cost of a response is unknown. The limit is then
  enforced against the new `AgentUsage` field `known_cost_usd`: the cost
  of the responses whose cost is known. The budget a subagent or a
  retained conversation is given is worked out from it too. A run that
  was stopped or failed now reports the cost of the requests that
  finished there, where `cost_usd` alone is `NA`.

- A run with `max_cost_usd` and a model ellmer can’t price now ends
  before its first request instead of paying for one. The warning gives
  the ways forward, and `deputy --max-cost` stops with the same advice.
  `Agent$new()` and `LeadAgent$new()` gain `prices`, for the prices of
  models ellmer doesn’t know or that cost you something else
  ([\#325](https://github.com/JamesHWade/deputy/issues/325)).

- A run with `max_cost_usd` now warns when ellmer’s price leaves out a
  charge, such as web search fees, a fast service tier or the higher
  price of a long prompt: the run cost at least the reported amount, and
  can go over its limit.
  [`?UsageLimits`](https://jameshwade.github.io/deputy/reference/UsageLimits.md)
  lists the charges
  ([\#325](https://github.com/JamesHWade/deputy/issues/325)).

- [`stream_result()`](https://jameshwade.github.io/deputy/reference/stream_result.md)
  takes the stream that `$stream_async()` returned and gives a promise
  of that run’s `AgentResult`. It resolves when the run has finished,
  however it ended, and is rejected when the run could not start.

- A run with a `type` that allows properties it doesn’t list now stops
  with an error before it sends anything, on the Claude models that
  can’t return them: Opus and Sonnet from 5.5, and Fable and Mythos from
  5.1. The run used to do all its work and then fail at its last
  request. List every property, or use an array of name and value pairs.
  Older Claude models, Bedrock and gateways work as before
  ([\#334](https://github.com/JamesHWade/deputy/issues/334)).

- `$interrupt()` called after `$stream_async()` but before the stream is
  first read now stops the run when it starts. It was ignored, and the
  run started.

- Saved limits and usage records gain a field each, so a durable job
  saved by an earlier version is refused when it is bound again, as a
  job from any other version is.

- `Agent$initialize()` with a different Chat drops the previous
  conversation’s subagent tool cards and pending activity, so they
  cannot appear in the new conversation or its saved session.
  Reinitializing with the same Chat keeps its activity
  ([\#249](https://github.com/JamesHWade/deputy/issues/249)).

- Subagent records keep the SQL behind a Commons query. Where Commons
  stores the SQL a metric or calculation ran, and the values bound into
  it, with the result, `$inspect_subagents()`, `$observe_subagents()`,
  `$export_subagents()`,
  [`delegation_history()`](https://jameshwade.github.io/deputy/reference/delegation_history.md)
  and saved conversations now keep them beside its card and tag, within
  fixed sizes. Saved records that carry them use a new format version,
  which earlier deputy versions ignore; records without them are saved
  as before ([\#238](https://github.com/JamesHWade/deputy/issues/238)).

- A conversation saved with shinychat’s history now reopens with every
  turn. A failed tool call inside a Shiny session carries Shiny’s call
  stacks, which shinychat’s file store can’t read back, so the turn
  holding it was dropped when the conversation was reopened.
  `$get_turns()` now returns tool errors as plain conditions with the
  same message; the model still sees the error as it was raised
  ([\#238](https://github.com/JamesHWade/deputy/issues/238)).

- New example `commons-subagents`: a Shiny app in which a root agent
  asks Commons specialists concurrently, one of them asks another, their
  tool calls and trusted measures appear in one conversation, and a
  reopened conversation shows them again without running anything. It
  runs against a local test server, with no API keys
  ([\#238](https://github.com/JamesHWade/deputy/issues/238)).

- [`TrustedResults()`](https://jameshwade.github.io/deputy/reference/TrustedResults.md)
  accepts the trusted tool itself, as in
  `TrustedResults(forecast = get_forecast)`; only that tool object may
  then produce the result, wherever it is registered. Each
  `"trusted_result"` event now also carries `tool_fingerprint`, a digest
  of the producing tool’s code, argument schema and metadata, not of a
  call’s inputs
  ([\#238](https://github.com/JamesHWade/deputy/issues/238)).

- An agent with a
  [`TrustedResults()`](https://jameshwade.github.io/deputy/reference/TrustedResults.md)
  policy can now retain agents (`$retain_agent()`,
  [`adopt_chat()`](https://jameshwade.github.io/deputy/reference/adopt_chat.md),
  `$retain_agent_graph()`) and call them through
  [`delegation_tool()`](https://jameshwade.github.io/deputy/reference/delegation_tool.md)
  or graph routes. Each retained agent’s tools are checked against the
  policy when it is retained and before every task, other tools that
  delegate are still refused, and every trusted result from a retained
  agent or graph member reaches the root’s `on_result` once, with the
  producing agent’s IDs. A retained agent’s own policy applies
  alongside, without weakening either, also to the graph members it asks
  through its routes, and two retained agents can’t give one result type
  different tools. The policy must give its trusted tools as tool
  objects ([\#238](https://github.com/JamesHWade/deputy/issues/238)).

- `$release_agent()` now also removes the owner’s
  [`delegation_tool()`](https://jameshwade.github.io/deputy/reference/delegation_tool.md)
  tools for the released agent, which could only fail once it was
  released ([\#238](https://github.com/JamesHWade/deputy/issues/238)).

- New
  [`subagent_chat_history()`](https://jameshwade.github.io/deputy/reference/subagent_chat_history.md)
  saves the subagents of each conversation in a shinychat chat with that
  conversation, through shinychat’s history, and brings them back
  read-only when it is reopened: tasks, outcomes, conversations with
  their tool results and cards, usage and which subagent ran for which.
  Nothing runs again and no subagent resumes.
  [`subagent_chat_server()`](https://jameshwade.github.io/deputy/reference/subagent_chat_ui.md)
  gains `conversation`, which shows the open conversation’s subagents,
  live or saved
  ([\#238](https://github.com/JamesHWade/deputy/issues/238)).

- `Agent$conversation_id` holds the host conversation an agent is
  answering in; shinychat’s
  [`chat_server()`](https://posit-dev.github.io/shinychat/r/reference/chat_app.html)
  sets it before each reply. Delegations record it, and
  `$inspect_subagents()` reports it as `host_conversation_id`; the
  summary a lead’s model reads leaves it out
  ([\#238](https://github.com/JamesHWade/deputy/issues/238)).

- New
  [`subagent_chat_activity()`](https://jameshwade.github.io/deputy/reference/subagent_chat_activity.md)
  shows the tool calls a lead’s subagents make, with their results, in
  the lead’s shinychat conversation as they happen. Each call is a tool
  card in the reply that delegated it, labelled with the subagent’s
  name, and looks as it did in the subagent’s chat. The cards are saved
  with the conversation and shown again when it is reopened, without
  running anything; the lead’s model still sees only each subagent’s
  summary. `$get_turns()` includes the cards, `$get_context_turns()`
  doesn’t, and `$set_turns()` and `$add_turn()` separate them again.
  `$save_session()` keeps them beside the conversation and
  `$load_session()` brings them back
  ([\#238](https://github.com/JamesHWade/deputy/issues/238)).

- A tool call whose provider ID repeats an earlier call’s in the same
  run, as with providers that number calls per response, now gets its
  own `"tool_start"` event, and a delegation tool called that way runs.
  Before, the later call was matched to the finished one: its start
  event was dropped and a delegation failed with “Delegation tools
  require their owner’s active governed run”. Agents with an
  `approval_dir` still refuse a repeated ID within one run, since their
  saved effects are kept by tool-call ID
  ([\#238](https://github.com/JamesHWade/deputy/issues/238)).

- Subagent tool results keep the card they showed in shinychat.
  Inspection, `$observe_subagents()`, `$export_subagents()` and
  [`delegation_history()`](https://jameshwade.github.io/deputy/reference/delegation_history.md)
  used to drop everything stored with a tool result, so a Commons table,
  plot or “Ran a trusted calculation” card, and its provenance tag,
  disappeared from the child panel and from saved history. They now keep
  the result’s `display` fields and Commons’ `commons_tag`, within fixed
  sizes; other stored data is still left out and named in the record.
  [`delegation_history()`](https://jameshwade.github.io/deputy/reference/delegation_history.md)
  checks a saved card before showing it, and
  [`subagent_chat_server()`](https://jameshwade.github.io/deputy/reference/subagent_chat_ui.md)
  removes scripts, event handlers, forms, external resources and
  `data-*` attributes from a card’s HTML and Markdown and keeps what is
  left inside the card
  ([\#238](https://github.com/JamesHWade/deputy/issues/238)).

- Tools with an
  [`ellmer::type_ignore()`](https://ellmer.tidyverse.org/reference/type_boolean.html)
  argument can be registered on an agent. Registration used to fail with
  “Names of `arguments` must match formals of `fun`”, which stopped
  [`adopt_chat()`](https://jameshwade.github.io/deputy/reference/adopt_chat.md)
  from adopting a Commons chat with a single data source. The argument
  still isn’t offered to the model, and the tool receives its default
  ([\#238](https://github.com/JamesHWade/deputy/issues/238)).

- [`ContextPolicy()`](https://jameshwade.github.io/deputy/reference/ContextPolicy.md)
  gains `estimator`. With the default `"auto"`, automatic compaction now
  runs when the provider cannot count tokens: it adds a conservative
  estimate of later content to the usage reported for the latest
  response. Previously such providers, including gateways whose
  token-counting route returns HTTP 404, never compacted. `"provider"`
  keeps the old behaviour. A token-counting endpoint that returns HTTP
  404, 405 or 501 is asked only once per provider class and base URL
  ([\#213](https://github.com/JamesHWade/deputy/issues/213)).

- New `LeadAgent$set_delegation_sources()` replaces the sources a
  subagent can be given as evidence, so sources that change during a
  conversation (a drawing revised, a document added) can be offered. The
  scope can change only between runs; earlier subagent records belong to
  the old conversation, so the change is refused while they exist unless
  `clear_records = TRUE` discards them. An evidence reference that
  doesn’t match now lists the sources available (and a stale revision
  names the current one) instead of “Requested evidence is unavailable.”

- `RSession`, `tool_run_r_code` and `tool_run_bash` no longer pass the
  host’s environment variables to the process that runs model-written
  code, and R there no longer reads `~/.Renviron` or a project
  `.Renviron`. The process gets the variables that locate programs,
  libraries, locales and temporary files. Name others, such as proxy
  settings, with the new `env` argument to `RSession$new()`,
  [`tools_code()`](https://jameshwade.github.io/deputy/reference/tools_code.md),
  [`tools_preset()`](https://jameshwade.github.io/deputy/reference/tools_preset.md)
  and
  [`tools_all()`](https://jameshwade.github.io/deputy/reference/tools_all.md),
  or the command-line app’s `--code-env`; `env = "inherit"` passes
  everything, as before. This keeps credentials out of what the code is
  given, not out of its reach: code running as the same user can still
  read the starting environment of the R process through the operating
  system, and any file that user can read
  ([\#224](https://github.com/JamesHWade/deputy/issues/224)).

- `RSession$new()` gains `libpath`, the library directories the R
  process loads packages from, in order, so a host can give its worker a
  library of its own ahead of the site library while keeping it off its
  own search path.

- New `Agent$set_chat()` replaces the Chat an agent sends requests to,
  so a host can continue a conversation with a model from another
  provider. The conversation, system prompt and tools move to the new
  Chat, reasoning content is dropped from the history, and the agent’s
  permissions, hooks, tool observers and usage limits keep applying.

- New `Agent$set_context_policy()` replaces the `ContextPolicy` between
  runs, for example to compact at a different size after changing model.
  The policy must keep the same `offload_dir`.

- `LeadAgent$register_sub_agent()` gains `replace`. With
  `replace = TRUE` it replaces a registered definition with the same
  name and updates the lead’s prompt; delegations already running keep
  the definition they started with.

- `$stream()` and `$stream_async()` reset a cancelled stream controller
  when a new run starts, as ellmer does. A host such as shinychat that
  reuses its controller no longer sees the previous run’s cancellation
  when the next run starts.

- A write restricted to a `file_write` directory is checked again just
  before `write_file`, `edit_file` or `multi_edit` runs. If a file or
  symbolic link in the path changed after the permission check so that
  the path now resolves outside the directory, the call is refused
  instead of writing there. A write that a `PermissionRequest` hook
  allowed outside the directory is not checked again
  ([\#219](https://github.com/JamesHWade/deputy/issues/219)).

- File writes restricted to a directory no longer refuse names that
  merely contain two dots, such as `notes..v2.md`. Only a `..` path
  segment counts as path traversal
  ([\#219](https://github.com/JamesHWade/deputy/issues/219)).

- Native tool names no longer grant native permission treatment to other
  tools ([\#216](https://github.com/JamesHWade/deputy/issues/216)). A
  host, skill or package tool named `read_file`, `ask_user`, `web_fetch`
  or any other native name (including variants such as `"Read-File"`) is
  now checked like any other custom tool: missing annotations take the
  conservative defaults, readonly mode does not treat it as a known
  read, and plan mode’s prompt-tool shortcut applies only to Deputy’s
  own `ask_user`. The name’s restrictions, such as readonly’s denial of
  write tools and write-path limits, still apply. A host-chosen prompt
  tool name keeps its shortcut, and direct
  [`permissions_check()`](https://jameshwade.github.io/deputy/reference/permissions_check.md)
  calls, including ones built from
  [`tool_metadata()`](https://jameshwade.github.io/deputy/reference/tool_metadata.md),
  keep name-based classification.

- `edit_file` and `multi_edit` now change only the replaced text. They
  previously rewrote the whole file through
  [`readLines()`](https://rdrr.io/r/base/readLines.html)/[`writeLines()`](https://rdrr.io/r/base/writeLines.html),
  converting CRLF line endings to LF and adding a final newline.
  Matching still reads every CRLF as LF, so multi-line edits written
  with `"\n"` apply in Windows and mixed files; new lines take the
  edited line’s ending. Files are compared and written as bytes, so
  non-UTF-8 content is kept
  ([\#217](https://github.com/JamesHWade/deputy/issues/217)).

- A `can_use_tool` permission callback can no longer allow a call that
  the rest of the policy denies. In standard mode its allow used to skip
  the capability checks, so a callback that allowed everything it didn’t
  block let the model run R code with `r_code = FALSE` or write outside
  the `file_write` directory. Plan and full modes ignored the callback.
  It is now called in every mode, for each call the policy allows, and
  can deny the call or pause it for approval. To allow a call the policy
  denies, use a `PermissionRequest` hook.

- Read-only and plan policies now allow an agent’s own delegation tools:
  a `LeadAgent`’s `delegate_to_agent`, and the
  [`delegation_tool()`](https://jameshwade.github.io/deputy/reference/delegation_tool.md)
  and `retain_agent_graph()` route tools that call its retained agents.
  An agent created with
  [`permissions_readonly()`](https://jameshwade.github.io/deputy/reference/permissions_readonly.md)
  or
  [`permissions_plan()`](https://jameshwade.github.io/deputy/reference/permissions_plan.md)
  can therefore delegate, and each tool call its subagents and retained
  agents make is still checked against its policy, so they can’t write
  or run code either. A custom tool doesn’t qualify by using one of
  these names
  ([\#227](https://github.com/JamesHWade/deputy/issues/227)).

- [`hook_log_tools()`](https://jameshwade.github.io/deputy/reference/hook_log_tools.md),
  [`hook_block_dangerous_bash()`](https://jameshwade.github.io/deputy/reference/hook_block_dangerous_bash.md)
  and
  [`hook_limit_file_writes()`](https://jameshwade.github.io/deputy/reference/hook_limit_file_writes.md)
  now return `NULL` when they don’t deny a call, so hooks added after
  them for the same event still run.

- `Agent$usage()` and `Agent$cost()` now include turns that compaction
  removed from the model’s context, and `Agent$usage()$tool_calls`
  counts the tool calls the model asked for instead of always being 0.

- The command-line app now reports how many model requests a run made,
  instead of “NA turn(s)”.

- `run_bash` now treats a non-zero exit status, including “command not
  found”, as an error and tells the model the status. Standard error is
  returned after a `[stderr]` line instead of being discarded
  ([\#215](https://github.com/JamesHWade/deputy/issues/215)).

- [`tools_interactive()`](https://jameshwade.github.io/deputy/reference/tools_interactive.md)
  handlers can now answer without blocking, for apps such as Shiny. A
  handler may return a promise for the answers, or
  [`AskUserDeferred()`](https://jameshwade.github.io/deputy/reference/AskUserDeferred.md)
  to show the questions and have the model end its turn so the answers
  arrive as the user’s next message. `AskUserDeferred(extra = )`
  attaches display data to the tool result. Subagents accept promises
  but not deferral
  ([\#215](https://github.com/JamesHWade/deputy/issues/215)).

- New `Agent$microcompact()` replaces old tool results in the model’s
  context with a short marker, like Posit Assistant’s `/microcompact`.
  Results in the last `keep_last` turns, or from tools in `keep_tools`,
  are kept. It makes no model call, keeps any earlier compaction
  summary, and leaves the original results in `$get_turns()`,
  `$last_turn()` and saved sessions
  ([\#209](https://github.com/JamesHWade/deputy/issues/209)).

- `agent_definition(model = )` can now be a bare model id such as
  `"gpt-6-luna"`, which runs the subagent with that model on the lead’s
  provider, endpoint and credentials, including gateway clients built
  outside ellmer. `"inherit"` and `"provider/model"` work as before; ids
  containing `/` still need the `"provider/model"` form
  ([\#210](https://github.com/JamesHWade/deputy/issues/210)).

- New
  [`TrustedResults()`](https://jameshwade.github.io/deputy/reference/TrustedResults.md)
  supports the trusted mini-agent pattern from Will Landau and Sam
  Parmar’s [*Trusted Mini-Agents*](https://trustedminiagents.dev): pass
  it to `Agent$new(trusted_results = )` to name the one local tool that
  may produce each kind of result. That tool’s return value reaches your
  app unchanged, as a `"trusted_result"` event (see
  [`result_trusted_results()`](https://jameshwade.github.io/deputy/reference/result_trusted_results.md))
  and through an optional `on_result` callback, before the model sees
  it; with `model_receipt = TRUE` the model gets only a receipt.
  Registration fails if another tool could produce results: code
  execution and delegation tools always, and tools that may write or
  reach the open world unless listed in `exempt_tools`
  ([\#197](https://github.com/JamesHWade/deputy/issues/197)).

- Permission callbacks and `PreToolUse` hooks now get the tool’s
  argument types in `context$tool_arguments`. New
  [`tool_input_review()`](https://jameshwade.github.io/deputy/reference/tool_input_review.md)
  turns a proposed tool input into a table of each field’s type,
  description and value
  ([\#197](https://github.com/JamesHWade/deputy/issues/197)).

- `LeadAgent$new(trusted_results = )` applies the policy to all
  subagents: each definition’s tools must pass the same check, a
  designated tool must be the same tool everywhere, and subagents’
  trusted results reach the lead’s `on_result` and run events
  ([\#197](https://github.com/JamesHWade/deputy/issues/197)).

- New
  [`approval_review_ui()`](https://jameshwade.github.io/deputy/reference/approval_review_ui.md)
  and
  [`approval_review_server()`](https://jameshwade.github.io/deputy/reference/approval_review_ui.md)
  are a Shiny module for reviewing a pending durable approval. They show
  each argument’s type, description and value, let the reviewer edit
  simple fields, and approve or deny. Pass `decide` to carry out the
  decision elsewhere, such as in a background process
  ([\#197](https://github.com/JamesHWade/deputy/issues/197)).

- New `inst/examples/trusted-results/` app, adapted from Landau and
  Parmar’s R template and weather example, shows chat, input review and
  results side by side. Only the forecast tool can fill the results
  panel ([\#197](https://github.com/JamesHWade/deputy/issues/197)).

- New
  [`vignette("trusted-mini-agents")`](https://jameshwade.github.io/deputy/articles/trusted-mini-agents.md)
  explains Landau and Parmar’s trusted mini-agent pattern and how Deputy
  enforces each of its rules
  ([\#197](https://github.com/JamesHWade/deputy/issues/197)).

- New
  [`mcp_console_connection()`](https://jameshwade.github.io/deputy/reference/mcp_console_connection.md)
  connects an agent to an [MCP
  Console](https://github.com/t-kalinowski/mcp-console) 0.0.4 server, a
  sandboxed workbench that keeps R, Python and DuckDB SQL state for a
  conversation, and
  [`mcp_console_control()`](https://jameshwade.github.io/deputy/reference/mcp_console_control.md)
  interrupts or restarts it
  ([\#190](https://github.com/JamesHWade/deputy/issues/190)). Deputy
  refuses `--no-sandbox`, options that widen file access, add a proxy or
  select a remote target, and an unreviewed
  `.agents/console/config.yaml`, and closes the connection unless the
  server reports its sandbox with restricted networking. `send` counts
  as shell code execution and needs the `bash` and `web` permissions;
  installing dependencies runs outside the sandbox and also needs
  `dependencies = "allow"` and `install_packages = TRUE`. `timeout_ms`
  is capped at 2500 ms, so long cells return a running marker and the
  model polls. MCP Console records every call and result, unredacted,
  under `.agents/console/sessions/` in the agent’s working directory.

- Deputy temporarily requires coro \>= 1.1.0.9000 from GitHub: CRAN coro
  1.1.0 recompiles every generator, costing 0.3 to 0.7 seconds of CPU
  per model request. Deputy will return to CRAN coro once the fix is
  released ([\#192](https://github.com/JamesHWade/deputy/issues/192)).

- `McpConnection` now checks the JSON-RPC id of every MCP stdio reply.
  The supported mcptools releases wait about 4 seconds for a reply, then
  take the next output line without checking its id, so a slow reply
  could become the answer to the next call. A missing or mismatched
  reply now stops the server, losing its session state, and signals a
  `deputy_mcp_desynchronized` error;
  [`tools_mcp()`](https://jameshwade.github.io/deputy/reference/tools_mcp.md)
  tools, which can’t see reply ids, stop the server on the first lost
  reply. `mcp_repl_connection()` and `tools_mcp_repl()` cap mcp-repl’s
  `timeout_ms` at 3000 ms, also when it is omitted, so long cells return
  a busy result and the model polls
  ([\#196](https://github.com/JamesHWade/deputy/issues/196)).

- `McpConnection`,
  [`tools_mcp()`](https://jameshwade.github.io/deputy/reference/tools_mcp.md)
  and `mcp_repl_connection()` now support CRAN mcptools 1.0.3 as well as
  1.0.2. Other versions are refused with an error that lists the
  supported ones
  ([\#195](https://github.com/JamesHWade/deputy/issues/195)).

- Model requests and tool calls use less CPU
  ([\#185](https://github.com/JamesHWade/deputy/issues/185)).

- New
  [`job_create()`](https://jameshwade.github.io/deputy/reference/job_create.md),
  [`job_run()`](https://jameshwade.github.io/deputy/reference/job_run.md),
  [`job_read()`](https://jameshwade.github.io/deputy/reference/job_read.md)
  and
  [`job_cancel()`](https://jameshwade.github.io/deputy/reference/job_cancel.md)
  save an agent task to disk for your own scheduler to run later, in any
  R process. A job keeps the definition and context revisions you
  supply, its budgets, completed tool effects and any pending approval.
  A job interrupted mid-run is marked indeterminate instead of retried,
  so side effects aren’t repeated;
  [`job_cancel()`](https://jameshwade.github.io/deputy/reference/job_cancel.md)
  asks a running job to stop at its next checkpoint
  ([\#42](https://github.com/JamesHWade/deputy/issues/42)).

- New
  [`ContextFork()`](https://jameshwade.github.io/deputy/reference/ContextFork.md)
  and
  [`fork_agent()`](https://jameshwade.github.io/deputy/reference/fork_agent.md)
  start a retained specialist from a copy of turns you select from
  another conversation, either its transcript or its current model
  context. Each continuation rechecks that the source may still be read.
  The copy is inert: tool bindings and private provider data are
  dropped, and current permissions apply
  ([\#62](https://github.com/JamesHWade/deputy/issues/62)).

- Subagent inspection and observation now keep `difftime` values, their
  units and missing values, including in data-frame columns. The
  subagent chat panel shows content nested in tool results, labels where
  it came from, notes anything left out, and keeps the original for
  replay ([\#166](https://github.com/JamesHWade/deputy/issues/166),
  [\#167](https://github.com/JamesHWade/deputy/issues/167)).

- New `Agent$retain_agent_graph()` sets up retained specialists that
  delegate to each other along routes you declare. The graph shares one
  lifetime budget with limits on depth, delegations and concurrency;
  cancelling a run cancels everything beneath it; and the root controls
  who may view each specialist’s conversation. See
  `inst/examples/recursive-agents/`
  ([\#169](https://github.com/JamesHWade/deputy/issues/169)).

- New
  [`adopt_chat()`](https://jameshwade.github.io/deputy/reference/adopt_chat.md)
  turns a configured ellmer chat into a retained specialist, copying its
  provider, system prompt, tools and optionally its history, and
  replacing its callbacks so the owning agent’s permissions and hooks
  apply.
  [`delegation_tool()`](https://jameshwade.github.io/deputy/reference/delegation_tool.md)
  gives the owning agent a tool for sending it tasks
  ([\#168](https://github.com/JamesHWade/deputy/issues/168)).

- New `Agent$retain_agent()` keeps a specialist agent and its
  conversation for repeated use: continue it with `$continue_agent()` or
  `$continue_agent_async()`, stop it with `$cancel_agent()` and free it
  with `$release_agent()`. Its budget is cumulative, the handle works
  only with the agent that retained it, and continuing it while it runs
  is an error. Plain `Agent`s now have the subagent inspection and
  observation methods too
  ([\#152](https://github.com/JamesHWade/deputy/issues/152)).

- New `inst/examples/trusted-mini-agent/` app: a subagent proposes
  inputs for a small plant-weight analysis, a person reviews them, and
  only a designated R tool produces the result
  ([\#154](https://github.com/JamesHWade/deputy/issues/154)).

- New
  [`subagent_chat_ui()`](https://jameshwade.github.io/deputy/reference/subagent_chat_ui.md)
  and
  [`subagent_chat_server()`](https://jameshwade.github.io/deputy/reference/subagent_chat_ui.md)
  add a read-only Shiny panel showing each subagent’s live activity and
  conversation, with shinychat tool cards and attachments. It can replay
  saved history and shows a cancel button if you supply `on_cancel`. See
  `inst/examples/subagent-chats/`
  ([\#158](https://github.com/JamesHWade/deputy/issues/158)).

- New `LeadAgent$observe_subagents()` returns a subscription for
  following subagent activity: a snapshot, then new events each time you
  poll, with access checked on every read. Events dropped from the
  limited buffer, or too large to keep, are reported as gaps. Closing a
  subscription doesn’t stop anything; `$interrupt_subagent()` cancels a
  subagent ([\#157](https://github.com/JamesHWade/deputy/issues/157)).

- Delegation now returns a `DelegationOutcome`, keeping the subagent’s
  reply separate from its history.
  [`DelegationDisclosure()`](https://jameshwade.github.io/deputy/reference/DelegationDisclosure.md)
  decides who may inspect subagents with `$inspect_subagents()`,
  `$read_subagent_result()` and `$export_subagents()`, which return
  redacted views.
  [`delegation_history()`](https://jameshwade.github.io/deputy/reference/delegation_history.md)
  replays exported history without running tools or changing the lead’s
  context. Long replies are offloaded like large tool results
  ([\#153](https://github.com/JamesHWade/deputy/issues/153)).

- New
  [`DelegationPolicy()`](https://jameshwade.github.io/deputy/reference/DelegationPolicy.md)
  controls subagents’ tools and human input. Tools can be shared, held
  exclusively (overlapping use is an error), or built per delegation by
  a factory returning
  [`DelegationResources()`](https://jameshwade.github.io/deputy/reference/DelegationResources.md),
  which are cleaned up when the subagent finishes or fails to start. A
  subagent using `ask_user` needs a handler from the policy, and durable
  approvals in subagents are an error for now. Each delegation’s
  manifest records the policy
  ([\#151](https://github.com/JamesHWade/deputy/issues/151)).

- New
  [`DelegationInput()`](https://jameshwade.github.io/deputy/reference/DelegationInput.md)
  describes a delegated task as a brief (task, constraints, evidence,
  deliverable and stop conditions); plain strings still work. Evidence
  names exact revisions of records passed to
  `LeadAgent$new(delegation_sources = )` and is checked before any
  request; each delegation’s `DelegationManifest` records what the
  subagent received, and text in a brief can’t pose as the evidence
  list. Directly invoked subagents now stop when the lead is
  interrupted, parallel delegation enforces the lead’s token limit, and
  a malformed brief no longer loses the other tasks in a batch
  ([\#149](https://github.com/JamesHWade/deputy/issues/149)).

- `LeadAgent$list_subagents()` now lists queued and running delegations
  in the order they were accepted, with exact stop reasons and any hook
  error; stopped runs no longer appear completed. Interrupting the lead
  interrupts its running subagents, and queued parallel tasks stay
  listed after cancellation
  ([\#150](https://github.com/JamesHWade/deputy/issues/150)).

- `Agent$chat()`, `$stream()` and their async versions accept dynamic
  dots (`!!!`), so shinychat can pass its input straight through. The
  Shiny chat example now shows compaction progress and the summary.

- `Agent$get_turns()` and `Agent$turns()` now return the whole
  conversation after compaction, so shinychat history keeps every reply;
  new `Agent$get_context_turns()` returns what the model receives. Saved
  sessions (schema 3) store both, and sessions saved with earlier
  development schemas can’t be loaded
  ([\#146](https://github.com/JamesHWade/deputy/issues/146)).

- `RSession$new(agent, tools = )` lets model-written R code call
  selected registered tools as `tools$name(...)`, through the agent’s
  permissions, hooks and limits, and keep the results as R data. The
  tools must use `convert = FALSE` and can’t pause for durable approval
  ([\#186](https://github.com/JamesHWade/deputy/issues/186)).

- New `RSession` gives a conversation a persistent R process for
  `run_r_code`: variables persist between calls, output and plots come
  back in order, and calls queue. `$cancel()` or a timeout discards the
  variables, and the next call says so. The code runs with your
  account’s access and is not sandboxed. New
  [`ContextPolicy()`](https://jameshwade.github.io/deputy/reference/ContextPolicy.md)
  arguments `max_tool_result_images` and `max_tool_result_image_bytes`
  limit images in tool results separately from text; the full result
  stays available for display
  ([\#143](https://github.com/JamesHWade/deputy/issues/143)).

- New `mcp_repl_connection()` gives an agent its own sandboxed mcp-repl
  session; `mcp_repl_control()` interrupts or resets it and reports the
  outcome. Interrupting the agent cancels its active MCP connections.
  Plots and output previews come back as ellmer content
  ([\#69](https://github.com/JamesHWade/deputy/issues/69)).

- New `McpConnection` connects one agent to an MCP server through a
  client in a separate R process. You can page through the server’s
  tools, resources and prompts, and must allow each one before use.
  Calls return promises; after a cancellation, timeout or
  [`close()`](https://rdrr.io/r/base/connections.html) the connection’s
  tools stop working. It supports mcptools 1.0.2 and is a stopgap until
  mcptools has a public client API
  ([\#48](https://github.com/JamesHWade/deputy/issues/48),
  [\#99](https://github.com/JamesHWade/deputy/issues/99)).

- New durable approvals: in an agent with an `approval_dir`, a
  permission callback can return
  [`PermissionResultPending()`](https://jameshwade.github.io/deputy/reference/PermissionResultPending.md)
  to pause a tool call and save it to disk for a person to decide later,
  even in another R process.
  [`approval_read()`](https://jameshwade.github.io/deputy/reference/approval_read.md)
  shows the pending call, and `Agent$resume_approval()` approves it
  (optionally with edited input or a higher budget) or denies it,
  checking both the saved and the current permissions. The tool must use
  `convert = FALSE`. Completed tool effects are logged, a call
  interrupted mid-run can’t be resumed and must be checked by hand, and
  your app tracks which conversation each approval belongs to
  ([\#43](https://github.com/JamesHWade/deputy/issues/43)).

- Hook and permission result constructors, such as
  [`HookResultPreToolUse()`](https://jameshwade.github.io/deputy/reference/HookResultPreToolUse.md)
  and
  [`PermissionResultAllow()`](https://jameshwade.github.io/deputy/reference/PermissionResultAllow.md),
  now return read-only S7 objects. Check their class with
  [`S7::S7_inherits()`](https://rconsortium.github.io/S7/reference/S7_inherits.html)
  (for example against `HookResult` or `PermissionResult`) and use
  [`S7::props()`](https://rconsortium.github.io/S7/reference/props.html)
  for a plain list. `continue` and `interrupt` must be a single `TRUE`
  or `FALSE`, and text fields must be strings; `suppress_output` is
  still coerced with [`isTRUE()`](https://rdrr.io/r/base/Logic.html)
  ([\#129](https://github.com/JamesHWade/deputy/issues/129)).

- [`Skill()`](https://jameshwade.github.io/deputy/reference/Skill.md)
  now returns a read-only S7 object. `skill$check_requirements()` is
  replaced by `skill_check_requirements(skill)`; to change a skill,
  build a new one from `S7::props(skill)`.
  [`skill_create()`](https://jameshwade.github.io/deputy/reference/skill_create.md)
  and
  [`skill_load()`](https://jameshwade.github.io/deputy/reference/skill_load.md)
  are unchanged
  ([\#127](https://github.com/JamesHWade/deputy/issues/127)).

- [`agent_definition()`](https://jameshwade.github.io/deputy/reference/agent_definition.md)
  and
  [`AgentDefinition()`](https://jameshwade.github.io/deputy/reference/agent_definition.md)
  are now the same constructor and return a read-only S7 object; build a
  changed definition from
  [`S7::props()`](https://rconsortium.github.io/S7/reference/props.html).
  Names, YAML files and delegated limits work as before
  ([\#125](https://github.com/JamesHWade/deputy/issues/125)).

- [`AgentUsage()`](https://jameshwade.github.io/deputy/reference/AgentUsage.md)
  and
  [`UsageLimits()`](https://jameshwade.github.io/deputy/reference/UsageLimits.md)
  now return read-only S7 objects. `$` still reads fields; use
  [`S7::props()`](https://rconsortium.github.io/S7/reference/props.html)
  instead of `[[` or [`unclass()`](https://rdrr.io/r/base/class.html)
  for a plain list
  ([\#121](https://github.com/JamesHWade/deputy/issues/121)).

- [`AgentResult()`](https://jameshwade.github.io/deputy/reference/AgentResult.md)
  and
  [`Permissions()`](https://jameshwade.github.io/deputy/reference/Permissions.md)
  now return read-only S7 objects, and their `$new()` and methods are
  removed. Inspect results with
  [`result_n_turns()`](https://jameshwade.github.io/deputy/reference/result_n_turns.md),
  [`result_tool_calls()`](https://jameshwade.github.io/deputy/reference/result_tool_calls.md),
  [`result_tool_results()`](https://jameshwade.github.io/deputy/reference/result_tool_results.md),
  [`result_text_chunks()`](https://jameshwade.github.io/deputy/reference/result_text_chunks.md)
  and
  [`result_is_success()`](https://jameshwade.github.io/deputy/reference/result_is_success.md),
  and test a policy with
  [`permissions_check()`](https://jameshwade.github.io/deputy/reference/permissions_check.md).
  `$` still reads fields.
  [`Permissions()`](https://jameshwade.github.io/deputy/reference/Permissions.md)
  now rejects malformed flags and callbacks
  ([\#117](https://github.com/JamesHWade/deputy/issues/117)).

- [`AgentEvent()`](https://jameshwade.github.io/deputy/reference/AgentEvent.md)
  and
  [`HookMatcher()`](https://jameshwade.github.io/deputy/reference/HookMatcher.md)
  now return read-only S7 objects. Create matchers with
  `HookMatcher(...)` instead of `HookMatcher$new()`, and test a tool
  name with
  [`hook_matches()`](https://jameshwade.github.io/deputy/reference/hook_matches.md).
  Check an event’s type with `event$type` instead of its S3 class;
  `event$data` holds the payload, and `$` still reads its fields
  directly ([\#59](https://github.com/JamesHWade/deputy/issues/59)).

- [`ContextPolicy()`](https://jameshwade.github.io/deputy/reference/ContextPolicy.md)
  and
  [`DeputyCompaction()`](https://jameshwade.github.io/deputy/reference/DeputyCompaction.md)
  now return read-only S7 objects. Read fields with `$`, or use
  [`S7::props()`](https://rconsortium.github.io/S7/reference/props.html)
  for a plain list
  ([\#123](https://github.com/JamesHWade/deputy/issues/123)).

- [`print()`](https://rdrr.io/r/base/print.html) methods now format with
  cli, wrap to the console width, show braces in your values literally,
  and write to stdout so
  [`capture.output()`](https://rdrr.io/r/utils/capture.output.html)
  works ([\#58](https://github.com/JamesHWade/deputy/issues/58)).

- Compaction summaries now include tool results, formatted by ellmer so
  structured results keep their field names. Previously a source
  returned by a tool could be missing from the summarizer’s input.

- New `inst/examples/history-recovery/` experiment tests whether a
  compacted agent answers better when it can also search and read the
  earlier conversation, including after a later instruction replaces an
  earlier rule
  ([\#112](https://github.com/JamesHWade/deputy/issues/112)).

- Automatic compaction now runs within the current run: it shares the
  run’s usage limits, stops when the run is interrupted, and can happen
  between tool rounds without losing completed tool calls or usage. New
  `ContextPolicy(summary_fallback_chats = )` lists chats to try in order
  when the summary request fails with a transient error, separately from
  the agent’s `fallback_chats`. A failed or interrupted compaction
  leaves the context unchanged, an accepted summary survives a later
  task fallback, and each summary attempt is recorded
  ([\#111](https://github.com/JamesHWade/deputy/issues/111)).

- Deputy now requires ellmer 0.5.0 or later.

- Structured output now uses ellmer types. Pass `type` to `$run()`,
  `$run_sync()` or `$run_async()` and the agent finishes its tool calls,
  then returns structured data within the same budget. An optional
  `validate` function can ask for up to `max_corrections` corrections,
  and each attempt is recorded. The `output_format` argument, its JSON
  parsing and validation helpers, and the jsonvalidate dependency are
  removed.

- `Agent$new()` and `LeadAgent$new()` accept `fallback_chats`, tried in
  order when a request fails with a transient error before any response
  or tool request. A request isn’t retried once output has arrived or a
  tool has run. Failed requests still count toward usage, and unknown
  costs stay unknown.

- With otel installed and a tracer configured, each run gets a
  `deputy.run` span around ellmer’s spans, including for async runs and
  subagents, with events for permission decisions, hooks, compaction,
  fallbacks and delegation. These spans contain no prompts, tool
  arguments or results; ellmer’s message capture stays opt-in. The
  standalone `10-evaluation.R` example joins evaluation cases to run
  IDs.

- After a run stops with a limit error, `Agent$last_run()` still returns
  its result.

- The `deputy` command-line tool now defaults to OpenAI’s
  `gpt-5.6-luna`. Models you choose, other providers’ defaults and chats
  you supply are unchanged
  ([\#106](https://github.com/JamesHWade/deputy/issues/106)).

- New standalone example `09-debate.R`: two subagents argue for and
  against a question in parallel, and a moderator weighs their arguments
  with the bundled `debate` skill. If either side fails, the script
  stops before the moderator
  ([\#40](https://github.com/JamesHWade/deputy/issues/40)).

- New `LeadAgent$parallel_delegate()` and `$parallel_delegate_async()`
  ask several tool-free subagents for one reply each, in parallel, at
  most `max_active` at a time. Results come back by name, including
  partial results when some fail. Each request is reserved from the
  lead’s budget in advance, failed requests count toward limits, and
  batches can be cancelled. Each subagent starts from a fresh chat
  without the lead’s history, tools or callbacks
  ([\#39](https://github.com/JamesHWade/deputy/issues/39)).

- New
  [`tool_metadata()`](https://jameshwade.github.io/deputy/reference/tool_metadata.md)
  reports each tool’s origin, declared and missing annotations, and the
  defaults used, including after cloning and delegation. MCP tools now
  keep the server’s annotations, connect only to the servers you name,
  and stop working after their connection reconnects. An MCP tool named
  like a built-in tool gets none of its privileges, and its path
  arguments are not rewritten. Subagents take their tools from their
  definition instead of inheriting the lead’s
  ([\#50](https://github.com/JamesHWade/deputy/issues/50)).

- Registering a tool whose name is taken is now an error unless you pass
  `replace = TRUE`; duplicate names within a batch are always an error.
  Each batch is checked in full before any tool is added, from
  `Agent$new()`, `$register_tools()`, `$set_tools()` or a skill. A
  custom tool without annotations is treated as possibly writing,
  destructive and reaching outside the workspace
  ([\#49](https://github.com/JamesHWade/deputy/issues/49)).

- New
  [`agent_definition_read()`](https://jameshwade.github.io/deputy/reference/agent_definition_read.md),
  [`agent_definition_write()`](https://jameshwade.github.io/deputy/reference/agent_definition_read.md)
  and
  [`agent_definitions()`](https://jameshwade.github.io/deputy/reference/agent_definition_read.md)
  read and write agent definitions as YAML files, by default in
  `.deputy/agents/`. Tools and skills are looked up by name in
  registries you supply; reading a file never runs code
  ([\#41](https://github.com/JamesHWade/deputy/issues/41)).

- A missing suggested package now triggers the standard install prompt,
  naming the feature that needs it. Loading a skill with YAML front
  matter now requires yaml instead of silently dropping the metadata
  ([\#57](https://github.com/JamesHWade/deputy/issues/57)).

- `Agent` can now stand in for an ellmer chat: `$chat()`,
  `$chat_async()`, `$stream()` and `$stream_async()` work like ellmer’s,
  and they, `$run_sync()` and `$run_async()` all apply the agent’s
  permissions, hooks, limits, checkpoints and usage tracking. shinychat
  can use `agent$stream_async()` directly, attachments included.
  `run_shiny()` and public access to the wrapped chat are removed, and
  `LeadAgent` delegation no longer blocks the R process.

- New
  [`ContextPolicy()`](https://jameshwade.github.io/deputy/reference/ContextPolicy.md)
  compacts the conversation automatically before a request when it gets
  too long, reporting whether it used the model, a `PreCompact` hook or
  the text fallback, and its own usage. It also stores large tool
  results on disk behind a short reference the model can read in chunks;
  `PostToolUse` hooks still see the full result, and a relative
  `offload_dir` is resolved when the policy is created. Saved sessions
  keep the summary and offloaded results, and loading a session replaces
  the agent’s offloaded results so they can’t leak into later saves.
  `$set_turns()` clears the summary, and `LeadAgent` passes the policy
  to its subagents.

- File and code tools now run in the agent’s `working_dir` without
  changing R’s working directory.

- Concurrent delegations from a `LeadAgent` now share its remaining
  usage limits instead of each receiving the full balance. A cloned
  `LeadAgent` now delegates with the clone’s own subagents, hooks and
  run history.

- The `deputy` command-line tool is now a Rapp 0.4 executable: run it
  once with `rx` or install a launcher with `ir tool install`. Its task
  and interactive modes now stream correctly, report tool failures and
  can resume saved sessions.

- `Agent$new()` and every run method accept `run_context`, a
  JSON-compatible list of your own identifiers, such as a user or
  conversation ID, which is attached to results, hook contexts, saved
  sessions and subagents. ID fields set when the agent was created can’t
  be changed per run. Tool events and subagent results also carry agent,
  run, parent, tool call and delegation IDs, and generating them no
  longer advances R’s random number generator.

- The public API is now smaller, centred on agents, tools, permissions,
  hooks, skills, delegation and usage. Removed: the pre-release Agent
  SDK and Claude compatibility functions, the Claude settings loader,
  automatic session stores, vendor tool and permission aliases,
  deprecated run arguments, the todo tools and redundant convenience
  exports. Each agent has a stable `session_id`, and conversations are
  saved and loaded only with `Agent$save_session()` and
  `Agent$load_session()`; sessions and file checkpoints from earlier
  versions can’t be loaded.

- `Agent$provider()` no longer fails with “Can’t get S7 properties with
  `$`” on current ellmer, which moved the model from `Provider` to a new
  `Model` class.

- `Agent$set_permission_mode()` can now only keep or narrow the
  permissions the agent was created with. Subagents follow the same rule
  and keep all the lead’s restrictions: capability flags, tool allow and
  deny lists, permission callback and write directory.

- [`agent_definition()`](https://jameshwade.github.io/deputy/reference/agent_definition.md)
  now validates its fields and lowercases names. `LeadAgent` rejects
  duplicate names, and `$sub_agent_defs` is a read-only copy: add
  definitions with `$register_sub_agent()` so delegation and the lead’s
  prompt stay in sync
  ([\#79](https://github.com/JamesHWade/deputy/issues/79)).

- `Agent` now rejects a tool request with a missing or malformed tool
  name before it reaches usage accounting, permissions, hooks or the
  tool ([\#26](https://github.com/JamesHWade/deputy/issues/26)).

- [`hook_limit_file_writes()`](https://jameshwade.github.io/deputy/reference/hook_limit_file_writes.md)
  now checks paths the same way permissions do, blocks escapes through
  symlinks and through paths that only share a prefix (`/data2` when
  `/data` is allowed), and covers every built-in file-writing tool
  ([\#75](https://github.com/JamesHWade/deputy/issues/75)).

- [`HookMatcher()`](https://jameshwade.github.io/deputy/reference/HookMatcher.md)
  callbacks now run in your R process by default; a positive `timeout`
  runs them in a subprocess and reports their full error messages.
  [`HookMatcher()`](https://jameshwade.github.io/deputy/reference/HookMatcher.md)
  also validates `timeout`, and rejects callbacks that can’t accept the
  event’s arguments and patterns that aren’t valid regular expressions
  ([\#35](https://github.com/JamesHWade/deputy/issues/35),
  [\#36](https://github.com/JamesHWade/deputy/issues/36),
  [\#74](https://github.com/JamesHWade/deputy/issues/74)).

- [`skill_check_requirements()`](https://jameshwade.github.io/deputy/reference/skill_check_requirements.md)
  now treats malformed or unknown provider names as not matching, while
  a skill and chat that name the same generic provider still match
  ([\#30](https://github.com/JamesHWade/deputy/issues/30)).

- `Agent$compact()` now summarizes with a copy of the agent’s own chat,
  without its callbacks and with tools that do nothing. Previously,
  providers other than OpenAI, Anthropic and Google fell back to
  `ellmer::chat_openai("gpt-4o-mini")`, which sent the conversation to
  OpenAI whenever `OPENAI_API_KEY` was set.

- `run_r_code` and `run_bash` now tell the model when a command timed
  out or its subprocess failed, instead of failing internally or
  reporting a generic “Command failed”
  ([\#27](https://github.com/JamesHWade/deputy/issues/27)).

- `Agent$cost()` now returns `NA` when the cost of any request is
  unknown; its `complete` and `missing` fields tell a real zero from an
  unknown total. A run with a cost limit stops with reason
  `"cost_unavailable"` when its cost can’t be known, rather than
  enforcing an understated total
  ([\#29](https://github.com/JamesHWade/deputy/issues/29)).

- A run stops with reason `"tool_loop"` when the model keeps making the
  same tool call and gets the same result. Small differences in the
  model’s surrounding text don’t reset the count, but a changed result
  does, so polling still works
  ([\#34](https://github.com/JamesHWade/deputy/issues/34)).

- [`permissions_standard()`](https://jameshwade.github.io/deputy/reference/permissions_standard.md),
  and
  [`Permissions()`](https://jameshwade.github.io/deputy/reference/Permissions.md)
  policies that don’t set `r_code`, no longer allow running R code, and
  `tools_preset("standard")` no longer includes `run_r_code`. The
  built-in R and shell tools run code with your account’s access and are
  not sandboxed. For sandboxed R, new `tools_mcp_repl()` loads mcp-repl
  only with the `read-only` or `workspace-write` sandbox, and refuses
  missing, inherited, external or unrestricted sandbox settings
  ([\#32](https://github.com/JamesHWade/deputy/issues/32)).

- [`tools_web()`](https://jameshwade.github.io/deputy/reference/tools_web.md)
  now behaves as documented. Provider-run web search and fetch tools are
  checked against the `web` permission at registration, because Deputy
  can’t see their individual calls (so a `can_use_tool` callback can’t
  approve them either); other provider-side tools are refused. Narrowing
  permissions to remove web access removes these tools.

- [`tools_interactive()`](https://jameshwade.github.io/deputy/reference/tools_interactive.md)
  now takes a `callback` and `context` for its `ask_user` tool, so
  concurrent agents, such as one per Shiny session, each get their own
  handler. Without a handler, `ask_user` signals
  `deputy_human_input_unavailable`.
  [`set_ask_user_callback()`](https://jameshwade.github.io/deputy/reference/set_ask_user_callback.md)
  remains as a process-wide fallback for single-agent scripts
  ([\#76](https://github.com/JamesHWade/deputy/issues/76)).

## deputy 0.0.0.9000

- Streaming now emits `tool_start`, `tool_end`, `usage` and
  `file_checkpoint` events. Each run has a stable ID,
  `Agent$interrupt()` asks a running agent to stop, and `AgentResult`
  includes the run’s usage.
- New
  [`UsageLimits()`](https://jameshwade.github.io/deputy/reference/UsageLimits.md)
  and
  [`AgentUsage()`](https://jameshwade.github.io/deputy/reference/AgentUsage.md)
  track and limit requests, tool calls, input, output and total tokens,
  and estimated cost for each run. Subagents inherit the lead’s
  remaining limits, and their usage is added to the lead’s.
- New file checkpoints: Deputy’s write and edit tools save each file’s
  exact bytes before changing it, so the agent can rewind them. The lead
  and its subagents share one checkpoint journal per workspace, which
  has a size limit and is kept in saved sessions.
- Stricter permission checks: every file-writing tool respects the
  allowed write directory, and `"readonly"` mode denies unknown,
  writing, destructive and disallowed open-world tools. Loading a saved
  conversation keeps the agent’s own permissions, workspace and tools.
- When a `PostToolUse` hook replaces or suppresses a tool’s output,
  streamed tool events show the change too.
  `PermissionResultDeny(interrupt = TRUE)` now stops an active stream.
- New `run_shiny()` runs an agent for Shiny with the agent’s limits,
  file roots and checkpoints. It starts lazily, can be cancelled, and
  recovers from incomplete tool calls. While a run is active, loading a
  session, rewinding files or compacting is an error.
- MCP status reporting and more detailed subagent run metadata.
- Initial development version.
- Core `Agent` class with streaming `run()` and blocking `run_sync()`
  methods.
- Built-in tools: `tool_read_file`, `tool_write_file`,
  `tool_list_files`, `tool_run_r_code`, `tool_run_bash`,
  `tool_read_csv`.
- Tool bundles:
  [`tools_file()`](https://jameshwade.github.io/deputy/reference/tools_file.md),
  [`tools_code()`](https://jameshwade.github.io/deputy/reference/tools_code.md),
  [`tools_data()`](https://jameshwade.github.io/deputy/reference/tools_data.md),
  [`tools_all()`](https://jameshwade.github.io/deputy/reference/tools_all.md).
- Permissions with
  [`permissions_readonly()`](https://jameshwade.github.io/deputy/reference/permissions_readonly.md),
  [`permissions_standard()`](https://jameshwade.github.io/deputy/reference/permissions_standard.md),
  [`permissions_full()`](https://jameshwade.github.io/deputy/reference/permissions_full.md)
  and custom `Permissions`.
- Hooks with `HookMatcher` for the `PreToolUse`, `PostToolUse`, `Stop`,
  `UserPromptSubmit` and `PreCompact` events.
- Delegation with
  [`agent_definition()`](https://jameshwade.github.io/deputy/reference/agent_definition.md)
  and `LeadAgent`.
- Skills with
  [`skill_load()`](https://jameshwade.github.io/deputy/reference/skill_load.md),
  [`skill_create()`](https://jameshwade.github.io/deputy/reference/skill_create.md)
  and `Skill`.
- Saving and loading conversations with `Agent$save_session()` and
  `Agent$load_session()`.
- Works with any chat provider that ellmer supports.
