# The probes. Each `run` makes its requests and hands the exchanges to a rule.
#
# `expected` is what the provider's page says and `source` is the page. `yes`
# and `no` say what each verdict means for deputy.

CLAUDE <- "https://platform.claude.com/docs/en/"
OPENAI <- "https://developers.openai.com/api/"
GOOGLE <- "https://aistudio.google.com/"
PAGES <- c(
  claude_prefix = paste0(
    CLAUDE,
    "build-with-claude/preserved-thinking/prefix-checks"
  ),
  claude_tools = paste0(
    CLAUDE,
    "build-with-claude/thinking/reference/tool-use"
  ),
  claude_blocks = paste0(CLAUDE, "build-with-claude/thinking/reference/blocks"),
  claude_results = paste0(
    CLAUDE,
    "agents-and-tools/tool-use/handle-tool-calls"
  ),
  claude_citations = paste0(CLAUDE, "build-with-claude/citations"),
  claude_api = paste0(CLAUDE, "api/messages/create"),
  openai_prefix = paste0(OPENAI, "docs/guides/keep-prefix-unchanged"),
  openai_tools = paste0(OPENAI, "docs/guides/function-calling"),
  openai_api = paste0(OPENAI, "reference/resources/responses/methods/create"),
  google_later = paste0(GOOGLE, "docs/mid-conversation-instructions"),
  google_thinking = paste0(GOOGLE, "docs/thinking"),
  google_tools = paste0(GOOGLE, "docs/function-calling"),
  google_api = paste0(GOOGLE, "api-reference/interactions-api")
)

# The first request of a conversation, after request `after`, that wasn't
# answered from a recording.
new_request <- function(ctx, lane, after = 0) {
  x <- Find(
    function(x) x$n > after && (x$live || x$reply$status == 0),
    ctx$exchanges(lane)
  )
  if (is.null(x)) {
    stop("nothing was sent after the recorded requests")
  }
  x
}

# Repeat a recording, make one edit, ask one more question.
after_edit <- function(ctx, recording, lane, probe, edit, ...) {
  agent <- ctx$resume(recording, lane, probe, ...)
  edit(agent)
  ctx$ask(agent, ASK_MORE)
  new_request(ctx, lane)
}
compact <- function(agent) agent$compact(keep_last = 2, summary = SUMMARY)

# Two more questions. Returns the first request of each.
two_questions <- function(ctx, agent, lane) {
  ctx$ask(agent, ASK_MORE)
  first <- new_request(ctx, lane)
  sent <- length(ctx$exchanges(lane))
  ctx$ask(agent, ASK_LAST)
  list(first, new_request(ctx, lane, after = sent))
}

# Repeat the first call of a recording and stop at a limit of one request, so
# deputy asks for an answer while that call is open.
wrap_up <- function(ctx, recording, lane, probe) {
  spec <- recording$spec
  ctx$open_lane(lane, probe, recording$exchanges[1])
  agent <- ctx$new_agent(lane, spec$chat, list(lookup_tool()))
  ctx$ask(agent, ASK_TOOL, limit = 1, wrap_up = TRUE)
  new_request(ctx, lane)
}
# The same request with no tools, as deputy sent it before #319.
without_tools <- function(ctx, x, lane, probe) {
  body <- x$body
  body$tools <- NULL
  ctx$open_lane(lane, probe)
  ctx$raw(lane, body)
  new_request(ctx, lane)
}

answer_type <- function() {
  ellmer::type_object(answer = ellmer::type_string("The answer."))
}
# Ask with an output type, and return the request for the structured result. If
# the question before it was refused, that is the request.
ask_structured <- function(ctx, agent, lane) {
  run <- ctx$ask(agent, ASK_MORE, type = answer_type())
  live <- Filter(function(x) x$live, ctx$exchanges(lane))
  x <- Find(
    function(x) {
      body <- x$body
      !x$reply$ok ||
        !is.null(
          body$output_config$format %||%
            body$text$format %||%
            body$response_format
        )
    },
    live
  )
  if (is.null(x)) {
    stop("no structured result was asked for")
  }
  if (x$reply$ok && inherits(run, "condition")) {
    stop("the provider answered, but deputy failed: ", conditionMessage(run))
  }
  x
}
structured_then_question <- function(ctx, recording, id) {
  agent <- ctx$resume(recording, id, id, cap = HISTORY_CAP)
  structured <- ask_structured(ctx, agent, id)
  sent <- length(ctx$exchanges(id))
  ctx$ask(agent, ASK_LAST)
  list(structured, new_request(ctx, id, after = sent))
}

