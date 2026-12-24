# Policy evaluation is separate from the read-only Permissions value.

# A denial's reason goes to the model as the call's result, and to the host in
# hooks, notifications and permissions_check(). So it states the facts, with
# the names of the tool and of the setting that decided, and one fact has one
# wording in every mode.
permission_denied_text <- function(tool_name, because) {
  paste0("`", tool_name, "` is not allowed: ", because, ".")
}

permission_readonly_text <- function(tool_name) {
  permission_denied_text(
    tool_name,
    "this agent is in readonly mode and can only read"
  )
}

permission_plan_text <- function(tool_name) {
  permission_denied_text(
    tool_name,
    "this agent is in plan mode and can only use tools marked read-only"
  )
}

permission_open_world_text <- function(tool_name) {
  permission_denied_text(
    tool_name,
    "it may reach outside systems, and this agent has no web access"
  )
}

permission_write_path_text <- function(permissions, problem = NULL) {
  paste0(
    if (!is.null(problem)) paste0("File writing ", problem, ". "),
    "Files can only be written inside ",
    permissions@file_write
  )
}

permission_unchecked_text <- "This call could not be checked, so it is not allowed"

permission_normalize_tool_names <- function(names_vec) {
  if (is.null(names_vec)) {
    return(NULL)
  }
  out <- trimws(as.character(names_vec))
  out <- out[nchar(out) > 0]
  unique(out)
}

permission_tool_name_in_list <- function(tool_name, names_vec) {
  if (is.null(names_vec) || length(names_vec) == 0) {
    return(FALSE)
  }
  tool_id <- normalize_native_tool_id(tool_name)
  if (is.na(tool_id)) {
    return(FALSE)
  }
  candidate_ids <- unique(vapply(
    names_vec,
    normalize_native_tool_id,
    character(1)
  ))
  tool_id %in% candidate_ids
}

permission_is_prompt_tool <- function(permissions, tool_name) {
  if (is.null(permissions@permission_prompt_tool_name)) {
    return(FALSE)
  }
  permission_tool_name_in_list(
    tool_name,
    permissions@permission_prompt_tool_name
  )
}

permission_gating_reason <- function(permissions, tool_name, base_reason) {
  reason <- base_reason
  if (permission_prompt_is_available(permissions)) {
    reason <- paste0(
      reason,
      " Use ",
      permissions@permission_prompt_tool_name,
      " to request approval."
    )
  }
  reason
}

permission_prompt_is_available <- function(permissions) {
  prompt <- permissions@permission_prompt_tool_name
  if (is.null(prompt)) {
    return(FALSE)
  }
  if (permission_tool_name_in_list(prompt, permissions@tool_denylist)) {
    return(FALSE)
  }
  if (
    !is.null(permissions@tool_allowlist) &&
      !permission_tool_name_in_list(prompt, permissions@tool_allowlist)
  ) {
    return(FALSE)
  }
  TRUE
}

# Deputy's own tools that only read what the agent already has: the reader of
# its offloaded results and the search over its tools on request.
permission_is_allowlist_exempt <- function(tool_name, context) {
  marker <- context$.deputy_internal_tool
  identical(marker, deputy_tool_search_marker) ||
    (identical(marker, deputy_tool_result_reader_marker) &&
      identical(
        normalize_native_tool_id(tool_name),
        "deputy_read_tool_result"
      ))
}

# An agent's own delegation tool: a LeadAgent's delegate_to_agent, or a
# delegation_tool() or graph route tool that calls a retained agent. Each is
# identified by Deputy's private marker rather than by its name, which any
# registered tool could use.
permission_is_own_delegation <- function(tool_name, context) {
  marker <- context$.deputy_internal_tool
  identical(marker, deputy_composition_tool_marker) ||
    (identical(marker, deputy_delegation_tool_marker) &&
      identical(normalize_native_tool_id(tool_name), "delegate_to_agent"))
}

# The `load_skill` tool from skills_on_request(), identified the same way.
permission_is_skill_loader <- function(context) {
  identical(context$.deputy_internal_tool, deputy_skill_loader_marker)
}

permission_check_tool_gating <- function(
  permissions,
  tool_name,
  allowlist_exempt = FALSE
) {
  if (permission_tool_name_in_list(tool_name, permissions@tool_denylist)) {
    return(PermissionResultDeny(
      reason = permission_gating_reason(
        permissions,
        tool_name,
        permission_denied_text(tool_name, "it is on the tool_denylist")
      )
    ))
  }

  if (!is.null(permissions@tool_allowlist) && !isTRUE(allowlist_exempt)) {
    if (!permission_tool_name_in_list(tool_name, permissions@tool_allowlist)) {
      return(PermissionResultDeny(
        reason = permission_gating_reason(
          permissions,
          tool_name,
          permission_denied_text(tool_name, "it is not on the tool_allowlist")
        )
      ))
    }
  }

  NULL
}

