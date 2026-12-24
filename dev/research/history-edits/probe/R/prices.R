# Prices in USD per million tokens, read from the providers' pages on
# 2026-12-23. ellmer 0.5.2 has no price for Opus 5.6 or GPT-6.2 Sol, so the
# harness keeps its own list. `write` is a cache write (5 minutes on Claude, 30
# on OpenAI). Gemini 4 Neon has no charge for one.
#
# Claude: https://platform.claude.com/docs/en/about-claude/pricing
# OpenAI: https://developers.openai.com/api/docs/pricing
# Gemini: https://aistudio.google.com/docs/pricing
#
# These are the short-context rates. Haiku 5.5 costs more above 100,000 input
# tokens and GPT-6.2 Sol above 272,000. MAX_BODY_BYTES keeps every call below.
PRICES_CHECKED <- "2026-12-23"
PRICES <- list(
  "claude-opus-5-6" = c(input = 4, write = 5, cached = 0.20, output = 20),
  "claude-haiku-5-5" = c(
    input = 0.10,
    write = 0.125,
    cached = 0.01,
    output = 0.50
  ),
  "gpt-6.2-sol" = c(input = 2, write = 2.5, cached = 0.10, output = 10),
  "gemini-4-neon" = c(input = 3, write = 3, cached = 0.15, output = 15)
)
MAX_BODY_BYTES <- 60000

output_cap <- function(body) {
  body$max_tokens %||%
    body$max_output_tokens %||%
    body$generation_config$max_output_tokens
}

# The most a call can cost. A token is at least one byte, so the size of the
# body bounds its text. The two allowances cover what the body does not show:
# the provider's own tool instructions, and pictures.
cost_bound <- function(body, bytes) {
  price <- PRICES[[body$model]]
  pictures <- lengths(regmatches(
    to_json(body),
    gregexpr('"(input_)?image"', to_json(body))
  ))
  input <- bytes + 1000 + 3000 * pictures
  unname(
    input *
      max(price[c("input", "write")]) +
      output_cap(body) * price[["output"]]
  ) /
    1e6
}

# What a call will probably cost: four bytes a token, 300 tokens of tool
# instructions, 400 for each reasoning block sent back, 900 tokens of output.
cost_guess <- function(body, bytes, blocks) {
  price <- PRICES[[body$model]]
  input <- bytes / 4 + 300 + 400 * blocks
  unname(
    input * price[["input"]] + min(900, output_cap(body)) * price[["output"]]
  ) /
    1e6
}

cost_reported <- function(model, usage) {
  price <- PRICES[[model]]
  sum(unlist(usage)[c("input", "write", "cached", "output")] * price) / 1e6
}