# What deputy would send next, kept without sending it.
next_body <- function(ctx, recording, lane, probe) {
  agent <- ctx$resume(recording, lane, probe, capture = TRUE)
  ctx$ask(agent, ASK_MORE)
  x <- new_request(ctx, lane)
  if (x$reply$error$type != "harness_captured") {
    stop(x$reply$error$message)
  }
  x$body
}

ANSWER_SCHEMA <- list(
  type = "object",
  properties = list(answer = list(type = "string")),
  required = list("answer"),
  additionalProperties = FALSE
)

# A recording is ready when it holds what the probe needs. `clean` also needs
# its replies to have kept every block, or an edit can't be told apart.
with_recording <- function(ctx, name, then, clean = TRUE) {
  recording <- ctx$record(name)
  why <- recording$why %||% if (clean) recording$dirty
  if (is.null(why)) then(recording) else unclear(why)
}

# No edit: every reply of the recording kept every block.
judge_baseline <- function(ctx, name) {
  recording <- ctx$record(name)
  used <- recording$exchanges
  refused <- Find(is_binding_error, used)
  if (!is.null(refused)) {
    return(contradicted(describe_error(refused)))
  }
  if (!is.null(recording$why)) {
    return(unclear(recording$why))
  }
  if (!is.null(recording$dirty)) {
    reasons <- unlist(lapply(used, function(x) {
      vapply(x$reply$report, function(r) r$reason %||% "none given", "")
    }))
    return(contradicted(sprintf(
      "%d blocks listed: %s",
      length(reasons),
      paste(unique(reasons), collapse = ", ")
    )))
  }
  if (
    ctx$provider == "anthropic" &&
      !all(vapply(used, function(x) x$reply$has_report, NA))
  ) {
    return(unclear(
      "a reply holds no `input_transformations`, so nothing can be read from it"
    ))
  }
  if (any(vapply(used, only_current_turn, NA))) {
    return(unclear(CURRENT_TURN))
  }
  documented(sprintf("%d replies, nothing listed", length(used)))
}

# One edit after a recording, judged by which blocks the reply lists.
edit_probe <- function(id, name, edit, touches, ...) {
  chat <- list(...)
  function(ctx) {
    with_recording(ctx, name, function(recording) {
      x <- do.call(after_edit, c(list(ctx, recording, id, id, edit), chat))
      judge_report(ctx$provider, x, ctx$seen(), touches)
    })
  }
}

# A tool that returns a picture as the provider's own content block.
picture_probe <- function(id) {
  function(ctx) {
    ctx$open_lane(id, id)
    agent <- ctx$new_agent(
      id,
      list(effort = "low"),
      list(picture_tool(ctx$provider))
    )
    ctx$ask(
      agent,
      "Call `picture` once, then name the main color of the picture in one word."
    )
    got <- ctx$exchanges(id)
    judge_picture(got)
  }
}
judge_picture <- function(got) {
  why <- trouble(got[[1]])
  if (!is.null(why)) {
    return(unclear(why))
  }
  if (length(got) < 2) {
    return(unclear("the model didn't call the tool"))
  }
  x <- got[[2]]
  if (!grepl(RED, to_json(x$body), fixed = TRUE)) {
    return(unclear("the picture wasn't in the request"))
  }
  out <- judge_accepted(x)
  if (out$verdict != "as documented") {
    out
  } else if (grepl("\\bred\\b", x$reply$text, ignore.case = TRUE)) {
    documented("accepted, and the answer names the color")
  } else {
    unclear("accepted, but the answer doesn't name the color")
  }
}

