#!/usr/bin/env python3
"""Build judge regions and batches from `sttlab fluid boost` events.

usage: extract.py --workspace WS --out DIR --vocab VOCAB.json
                  --run NAME=BASE_TAG:BOOST_TAG:ENGINE [--run ...]
                  [--sample ENGINE=N] [--batch-size 118]
Prints counts only.
"""
import argparse, collections, glob, json, os, random, re

p = argparse.ArgumentParser()
p.add_argument("--workspace", required=True)
p.add_argument("--out", required=True)
p.add_argument("--vocab", required=True, help="meeting id -> [term] (|alias syntax allowed)")
p.add_argument("--run", action="append", required=True)
p.add_argument("--sample", action="append", default=[], help="ENGINE=N: keep a random N swaps for that engine")
p.add_argument("--batch-size", type=int, default=118)
p.add_argument("--seed", type=int, default=11)
a = p.parse_args()

WS = os.path.expanduser(a.workspace)
os.makedirs(f"{a.out}/batches", exist_ok=True)
os.makedirs(f"{a.out}/decisions", exist_ok=True)
VOC = json.load(open(a.vocab))

def ref_words(mid):
    out = []
    for path in glob.glob(f"{WS}/home/reference/{mid}/chunk_*.response.json"):
        off = int(re.search(r"chunk_s(\d+)_", path).group(1)) / 16000.0
        for w in json.load(open(path)).get("words", []):
            out.append((w["start"] + off, w["end"] + off, w["word"]))
    return sorted(out)

refs, regions = {}, {}
for spec in a.run:
    name, rest = spec.split("=", 1)
    base_tag, boost_tag, engine = rest.split(":")
    for path in sorted(glob.glob(f"{WS}/home/fluid/{boost_tag}/*.boost.json")):
        mid = os.path.basename(path).split(".")[0]
        base = json.load(open(f"{WS}/home/fluid/{base_tag}/{mid}.json"))["transcript"]["words"]
        refs.setdefault(mid, ref_words(mid))
        terms = [t.split("|")[0] for t in VOC.get(mid, [])]
        for e in json.load(open(path)).get("events", []):
            ti = e.get("termIndex")
            if ti is None:
                continue
            term, ws, we = terms[ti], e["wordStart"], e["wordEnd"]
            key = f"{engine}:{mid}:{ws}:{we}:{term}"
            if key in regions:
                regions[key]["runs"].append(name)
                continue
            t0, t1 = base[ws]["start"], base[we - 1]["end"]
            lo, hi = max(0, ws - 30), min(len(base), we + 30)
            pre = " ".join(w["text"] for w in base[lo:ws])
            post = " ".join(w["text"] for w in base[we:hi])
            orig = " ".join(w["text"] for w in base[ws:we])
            regions[key] = dict(
                key=key, engine=engine, mid=mid, term=term, termIndex=ti, runs=[name],
                wordStart=ws, wordEnd=we, spanWords=we - ws, t0=round(t0, 2), t1=round(t1, 2),
                minProbability=e["minProbability"], originalScore=e["originalScore"],
                replacementScore=e.get("replacementScore"),
                baseline=f"{pre} [[{orig}]] {post}", boosted=f"{pre} [[{term}]] {post}",
                reference=" ".join(x[2] for x in refs[mid] if x[1] >= t0 - 8 and x[0] <= t1 + 8))

rng = random.Random(a.seed)
allr = list(regions.values())
rng.shuffle(allr)
for s in a.sample:
    eng, n = s.split("=")
    keep = [r for r in allr if r["engine"] == eng][: int(n)]
    allr = [r for r in allr if r["engine"] != eng] + keep
rng.shuffle(allr)
for i, r in enumerate(allr):
    r["id"] = f"g{i:04d}"
json.dump(allr, open(f"{a.out}/regions.json", "w"), indent=1)
nb = max(1, round(len(allr) / a.batch_size))
for b in range(nb):
    json.dump([{k: r[k] for k in ("id", "term", "baseline", "boosted", "reference")} for r in allr[b::nb]],
              open(f"{a.out}/batches/batch_{b}.json", "w"), indent=1)
print("regions", len(allr), dict(collections.Counter("+".join(r["runs"]) for r in allr)),
      "batches", nb, [len(allr[b::nb]) for b in range(nb)])
