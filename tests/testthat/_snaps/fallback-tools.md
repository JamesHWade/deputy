# a web tool with settings is left out of another provider's fallback

    Code
      result <- agent$run_sync("Again")
    Condition
      Warning:
      The agent continues without "web_search" and "web_fetch" on its fallback chat.
      x The first provider runs these tools, and Deputy can't move them to OpenAI.
      i Use `tools_web()` for web tools that work with every provider.

