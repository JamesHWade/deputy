# skills_on_request() says what is wrong with a skill

    Code
      skills_on_request(Skill("plain", prompt = "Text."))
    Condition
      Error in `skills_on_request()`:
      ! Skill "plain" needs a description to be offered.
      i The model chooses a skill by its description. Add a description to its 'SKILL.md' front matter or 'SKILL.yaml', or to `Skill()`.
    Code
      skills_on_request(described("tools-only"))
    Condition
      Error in `skills_on_request()`:
      ! Skill "tools-only" has no prompt for the model to load.
      i Use `agent$load_skill()` for a skill that only has tools.
    Code
      skills_on_request(list(described("a", prompt = "One."), described("a", prompt = "Two.")))
    Condition
      Error in `skills_on_request()`:
      ! Offered skills must have different names. Repeated: "a".
    Code
      skills_on_request(list(42))
    Condition
      Error in `skills_on_request()`:
      ! Each element of `skills` must be a Skill object or a path to a skill.
    Code
      skills_on_request(TRUE)
    Condition
      Error in `skills_on_request()`:
      ! `skills` must be a list of Skill objects or paths to skills.
    Code
      skills_on_request(list(described("a", prompt = "One.", tools = list(helper)),
      described("b", prompt = "Two.", tools = list(helper))))
    Condition
      Error in `validate_tool_batch()`:
      ! Duplicate tool name "helper" in the registration batch.

