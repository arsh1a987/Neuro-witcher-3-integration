"""Summary of an llm_neuro.py session log: per-action counts and outcomes, model latency, and the
refusals/rejections with the game's reasons.

    python llm_log_report.py [llm_sessions/session_....jsonl]   (default: the newest session)
"""
import collections, glob, json, os, sys

HERE = os.path.dirname(os.path.abspath(__file__))
path = sys.argv[1] if len(sys.argv) > 1 else max((f for f in glob.glob(os.path.join(HERE, "llm_sessions", "*.jsonl"))
                                                  if not f.endswith(".prompts.jsonl")), key=os.path.getmtime)
rows = [json.loads(l) for l in open(path, encoding="utf-8") if l.strip()]

decisions = [r for r in rows if r["type"] == "decision"]
results = [r for r in rows if r["type"] == "result"]
session = next((r for r in rows if r["type"] == "session"), {})


def report_outcome(row):
    outcome = row.get("outcome", "unknown")
    if outcome == "progress":
        return "ok"         # older logs rated a finished walk "progress"
    if not session.get("format_version") and row.get("success"):
        message = (row.get("message") or "").strip().lower()
        if row.get("action") == "loot" and message.startswith("walk to container ended: ok=true"):
            return "ok"
        if row.get("action") == "eat" and message.startswith("geralt eats "):
            return "ok"
    return outcome


for row in results:
    row["report_outcome"] = report_outcome(row)

per = collections.defaultdict(collections.Counter)
for r in results:
    per[r["action"]][r["report_outcome"]] += 1
total = collections.Counter(r["report_outcome"] for r in results)
end = next((r for r in reversed(rows) if r["type"] == "end"), None)

print("Session:", os.path.basename(path))
if session:
    print("Logger format: %s, model: %s" % (
        session.get("format_version", "unknown"), session.get("requested_model", "unknown")))
print("Length: %.1f min, %d decisions (%d forced), %d results"
      % ((end or rows[-1])["t"] / 60, len(decisions), sum(d["forced"] for d in decisions), len(results)))
forces = [r for r in rows if r["type"] == "force"]
if forces:
    print("Force events: %d (%d decisions flagged forced)" % (
        len(forces), sum(d["forced"] for d in decisions)))
