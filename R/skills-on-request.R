#' @include skills.R
NULL

# Skills the model loads when a task needs them. The host loads the files and
# offers the skills; `load_skill` only returns text the host already chose.

# A folder can hold any number of files; the model is told about this many.
skill_files_shown <- 50L

#' Let the model load skills when it needs them
#'
#' @description
#' Creates a `load_skill` tool that offers skills to the model. Each request
#' carries only the skills' names and descriptions. When a task matches one,
#' the model calls the tool and gets that skill's full text as the result.
#'
#' Use this when an agent has several skills and a task needs only some of
#' them. When a skill applies to every task, use `agent$load_skill()`, which
#' puts its text in the system prompt.
#'
#' @param skills A list of [Skill] objects, paths to skill directories or
#'   Markdown files, or a mix. Paths are loaded with [skill_load()], which runs
#'   the R files a skill's tools come from. Treat a skill like code you
#'   install: offer only skills whose text, tools and files you trust.
#' @return A named list of ellmer tools to register: `load_skill`, then the
#'   skills' own tools. An empty list if `skills` is empty.
#'
#' @details
#' Every skill needs a `description`, which is all the model has to choose by,
#' so say what the skill does and when to use it. A skill also needs a prompt
#' and a name that no other offered skill has. You get a warning if a skill
#' needs packages that aren't installed or, when you register the tools, a
#' different provider.
#'
#' Offer all of an agent's skills in one call, before its first run. The
#' skills' own tools are registered then too, so the system prompt and the tool
#' list stay the same when the model loads a skill. That keeps the provider's
#' prompt cache and the model's earlier reasoning valid.
#'
#' `load_skill` works in every permission mode, including `"readonly"` and
#' `"plan"`, because it only returns text you chose. If the permissions have a
#' `tool_allowlist`, add `"load_skill"` to it. Loading a skill doesn't change
#' what the agent may do: its tools are checked like any others, and
#' `allowed-tools` in a published skill grants nothing. Each load counts as one
#' tool call and usually takes one more model request.
#'
#' The model always gets a skill's whole text, even if it's longer than the
#' `max_tool_result_bytes` of the agent's [ContextPolicy]. Loading a skill
#' that's still in the conversation returns a short reminder instead. Once
#' compaction has removed the text, the model can load it again. To keep it
#' through `agent$microcompact()`, pass `keep_tools = "load_skill"`.
#'
#' If a skill's folder has other files, the text the model gets ends with their
#' names, as they were when you offered the skill. The model can open them only
#' if the agent has Deputy's `read_file` tool and permission to use it.
#'
#' To see which skills the model loaded, look for calls to `load_skill` in
#' [result_tool_calls()], or in the `tool_start` events of a stream; the
#' argument `name` says which. `agent$skills()` lists only skills loaded with
#' `agent$load_skill()`.
#'
#' For subagents, add the tools to `tools` in [agent_definition()].
#'
#' @seealso [skill_load()], [Skill], [Agent]
#' @examples
#' skills <- list(
#'   Skill(
#'     "code-review",
#'     description = "Review R code for correctness and style.",
#'     prompt = "List bugs first, then style, one line each."
#'   ),
#'   Skill(
#'     "release-notes",
#'     description = "Write release notes from a list of changes.",
#'     prompt = "Group changes by what users will notice."
#'   )
#' )
#' tools <- skills_on_request(skills)
#' names(tools)
#'
#' \dontrun{
#' agent <- Agent$new(
#'   ellmer::chat("anthropic/claude-sonnet-5-5"),
#'   tools = tools
#' )
#' agent$run_sync("Review this function: function(x) mean(x)")
#'
#' # Every skill in a directory
#' skills_on_request(skills_list("skills")$path)
#' }
#' @export
skills_on_request <- function(skills) {
  skills <- check_requested_skills(skills)
  if (length(skills) == 0L) {
    return(list())
  }
  for (skill in skills) {
    warn_unmet_skill_requirements(skill)
  }
  skill_tools <- unlist(
    lapply(skills, function(skill) skill$tools),
    recursive = FALSE
  )
  validate_tool_batch(c(list(new_skill_loader(skills)), skill_tools))
}

check_requested_skills <- function(skills, call = rlang::caller_env()) {
  if (S7::S7_inherits(skills, Skill)) {
    skills <- list(skills)
  }
  if (!is.list(skills) && !is.character(skills)) {
    cli_abort(
      "{.arg skills} must be a list of Skill objects or paths to skills.",
      call = call
    )
  }
  skills <- lapply(unname(as.list(skills)), function(skill) {
    if (is_nonempty_string(skill)) {
      skill <- skill_load(skill, check_requirements = FALSE)
    }
    if (!S7::S7_inherits(skill, Skill)) {
      cli_abort(
        "Each element of {.arg skills} must be a Skill object or a path to a skill.",
        call = call
      )
    }
    if (!nzchar(trimws(skill$description %||% ""))) {
      cli_abort(
        c(
          "Skill {.val {skill$name}} needs a description to be offered.",
          "i" = "The model chooses a skill by its description. Add a {.field description} to its {.file SKILL.md} front matter or {.file SKILL.yaml}, or to {.fn Skill}."
        ),
        call = call
      )
    }
    if (!nzchar(trimws(skill$prompt %||% ""))) {
      cli_abort(
        c(
          "Skill {.val {skill$name}} has no prompt for the model to load.",
          "i" = "Use {.code agent$load_skill()} for a skill that only has tools."
        ),
        call = call
      )
    }
    skill
  })
  names <- vapply(skills, function(skill) skill$name, character(1))
  repeated <- unique(names[duplicated(names)])
  if (length(repeated) > 0L) {
    cli_abort(
      "Offered skills must have different names. Repeated: {.val {repeated}}.",
      call = call
    )
  }
  stats::setNames(skills, names)
}

