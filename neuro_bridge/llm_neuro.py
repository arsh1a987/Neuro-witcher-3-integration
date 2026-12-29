"""A local LLM standing in for Neuro: a Neuro API websocket server on port 8000 (like mock_neuro.py)
that lets a model served by LM Studio pick the actions, and logs everything it does.

    lms server start ; lms load <model>          (LM Studio, OpenAI-compatible API on :1234)
    python llm_neuro.py [--minutes 10] [--max-actions 40] [--url http://localhost:1234/v1]
    python neuro_bridge.py                       (in another window; it connects to this)
    python llm_log_report.py [log.jsonl]         (summary of a session)

Each session writes llm_sessions/session_<time>.jsonl: one JSON object per line, type =
session (runner settings), context (a game message), force (the game asked for a decision),
decision (what the model picked and why, with latency), result, error, end. Outcomes are
ok, refused, or rejected.
"""
import argparse, asyncio, itertools, json, os, re, sys, time, urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
ap = argparse.ArgumentParser()
ap.add_argument("--url", default="http://localhost:1235/v1", help="LM Studio's server (this PC serves on 1235)")
ap.add_argument("--port", type=int, default=8000,
                help="port this stand-in serves the bridge on; if not 8000, start the bridge with NEURO_SDK_WS_URL=ws://localhost:<port>")
ap.add_argument("--model", default="", help="model id (default: the first one LM Studio serves)")
ap.add_argument("--minutes", type=float, default=10.0, help="stop deciding after this long")
ap.add_argument("--max-actions", type=int, default=40, help="stop deciding after this many actions")
ap.add_argument("--settle", type=float, default=1.5,
                help="seconds of game messages to collect after an action the game reacts to (talk, choose...)")
ap.add_argument("--history", type=int, default=7000, help="characters of recent events in each prompt")
ap.add_argument("--selftest", action="store_true")
args = ap.parse_args()

SYSTEM = (
    "You are Neuro-sama, an AI VTuber, playing The Witcher 3 as Geralt of Rivia through game actions. "
    "Each turn you pick exactly ONE action from the list. Ids in actions come from the numbers in recent "
    "game messages (e.g. [3] or 'Wolf [12]'); use them exactly. Play the game: follow the tracked quest, "
    "talk to people, fight what attacks you, loot, explore. If an action failed or was refused, read why "
    "and do something different instead of repeating the same action with the same arguments. "
    # game rules belong in the action descriptions and game messages, which real Neuro also sees:
    # rules only in this prompt would make test sessions look better than she'll play
    "Keep 'why' under 10 words. /no_think"
)


def outcome(ok, message, name=""):
    """ok / refused / rejected. Success=true means the game ran the command; refusals come back as text."""
    if not ok:
        return "rejected"
    head = message.strip().lower()[:90]
    # the mod's refusals start with the command's own word: "talk: they're gone", "bomb: no living target 3"
    word = name.split("_")[0]
    if word and (head.startswith(word + ":") or head.startswith(name + ":")):
        return "refused"
    if re.search(r"(nobody|no one) called", head):
        return "refused"
    if re.search(r"\b(can't|couldn't|cannot|won't|isn't possible|not while|no living|nothing to|"
                 r"is gone|got stuck|too low|didn't answer|refused)\b", head):
        return "refused"
    if head.startswith("gwent:"):
        return "refused"
    return "ok"


# While Geralt travels the runner waits instead of asking the model every few seconds (it re-targeted
# every 7 s and never arrived). Walk messages keep the wait going; an end, a force or 45 s of silence stop it.
WALK_START = ("Walking ", "Asking the game for the way", "Heading out the door", "Still heading to",
              "Already on the way", "Riding ", "Following ", "Still following")
WALK_END = (" ended:", "interrupted", "Couldn't get past", "No route to", "not while Geralt", "Stopped",
            "Lost ", "Stuck following", "has stopped here", "Loot sweep")


# Actions the game answers a moment later (a scene starts, the next line plays, a load): wait --settle for
# that. Everything else carries its answer in the result: ask again after QUICK_SETTLE. A fixed 2.5 s after
# every result was ~40% of each 7 s action cycle.
SLOW = {"talk", "choose", "haggle", "haggle_safe", "use", "popup_choose", "continue", "load_older", "take_notice",
        "meditate", "fast_travel", "board", "read", "track"}
