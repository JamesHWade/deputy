# Live probes for history edits (#318)

deputy edits a conversation when it compacts, wraps up, clears old results or changes tools. The providers' pages say what each edit costs. These 29 probes ask the providers and compare the answer with the page.

**No live run has been made yet.**

## Run it

You need R with released ellmer (0.5.2 here), `pkgload`, `callr`, `httpuv` and `digest`, and a file with one key for each provider you want to test.

```sh
Rscript run.R --anthropic-key-file F --openai-key-file F --gemini-key-file F \
  [--only C1,C2] [--max-usd 1.50] [--out DIR] [--dry-run]
```

- Without a key file, that provider's probes are skipped and listed.
- `--dry-run` needs no keys and calls no provider. Run it first if you changed anything.
- Ctrl-C stops the run and still writes a report of the finished probes.

## What it costs

| Set | Calls | Likely | If every reply ran to its cap |
|---|---|---|---|
| Smallest useful set: `--only C1,C2,C3,C4,O1,O2,O3,O9,G1` | 23 | $0.39 | $1.21 |
| Everything | 55 | $0.91 | $2.43 |
| Claude (C1 to C13, H1) | 28 | $0.56 | $1.64 |
| OpenAI (O1 to O11) | 18 | $0.21 | $0.46 |
| Gemini (G1 to G4) | 9 | $0.14 | $0.33 |

These are estimates from a dry run. `--max-usd` is the hard limit: before each call the harness works out the most it could cost and refuses it if the total could pass the limit. Prices are in `R/prices.R` with their sources, checked on 2026-12-23. No provider says whether a refused request is billed, so those are counted as if they were.

A conversation without the signed reasoning a probe needs is recorded again, up to three times, which adds calls.

## Read the result

`results.md` has one row per probe, and `results.json` has the evidence. Both go in `results/<time>/`.

- **as documented**: the provider did what its page says.
- **not as documented**: it did something else. The last column says what that means for deputy.
- **inconclusive**: the reply doesn't answer the question, for example a full provider, the cost limit, or a conversation with no reasoning in it. Run that probe again with `--only`.

Read C1 and O1 first. If either is not as documented, blocks are lost before any edit, and the probes that build on it stay inconclusive.

C11, O11 and G4 (a `tool_choice` left behind without tools) have a weak expectation: no page mentions the case.

## How it works

- One local process holds the keys and passes requests on. deputy, ellmer and the hand-built requests only get a placeholder. Replies are searched for the keys before anything else sees them.
- Each conversation is recorded once through deputy. Later probes replay it to deputy for free, make one edit, and send one live request. If deputy doesn't repeat the recording exactly, the probe is inconclusive.
- `R/wire.R` applies the documented rule to the request that was really sent, and works out which blocks should be listed. `R/rules.R` compares that with the reply.
- `--dry-run` runs every probe against a local server that follows the pages, then against one that does the opposite. C1 and O1 make no edit, so a third pass gives them a bad recording instead. This proves the rules, not the request formats: only a live run shows that a provider accepts them.
- `Rscript tests.R` checks the keys, the cost limit and provider failures with made-up keys.

## Where the plan was wrong

- **C5 and C6** need their own recording. Claude's thinking setting shouldn't change between a tool call and its result, so that round must start with `drop_block`.
- **G1** isn't fully open. Google's page says the API checks history against each request's `tools`, and that dropping a tool taken away with `removed_tools` returns a 400. Expecting the same after a plain call is an inference.
- **O3 and O7** aren't open either. OpenAI's prefix page names `tools` and `text.format`. Its reasoning page mentions only history.
- **C3** needs a second question. Otherwise compaction keeps a tool result without its call, which fails for another reason.
- **O1 to O9** depend on `reasoning.context`. The page gives no default for GPT-6.2 Sol, so the harness reads it from each reply.
- **C13** is new: it checks whether citations count as part of an earlier message.