permission_is_write_tool <- function(tool_name) {
  normalize_native_tool_id(tool_name) %in%
    c(
      "write_file",
      "edit_file",
      "multi_edit",
      "run_bash",
      "run_r_code",
      "install_package"
    )
}

permission_check_callback <- function(
  permissions,
  tool_name,
  tool_input,
  context
) {
  if (is.null(permissions@can_use_tool)) {
    return(NULL)
  }

  result <- tryCatch(
    permissions@can_use_tool(tool_name, tool_input, context),
    error = function(e) {
      cli_warn(c(
        "Permission callback failed, denying for safety",
        "x" = "{conditionMessage(e)}"
      ))
      PermissionResultDeny(reason = permission_unchecked_text)
    }
  )
  if (S7::S7_inherits(result, PermissionResult)) {
    return(result)
  }

  cli_warn("Permission callback returned invalid type, denying for safety")
  PermissionResultDeny(reason = permission_unchecked_text)
}

permission_apply_callback_veto <- function(
  permissions,
  tool_name,
  tool_input,
  context
) {
  permission_check_callback(
    permissions,
    tool_name,
    tool_input,
    context
  ) %||%
    PermissionResultAllow()
}

permission_check_tool_specific <- function(
  permissions,
  tool_name,
  tool_input,
  context
) {
  if (is_mcp_tool_context(context)) {
    return(
      permission_check_mcp_console(
        permissions,
        tool_name,
        tool_input,
        context
      ) %||%
        permission_check_annotation_capabilities(
          permissions,
          tool_name,
          context
        )
    )
  }
  result <- permission_check_named_capability(
    permissions,
    tool_name,
    tool_input,
    context
  )
  # A tool that only shares a native name keeps the name's restrictions but
  # not its grant: it must also pass the conservative annotation checks.
  if (
    permission_trusts_native_name(context) ||
      !S7::S7_inherits(result, PermissionResultAllow)
  ) {
    return(result)
  }
  permission_check_annotation_capabilities(permissions, tool_name, context)
}

# The directory a write tool's path was checked against. This mirrors
# `permission_check_named_capability()`: a standard-mode policy with a
# directory grant checks the path of every non-MCP tool with a native write
# name. NULL when no directory check applied, as in full mode.
permission_enforced_write_root <- function(permissions, tool_name, context) {
  if (
    permissions@mode %in%
      c("full", "readonly", "plan") ||
      !is.character(permissions@file_write) ||
      is_mcp_tool_context(context) ||
      !normalize_native_tool_id(tool_name) %in%
        c("write_file", "edit_file", "multi_edit")
  ) {
    return(NULL)
  }
  permissions@file_write
}