QUICK_SETTLE = 0.4
REFUSED_SECS = 60.0         # a refusal is about that moment (a fight, a closed shop): then it may be tried again
# the mod asks for the same call again as a confirmation: that's the way through, not a repeat
ASKS_AGAIN = re.compile(r"Send the same|again to go on|drop it again|anyway, \w+\(")


def settle_after(name):
    return args.settle if name in SLOW else min(QUICK_SETTLE, args.settle)


def is_npc_line(text):
    return text.startswith("[Dialogue]") or " says: " in text


def walking_after(walking, text):
    """Still travelling after this message? An end wins over a start in the same message. NPC lines
    ("Guard says: Stopped by the gate") say nothing about Geralt's walk."""
    if is_npc_line(text):
        return walking
    if any(k in text for k in WALK_END):
        return False
    if any(k in text for k in WALK_START):
        return True
    return walking


def action_lines(actions):
    out = []
    for name in sorted(actions):
        a = actions[name]
        props = (a.get("schema") or {}).get("properties") or {}
        p = ""
        if props:
            required = set((a.get("schema") or {}).get("required") or [])
            p = " args: " + ", ".join(
                "%s%s%s" % (k, "=" + "|".join(v["enum"]) if v.get("enum") else ":" + str(v.get("type", "")),
                            " (required)" if k in required else "")
                for k, v in props.items())
        out.append("- %s: %s%s" % (name, a.get("description", ""), p))
    return "\n".join(out)


def action_key(name, data):
    return name, json.dumps(data, sort_keys=True, separators=(",", ":"))


