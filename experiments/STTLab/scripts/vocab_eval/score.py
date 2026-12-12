#!/usr/bin/env python3
"""Score judged vocabulary-boost swaps with the user-value weights.

usage: score.py --workspace WS --dir DIR --base ENGINE=BASE_TAG [--base ...]
                [--engine parakeet] [--run A] [--grid]
                [--tiers-from-events BOOST_TAG]
Reads DIR/regions.json and DIR/decisions/*.json. Prints counts and scores only.
Method: specs/projects/parakeet_vocab/eval_method.md.
"""
import argparse, collections, glob, itertools, json, os, re

p = argparse.ArgumentParser()
p.add_argument("--workspace", required=True)
p.add_argument("--dir", required=True)
p.add_argument("--base", action="append", required=True)
p.add_argument("--engine")
p.add_argument("--run")
p.add_argument("--grid", action="store_true", help="grid-search the two-tier gate with meeting-parity CV")
p.add_argument("--tiers-from-events", metavar="BOOST_TAG",
               help="Read each swap's tier from the boost event file (production gate) "
                    "instead of re-deriving from thresholds. Also needs a --gate-off-tag "
                    "run for the 'no gate' comparison row.")
p.add_argument("--gate-off-tag", metavar="BOOST_TAG",
               help="Boost tag for a --gate off run (used with --tiers-from-events)")
a = p.parse_args()
WS = os.path.expanduser(a.workspace)

SEV = collections.defaultdict(lambda: 3, {"none": 0, "low": 1, "medium": 3, "high": 6})
# User-value weights per tier and outcome (eval_method.md §5).
WEIGHTS = {
    "H": {"fixBig": 6, "fixSmall": 2, "bothWrong": 0, "bothOK": 0, "dmgSmall": -3, "dmgBig": -10},
    "L": {"fixBig": 3, "fixSmall": 0.5, "bothWrong": -0.5, "bothOK": -0.5, "dmgSmall": -0.5, "dmgBig": -1},
}
OUTCOMES = ["fixBig", "fixSmall", "bothWrong", "bothOK", "dmgSmall", "dmgBig"]

def norm(s): return re.sub(r"[^0-9a-z]", "", s.lower())

def outcome(d):
    b, o = SEV[d["baseline_error"]], SEV[d["boosted_error"]]
    if b >= 3 and o <= 1: return "fixBig"
    if b > o: return "fixSmall"
    if b <= 1 and o >= 3: return "dmgBig"
    if o > b: return "dmgSmall"
    return "bothWrong" if b >= 3 else "bothOK"

bases = dict(s.split("=", 1) for s in a.base)
conf = {}
def confident_counts(engine, mid):
    if (engine, mid) not in conf:
        words = json.load(open(f"{WS}/home/fluid/{bases[engine]}/{mid}.json"))["transcript"]["words"]
        conf[(engine, mid)] = collections.Counter(norm(w["text"]) for w in words if w["probability"] >= 0.9)
    return conf[(engine, mid)]

R = {r["id"]: r for r in json.load(open(f"{a.dir}/regions.json"))}
rows = []
for path in glob.glob(f"{a.dir}/decisions/batch_*.json"):
    for d in json.load(open(path)):
        r = R[d["id"]]
        if a.engine and r["engine"] != a.engine: continue
        if a.run and a.run not in r["runs"]: continue
        orig = re.search(r"\[\[(.*?)\]\]", r["baseline"]).group(1)
        rows.append(dict(
            mid=r["mid"], out=outcome(d), chars=len(norm(r["term"])), prob=r["minProbability"],
            fit=r["replacementScore"] if r["replacementScore"] is not None else -99.0,
            freq=confident_counts(r["engine"], r["mid"])[norm(orig)],
            key=r["key"]))

def gate(prob, fit, freq, chars):
    return lambda x: x["chars"] >= chars and x["prob"] < prob and x["fit"] > fit and x["freq"] <= freq
NEVER = lambda x: False
INF = 10**9

METHODS = [
    ("1 No gate", gate(9, -INF, INF, 0), NEVER),
    ("2 Length only", gate(9, -INF, INF, 4), NEVER),
    ("3 Length + prob", gate(.9, -INF, INF, 4), NEVER),
    ("4 Hand gate", gate(.9, -1, 1, 4), NEVER),
    ("5 Tuned, replace only", gate(.9, 0, INF, 4), NEVER),
    ("6 Show-both for all", NEVER, gate(9, -INF, INF, 4)),
    ("7 Hand gate + show-both", gate(.9, -1, 1, 4), gate(.97, -3, INF, 4)),
    ("8 Tuned two-tier", gate(.9, 0, INF, 4), gate(.99, -1.5, 5, 4)),
]

