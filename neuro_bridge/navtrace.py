"""What Geralt really did on a walk: a recorder that runs in the game, a report, and a map.

    python w3.py trace "neuro_walk_to(\\"Barber\\")"      record one command's walk
    python w3.py walktest                               the fixed walks, each recorded
    python navtrace.py --selftest

Every 0.05 s of game time: where he is and faces, where the mod steers him and how fast, how fast he really
moves, and how far the nearest wall is ahead and 45 degrees to each side, at chest and at shin height.
"""
import math, os, sys

OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "bin", "x64_dx12", "tw3se", "out", "neuro_trace.csv")
FEEL = 1.5              # metres the recorder looks for walls
FIELDS = ("t", "x", "y", "z", "face", "want", "push", "steer", "ahead", "left", "right", "low", "person")

# One Lua line for TW3SE. Headings are the game's: 0 = north (+y), growing to the left.
START = """
if NTH then w3.off_tick(NTH) end
NT = {} local last = 0
local V = function(p, h, d, up) local r = math.rad(h) return {X = p.X - math.sin(r) * d, Y = p.Y + math.cos(r) * d, Z = p.Z + up, W = 1} end
NTH = w3.on_tick(function()
  local pl = w3.player() if not pl then return end
  local now = w3.global("theGame"):GetEngineTimeAsSeconds() if now - last < 0.05 then return end last = now
  local pr = w3.global("theGame"):GetNeuroProbe() local p = pl:GetWorldPosition() local want = pr.steerHeading
  local feel = function(h, up) local a = V(p, h, 0, up) local hit, q = w3.world.trace(a, V(p, h, FEEL, up))
    if hit and q then return math.sqrt((q.X - a.X) ^ 2 + (q.Y - a.Y) ^ 2) end return FEEL end
  local near = 9 if pr.steerActive then local ok, acts = pcall(w3.call, "GetActorsInRange", pl, 1.5, 6, "", true)
    if ok and type(acts) == "table" then for _, a in ipairs(acts) do if a ~= pl then local q = a:GetWorldPosition()
      near = math.min(near, math.sqrt((q.X - p.X) ^ 2 + (q.Y - p.Y) ^ 2)) end end end end
  NT[#NT + 1] = string.format("%.3f,%.2f,%.2f,%.2f,%.0f,%.0f,%.2f,%d,%.2f,%.2f,%.2f,%.2f,%.2f", now, p.X, p.Y, p.Z, pl:GetHeading(),
    want, pr.steerSpeed, pr.steerActive and 1 or 0, feel(want, 1.2), feel(want + 45, 1.2), feel(want - 45, 1.2), feel(want, 0.45), near)
end) return "ok"
""".replace("FEEL", str(FEEL))
STOP = """if NTH then w3.off_tick(NTH) NTH = nil end local f = io.open([[%s]], "w") f:write(table.concat(NT, "\\n")) f:close() local n = #NT NT = nil return tostring(n)"""


def one_line(lua):
    return " ".join(lua.split("\n"))


async def start(g):
    answer = await g.ask("lua " + one_line(START), 5)
    if answer != "ok":
        raise RuntimeError("the recorder didn't start: " + answer)


async def stop(g):
    path = os.path.abspath(OUT)
    answer = await g.ask("lua " + STOP % path, 10)
    if not answer.isdigit():
        raise RuntimeError("the recording wasn't written: " + answer)
    return read(open(path).read())


def read(text):
    return [dict(zip(FIELDS, map(float, l.split(",")))) for l in text.split("\n") if l.count(",") == len(FIELDS) - 1]


def turn(a, b):
    """Degrees from heading b to a, -180..180: + is to the left."""
    return (a - b + 180) % 360 - 180


def flat(a, b):
    return math.hypot(a["x"] - b["x"], a["y"] - b["y"])


def compass(h):
    return ("north", "north-west", "west", "south-west", "south", "south-east", "east", "north-east")[round((h % 360) / 45) % 8]