class Session:
    def __init__(self):
        os.makedirs(os.path.join(HERE, "llm_sessions"), exist_ok=True)
        self.path = os.path.join(HERE, "llm_sessions", time.strftime("session_%Y%m%d_%H%M%S.jsonl"))
        self.log_f = open(self.path, "a", encoding="utf-8")
        # every prompt and raw reply, apart from the main log so that one stays readable
        self.prompt_f = open(self.path.replace(".jsonl", ".prompts.jsonl"), "a", encoding="utf-8")
        self.actions = {}           # name -> registered action (name, description, schema)
        self.events = []            # recent lines for the prompt
        self.force = None           # pending actions/force data
        self.pending = {}           # action id -> (name, data, sent time)
        self.failed_calls = {}      # exact action arguments -> (refusal text, when)
        self.ids = itertools.count(1)
        self.t0 = time.time()
        self.count = 0
        self.last_result = 0.0
        self.last_name = ""         # the last result's action: how long to let the game's messages settle
        self.walking, self.walk_heard = False, 0.0
        self.ws = None
        self.model = args.model
        self.done = False
        self.log("session", format_version=3, endpoint=args.url,
                 requested_model=args.model or "auto", max_actions=args.max_actions,
                 settle_seconds=args.settle, history_chars=args.history)

    def log(self, kind, **kw):
        # wall: clock time, to line this log up with the bridge's journal (logs/bridge_*.jsonl)
        kw = {"t": round(time.time() - self.t0, 2), "wall": round(time.time(), 2), "type": kind, **kw}
        self.log_f.write(json.dumps(kw, ensure_ascii=False) + "\n")
        self.log_f.flush()

    def event(self, line):
        self.events.append(line)
        while sum(len(e) for e in self.events) > args.history and len(self.events) > 1:
            self.events.pop(0)

    # ---------------------------------------------------------------- the model
    def ask(self, prompt, names):
        if not self.model:
            with urllib.request.urlopen(args.url + "/models", timeout=10) as r:
                self.model = json.load(r)["data"][0]["id"]
        body = {
            "model": self.model,
            "messages": [{"role": "system", "content": SYSTEM}, {"role": "user", "content": prompt}],
            "temperature": 0.6,
            "max_tokens": 600,
            "reasoning_effort": "none",     # Qwen 3.5 otherwise reasons 1000+ tokens and never answers (5 s vs 35+ s)
            "response_format": {"type": "json_schema", "json_schema": {"name": "action", "strict": True, "schema": {
                "type": "object",
                "properties": {"action": {"type": "string", "enum": sorted(names)},
                               "data": {"type": "object"},
                               "why": {"type": "string"}},
                "required": ["action", "data", "why"]}}},
        }
        req = urllib.request.Request(args.url + "/chat/completions", json.dumps(body).encode(),
                                     {"Content-Type": "application/json"})
        with urllib.request.urlopen(req, timeout=180) as r:
            reply = json.load(r)
        text = reply["choices"][0]["message"]["content"] or ""
        self.prompt_f.write(json.dumps({"wall": round(time.time(), 2), "model": self.model, "prompt": prompt,
                                        "reply": text}, ensure_ascii=False) + "\n")
        self.prompt_f.flush()
        text = re.sub(r"<think>.*?</think>", "", text, flags=re.S).strip()
        if not text:
            raise ValueError("no answer (it spent all its tokens thinking)")
        return json.loads(text), reply.get("usage", {})

    async def decide(self):
        ws = self.ws
        if not ws:
            return
        names = set(self.actions)
        force = self.force
        if force:
            names &= set(force.get("action_names", []))
        if not names:
            return
        prompt = "Actions you can use now:\n" + action_lines({n: self.actions[n] for n in names})
        prompt += "\n\nRecent game events (oldest first):\n" + "\n".join(self.events[-60:])
        if force:
            prompt += "\n\nTHE GAME NEEDS A DECISION NOW: %s\n%s\nPick one of: %s" % (
                force.get("query", ""), force.get("state", ""), ", ".join(sorted(names)))
        self.failed_calls = {k: v for k, v in self.failed_calls.items() if time.time() - v[1] < REFUSED_SECS}
        if self.failed_calls:
            prompt += "\n\nDo not repeat these exact refused/rejected calls unless the relevant list has been refreshed:"
            for (failed_name, failed_data), (message, _) in list(self.failed_calls.items())[-6:]:
                prompt += "\n- %s %s: %s" % (failed_name, failed_data, message[:180])
        prompt += "\n\nYour next action as JSON:"
        t = time.time()
        try:
            pick, usage = await asyncio.to_thread(self.ask, prompt, names)
        except Exception as e:
            self.log("error", where="model", error=str(e))
            print("model error:", e, flush=True)
            await asyncio.sleep(5)
            return
        latency = round(time.time() - t, 2)
        name, data, why = pick.get("action"), pick.get("data") or {}, pick.get("why", "")
        if self.ws is not ws or self.force is not force:
            self.log("superseded", action=name, reason="connection or force changed during inference",
                     forced=bool(force), latency=latency)
            return
        signature = action_key(name, data)
        if signature in self.failed_calls:
            failed_message = self.failed_calls[signature][0]
            correction = ("\n\nYour selected call was already refused: %s %s -> %s. "
                          "Do not repeat it. Choose a different action or a corrected id."
                          % (name, json.dumps(data, sort_keys=True), failed_message[:180]))
            try:
                pick, usage = await asyncio.to_thread(self.ask, prompt + correction, names)
            except Exception as e:
                self.log("error", where="model_retry", error=str(e))
                print("model correction error:", e, flush=True)
                self.last_result = time.time()
                return
            latency = round(time.time() - t, 2)
            name, data, why = pick.get("action"), pick.get("data") or {}, pick.get("why", "")
            if self.ws is not ws or self.force is not force:
                self.log("superseded", action=name, reason="connection or force changed during correction",
                         forced=bool(force), latency=latency)
                return
            signature = action_key(name, data)
            if signature in self.failed_calls:
                self.log("guarded_repeat", action=name, data=data, message=self.failed_calls[signature][0])
                self.event("I was prevented from repeating a refused action with the same arguments.")
                self.last_result = time.time()
                return
        if name not in names or name not in self.actions:
            self.log("error", where="pick", error="not an available action", pick=pick)
            return
        aid = "a%d" % next(self.ids)
        if force is not None:
            self.force = None
        self.pending[aid] = (name, data, time.time())
        self.count += 1
        self.log("decision", id=aid, action=name, data=data, why=why, forced=bool(force),
                 model=self.model, latency=latency, prompt_tokens=usage.get("prompt_tokens"),
                 completion_tokens=usage.get("completion_tokens"))
        self.event("> I did %s %s (%s)" % (name, json.dumps(data), why))
        print("%6.1f  [%d] %s %s  (%.1fs) %s" % (time.time() - self.t0, self.count, name, json.dumps(data), latency, why), flush=True)
        try:
            await ws.send(json.dumps({"command": "action", "data": {"id": aid, "name": name, "data": json.dumps(data)}}))
        except Exception as e:
            self.pending.pop(aid, None)
            self.last_result = time.time()
            self.log("error", where="websocket", error=str(e))

    # ---------------------------------------------------------------- the bridge
    def on_message(self, msg):
        c, d = msg.get("command"), msg.get("data") or {}
        if c == "actions/register":
            for a in d.get("actions", []):
                self.actions[a["name"]] = a
        elif c == "actions/unregister":
            for n in d.get("action_names", []):
                self.actions.pop(n, None)
            # a force whose actions are all gone (a tutorial popup closed before the model answered) is
            # over: kept, it left nothing to pick and the runner stood still for good
            if self.force and not set(self.force.get("action_names", [])) & set(self.actions):
                self.log("force_dropped", actions=self.force.get("action_names", []))
                self.force = None
        elif c == "context":
            m = d.get("message", "")
            self.log("context", message=m, silent=d.get("silent", True))
            self.track_walk(m)
            self.event(m.replace("\n", " / "))
        elif c == "actions/force":
            self.force = d
            self.log("force", query=d.get("query"), actions=d.get("action_names"), priority=d.get("priority"))
            self.event("! The game asks: " + d.get("query", ""))
        elif c == "action/result":
            aid = d.get("id", "")
            name, data, sent = self.pending.pop(aid, ("?", {}, time.time()))
            msg_text = d.get("message", "") or ""
            rating = outcome(d.get("success", False), msg_text, name)
            self.track_walk(msg_text)
            if ASKS_AGAIN.search(msg_text):
                self.failed_calls.pop(action_key(name, data), None)
            elif rating in ("refused", "rejected"):
                self.failed_calls[action_key(name, data)] = (msg_text, time.time())
            else:
                self.failed_calls.pop(action_key(name, data), None)
                if name == "inventory":
                    self.failed_calls = {k: v for k, v in self.failed_calls.items() if k[0] != "eat"}
                elif name == "potions":
                    self.failed_calls = {k: v for k, v in self.failed_calls.items() if k[0] != "drink"}
                elif name == "alchemy":
                    self.failed_calls = {k: v for k, v in self.failed_calls.items() if k[0] != "brew"}
            self.log("result", id=aid, action=name, data=data, success=d.get("success"), outcome=rating,
                     seconds=round(time.time() - sent, 2), message=msg_text)
            self.event("< %s %s: %s" % (name, rating, msg_text.replace("\n", " / ")[:600]))
            print("        -> %s: %s" % (rating, msg_text.replace("\n", " / ")[:160]), flush=True)
            self.last_result = time.time()
            self.last_name = name

    def track_walk(self, text):
        was = self.walking
        self.walking = walking_after(self.walking, text)
        if self.walking and not is_npc_line(text) and any(k in text for k in WALK_START):
            self.walk_heard = time.time()
        if self.walking != was:
            self.log("walking", now=self.walking)
        if was and not self.walking:
            self.last_result = time.time()      # a walk's end is its result: settle as after the order itself

    async def brain(self):
        while not self.done:
            await asyncio.sleep(0.1)
            if self.pending or not self.ws:
                continue
            if time.time() - self.t0 > args.minutes * 60 or self.count >= args.max_actions:
                self.done = True
                break
            # act on a force at once; otherwise let the game's messages settle after the last result
            # travelling: wait for the walk's end, a force, or 45 s without a walk message
            if self.walking and not self.force and time.time() - self.walk_heard < 45.0:
                continue
            if self.force or (self.actions and time.time() - self.last_result > settle_after(self.last_name)):
                await self.decide()
        self.log("end", actions=self.count, minutes=round((time.time() - self.t0) / 60, 1))
        print("session over: %d actions, log %s" % (self.count, self.path), flush=True)

    async def handler(self, ws):
        self.ws = ws
        self.pending.clear()    # actions sent on an old connection get no result: waiting on them stalled for good
        print("bridge connected", flush=True)
        try:
            async for raw in ws:
                try:
                    self.on_message(json.loads(raw))
                except ValueError:
                    pass
        finally:
            self.ws = None

    async def run(self):
        import websockets
        try:
            server = await websockets.serve(self.handler, "localhost", args.port)
        except OSError:
            sys.exit("Port %d is taken by another program. Use another one, e.g. --port 8001, and start the bridge "
                     "with NEURO_SDK_WS_URL=ws://localhost:8001" % args.port)
        async with server:
            print("LLM Neuro on ws://localhost:%d, logging to %s" % (args.port, self.path), flush=True)
            await self.brain()


