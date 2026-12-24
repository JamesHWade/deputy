# settings another provider won't get are named once, without values

    Code
      batch <- lead$parallel_delegate(c(helper = "Check it"))
    Condition
      Warning:
      Subagent "helper" runs without some settings of the lead's chat.
      ! Not used with "anthropic/claude-once": `api_headers`, `service_tier`, and `safety_identifier`.
      i Set the model's own settings with `agent_definition(params = )`. For the rest, build the subagent's chat with `DelegationPolicy(chat = )`.
      This warning is displayed once per session.

# another provider is refused when the lead's requests are confined

    Code
      LeadAgent$new(confined$residency, sub_agents = list(definition))
    Condition
      Error in `private$check_definition_chat()`:
      ! Subagent "helper" can't use the model "google_gemini/gemini-4-neon" without dropping a limit on where the lead's requests go.
      x A new chat for it wouldn't have `inference_geo` from the lead's chat.
      i To allow it, build the subagent's chat yourself with `DelegationPolicy(chat = )`.
    Code
      LeadAgent$new(confined$router, sub_agents = list(subagent_on(
        "anthropic/claude-sonnet-5-5")))
    Condition
      Error in `private$check_definition_chat()`:
      ! Subagent "helper" can't use the model "anthropic/claude-sonnet-5-5" without dropping a limit on where the lead's requests go.
      x A new chat for it wouldn't have `base_url` from the lead's chat.
      i If that is a model id on the lead's provider, use "openrouter/anthropic/claude-sonnet-5-5".
      i To allow it, build the subagent's chat yourself with `DelegationPolicy(chat = )`.

