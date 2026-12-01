"""Summary of an llm_neuro.py session log: per-action counts and outcomes, model latency, and the
refusals/rejections with the game's reasons.

    python llm_log_report.py [llm_sessions/session_....jsonl]   (default: the newest session)
"""
import collections, glob, json, os, sys

HERE = os.path.dirname(os.path.abspath(__file__))
path = sys.argv[1] if len(sys.argv) > 1 else max(glob.glob(os.path.join(HERE, "llm_sessions", "*.jsonl")), key=os.path.getmtime)
rows = [json.loads(l) for l in open(path, encoding="utf-8") if l.strip()]

decisions = [r for r in rows if r["type"] == "decision"]
results = [r for r in rows if r["type"] == "result"]
session = next((r for r in rows if r["type"] == "session"), {})


def report_outcome(row):
    outcome = row.get("outcome", "unknown")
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
print("\nPer action (ok / progress / refused / rejected):")
for name, c in sorted(per.items(), key=lambda kv: -sum(kv[1].values())):
    print("  %-18s %3d  %3d / %3d / %3d / %3d"
          % (name, sum(c.values()), c["ok"], c["progress"], c["refused"], c["rejected"]))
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