def selftest():
    assert walking_after(False, "Walking 11 m to Elsa") is True
    assert walking_after(True, "Walk to Elsa ended: ok=true, 1.2 m left") is False
    assert walking_after(True, "Walking 3 m to Elsa / Walk to Elsa ended: ok=true") is False
    assert walking_after(True, "Geralt hit by Wolf, HP 80%") is True
    assert walking_after(True, "Stopped") is False                      # the result of stop()
    assert walking_after(True, "Guard says: Stopped by the gate, Walking ") is True
    assert walking_after(True, "Loot sweep done (5 containers): 3 books.") is False   # its walks end silently
    assert walking_after(False, "Still following Mererid, 4 m ahead of Geralt (60 m so far).") is True
    assert outcome(True, "walk_to: nobody called Mererid nearby. People here (use the id):", "walk_to") == "refused"
    assert outcome(True, "talk: nobody called Mererid nearby.", "talk") == "refused"
    assert outcome(True, "Talking to Barber", "talk") == "ok"
    assert settle_after("status") < settle_after("talk") and settle_after("choose") == args.settle
    class Stub:
        pass
    s = Stub()
    s.actions, s.log = {"tutorial_continue": {}, "walk_to": {}}, lambda *a, **k: None
    s.force = {"action_names": ["tutorial_continue"]}
    Session.on_message(s, {"command": "actions/unregister", "data": {"action_names": ["walk_to"]}})
    assert s.force is not None                  # its action is still there
    Session.on_message(s, {"command": "actions/unregister", "data": {"action_names": ["tutorial_continue"]}})
    assert s.force is None                      # popup gone before the model answered: force over
    for ask in ("walk_to: not while Geralt is still on the way (last order: a walk, 9 m left). Send the same walk_to again within 20 s",
                "drop: [23] in the bag is Pig hide. 23 is also Container 5 m away: loot(23) opens it. To drop Pig hide anyway, drop(23) again",
                "Careful before talking to Vesemir: ... or talk to Vesemir again to go on", "Opened the inventory: drop it again now"):
        assert ASKS_AGAIN.search(ask), ask
    assert not ASKS_AGAIN.search("talk: Barber won't talk right now")
    assert outcome(False, "x") == "rejected"
    assert outcome(True, "talk: they're gone", "talk_name") == "refused"
    assert outcome(True, "bomb: no living target 3, run neuro_combat first", "bomb") == "refused"
    assert outcome(True, "Walk to Container ended: ok=true, 2.4 m left", "loot") == "ok"
    assert outcome(True, "Geralt eats Bread: HP refills slowly for a while. HP 5%", "eat") == "ok"
    assert outcome(True, "gwent: no card choice is open", "gwent_pick") == "refused"
    assert outcome(True, "Walking 11 m to Elsa") == "ok"
    assert outcome(True, "Threw Samum at Wolf [116] (1 left)") == "ok"
    assert outcome(True, "Couldn't reach Wolf [63] (6.2 m away)") == "refused"
    assert outcome(True, "Hint: keep the hand") == "ok"
    assert outcome(True, "gwent: no card choice is open") == "refused"
    assert action_key("eat", {"id": 3, "qty": 1}) == action_key("eat", {"qty": 1, "id": 3})
    assert action_key("eat", {"id": 3}) != action_key("drink", {"id": 3})
    lines = action_lines({"stance": {"name": "stance", "description": "How to fight.",
                                     "schema": {"properties": {"style": {"type": "string", "enum": ["a", "b"]}}}}})
    assert lines == "- stance: How to fight. args: style=a|b", lines
    lines = action_lines({"go": {"name": "go", "description": "Travel.",
                                 "schema": {"properties": {"id": {"type": "integer"},
                                                           "rs": {"type": "string", "enum": ["road"]}},
                                            "required": ["id"]}}})
    assert lines == "- go: Travel. args: id:integer (required), rs=road", lines
    print("selftest ok")


if __name__ == "__main__":
    if args.selftest:
        selftest()
        sys.exit(0)
    s = Session()
    try:
        asyncio.run(s.run())
    except KeyboardInterrupt:
        s.log("end", actions=s.count, minutes=round((time.time() - s.t0) / 60, 1), interrupted=True)
        print("stopped: %d actions, log %s" % (s.count, s.path))
