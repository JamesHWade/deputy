# JSON Schema for a tool's arguments, and the checks and conversion a call
# needs when its provider has not held it to that schema.
#
# ellmer keeps its own converter internal, so `typed_arguments()` follows the
# same rules: a tool gets the same R values whichever way it was called.

# Only the parts of JSON Schema a model gets wrong are checked: names, types,
# choices and what is required. Limits such as `minimum` or `pattern`, and
# references, are left to the tool or its server.
schema_max_problems <- 10L

type_schema <- function(type) {
  schema <- if (inherits(type, "ellmer::TypeJsonSchema")) {
    type@json
  } else if (inherits(type, "ellmer::TypeBasic")) {
    list(type = type@type)
  } else if (inherits(type, "ellmer::TypeEnum")) {
    list(type = "string", enum = as.list(type@values))
  } else if (inherits(type, "ellmer::TypeArray")) {
    list(type = "array", items = type_schema(type@items))
  } else if (inherits(type, "ellmer::TypeObject")) {
    required <- vapply(
      type@properties,
      function(property) isTRUE(property@required),
      logical(1)
    )
    c(
      list(
        type = "object",
        properties = rlang::set_names(
          lapply(type@properties, type_schema),
          names(type@properties) %||% character()
        )
      ),
      if (any(required)) {
        list(required = as.list(names(type@properties)[required]))
      },
      list(additionalProperties = isTRUE(type@additional_properties))
    )
  } else {
    list()
  }
  if (
    is.null(schema[["description"]]) && is_nonempty_string(type@description)
  ) {
    schema[["description"]] <- type@description
  }
  schema
}

json_text <- function(value) {
  as.character(jsonlite::toJSON(
    value,
    auto_unbox = TRUE,
    null = "null",
    digits = NA
  ))
}

json_value_type <- function(value) {
  if (is.null(value)) {
    "null"
  } else if (is.list(value)) {
    if (is.null(names(value))) "array" else "object"
  } else if (length(value) != 1L) {
    "array"
  } else if (is.logical(value)) {
    "boolean"
  } else if (is.numeric(value)) {
    "number"
  } else {
    "string"
  }
}

json_type_matches <- function(value, type) {
  actual <- json_value_type(value)
  switch(
    type,
    integer = identical(actual, "number") && isTRUE(value == floor(value)),
    # An empty list is an empty object or an empty array.
    object = identical(actual, "object") ||
      (is.list(value) && length(value) == 0L),
    array = identical(actual, "array") ||
      (is.list(value) && length(value) == 0L),
    identical(actual, type)
  )
}

schema_type_label <- function(type) {
  article <- function(name) {
    paste(if (grepl("^[aeiou]", name)) "an" else "a", name)
  }
  labels <- vapply(
    type,
    function(name) if (identical(name, "null")) "null" else article(name),
    character(1)
  )
  paste(labels, collapse = " or ")
}

# What is wrong with `value`, one sentence each, naming the argument.
schema_problems <- function(value, schema, path = "arguments") {
  if (!is.list(schema) || !length(schema) || !is.null(schema[["$ref"]])) {
    return(character())
  }
  choices <- schema[["anyOf"]] %||% schema[["oneOf"]]
  if (length(choices)) {
    found <- lapply(choices, function(choice) {
      schema_problems(value, choice, path)
    })
    if (any(lengths(found) == 0L)) {
      return(character())
    }
    # The form that comes closest says most about what to change.
    return(found[[which.min(lengths(found))]])
  }
  for (part in schema[["allOf"]]) {
    found <- schema_problems(value, part, path)
    if (length(found)) {
      return(found)
    }
  }

  type <- as.character(unlist(schema[["type"]]))
  scalar <- length(type) && !any(c("array", "object") %in% type)
  if (scalar && is.list(value) && length(value) == 1L) {
    # Some models wrap a single value in an array; ellmer unwraps it too.
    value <- value[[1L]]
  }
  if (length(type)) {
    matches <- vapply(
      type,
      function(name) json_type_matches(value, name),
      logical(1)
    )
    if (!any(matches)) {
      return(paste0(
        "`",
        path,
        "` must be ",
        schema_type_label(type),
        ", not ",
        schema_type_label(json_value_type(value)),
        "."
      ))
    }
  }
  allowed <- schema[["enum"]] %||%
    if (!is.null(schema[["const"]])) list(schema[["const"]])
  if (length(allowed) && !any(vapply(allowed, json_equal, logical(1), value))) {
    return(paste0(
      "`",
      path,
      "` must be one of ",
      paste(vapply(allowed, json_text, character(1)), collapse = ", "),
      "."
    ))
  }
  if (is.null(value)) {
    return(character())
  }

  problems <- if (length(schema[["properties"]]) || "object" %in% type) {
    schema_object_problems(value, schema, path)
  } else if (is.list(schema[["items"]]) && "array" %in% type) {
    unlist(lapply(seq_along(value), function(index) {
      schema_problems(
        value[[index]],
        schema[["items"]],
        paste0(path, "[", index, "]")
      )
    }))
  }
  utils::head(as.character(problems), schema_max_problems)
}