def run(rows, high, low):
    c, score = collections.Counter(), 0.0
    for x in rows:
        tier = "H" if high(x) else "L" if low(x) else None
        if tier:
            c[tier + x["out"]] += 1
            score += WEIGHTS[tier][x["out"]]
    return c, score

def print_header():
    print(f"{'method':26s} | replaced: " + " ".join(f"{o:>9s}" for o in OUTCOMES) + " | shown: n  fixBig dmgBig | score")

def print_row(name, c, s):
    shown = sum(v for k, v in c.items() if k[0] == "L")
    print(f"{name:26s} |           " + " ".join(f"{c['H' + o]:9d}" for o in OUTCOMES)
          + f" | {shown:7d} {c['LfixBig']:6d} {c['LdmgBig']:6d} | {s:+8.1f}")

print(f"swaps {len(rows)}")

# -- Production-tier scoring from events --
if a.tiers_from_events:
    # Build a lookup: (mid, wordStart, wordEnd) -> tier from the boost events.
    tier_map = {}
    for path in sorted(glob.glob(f"{WS}/home/fluid/{a.tiers_from_events}/*.boost.json")):
        mid = os.path.basename(path).split(".")[0]
        for e in json.load(open(path)).get("events", []):
            tier_map[(mid, e["wordStart"], e["wordEnd"])] = e.get("tier", "high")

    # Map region keys to (mid, wordStart, wordEnd).
    region_lookup = {}
    for rid, r in R.items():
        region_lookup[r["key"]] = (r["mid"], r["wordStart"], r["wordEnd"])

    # Score with production tiers.
    c_prod, score_prod = collections.Counter(), 0.0
    for x in rows:
        loc = region_lookup.get(x["key"])
        tier_str = tier_map.get(loc) if loc else None
        tier = "H" if tier_str == "high" else "L" if tier_str == "low" else None
        if tier:
            c_prod[tier + x["out"]] += 1
            score_prod += WEIGHTS[tier][x["out"]]

    print_header()
    print_row("Production gate", c_prod, score_prod)

    # If a --gate off run is provided, score it as "no gate" (all HIGH).
    if a.gate_off_tag:
        # For the "no gate" row, every swap that has an event in the off-gate run is HIGH.
        off_set = set()
        for path in sorted(glob.glob(f"{WS}/home/fluid/{a.gate_off_tag}/*.boost.json")):
            mid = os.path.basename(path).split(".")[0]
            for e in json.load(open(path)).get("events", []):
                off_set.add((mid, e["wordStart"], e["wordEnd"]))

        c_off, score_off = collections.Counter(), 0.0
        for x in rows:
            loc = region_lookup.get(x["key"])
            if loc and loc in off_set:
                c_off["H" + x["out"]] += 1
                score_off += WEIGHTS["H"][x["out"]]

        print_row("No gate (all HIGH)", c_off, score_off)
else:
    print_header()
    for name, h, l in METHODS:
        c, s = run(rows, h, l)
        print_row(name, c, s)

if a.grid:
    HG = [(p, f, q, c) for p in (.7, .8, .85, .9, .95, 1.01) for f in (-2, -1.5, -1, -.5, 0, .5, 1)
          for q in (0, 1, 2, 3, INF) for c in (4, 5)]
    LG = [(p, f, q) for p in (.9, .95, .97, .99, 1.01) for f in (-4, -3, -2.5, -2, -1.5, -1)
          for q in (1, 3, 5, INF)] + [None]
    def best(sub):
        return max(((run(sub, gate(*h), gate(*l, 4) if l else NEVER)[1], h, l) for h in HG for l in LG),
                   key=lambda t: t[0])
    s, h, l = best(rows)
    print(f"\nbest on all (training score, optimistic): {s:+.1f} high={h} low={l}")
    even = [x for x in rows if int(x["mid"][1:]) % 2 == 0]
    odd = [x for x in rows if int(x["mid"][1:]) % 2 == 1]
    for tr, te, label in ((even, odd, "even->odd"), (odd, even, "odd->even")):
        s_tr, h, l = best(tr)
        s_te = run(te, gate(*h), gate(*l, 4) if l else NEVER)[1]
        print(f"CV {label}: held-out score {s_te:+.1f} with high={h} low={l}")
