# What Deputy tells a model

The rules for every text Deputy itself writes to a model: tool descriptions,
the lead's list of subagents, instructions during a run, and refusals. They
were written in December 2026 from the prompting guides of Anthropic, OpenAI
("Prompting guidance for GPT-5.6 Sol" and later) and Google ("Prompt design
strategies" for Gemini). No text here was compared on a live model.

1. **A tool says what it does, when it is worth using and when it isn't, what
   each argument means and what comes back.** Anthropic,
   [Define tools](https://platform.claude.com/docs/en/agents-and-tools/tool-use/define-tools);
   OpenAI asks for the same. For subagents,
   [Anthropic](https://platform.claude.com/docs/en/build-with-claude/prompt-engineering/prompting-claude-fable-5-2)
   adds what one costs and how to brief it.
2. **State facts in plain words.** No emphasis, and "never" or "must" only for
   what always holds. OpenAI keeps absolutes for true invariants, Anthropic's
   [best practices](https://platform.claude.com/docs/en/build-with-claude/prompt-engineering/claude-prompting-best-practices)
   soften aggressive wording, and Google advises against persuasive language.
3. **Say each thing once.** Not again in the description what the schema says,
   and not in the system prompt what the tool says. OpenAI: remove repeated
   statements of the same rule.
4. **A refusal says that the call did not run, why, and what can be done
   instead, if anything can.** Anthropic,
   [Handle tool calls](https://platform.claude.com/docs/en/agents-and-tools/tool-use/handle-tool-calls).
5. **What a text states is true in the code, and one fact has one wording.**
   OpenAI: contradicting instructions do more harm than missing ones.
6. **Only what the model can act on.** No host functions, class names, IDs or
   Deputy's own vocabulary, and no running counts of a budget, which
   Anthropic's guide for Fable 5 advises against showing. A permission or size
   refusal is the exception: it also reaches the host, so it names the setting
   that decided, such as `tool_denylist`.

A refusal at a run limit has two texts for that reason: `limit_refusal()` for
the model and `usage_limit_message()`, with the counts, for the host.

## What a host can change

| Text | How |
| --- | --- |
| When to delegate | the lead's `system_prompt`, and each definition's `description` |
| `delegation_tool()` and graph routes | their `description` |
| `ask_user` | change `description` on the tool from `tools_interactive()` before registering it |
| Questions shown, answers to come | `AskUserDeferred(instructions = )` |
| Why a run wraps up | `$request_wrap_up(reason)` |
| Why a call is denied | the `reason` of `PermissionResultDeny()` or `HookResultPreToolUse()` |

The rest is fixed. A saved approval or job is checked against the tools it was
saved with, descriptions included, so changing one of these descriptions needs
a line in NEWS.md that pending ones must be finished first.