def off_route(s, route):
    """How far a sample is from the route's line (0 without one)."""
    best = 1e9
    for a, b in zip(route, route[1:]):
        dx, dy = b[0] - a[0], b[1] - a[1]
        k = max(0, min(1, ((s["x"] - a[0]) * dx + (s["y"] - a[1]) * dy) / ((dx * dx + dy * dy) or 1)))
        best = min(best, math.hypot(s["x"] - a[0] - k * dx, s["y"] - a[1] - k * dy))
    return best if len(route) > 1 else 0.0


def cause(s):
    """Why he isn't moving, from what's round him."""
    if s["push"] < 0.1:
        return "waiting (the mod stands him still)"
    if s["ahead"] < 0.8:
        return "a wall %.1f m ahead" % s["ahead"]
    if s["low"] < 0.8:
        return "something low %.1f m ahead (chest height is clear)" % s["low"]
    if s["person"] < 1.2:
        return "a person %.1f m away" % s["person"]
    if min(s["left"], s["right"]) < 0.5:
        return "a wall on the %s, %.1f m" % ("left" if s["left"] < s["right"] else "right", min(s["left"], s["right"]))
    if abs(turn(s["want"], s["face"])) > 60:
        return "turning %d degrees" % abs(turn(s["want"], s["face"]))
    return "nothing the rays see"


def analyse(samples, route=()):
    """Numbers and a list of moments worth looking at: (seconds from the start, length, sample, text)."""
    s = [x for x in samples if x["steer"]]
    if len(s) < 3:
        return None
    t0, moments, halt = s[0]["t"], [], None
    back = 0
    for i, x in enumerate(s):
        while x["t"] - s[back]["t"] > 0.25:             # speed over the last quarter second: single frames jitter
            back += 1
        dt = x["t"] - s[back]["t"]
        x["speed"] = flat(x, s[back]) / dt if dt > 0.04 else 0.0
        slow = x["speed"] < 0.6 and x["t"] - t0 > 0.6   # he needs ~0.5 s to get going
        if slow and halt is None:
            halt = x
        if halt is not None and (not slow or i == len(s) - 1):
            if x["t"] - halt["t"] > 0.35:
                moments.append((halt["t"] - t0, x["t"] - halt["t"], halt, cause(halt)))
            halt = None
    gone = sum(flat(a, b) for a, b in zip(s, s[1:]) if flat(a, b) < 2)      # not a teleport
    secs = s[-1]["t"] - t0
    stray = [off_route(x, route) for x in s]
    return {"secs": secs, "walked": gone, "straight": flat(s[0], s[-1]), "speed": gone / secs if secs else 0,
            "top": max(x["speed"] for x in s), "halted": sum(m[1] for m in moments),
            "brushed": sum(1 for x in s if min(x["ahead"], x["left"], x["right"]) < 0.4) / len(s),
            "aim": sum(abs(turn(x["want"], x["face"])) for x in s) / len(s), "stray": max(stray), "moments": moments}


def report(r):
    if not r:
        return "  he never moved"
    out = ["  %.1f s, walked %.0f m for %.0f m as the crow flies; %.1f m/s on average, %.1f at best" % (
        r["secs"], r["walked"], r["straight"], r["speed"], r["top"]),
        "  stood still %.1f s; within 0.4 m of a wall %.0f%% of the time; faced %.0f degrees off his course on average; at most %.1f m off the route" % (
        r["halted"], 100 * r["brushed"], r["aim"], r["stray"])]
    for at, long, s, why in r["moments"][:12]:
        out.append("  %5.1f s  stopped %.1f s at (%.0f, %.0f, %.0f) heading %s: %s" % (at, long, s["x"], s["y"], s["z"], compass(s["want"]), why))
    return "\n".join(out)