json_equal <- function(allowed, value) {
  if (is.null(allowed) || is.null(value)) {
    return(is.null(allowed) && is.null(value))
  }
  identical(json_text(allowed), json_text(value))
}

schema_object_problems <- function(value, schema, path) {
  properties <- schema[["properties"]]
  inside <- function(name) {
    if (identical(path, "arguments")) name else paste0(path, ".", name)
  }
  required <- as.character(unlist(schema[["required"]]))
  absent <- required[vapply(
    required,
    function(name) is.null(value[[name]]),
    logical(1)
  )]
  # A required value may be null when its own schema says so.
  absent <- absent[vapply(
    absent,
    function(name) {
      !name %in% names(value) ||
        length(schema_problems(NULL, properties[[name]], name)) > 0L
    },
    logical(1)
  )]
  unknown <- if (isFALSE(schema[["additionalProperties"]])) {
    setdiff(names(value), names(properties))
  }
  c(
    if (length(absent)) {
      paste0("`", vapply(absent, inside, character(1)), "` is required.")
    },
    if (length(unknown)) {
      paste0(
        "`",
        vapply(unknown, inside, character(1)),
        "` is not an argument of this tool."
      )
    },
    unlist(lapply(intersect(names(value), names(properties)), function(name) {
      # Null stands for an optional argument the model left out.
      if (is.null(value[[name]])) {
        return(NULL)
      }
      schema_problems(value[[name]], properties[[name]], inside(name))
    }))
  )
}

# The R values ellmer gives a tool registered with `convert = TRUE`.
typed_arguments <- function(arguments, type) {
  arguments <- typed_value(arguments, type)
  arguments[!vapply(arguments, is.null, logical(1))]
}

typed_value <- function(value, type) {
  if (is.null(value)) {
    NULL
  } else if (inherits(type, "ellmer::TypeArray")) {
    typed_items(value, type@items)
  } else if (inherits(type, "ellmer::TypeObject")) {
    known <- names(type@properties) %||% character()
    out <- lapply(known, function(name) {
      typed_value(value[[name]], type@properties[[name]])
    })
    names(out) <- known
    if (isTRUE(type@additional_properties)) {
      out <- c(out, as.list(value[setdiff(names(value), known)]))
    }
    out
  } else if (inherits(type, "ellmer::TypeEnum")) {
    as.character(value)
  } else if (
    inherits(type, "ellmer::TypeBasic") &&
      is.list(value) &&
      length(value) == 1L
  ) {
    value[[1L]]
  } else {
    value
  }
}

typed_items <- function(value, items) {
  if (inherits(items, "ellmer::TypeBasic")) {
    typed_vector(value, items@type)
  } else if (inherits(items, "ellmer::TypeEnum")) {
    factor(as.character(value), levels = items@values)
  } else if (inherits(items, "ellmer::TypeArray")) {
    lapply(value, function(item) {
      if (is.null(item) && !isTRUE(items@required)) {
        NULL
      } else {
        typed_items(item, items@items)
      }
    })
  } else if (inherits(items, "ellmer::TypeObject")) {
    known <- names(items@properties) %||% character()
    if (isTRUE(items@additional_properties)) {
      return(lapply(value, function(item) item[union(known, names(item))]))
    }
    columns <- lapply(known, function(name) {
      typed_items(
        lapply(value, function(item) item[[name]]),
        items@properties[[name]]
      )
    })
    names(columns) <- known
    # A tibble, as ellmer returns, without needing the package here.
    structure(
      columns,
      class = c("tbl_df", "tbl", "data.frame"),
      row.names = .set_row_names(length(value))
    )
  } else {
    value
  }
}

typed_vector <- function(value, type) {
  mode <- switch(
    type,
    boolean = "logical",
    integer = "integer",
    number = "double",
    "character"
  )
  vapply(
    value,
    function(item) {
      if (is.list(item) && length(item) == 1L) {
        item <- item[[1L]]
      }
      as.vector(if (is.null(item)) NA else item, mode)
    },
    vector(mode, 1L),
    USE.NAMES = FALSE
  )
}
