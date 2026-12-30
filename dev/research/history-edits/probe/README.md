# Live probes for history edits (#318)

The providers' pages say what a change to an earlier part of a conversation costs. deputy now adds only to the end, except when it compacts or asks for a structured result (ADR-0039, ADR-0040). These 31 probes ask the providers whether what deputy sends is accepted, and whether the changes it stopped making cost what the pages say.

**No live run has been made yet.** Updated on 2026-12-30 for deputy at `1f3f92ab`.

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
| Smallest useful set: `--only C1,C2,C3,C4,C5,O1,O2,O4,O9,G1,G5` | 29 | $0.53 | $1.84 |
| Everything | 60 | $1.03 | $2.96 |
| Claude (C1 to C13, H1) | 28 | $0.59 | $1.84 |
| OpenAI (O1 to O12) | 21 | $0.25 | $0.63 |
| Gemini (G1 to G5) | 11 | $0.19 | $0.49 |

These are estimates from a dry run. `--max-usd` is the hard limit, $1.50 unless you change it: before each call the harness works out the most it could cost and refuses it if the total could pass the limit. Prices are in `R/prices.R` with their sources, checked on 2026-12-23. No provider says whether a refused request is billed, so those are counted as if they were.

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

## What the probes no longer ask

The first version tested deputy as it was before #366 to #370 and #391. Seven probes changed with it:

| Probe | Then | Now |
|---|---|---|
| C2 | Compaction with the thinking left in | Compaction with it taken out, and the question after |
| C4, O4 | A wrap-up without the tools | deputy's wrap-up, which keeps them. The old request is sent by hand to compare |
| C5 | Tools back after a wrap-up without them | A structured result, the one request deputy still sends without the tools |
| C6 | The reader tool added in the middle of a round | The reader tool there from the start |
| O8 | Sent without the reader tool, so it tested two changes | Sent with it |
| G1 | A wrap-up without the tools | deputy's wrap-up, which keeps them |

O12 and G5 are new: a structured result after a tool call. **G5 matters most.** ellmer sends no tools with an output type, and Google's page suggests that Gemini refuses such a request after a tool call.

## Where the plan was wrong

- **G5** isn't fully open. Google's page says the API checks history against each request's `tools`, and that dropping a tool taken away with `removed_tools` returns a 400. Expecting the same after a plain call is an inference.
- **O3 and O7** aren't open either. OpenAI's prefix page names `tools` and `text.format`. Its reasoning page mentions only history.
- **C3** needs a second question. Otherwise compaction keeps a tool result without its call, which fails for another reason.
- **O1 to O9 and O12** depend on `reasoning.context`. The page gives no default for GPT-6.2 Sol, so the harness reads it from each reply.
- **C13** is new: it checks whether citations count as part of an earlier message.