# `tool_choice` left in a request that has no tools.
choice_probe <- function(id, choices) {
  function(ctx) {
    parts <- lapply(names(choices), function(name) {
      lane <- paste0(id, "-", name)
      ctx$open_lane(lane, id)
      agent <- ctx$new_agent(
        lane,
        list(effort = "low", tool_choice = choices[[name]])
      )
      ctx$ask(agent, "How many legs do three spiders have together?")
      x <- new_request(ctx, lane)
      body <- x$body
      if (
        length(body$tools) ||
          is.null(body$tool_choice %||% body$generation_config$tool_choice)
      ) {
        return(unclear("the request didn't hold a leftover `tool_choice`"))
      }
      judge_accepted(x)
    })
    do.call(combine, stats::setNames(parts, names(choices)))
  }
}

PROBES <- list(
  C1 = list(
    provider = "anthropic",
    question = "Does a tool round and a second question, with no edit, keep every thinking block?",
    expected = "Success, nothing listed",
    source = PAGES[["claude_prefix"]],
    yes = "deputy and ellmer send blocks back unharmed.",
    no = "ellmer or deputy alters the history. Fix that first: it blurs every other probe.",
    run = function(ctx) judge_baseline(ctx, "claude-base")
  ),
  C2 = list(
    provider = "anthropic",
    question = "Does a conversation survive deputy's compaction, and the question after that?",
    expected = "Both accepted. The first sends none of the earlier thinking, and the second keeps the thinking made since",
    source = PAGES[["claude_prefix"]],
    yes = "Compaction works on Claude. It costs the earlier thinking and nothing after it.",
    no = "Taking the thinking out isn't enough, so compaction still breaks a Claude conversation.",
    run = function(ctx) {
      with_recording(ctx, "claude-base", function(recording) {
        agent <- ctx$resume(recording, "C2", "C2", cap = HISTORY_CAP)
        compact(agent)
        two <- two_questions(ctx, agent, "C2")
        combine(
          `after compaction` = judge_left_out("anthropic", two[[1]]),
          `next question` = judge_report(
            "anthropic",
            two[[2]],
            ctx$seen(),
            "none"
          )
        )
      })
    }
  ),
  C3 = list(
    provider = "anthropic",
    question = "At Claude's default display, where ellmer sends no thinking back, do a tool round and compaction work?",
    expected = "Both accepted, nothing listed",
    source = PAGES[["claude_blocks"]],
    yes = "deputy's default Claude chats aren't affected, because ellmer sends no blocks.",
    no = "A refusal in the tool round means ellmer's default Claude tool loop fails now. One after compaction means hidden thinking gives no protection.",
    run = function(ctx) {
      recording <- ctx$record("claude-default")
      used <- recording$exchanges
      if (
        length(used) > 1 && !used[[2]]$reply$ok && is.null(trouble(used[[2]]))
      ) {
        return(contradicted(paste("tool round:", describe_error(used[[2]]))))
      }
      if (!is.null(recording$why)) {
        return(unclear(recording$why))
      }
      after <- after_edit(ctx, recording, "C3", "C3", compact)
      nothing <- function(x) {
        out <- judge_accepted(x)
        if (out$verdict == "as documented" && length(x$reply$report)) {
          contradicted(sprintf(
            "accepted, %d blocks listed",
            length(x$reply$report)
          ))
        } else {
          out
        }
      }
      out <- combine(
        `tool round` = nothing(used[[2]]),
        `after compaction` = nothing(after)
      )
      sent <- length(history("anthropic", used[[2]]$body)$marks)
      out$got <- sprintf("%s; %d blocks sent back", out$got, sent)
      out
    }
  ),
  C4 = list(
    provider = "anthropic",
    question = "When a run reaches its limit in an open tool round, does deputy's request for an answer keep every thinking block? What if it had taken the tools away?",
    expected = "As deputy sends it: success, nothing listed. Without the tools: 400",
    source = PAGES[["claude_prefix"]],
    yes = "Wrap-up costs nothing on Claude, and deputy is right to keep the tools.",
    no = "If deputy's request lost blocks or was refused, wrap-up needs another design. If the one without tools was accepted, Claude checks less than its page says.",
    run = function(ctx) {
      with_recording(ctx, "claude-base", function(recording) {
        wrapped <- wrap_up(ctx, recording, "C4", "C4")
        gone <- without_tools(ctx, wrapped, "C4-gone", "C4")
        combine(
          `as sent` = judge_report("anthropic", wrapped, ctx$seen(), "none"),
          `tools gone` = judge_refused("anthropic", gone, ctx$seen())
        )
      })
    }
  ),
  C5 = list(
    provider = "anthropic",
    question = "Can deputy ask for a structured result after a tool round, and does the earlier thinking work again in the next question?",
    expected = "Both accepted. The structured request sends no thinking, and the next question sends it again with nothing listed",
    source = PAGES[["claude_prefix"]],
    yes = "`type =` works on Claude after a tool call and costs no later request its thinking.",
    no = "If the structured request was refused, `type =` fails on Claude after a tool call. If the next one lost blocks, they should stay out.",
    run = function(ctx) {
      with_recording(ctx, "claude-base", function(recording) {
        two <- structured_then_question(ctx, recording, "C5")
        combine(
          `structured result` = judge_left_out("anthropic", two[[1]]),
          `next question` = judge_report(
            "anthropic",
            two[[2]],
            ctx$seen(),
            "none"
          )
        )
      })
    }
  ),
  C6 = list(
    provider = "anthropic",
    question = "Does an open tool round keep its thinking when deputy saves a large result and sends a reference to it?",
    expected = "Success, nothing listed",
    source = PAGES[["claude_prefix"]],
    yes = "Offering the reader tool from the start keeps the thinking.",
    no = "A saved result still costs the open round's thinking.",
    run = function(ctx) {
      with_recording(ctx, "claude-base", function(recording) {
        ctx$open_lane("C6", "C6", recording$exchanges[1])
        long <- paste(
          sprintf("Bin %d of part 28: 1 in stock.", 1:120),
          collapse = "\n"
        )
        agent <- ctx$new_agent(
          "C6",
          recording$spec$chat,
          list(lookup_tool(long)),
          result_bytes = 1000
        )
        ctx$ask(agent, ASK_TOOL, limit = 2)
        x <- new_request(ctx, "C6")
        if (!grepl("deputy://tool-result", to_json(x$body), fixed = TRUE)) {
          return(unclear("deputy didn't save the result"))
        }
        judge_report("anthropic", x, ctx$seen(), "none")
      })
    }
  ),
  C7 = list(
    provider = "anthropic",
    question = "Does one more line in the system prompt cost all earlier thinking?",
    expected = "Success with `drop_block`, every block listed",
    source = PAGES[["claude_prefix"]],
    yes = "deputy is right to leave the system prompt alone and add to the end.",
    no = "Changing the system prompt is safer than the page says.",
    run = edit_probe(
      "C7",
      "claude-base",
      function(agent) {
        agent$set_system_prompt(paste0(
          SYSTEM,
          "\nThe warehouse is in the north."
        ))
      },
      "all",
      binding = "drop_block"
    )
  ),
  C8 = list(
    provider = "anthropic",
    question = "Which thinking does clearing an old tool result cost?",
    expected = "Success with `drop_block`, only blocks after the cleared result listed",
    source = PAGES[["claude_prefix"]],
    yes = "Clearing old results costs the thinking after them and no more.",
    no = "Clearing costs a different set of blocks than the page says.",
    run = edit_probe(
      "C8",
      "claude-base",
      function(agent) agent$microcompact(),
      "some",
      binding = "drop_block"
    )
  ),
  C9 = list(
    provider = "anthropic",
    question = "Can a request ask for structured output if the tools stay?",
    expected = "Success, nothing listed",
    source = PAGES[["claude_prefix"]],
    yes = "Structured results could keep their thinking if ellmer could send the tools with an output type.",
    no = "Structured output counts as an edit even with the tools kept.",
    run = function(ctx) {
      with_recording(ctx, "claude-base", function(recording) {
        body <- next_body(ctx, recording, "C9-body", "C9")
        body$output_config$format <- list(
          type = "json_schema",
          schema = ANSWER_SCHEMA
        )
        ctx$open_lane("C9", "C9")
        ctx$raw("C9", body)
        judge_report("anthropic", new_request(ctx, "C9"), ctx$seen(), "none")
      })
    }
  ),
  C10 = list(
    provider = "anthropic",
    question = "Does Claude read a picture inside a tool result that ellmer sends as a raw block?",
    expected = "Accepted, and the answer names the color",
    source = PAGES[["claude_results"]],
    yes = "Tools can return pictures as raw blocks today.",
    no = "Pictures need another route into the conversation.",
    run = picture_probe("C10")
  ),
  C11 = list(
    provider = "anthropic",
    question = "Is a leftover `tool_choice` harmless when a request has no tools?",
    expected = "Accepted. The page names no error, so this is a weak expectation",
    source = PAGES[["claude_api"]],
    yes = "Removing tools doesn't also need `tool_choice` removed.",
    no = "deputy must drop `tool_choice` whenever it removes the tools.",
    run = choice_probe(
      "C11",
      list(auto = list(type = "auto", disable_parallel_tool_use = TRUE))
    )
  ),
  C12 = list(
    provider = "anthropic",
    question = "Can a cited answer be sent back without its citations, as ellmer does?",
    expected = "Accepted, nothing listed",
    source = PAGES[["claude_citations"]],
    yes = "Dropping citations costs nothing.",
    no = "ellmer's missing citations break or weaken the conversation.",
    run = function(ctx) {
      with_recording(ctx, "claude-cited", function(recording) {
        x <- cited_question(ctx, recording)
        if (!recording$exchanges[[2]]$reply$citations) {
          return(unclear("the recorded answer held no citations"))
        }
        out <- judge_report("anthropic", x, ctx$seen(), "none")
        if (is.null(trouble(x)) && !x$reply$ok) {
          contradicted(describe_error(x))
        } else {
          out
        }
      })
    }
  ),
  C13 = list(
    provider = "anthropic",
    question = "Do citations count as part of an earlier message? This puts them back after a reply that was made without them.",
    expected = "Success with `drop_block`, the later block listed",
    source = PAGES[["claude_prefix"]],
    yes = "If ellmer starts sending citations, running conversations lose thinking once.",
    no = "Citations aren't compared, so ellmer can start sending them at any time.",
    run = function(ctx) {
      with_recording(ctx, "claude-cited", function(recording) {
        cited <- recording$exchanges[[2]]$reply
        if (!cited$citations) {
          return(unclear("the recorded answer held no citations"))
        }
        x <- cited_question(ctx, recording)
        if (!x$reply$ok) {
          return(unclear(paste(
            "the question before it failed:",
            describe_error(x)
          )))
        }
        if (!length(x$reply$signatures)) {
          return(unclear(
            "the reply made without citations held no signed thinking"
          ))
        }
        body <- restore_citations(x$body, cited$content)
        body$messages <- c(
          body$messages,
          list(
            list(role = "assistant", content = x$reply$content),
            list(
              role = "user",
              content = list(list(type = "text", text = "Which part rusts?"))
            )
          )
        )
        ctx$open_lane("C13", "C13")
        ctx$raw("C13", body)
        judge_report("anthropic", new_request(ctx, "C13"), ctx$seen(), "some")
      })
    }
  ),
  H1 = list(
    provider = "anthropic",
    question = "On Haiku 5.5, does a changed system prompt fail the request or only get reported?",
    expected = "A 400, or success with every block listed as `thinking_mismatch_allowed`",
    source = PAGES[["claude_prefix"]],
    yes = "Shows which of the two documented results this account gets today. Anthropic promises nothing about later requests.",
    no = "Haiku 5.5 doesn't check the way the page says.",
    run = function(ctx) {
      with_recording(ctx, "haiku-base", function(recording) {
        x <- after_edit(ctx, recording, "H1", "H1", function(agent) {
          agent$set_system_prompt(paste0(
            SYSTEM,
            "\nThe warehouse is in the north."
          ))
        })
        if (is_binding_error(x)) {
          return(documented("400, bound to a different conversation"))
        }
        out <- judge_report("anthropic", x, ctx$seen(), "all")
        types <- unique(vapply(x$reply$report, `[[`, "", "type"))
        if (
          out$verdict == "as documented" &&
            !identical(types, "thinking_mismatch_allowed")
        ) {
          return(contradicted(paste0(
            out$got,
            " as ",
            paste(types, collapse = ", ")
          )))
        }
        if (length(types)) {
          out$got <- paste0(out$got, " as ", paste(types, collapse = ", "))
        }
        out
      })
    }
  ),
  O1 = list(
    provider = "openai",
    question = "Does a tool round and a second question, with no edit, keep every reasoning item?",
    expected = "Success, nothing listed",
    source = PAGES[["openai_prefix"]],
    yes = "deputy and ellmer send items back unharmed.",
    no = "The items ellmer rebuilds already cost reasoning. Fix that first.",
    run = function(ctx) judge_baseline(ctx, "openai-base")
  ),
  O2 = list(
    provider = "openai",
    question = "What does deputy's compaction cost?",
    expected = "Success, every kept item listed as `prefix_mismatch`",
    source = PAGES[["openai_prefix"]],
    yes = "Compaction works on OpenAI, at the cost of the kept turns' reasoning.",
    no = "Compaction is safe here, or costs other items than the page says.",
    run = edit_probe("O2", "openai-base", compact, "all")
  ),
  O3 = list(
    provider = "openai",
    question = "Does adding one tool cost all earlier reasoning?",
    expected = "Success, every item listed. The prefix page names `tools`; the reasoning page doesn't",
    source = PAGES[["openai_prefix"]],
    yes = "deputy is right not to add a tool by itself. A host that adds one pays with the reasoning.",
    no = "Adding a tool is safe on OpenAI.",
    run = edit_probe(
      "O3",
      "openai-base",
      function(agent) agent$register_tool(reorder_tool()),
      "all"
    )
  ),
  O4 = list(
    provider = "openai",
    question = "When a run reaches its limit in an open tool round, does deputy's request for an answer keep every reasoning item? What if it had taken the tools away?",
    expected = "As deputy sends it: nothing listed. Without the tools: every item listed",
    source = PAGES[["openai_prefix"]],
    yes = "Wrap-up costs nothing on OpenAI, and deputy is right to keep the tools.",
    no = "If deputy's request lost items, wrap-up always costs reasoning. If the one without tools lost none, OpenAI checks less than its page says.",
    run = function(ctx) {
      with_recording(ctx, "openai-base", function(recording) {
        wrapped <- wrap_up(ctx, recording, "O4", "O4")
        gone <- without_tools(ctx, wrapped, "O4-gone", "O4")
        combine(
          `as sent` = judge_report("openai", wrapped, ctx$seen(), "none"),
          `tools gone` = judge_report("openai", gone, ctx$seen(), "all")
        )
      })
    }
  ),
  O5 = list(
    provider = "openai",
    question = "Does one more line in the system prompt cost all earlier reasoning?",
    expected = "Success, every item listed. ellmer sends the prompt as the first input item",
    source = PAGES[["openai_prefix"]],
    yes = "deputy is right to leave the system prompt alone and add to the end.",
    no = "Changing the system prompt is safer than the page says.",
    run = edit_probe(
      "O5",
      "openai-base",
      function(agent) {
        agent$set_system_prompt(paste0(
          SYSTEM,
          "\nThe warehouse is in the north."
        ))
      },
      "all"
    )
  ),
  O6 = list(
    provider = "openai",
    question = "Which reasoning does clearing an old tool result cost?",
    expected = "Success, only items after the cleared result listed",
    source = PAGES[["openai_prefix"]],
    yes = "Clearing old results costs the reasoning after them and no more.",
    no = "Clearing costs a different set of items than the page says.",
    run = edit_probe(
      "O6",
      "openai-base",
      function(agent) agent$microcompact(),
      "some"
    )
  ),
  O7 = list(
    provider = "openai",
    question = "Does asking for structured output cost reasoning, even with the tools kept?",
    expected = "Success, every item listed. The prefix page names `text.format`; the reasoning page doesn't",
    source = PAGES[["openai_prefix"]],
    yes = "Structured output costs reasoning. A `configuration_update` item is the documented way around it.",
    no = "Structured output is safe if the tools stay.",
    run = function(ctx) {
      with_recording(ctx, "openai-base", function(recording) {
        body <- next_body(ctx, recording, "O7-body", "O7")
        body$text$format <- list(
          type = "json_schema",
          name = "answer",
          strict = TRUE,
          schema = ANSWER_SCHEMA
        )
        ctx$open_lane("O7", "O7")
        ctx$raw("O7", body)
        judge_report("openai", new_request(ctx, "O7"), ctx$seen(), "all")
      })
    }
  ),
  O8 = list(
    provider = "openai",
    question = "Can an instruction be added later in the conversation at no cost?",
    expected = "Success, nothing listed",
    source = PAGES[["openai_prefix"]],
    yes = "A later `SystemTurn` is a safe way to add instructions.",
    no = "ellmer has no safe way to add instructions on OpenAI.",
    run = function(ctx) {
      with_recording(ctx, "openai-base", function(recording) {
        agent <- ctx$resume(recording, "O8", "O8")
        chat <- do.call(ctx$chat, c(list("O8", PROBE_CAP), recording$spec$chat))
        chat$set_tools(agent$get_tools())
        later <- ellmer::SystemTurn("The warehouse is in the north.")
        chat$set_turns(c(agent$get_turns(), list(later)))
        try(chat$chat(ASK_MORE), silent = TRUE)
        x <- new_request(ctx, "O8")
        roles <- unlist(lapply(x$body$input, `[[`, "role"))
        if (sum(roles %in% c("system", "developer")) != 2) {
          return(unclear("ellmer didn't send the later instruction"))
        }
        judge_report("openai", x, ctx$seen(), "none")
      })
    }
  ),
  O9 = list(
    provider = "openai",
    question = "Does compaction cost the same when no reasoning summary was asked for?",
    expected = "Success, every kept item listed as `prefix_mismatch`",
    source = PAGES[["openai_prefix"]],
    yes = "Hiding the summary gives no protection on OpenAI, unlike on Claude.",
    no = "Whether a summary is visible matters on OpenAI too.",
    run = edit_probe("O9", "openai-plain", compact, "all")
  ),
  O10 = list(
    provider = "openai",
    question = "Does GPT-6.2 Sol read a picture inside a tool result that ellmer sends as a raw block?",
    expected = "Accepted, and the answer names the color",
    source = PAGES[["openai_tools"]],
    yes = "Tools can return pictures as raw blocks today.",
    no = "Pictures need another route into the conversation.",
    run = picture_probe("O10")
  ),
  O11 = list(
    provider = "openai",
    question = "Is a leftover `tool_choice` harmless when a request has no tools?",
    expected = "Accepted. The page names no error, so this is a weak expectation",
    source = PAGES[["openai_api"]],
    yes = "Removing tools doesn't also need `tool_choice` removed.",
    no = "deputy must drop `tool_choice` whenever it removes the tools.",
    run = choice_probe("O11", list(auto = "auto", required = "required"))
  ),
  O12 = list(
    provider = "openai",
    question = "What does deputy's structured result cost after a tool round, and does the earlier reasoning work again in the next question?",
    expected = "Both accepted. The structured request lists every item, and the next question only the one made without the tools",
    source = PAGES[["openai_prefix"]],
    yes = "`type =` works on OpenAI after a tool call. Only the structured request goes without its reasoning.",
    no = "Structured results cost other items than the page says.",
    run = function(ctx) {
      with_recording(ctx, "openai-base", function(recording) {
        two <- structured_then_question(ctx, recording, "O12")
        combine(
          `structured result` = judge_report(
            "openai",
            two[[1]],
            ctx$seen(),
            "all"
          ),
          `next question` = judge_report(
            "openai",
            two[[2]],
            ctx$seen(),
            "some"
          )
        )
      })
    }
  ),
  G1 = list(
    provider = "gemini",
    question = "When a run reaches its limit in an open tool round, does Gemini accept deputy's request for an answer?",
    expected = "Accepted",
    source = PAGES[["google_later"]],
    yes = "Wrap-up works on Gemini, with a user message right after a tool result.",
    no = "A run that reaches its limit on Gemini ends without an answer.",
    run = function(ctx) {
      # The recording is the control: the same result was accepted without the
      # message that asks for an answer.
      with_recording(ctx, "gemini-base", function(recording) {
        judge_accepted(wrap_up(ctx, recording, "G1", "G1"))
      })
    }
  ),
  G2 = list(
    provider = "gemini",
    question = "Does a Gemini conversation survive deputy's compaction?",
    expected = "Accepted",
    source = PAGES[["google_thinking"]],
    yes = "Compaction doesn't break Gemini. This doesn't show the thoughts were used, because Gemini reports nothing.",
    no = "Gemini checks more than it documents.",
    run = function(ctx) {
      with_recording(ctx, "gemini-base", function(recording) {
        judge_accepted(after_edit(ctx, recording, "G2", "G2", compact))
      })
    }
  ),
  G3 = list(
    provider = "gemini",
    question = "Does Gemini 4 Neon read a picture inside a tool result that ellmer sends as a raw block?",
    expected = "Accepted, and the answer names the color",
    source = PAGES[["google_tools"]],
    yes = "Tools can return pictures as raw blocks today.",
    no = "Pictures need another route into the conversation.",
    run = picture_probe("G3")
  ),
  G4 = list(
    provider = "gemini",
    question = "Is a leftover `tool_choice` harmless when a request has no tools?",
    expected = "Accepted. The page names no error, so this is a weak expectation",
    source = PAGES[["google_api"]],
    yes = "Removing tools doesn't also need `tool_choice` removed.",
    no = "deputy must drop `tool_choice` whenever it removes the tools.",
    run = choice_probe("G4", list(auto = "auto", any = "any"))
  ),
  G5 = list(
    provider = "gemini",
    question = "Can deputy ask for a structured result after a tool call? ellmer sends that request without the tools.",
    expected = "400: the history must match the request's `tools`",
    source = PAGES[["google_later"]],
    yes = "`type =` fails on Gemini after any tool call, and deputy needs another way to ask.",
    no = "Structured results work on Gemini after a tool call.",
    run = function(ctx) {
      with_recording(ctx, "gemini-base", function(recording) {
        agent <- ctx$resume(recording, "G5", "G5", cap = HISTORY_CAP)
        x <- ask_structured(ctx, agent, "G5")
        if (length(x$body$tools)) {
          return(unclear("the request still had its tools"))
        }
        out <- judge_accepted(x)
        if (out$verdict == "as documented") {
          contradicted("accepted")
        } else if (out$verdict == "inconclusive") {
          out
        } else if (
          grepl("tool|function", x$reply$error$message, ignore.case = TRUE)
        ) {
          documented(describe_error(x))
        } else {
          unclear(describe_error(x))
        }
      })
    }
  )
)

# The third question of the cited conversation, asked once for C12 and C13.
cited_question <- function(ctx, recording) {
  if (!length(Filter(function(x) x$lane == "C12", ctx$seen()))) {
    # C13 needs the thinking of this reply, so it isn't held to the lower cap.
    agent <- ctx$resume(recording, "C12", "C12", cap = HISTORY_CAP)
    ctx$ask(
      agent,
      "Is that shelf dry? Work out from the notes whether part 28 will rust there."
    )
  }
  new_request(ctx, "C12")
}
restore_citations <- function(body, cited) {
  for (i in seq_along(body$messages)) {
    content <- body$messages[[i]]$content
    for (j in seq_along(content)) {
      from <- Find(
        function(block) {
          !is.null(block$citations) && identical(block$text, content[[j]]$text)
        },
        cited
      )
      if (!is.null(from)) body$messages[[i]]$content[[j]] <- from
    }
  }
  body
}
