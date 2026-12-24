"""Cost of one 60-round agent run at different compaction triggers.

Input: none. Output: Markdown tables on stdout. No network, no model calls.
Prices are USD per million tokens, from the list-price pages, 2026-12-23.
"""

M = 1e6
# (input, output, cache write, cache read); `step` = prompt size above which the
# `long` prices apply to the whole request, output included.
MODELS = {
    "Opus 5.6": dict(base=(4, 20, 5, 0.20), step=None, long=None, limit=1_000_000, seventy=700_000),
    "GPT-6.2 Sol": dict(base=(2, 10, 2.5, 0.10), step=272_000, long=(4, 15, 5, 0.20),
                        limit=922_000, seventy=645_400),
    "Haiku 5.5": dict(base=(0.10, 0.50, 0.125, 0.01), step=100_000, long=(0.50, 2.50, 0.625, 0.05),
                      limit=1_000_000, seventy=700_000),
}


def price(model, prompt):
    m = MODELS[model]
    return m["long"] if m["step"] and prompt > m["step"] else m["base"]


def request(model, read, write, out, fresh=0):
    """One request: `read` from cache, `write` to cache, `fresh` uncached and not cached."""
    pin, pout, pw, pr = price(model, read + write + fresh)
    return (read * pr + write * pw + fresh * pin + out * pout) / M


def run(model, trigger, rounds=60, prefix=10_000, task=1_000, out=500, result=4_500,
        summary=2_000, keep=10_000, style="cached", extra=0):
    """Simulate one run. Returns (total USD, compactions, compaction USD, largest prompt).

    style "cached":    the summary request reuses the conversation's cached prefix, and system
                       and tools stay unchanged (provider on-demand compaction; Claude Code).
    style "resend":    the summary request sends the old turns as new text, and the summary goes
                       into the system prompt, so the whole new prefix is written again (Deputy today).
    keep:              recent tokens kept word for word (a number, or a share of the trigger if < 1).
    extra:             extra rounds after each compaction, to look things up again.
    Returns None when the run never ends: each compaction adds as many rounds as it makes room for.
    """
    cached, ctx = 0, prefix + task          # tokens in cache; tokens in the next prompt
    total = comp_cost = 0.0
    n_comp = peak = 0
    todo = rounds
    kept_target = keep if keep >= 1 else keep * (trigger or 0)
    while todo > 0:
        if trigger and ctx > trigger:
            kept = min(kept_target, ctx - prefix)
            if style == "cached":
                c = request(model, cached, ctx - cached, summary)
                cached = prefix              # system and tools still match
            else:
                c = request(model, 0, ctx - prefix - kept, summary)
                cached = 0                   # new system prompt: nothing matches
            comp_cost += c
            total += c
            n_comp += 1
            ctx = prefix + summary + kept
            todo += extra
            if n_comp > 20 * rounds:
                return None
        total += request(model, cached, ctx - cached, out)
        peak = max(peak, ctx)
        cached = ctx                         # the whole prompt is now cached
        ctx += out + result
        todo -= 1
    return total, n_comp, comp_cost, peak


def check_haiku():
    """Rebuild Anthropic's published Haiku 5.5 test (45 turns of 10,000 tokens, 5,000 system)."""
    print("| Trigger | This model | Anthropic measured |\n| --- | --- | --- |")
    for trigger, seen in ((None, 0.729), (150_000, 0.272), (90_000, 0.082), (50_000, 0.075)):
        cached, ctx, total = 0, 5_000, 0.0
        for _ in range(45):
            ctx += 10_000
            if trigger and ctx >= trigger:
                total += request("Haiku 5.5", cached, ctx - cached, 400)
                cached, ctx = 5_000, 5_400
            total += request("Haiku 5.5", cached, ctx - cached, 10)
            cached = ctx
        print(f"| {trigger or 'none'} | ${total:.3f} | ${seen:.3f} |")


def table(title, **kw):
    print(f"\n**{title}**\n")
    print("| Model | 32K | 100K | 200K | 70% of window | never |\n| --- | --- | --- | --- | --- | --- |")
    for name, m in MODELS.items():
        cells = []
        for trigger in (32_000, 100_000, 200_000, m["seventy"], None):
            res = run(name, trigger, **kw)
            if res is None:
                cells.append("never ends")
                continue
            usd, n, _, peak = res
            mark = " (over the window)" if peak + 500 > m["limit"] else ""
            cells.append(f"${usd:.3f} ({n}x){mark}" if trigger else f"${usd:.3f}{mark}")
        print(f"| {name} | " + " | ".join(cells) + " |")


if __name__ == "__main__":
    print("Check against a published measurement\n")
    check_haiku()
    table("A. 5K tokens a round (311K in all), cached summary request, 10K kept, 2K summary")
    table("B. 2K a round (131K in all), same policy", result=1_500)
    table("C. 14K a round (851K in all), same policy", result=13_500)
    table("D. As A, but summary re-sends old turns uncached and edits the system prompt; keeps 50% of the trigger",
          style="resend", keep=0.5, summary=700)
    table("E. As A, plus 1 extra round after each compaction", extra=1)
    table("E2. As A, plus 2 extra rounds after each compaction", extra=2)

    print("\n**F. Trigger just under the price step, run A**\n")
    print("| Model | Trigger | Cost |\n| --- | --- | --- |")
    for name, trigger in (("Haiku 5.5", 90_000), ("Haiku 5.5", 100_000), ("GPT-6.2 Sol", 260_000),
                          ("GPT-6.2 Sol", 272_000)):
        usd, n, _, peak = run(name, trigger)
        print(f"| {name} | {trigger:,} | ${usd:.3f} ({n}x, largest prompt {peak:,}) |")

    print("\n**H. Sweep of run A: cached summary request / re-sent and system prompt edited (10K kept in both)**\n")
    sweep = (32_000, 50_000, 75_000, 90_000, 125_000, 150_000, 200_000, 250_000)
    print("| Model | " + " | ".join(f"{t // 1000}K" for t in sweep) + " |\n|" + " --- |" * (len(sweep) + 1))
    for name in MODELS:
        print(f"| {name} | " + " | ".join(
            f"${run(name, t)[0]:.3f} / ${run(name, t, style='resend', summary=2_000)[0]:.3f}" for t in sweep) + " |")

    print("\n**G. One compaction at 100K tokens: the summary request alone**\n")
    print("| Model | Reads the cache | Re-sends as new text |\n| --- | --- | --- |")
    for name in MODELS:
        a = request(name, 95_000, 5_000, 2_000)
        b = request(name, 0, 90_000, 2_000)
        print(f"| {name} | ${a:.4f} | ${b:.4f} |")
