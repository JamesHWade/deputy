# the refusal says what to use instead

    Code
      ellmer::parallel_chat(agent, list("one", "two"))
    Condition
      Error in `ellmer::parallel_chat()`:
      ! `ellmer::parallel_chat()` can't use an <Agent>.
      x It works outside the agent, so the agent's permissions, hooks and usage limits wouldn't apply.
      i Use one agent per prompt with `$run_async()`, or `$parallel_delegate()` on a <LeadAgent>.
      i If you don't need the agent's permissions, pass a separate ellmer Chat.

