"""Developer tool for the running game, over the same pipe as the bridge.

    python w3.py "neuro_status()" "sleep:2" "neuro_more()"    run commands, print what the mod says
    python w3.py reload                 stop Geralt, recompile the scripts; compile errors with file and line
    python w3.py watch [seconds]        print the mod's lines as they come
    python w3.py trace "neuro_walk_to(\\"Barber\\")"    record that walk: speed, stops and why, a map (navtrace.py)
    python w3.py walktest [name...]     the fixed walks below, recorded; exit code 1 if one fails

Reading here doesn't take anything from the bridge: each reader has its own place in TW3SE's lines.
"""
import asyncio, os, re, sys, time
import navtrace
from neuro_bridge import EXEC_FAIL, HERE, Game, clean, game_in_front, tell_active, unescape

# world (part of its path) -> walks: name, start, goal (x, y, z), seconds allowed. Geralt is put on the start, walks
# to the goal, and must end within ARRIVE metres of it (height counted); a name with "no way" must report no_route
# in time instead. Add a walk here when one goes wrong.
ARRIVE = 2.5
WALKS = {
    "wyzima_castle": [       # the palace in Vizima
        ("across the hall", (-37, -4, 10.2), (-49, -11, 10.1), 7),
        ("hall to gate", (-49, -1, 10.2), (10, -21, 10.1), 21),
        ("gate to barber", (10, -21, 10.2), (-4, 49, 10.1), 26),
        ("no way up", (-12, -10, 9.3), (0.6, -8.5, 14.2), 16),       # workers' scaffolding: say so soon
    ],
    "prolog_village": [      # White Orchard, round the tavern
        ("tavern to merchant", (54, 10, 2.5), (85.6, 3, 2.5), 15),
        ("merchant to tavern", (85.6, 3, 2.6), (54, 10, 2.4), 15),
        ("long way to a field", (85.6, 3, 2.6), (219, 69, 0), 45),
    ],
}


def said(reply):
    """The mod's messages in a reply, as Neuro reads them."""
    return [clean(unescape(l.split("|", 4)[4])) for l in (reply or "").split("\n") if re.match(r"NEURO\|[^|]*\|notify\|", l)]


async def run(g, cmd):
    if cmd.startswith("sleep:"):
        await asyncio.sleep(float(cmd[6:]))
        return
    reply = await g.exec(cmd)
    print("> %s" % cmd)
    if reply is None or reply.startswith(EXEC_FAIL):
        print("   ", reply or "no answer")
    for m in said(reply):
        print("   ", m.replace("\n", "\n    "))


async def watch(g, secs):
    end = time.time() + secs
    while time.time() < end:
        for l in await g.lines():
            print(unescape(l)[:240], flush=True)
        await asyncio.sleep(0.3)


async def reload(g):
    await g.exec("neuro_stop()")            # new code under a running walk state crashed the game (2026-12-02)
    await asyncio.sleep(0.5)
    print(await g.ask("reloadscripts force", 120))


async def trace(g, cmd, name, secs):
    """Run a walk command to its end, recorded. Returns (its walk_end line or "", seconds, the report)."""
    await navtrace.start(g)
    t0, end, route = time.time(), "", []
    lines = (await g.exec(cmd) or "").split("\n")
    while not end and time.time() - t0 < secs:
        for l in lines:
            if "|follow|" in l:             # each piece of the route takes over from the one before
                route += [tuple(map(float, p.split())) for p in l.split("pts=")[1].split(",") if p]
            if "|walk_end|" in l:
                end = l.split("|walk_end|")[1]
        await asyncio.sleep(0.1)
        lines = await g.lines()
    took = time.time() - t0
    if not end:
        await g.exec("neuro_stop()")
    samples = await navtrace.stop(g)
    r = navtrace.analyse(samples, route)
    if r:
        path = os.path.join(HERE, "logs", "walks", re.sub(r"\W+", "_", name).strip("_") + ".svg")
        os.makedirs(os.path.dirname(path), exist_ok=True)
        open(path, "w", encoding="utf-8").write(navtrace.draw(samples, route, r, "%s: %.1f s, %s" % (name, took, end or "no walk end")))
    return end, took, r


async def walk(g, name, start, goal, secs):
    await g.exec("neuro_stop()")
    await g.exec('neuro_lua("w3.player():Teleport({X = %.2f, Y = %.2f, Z = %.2f, W = 1}) return 1")' % start)
    await asyncio.sleep(2.0)                # he drops onto the floor, people around him load
    end, took, r = await trace(g, "neuro_route_to(%.2f, %.2f, %.2f)" % goal, name, secs + 5)
    left = float((re.search(r"remaining=([\d.]+)", end) or [0, "999"])[1])
    ok = took <= secs and ("reason=no_route" in end if "no way" in name else left <= ARRIVE)
    print("%-4s %-22s %5.1f s (max %d)  %5.1f m left  %s" % ("ok" if ok else "FAIL", name, took, secs, left,
                                                           re.sub(r"^mode=latent;|secs=[\d.]+;|remaining=[\d.]+;", "", end) or "no walk end"))
    print(navtrace.report(r))
    return ok


async def walktest(g, names):
    state = await g.exec("neuro_poll(999999, 0)")
    world = (await g.exec('neuro_lua("return w3.world.path()")')) or ""
    walks = next((w for k, w in WALKS.items() if k in world), None)
    if not walks or "alive=true" not in (state or ""):
        sys.exit("no walks for this world: " + (said(world) or ["is a save loaded?"])[0])
    walks = [w for w in walks if not names or w[0] in names]
    if not walks:
        sys.exit("no such walk in this world: " + ", ".join(names))
    results = [await walk(g, *w) for w in walks]
    print("%d of %d walks ok" % (sum(results), len(results)))
    return all(results)


async def main(args):
    g = Game()
    try:
        await g.connect()
    except OSError:
        sys.exit("the game isn't running (or TW3SE isn't installed)")
    if not game_in_front():                 # behind another window it pauses: tests would measure that
        tell_active()
        await asyncio.sleep(0.2)
        await g.exec('neuro_lua("local r = w3.global([[theGame]]):GetGuiManager():GetRootMenu() if r and tostring(r):find([[CommonIngame]]) then r:CloseMenu() end return 1")')
        await asyncio.sleep(0.5)
    if args[0] == "reload":
        await reload(g)
    elif args[0] == "watch":
        await watch(g, float(args[1]) if len(args) > 1 else 60)
    elif args[0] == "trace":
        end, took, r = await trace(g, args[1], args[1], 120)
        print("%.1f s: %s\n%s\nmap: logs/walks/" % (took, end or "no walk end", navtrace.report(r)))
    elif args[0] == "walktest":
        sys.exit(0 if await walktest(g, args[1:]) else 1)
    else:
        for cmd in args:
            await run(g, cmd)


if __name__ == "__main__":
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    asyncio.run(main(sys.argv[1:]))