permission_check_named_capability <- function(
  permissions,
  tool_name,
  tool_input,
  context
) {
  tool_id <- normalize_native_tool_id(tool_name)

  # File read tools
  if (is_permission_file_read_tool(tool_name)) {
    if (!permissions@file_read) {
      return(PermissionResultDeny(reason = "File reading is not allowed"))
    }
    return(PermissionResultAllow())
  }

  # File write tools
  if (
    tool_id %in%
      c(
        "write_file",
        "edit_file",
        "multi_edit"
      )
  ) {
    if (isFALSE(permissions@file_write)) {
      return(PermissionResultDeny(reason = "File writing is not allowed"))
    }

    # Check directory restriction
    if (is.character(permissions@file_write)) {
      path <- tool_input$path
      if (
        is.null(path) ||
          !is.character(path) ||
          length(path) != 1 ||
          is.na(path) ||
          !nzchar(trimws(path))
      ) {
        return(PermissionResultDeny(
          reason = permission_write_path_text(permissions, "needs a path")
        ))
      }

      # Check for path traversal attempts first
      if (has_path_traversal(path)) {
        return(PermissionResultDeny(
          reason = permission_write_path_text(
            permissions,
            "cannot use a path with `..` or `~`"
          )
        ))
      }

      # Tool paths are interpreted by the agent relative to its configured
      # working directory, which may differ from the R process directory.
      # Resolve the same way here before checking containment so permission
      # validation and eventual tool execution agree.
      path_for_check <- path
      if (!is_absolute_path(path)) {
        working_dir <- context$working_dir %||% getwd()
        if (
          !is.character(working_dir) ||
            length(working_dir) != 1 ||
            is.na(working_dir) ||
            !nzchar(trimws(working_dir))
        ) {
          return(PermissionResultDeny(
            reason = permission_write_path_text(
              permissions,
              "needs an absolute path"
            )
          ))
        }

        working_dir <- expand_and_normalize(working_dir)
        if (is.na(working_dir)) {
          return(PermissionResultDeny(
            reason = permission_write_path_text(
              permissions,
              "needs an absolute path"
            )
          ))
        }
        path_for_check <- file.path(working_dir, path)
      }

      # Then check if within allowed directory
      if (
        !is_path_within_permission_root(
          path_for_check,
          permissions@file_write
        )
      ) {
        return(PermissionResultDeny(
          reason = permission_write_path_text(permissions)
        ))
      }
    }

    return(PermissionResultAllow())
  }

  # Bash tools
  if (identical(tool_id, "run_bash")) {
    if (!permissions@bash) {
      return(PermissionResultDeny(
        reason = "Bash command execution is not allowed"
      ))
    }
    return(PermissionResultAllow())
  }

  # R code tools
  if (identical(tool_id, "run_r_code")) {
    if (!permissions@r_code) {
      return(PermissionResultDeny(
        reason = "R code execution is not allowed"
      ))
    }
    return(PermissionResultAllow())
  }

  # Web tools
  if (tool_id %in% c("web_search", "web_fetch")) {
    if (!permissions@web) {
      return(PermissionResultDeny(reason = "Web access is not allowed"))
    }
    return(PermissionResultAllow())
  }

  # Package installation
  if (identical(tool_id, "install_package")) {
    if (!permissions@install_packages) {
      return(PermissionResultDeny(
        reason = "Package installation is not allowed"
      ))
    }
    return(PermissionResultAllow())
  }

  permission_check_annotation_capabilities(permissions, tool_name, context)
}

# MCP Console submits code with shell-class capability. Its dependency
# preparation runs outside the worker sandbox with server permissions, so a
# call that declares requirements also needs the package-installation grant.
permission_check_mcp_console <- function(
  permissions,
  tool_name,
  tool_input,
  context
) {
  execution <- context$tool_metadata$source$execution
  if (!identical(execution$backend, "mcp-console")) {
    return(NULL)
  }
  if (!isTRUE(permissions@bash)) {
    return(PermissionResultDeny(
      reason = permission_denied_text(
        tool_name,
        "it runs code, and this agent may not run shell commands (bash)"
      )
    ))
  }
  if (mcp_console_has_requirements(tool_input)) {
    if (!isTRUE(permissions@install_packages)) {
      return(PermissionResultDeny(
        reason = paste(
          "Package installation is not allowed.",
          "Send the code without `requirements`."
        )
      ))
    }
  }
  NULL
}

permission_check_annotation_capabilities <- function(
  permissions,
  tool_name,
  context
) {
  # Unknown and MCP tools use conservative defaults for missing annotations.
  annotations <- effective_tool_annotations(context$tool_annotations)
  if (
    isTRUE(annotations$destructive_hint) &&
      isFALSE(permissions@file_write) &&
      !permissions@bash
  ) {
    return(PermissionResultDeny(
      reason = permission_denied_text(
        tool_name,
        paste(
          "it may change or delete things for good,",
          "and this agent may not write files or run commands"
        )
      )
    ))
  }
  # External access needs its capability even for read-only tools.
  if (isTRUE(annotations$open_world_hint) && !permissions@web) {
    return(PermissionResultDeny(
      reason = permission_open_world_text(tool_name)
    ))
  }

  # The tool passed the effective annotation capability checks.
  PermissionResultAllow()
}

permission_check_plan_mode <- function(
  permissions,
  tool_name,
  tool_input,
  context
) {
  annotations <- context$tool_annotations

  if (!is_mcp_tool_context(context) && permission_is_write_tool(tool_name)) {
    return(PermissionResultDeny(
      reason = permission_plan_text(tool_name)
    ))
  }

  if (
    !is_mcp_tool_context(context) &&
      is_permission_file_read_tool(tool_name) &&
      !isTRUE(permissions@file_read)
  ) {
    return(PermissionResultDeny(
      reason = "File reading is not allowed"
    ))
  }

  # Plan mode is intentionally conservative: no annotation means deny.
  if (length(annotations) == 0L) {
    return(PermissionResultDeny(
      reason = permission_plan_text(tool_name)
    ))
  }

  if (!permission_is_native_capability(tool_name, context)) {
    annotations <- effective_tool_annotations(annotations)
  }

  if (isTRUE(annotations$destructive_hint)) {
    return(PermissionResultDeny(
      reason = permission_plan_text(tool_name)
    ))
  }

  if (isTRUE(annotations$open_world_hint) && !isTRUE(permissions@web)) {
    return(PermissionResultDeny(
      reason = permission_open_world_text(tool_name)
    ))
  }

  # Every tool call a subagent or retained agent makes is also checked against
  # this policy, so delegating can't widen what runs.
  if (permission_is_own_delegation(tool_name, context)) {
    return(PermissionResultAllow())
  }

  if (!isTRUE(annotations$read_only_hint)) {
    return(PermissionResultDeny(
      reason = permission_plan_text(tool_name)
    ))
  }

  PermissionResultAllow()
}