# `convert = FALSE` lets an agent with an `approval_dir` pause on the call.
new_skill_loader <- function(skills) {
  offered <- lapply(skills, function(skill) {
    list(skill = skill, files = skill_other_files(skill))
  })
  roster <- vapply(
    skills,
    function(skill) {
      paste0(
        "- ",
        skill$name,
        ": ",
        gsub("[[:space:]]+", " ", trimws(skill$description))
      )
    },
    character(1)
  )
  tool <- ellmer::tool(
    function(name) offered_skill_text(offered_skill(offered, name)),
    name = "load_skill",
    description = paste0(
      "Load a skill: instructions for one kind of task, written for you by ",
      "the people who set you up. When a task matches a skill below, load the ",
      "skill before you start, then follow its instructions. Load a skill ",
      "once; load it again only if its instructions are no longer in the ",
      "conversation.\n\nSkills:\n",
      paste(roster, collapse = "\n")
    ),
    arguments = list(
      name = ellmer::type_enum(names(offered), "Name of the skill")
    ),
    convert = FALSE,
    annotations = ellmer::tool_annotations(
      title = "Load skill",
      read_only_hint = TRUE,
      destructive_hint = FALSE,
      idempotent_hint = TRUE,
      open_world_hint = FALSE
    )
  )
  attr(tool, "deputy_internal_tool") <- deputy_skill_loader_marker
  attr(tool, "deputy_offered_skills") <- offered
  tool
}

is_skill_loader <- function(tool) {
  identical(
    attr(tool, "deputy_internal_tool", exact = TRUE),
    deputy_skill_loader_marker
  )
}

offered_skill <- function(offered, name) {
  if (!is_nonempty_string(name) || !name %in% names(offered)) {
    ellmer::tool_reject(paste0(
      "`name` must be one of these skills: ",
      paste(names(offered), collapse = ", "),
      "."
    ))
  }
  offered[[name]]
}

# `agent` runs its `load_skill` tool. What is loaded is read from the
# conversation, so it is right after compaction, in a restored session and in
# a clone.
load_offered_skill <- function(agent, tool, name) {
  entry <- offered_skill(
    attr(tool, "deputy_offered_skills", exact = TRUE),
    name
  )
  text <- offered_skill_text(entry, readable = can_read_skill_files(agent))
  if (tool_result_in_context(agent, text)) {
    return(paste0(
      "The instructions of skill `",
      entry$skill$name,
      "` are already in this conversation. Follow them. If you can't find ",
      "them, load the skill again."
    ))
  }
  text
}

tool_result_in_context <- function(agent, value) {
  for (turn in agent$get_context_turns()) {
    for (content in turn@contents) {
      if (
        S7::S7_inherits(content, ellmer::ContentToolResult) &&
          identical(content@value, value)
      ) {
        return(TRUE)
      }
    }
  }
  FALSE
}

offered_skill_text <- function(entry, readable = FALSE) {
  text <- paste0("# Skill: ", entry$skill$name, "\n\n", entry$skill$prompt)
  files <- entry$files
  if (length(files) == 0L) {
    return(text)
  }
  shown <- utils::head(files, skill_files_shown)
  more <- length(files) - length(shown)
  paste0(
    text,
    "\n\n## Other files in this skill's folder\n\n",
    if (readable) {
      paste0(
        "The folder is ",
        entry$skill$path,
        ". When the instructions call for one of these files, read it with ",
        "read_file, using its full path."
      )
    } else {
      "You have no tool that can open these files."
    },
    "\n\n",
    paste0("- ", shown, collapse = "\n"),
    if (more > 0L) paste0("\n- and ", more, " more")
  )
}

# Only the names are read, when the host offers the skill. A skill loaded from
# a lone Markdown file has no folder of its own. The R files its tools came
# from are code for the host, not something for the model to read.
skill_other_files <- function(skill) {
  if (is.null(skill$path)) {
    return(character())
  }
  files <- list.files(skill$path, recursive = TRUE)
  own <- tolower(files) %in% c("skill.md", "skill.yaml")
  if (!any(own)) {
    return(character())
  }
  sources <- lapply(skill$tools, attr, "deputy_skill_tool_file", exact = TRUE)
  paths <- normalizePath(
    file.path(skill$path, files),
    winslash = "/",
    mustWork = FALSE
  )
  files[!own & !paths %in% unlist(sources)]
}

# Whether the agent has Deputy's `read_file` and its policy allows the call.
# `can_use_tool` and hooks can still refuse one, so they are not asked here.
can_read_skill_files <- function(agent) {
  tool <- agent$get_tools()[["read_file"]]
  if (is.null(tool) || !is_native_tool(tool)) {
    return(FALSE)
  }
  permissions <- agent$permissions
  is.null(permission_check_tool_gating(permissions, "read_file")) &&
    S7::S7_inherits(
      permission_check_mode(
        permissions,
        "read_file",
        list(),
        list(tool_annotations = tool@annotations)
      ),
      PermissionResultAllow
    )
}

# Offering a skill can't know the provider, so registering the tool checks it.
warn_offered_skill_providers <- function(agent, tools) {
  for (tool in tools) {
    offered <- attr(tool, "deputy_offered_skills", exact = TRUE)
    for (entry in offered) {
      if (length(entry$skill$requires[["providers"]]) > 0L) {
        warn_skill_provider(entry$skill, skill_provider_name(agent))
      }
    }
  }
  invisible(NULL)
}
