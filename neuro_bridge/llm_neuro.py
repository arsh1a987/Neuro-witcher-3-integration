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
ap.add_argument("--model", default="", help="model id (default: the first one LM Studio serves)")
ap.add_argument("--minutes", type=float, default=10.0, help="stop deciding after this long")
ap.add_argument("--max-actions", type=int, default=40, help="stop deciding after this many actions")
ap.add_argument("--settle", type=float, default=2.5, help="seconds of game messages to collect after a result")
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
    "Keep 'why' to one short sentence. /no_think"
)


def outcome(ok, message, name=""):
    """ok / refused / rejected. Success=true means the game ran the command; refusals come back as text."""
    if not ok:
        return "rejected"
    head = message.strip().lower()[:90]
    # the mod's refusals start with the command's own word: "talk: they're gone", "bomb: no living target 3"
    word = name.split("_")[0]
    if word and head.startswith(word + ":"):
        return "refused"
    if re.search(r"\b(can't|couldn't|cannot|won't|isn't possible|not while|no living|nothing to|"
                 r"is gone|got stuck|too low|didn't answer|refused)\b", head):
        return "refused"
    if head.startswith("gwent:"):
        return "refused"
    return "ok"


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
        self.actions = {}           # name -> registered action (name, description, schema)
        self.events = []            # recent lines for the prompt
        self.force = None           # pending actions/force data
        self.pending = {}           # action id -> (name, data, sent time)
        self.failed_calls = {}      # exact action arguments -> refusal text
        self.ids = itertools.count(1)
        self.t0 = time.time()
        self.count = 0
        self.last_result = 0.0
        self.ws = None
        self.model = args.model
        self.done = False
        self.log("session", format_version=2, endpoint=args.url,
                 requested_model=args.model or "auto", max_actions=args.max_actions,
                 settle_seconds=args.settle, history_chars=args.history)

    def log(self, kind, **kw):
        kw = {"t": round(time.time() - self.t0, 2), "type": kind, **kw}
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
        if self.failed_calls:
            prompt += "\n\nDo not repeat these exact refused/rejected calls unless the relevant list has been refreshed:"
            for (failed_name, failed_data), message in list(self.failed_calls.items())[-6:]:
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
            failed_message = self.failed_calls[signature]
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
                self.log("guarded_repeat", action=name, data=data, message=self.failed_calls[signature])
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
        elif c == "context":
            m = d.get("message", "")
            self.log("context", message=m, silent=d.get("silent", True))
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
            if rating in ("refused", "rejected"):
                self.failed_calls[action_key(name, data)] = msg_text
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

    async def brain(self):
        while not self.done:
            await asyncio.sleep(0.3)
            if self.pending or not self.ws:
                continue
            if time.time() - self.t0 > args.minutes * 60 or self.count >= args.max_actions:
                self.done = True
                break
            # act on a force at once; otherwise let the game's messages settle after the last result
            if self.force or (self.actions and time.time() - self.last_result > args.settle):
                await self.decide()
        self.log("end", actions=self.count, minutes=round((time.time() - self.t0) / 60, 1))
        print("session over: %d actions, log %s" % (self.count, self.path), flush=True)

    async def handler(self, ws):
        self.ws = ws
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
        async with websockets.serve(self.handler, "localhost", 8000):
            print("LLM Neuro on ws://localhost:8000, logging to", self.path, flush=True)
            await self.brain()


def selftest():
    assert outcome(False, "x") == "rejected"
    assert outcome(True, "talk: they're gone", "talk_name") == "refused"
    assert outcome(True, "bomb: no living target 3, run neuro_combat first", "bomb") == "refused"
    assert outcome(True, "Walk to Container ended: ok=true, 2.4 m left", "loot") == "ok"
    assert outcome(True, "Geralt eats Bread: HP refills slowly for a while. HP 5%", "eat") == "ok"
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