if results:
    print("Outcomes: " + ", ".join("%s %d (%d%%)" % (k, v, 100 * v // len(results)) for k, v in total.most_common()))
if decisions:
    lat = sorted(d["latency"] for d in decisions)
    print("Model latency: median %.1fs, max %.1fs" % (lat[len(lat) // 2], lat[-1]))
print("\nPer action (ok / refused / rejected):")
for name, c in sorted(per.items(), key=lambda kv: -sum(kv[1].values())):
    print("  %-18s %3d  %3d / %3d / %3d"
          % (name, sum(c.values()), c["ok"], c["refused"], c["rejected"]))
bad = [r for r in results if r["report_outcome"] in ("refused", "rejected")]
if bad:
    print("\nRefused or rejected:")
    for r in bad:
        print("  %6.1fs %-9s %s %s: %s" % (r["t"], r["report_outcome"], r["action"], json.dumps(r["data"]),
                                          r["message"].replace("\n", " / ")[:150]))
errs = [r for r in rows if r["type"] == "error"]
if errs:
    print("\nErrors:")
    for r in errs:
        print("  %6.1fs %s: %s" % (r["t"], r["where"], r["error"][:150]))
# the same action with the same arguments again and again: the model stuck in a loop
streak, longest, prev = 0, (0, None), None
for d in decisions:
    key = (d["action"], json.dumps(d["data"], sort_keys=True))
    streak = streak + 1 if key == prev else 1
    prev = key
    if streak > longest[0]:
        longest = (streak, key)
if longest[0] >= 3:
    print("\nLongest repeat: %s %s x%d" % (longest[1][0], longest[1][1], longest[0]))


# ---- notable moments, in order: where to start when something went wrong
NOTABLE = (("death", ("geralt died", "was defeated")),
           ("walk failed", ("ended: ok=false", "no route to", "couldn't reach")),
           ("warning", ("warning:",)),
           ("reload", ("the game (re)loaded",)),
           ("message box", ("message box",)),
           ("stalled quest", ("still on '",)),
           ("level up", ("level up",)))
moments = []
for r in rows:
    if r["type"] == "context":
        low = r["message"].lower()
        for label, keys in NOTABLE:
            if any(k in low for k in keys):
                moments.append((r["t"], label, r["message"]))
                break
    elif r["type"] == "force":
        moments.append((r["t"], "force", "%s: %s" % (", ".join(r.get("actions") or []), r.get("query") or "")))
    elif r["type"] in ("error", "guarded_repeat"):
        moments.append((r["t"], r["type"], r.get("error") or r.get("message") or ""))
if moments:
    print("\nNotable moments (%d):" % len(moments))
    for t, label, text in moments[:80]:
        print("  %7.1fs %-13s %s" % (t, label, text.replace("\n", " / ")[:140]))
    if len(moments) > 80:
        print("  ... and %d more" % (len(moments) - 80))

# ---- activity per 10 minutes: where a long run slowed down or went wrong
if results:
    print("\nPer 10 minutes (decisions, ok %):")
    buckets = collections.defaultdict(collections.Counter)
    for r in results:
        buckets[int(r["t"] // 600)][r["report_outcome"]] += 1
    for k in sorted(buckets):
        c = buckets[k]
        n = sum(c.values())
        print("  %3d-%3d min: %3d decisions, %3d%% ok" % (k * 10, k * 10 + 10, n, 100 * c["ok"] // max(n, 1)))

# ---- the bridge journal for the same time (logs/bridge_*.jsonl), if there is one
walls = [r["wall"] for r in rows if "wall" in r]
if walls:
    lo, hi = min(walls), max(walls)
    jrows = []
    for jf in sorted(glob.glob(os.path.join(HERE, "logs", "bridge_*.jsonl"))):
        for line in open(jf, encoding="utf-8"):
            try:
                j = json.loads(line)
            except ValueError:
                continue
            if lo - 60 <= j.get("wall", 0) <= hi + 60:
                jrows.append(j)
    if jrows:
        print("\nBridge journal (%d lines in the same time):" % len(jrows))
        keys = [j for j in jrows if j["type"] == "key"]
        print("  key presses: %d sent, %d skipped (game window not in front)"
              % (sum(j["sent"] for j in keys), sum(not j["sent"] for j in keys)))
        dbg = collections.Counter(j["line"].split("|")[1] for j in jrows
                                  if j["type"] == "dbg" and j["line"].count("|") >= 2)
        if dbg:
            print("  mod debug lines: " + ", ".join("%s %d" % kv for kv in dbg.most_common(12)))
        skipped = [j for j in jrows if j["type"] == "dbg" and "|direct_walk_skipped|" in j["line"]]
        if skipped:
            print("  direct walks skipped by TW3SE's check: %d (e.g. %s)" % (len(skipped), skipped[0]["line"][:120]))
        shots = [j for j in jrows if j["type"] == "shot"]
        if shots:
            print("  screenshots (logs/shots): " + ", ".join("%s %s" % (j["file"], j["reason"]) for j in shots[:12])
                  + (" ..." if len(shots) > 12 else ""))
        trouble = [j for j in jrows if j["type"] == "log" and any(
            k in j["msg"] for k in ("connection lost", "timed out", "hot-reloading", "failed", "not sent"))]
        for j in trouble[:10]:
            print("  bridge: %s" % j["msg"][:140])
        # time in each situation, from the state lines
        sit_time, last_sit, last_t = collections.Counter(), None, None
        for j in jrows:
            if j["type"] == "state" and "sit" in j:
                if last_sit is not None:
                    sit_time[last_sit] += j["wall"] - last_t
                last_sit, last_t = j["sit"], j["wall"]
        if sit_time:
            names = {"E": "exploring", "C": "combat", "T": "threat", "D": "dialogue", "L": "loot", "S": "shop",
                     "ST": "stash", "G": "gwent", "K": "deck", "M": "menu", "X": "dead", "B": "letter",
                     "U": "tutorial", "P": "message box", "": "scene"}
            print("  time per situation: " + ", ".join("%s %.0f min" % (names.get(k, k), v / 60)
                                                       for k, v in sit_time.most_common()))