# Mode and capability checks, without the custom callback.
permission_check_mode <- function(
  permissions,
  tool_name,
  tool_input,
  context,
  allowlist_exempt = FALSE
) {
  if (permissions@mode == "full") {
    return(PermissionResultAllow())
  }

  # MCP Console executes code whatever annotations its server supplies.
  if (
    permissions@mode %in%
      c("readonly", "plan") &&
      identical(
        context$tool_metadata$source$execution$backend,
        "mcp-console"
      )
  ) {
    return(PermissionResultDeny(
      reason = permission_denied_text(
        tool_name,
        paste0("it runs code, and this agent is in ", permissions@mode, " mode")
      )
    ))
  }

  # Extract tool annotations from context if available
  annotations <- context$tool_annotations
  if (
    !permission_is_native_capability(tool_name, context) &&
      !isTRUE(allowlist_exempt)
  ) {
    annotations <- effective_tool_annotations(annotations)
  }

  if (permissions@mode == "readonly") {
    return(permission_check_readonly_mode(
      permissions,
      tool_name,
      annotations,
      context,
      allowlist_exempt = allowlist_exempt
    ))
  }

  if (permissions@mode == "plan") {
    return(permission_check_plan_mode(
      permissions,
      tool_name,
      tool_input,
      context
    ))
  }

  # Tool-specific checks (with annotation awareness)
  permission_check_tool_specific(permissions, tool_name, tool_input, context)
}

permission_check_readonly_mode <- function(
  permissions,
  tool_name,
  annotations,
  context,
  allowlist_exempt = FALSE
) {
  tool_id <- normalize_native_tool_id(tool_name)
  explicitly_allowed <- permission_tool_name_in_list(
    tool_name,
    permissions@tool_allowlist
  ) ||
    isTRUE(allowlist_exempt)

  # Native mutating tools remain denied even if their annotations are
  # incorrect. MCP tools are classified by metadata, not remote names.
  if (!is_mcp_tool_context(context) && permission_is_write_tool(tool_name)) {
    return(PermissionResultDeny(
      reason = permission_readonly_text(tool_name)
    ))
  }
  if (isTRUE(annotations$destructive_hint)) {
    return(PermissionResultDeny(
      reason = permission_readonly_text(tool_name)
    ))
  }
  if (isTRUE(annotations$open_world_hint) && !isTRUE(permissions@web)) {
    return(PermissionResultDeny(
      reason = permission_open_world_text(tool_name)
    ))
  }

  # Native read and web names keep their restrictions for every non-MCP
  # tool, but only Deputy's own tools are known reads (#216).
  if (
    !is_mcp_tool_context(context) &&
      is_permission_file_read_tool(tool_name)
  ) {
    if (!isTRUE(permissions@file_read)) {
      return(PermissionResultDeny(
        reason = "File reading is not allowed"
      ))
    }
    if (permission_trusts_native_name(context)) {
      return(PermissionResultAllow())
    }
  }

  if (
    !is_mcp_tool_context(context) &&
      tool_id %in% c("web_search", "web_fetch")
  ) {
    if (!isTRUE(permissions@web)) {
      return(PermissionResultDeny(
        reason = "Web access is not allowed"
      ))
    }
    if (permission_trusts_native_name(context)) {
      return(PermissionResultAllow())
    }
  }
  # Every tool call a subagent or retained agent makes is also checked against
  # this policy, so delegating can't widen what runs.
  if (permission_is_own_delegation(tool_name, context)) {
    return(PermissionResultAllow())
  }
  # It returns text the host already chose, and reads and runs nothing.
  if (permission_is_skill_loader(context)) {
    return(PermissionResultAllow())
  }
  if (isTRUE(explicitly_allowed)) {
    return(PermissionResultAllow())
  }
  PermissionResultDeny(
    reason = permission_denied_text(
      tool_name,
      paste(
        "this agent is in readonly mode, and the tool is neither one of the",
        "built-in read tools nor on the tool_allowlist"
      )
    )
  )
}
