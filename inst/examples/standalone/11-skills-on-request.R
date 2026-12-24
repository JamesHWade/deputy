# Run with Rscript after installing deputy and setting OPENAI_API_KEY.
library(deputy)
rlang::check_installed(
  c("yaml", "dplyr", "ggplot2"),
  reason = "to load the bundled skills"
)
chat <- ellmer::chat_openai(
  model = Sys.getenv("DEPUTY_EXAMPLE_MODEL", "gpt-6.2-sol")
)

# The model sees each skill's name and description, and loads the text of the
# one it needs.
skills <- skills_on_request(
  system.file("skills", c("data_analysis", "debate"), package = "deputy")
)
agent <- Agent$new(
  chat = chat,
  tools = skills,
  usage_limits = UsageLimits(max_requests = 5)
)
result <- agent$run_sync(paste(
  "Weigh the case for and against rewriting a working set of R scripts as a",
  "package, for a team of three."
))

loads <- Filter(
  function(call) call$tool_name == "load_skill",
  result_tool_calls(result)
)
loaded <- vapply(loads, function(call) call$tool_input$name, character(1))
cli::cli_text("Skills loaded: {.val {loaded}}")
cli::cli_text("{result$response}")