def draw(samples, route, r, title):
    """An SVG map, north up: the route (blue), his path (green fast, red slow), walls the rays hit (grey), stops (rings)."""
    s = [x for x in samples if x["steer"]]
    xs, ys = [x["x"] for x in s] + [p[0] for p in route], [x["y"] for x in s] + [p[1] for p in route]
    x0, y1 = min(xs) - 3, max(ys) + 3
    k = 900 / max(max(xs) + 3 - x0, y1 - min(ys) + 3)
    at = lambda x, y: (round((x - x0) * k, 1), round((y1 - y) * k, 1))
    out = []
    for x in s:
        for side, d in ((0, x["ahead"]), (45, x["left"]), (-45, x["right"])):
            if d < FEEL - 0.01:
                h = math.radians(x["want"] + side)
                out.append('<circle cx="%s" cy="%s" r="2" fill="#888"/>' % at(x["x"] - math.sin(h) * d, x["y"] + math.cos(h) * d))
    if len(route) > 1:
        out.append('<polyline points="%s" fill="none" stroke="#36c" stroke-width="1.5" stroke-dasharray="6 4"/>' % " ".join("%s,%s" % at(p[0], p[1]) for p in route))
    for a, b in zip(s, s[1:]):
        if flat(a, b) < 2:
            out.append('<line x1="%s" y1="%s" x2="%s" y2="%s" stroke="hsl(%d 80%% 40%%)" stroke-width="3"/>' % (*at(a["x"], a["y"]), *at(b["x"], b["y"]), min(120, 25 * b.get("speed", 0))))
    for n, m in enumerate((r or {}).get("moments", []), 1):
        x, y = at(m[2]["x"], m[2]["y"])
        out.append('<circle cx="%s" cy="%s" r="9" fill="none" stroke="#c00" stroke-width="2"/><text x="%s" y="%s" fill="#c00">%d: %s</text>' % (x, y, x + 12, y + 4, n, m[3]))
    w, h = 900, round((y1 - min(ys) + 3) * k)
    return ('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 %d %d" font-family="sans-serif" font-size="13"><rect width="100%%" height="100%%" fill="#fff"/>'
            '<text x="10" y="18">%s</text>%s<line x1="10" y1="%d" x2="%d" y2="%d" stroke="#000" stroke-width="2"/><text x="10" y="%d">5 m</text></svg>'
            % (w, h + 30, title.replace("&", "&amp;").replace("<", "&lt;"), "".join(out), h + 12, 10 + 5 * k, h + 12, h + 27))


def selftest():
    def at(i, x, y, **kw):
        return dict({"t": i * 0.05, "x": x, "y": y, "z": 0, "face": 0, "want": 0, "push": 1, "steer": 1, "ahead": FEEL, "left": FEEL, "right": FEEL, "low": FEEL, "person": 9}, **kw)
    run = [at(i, 0, i * 0.2) for i in range(60)]                                # 4 m/s north for 3 s
    wall = [at(60 + i, 0, 11.8, ahead=0.4) for i in range(40)]                  # then 2 s against a wall
    r = analyse(run + wall, [(0, 0, 0), (0, 30, 0)])
    assert abs(r["walked"] - 11.8) < 0.1 and r["stray"] < 0.01, r
    assert len(r["moments"]) == 1 and "a wall 0.4 m ahead" in r["moments"][0][3] and 1.5 < r["halted"] < 2.1, r["moments"]
    assert analyse(run)["moments"] == [] and analyse([]) is None
    assert turn(170, -170) == -20 and compass(90) == "west" and compass(-90) == "east"
    assert abs(off_route(at(0, 3, 5), [(0, 0, 0), (0, 10, 0)]) - 3) < 0.01
    assert "something low" in cause(at(0, 0, 0, low=0.5)) and "waiting" in cause(at(0, 0, 0, push=0))
    assert read("1,2,3\n" + ",".join(["1"] * len(FIELDS)))[0]["person"] == 1
    assert draw(run + wall, [(0, 0, 0), (0, 30, 0)], r, "a & b").startswith("<svg")
    print("selftest ok")


if __name__ == "__main__":
    selftest() if "--selftest" in sys.argv else print(__doc__)
