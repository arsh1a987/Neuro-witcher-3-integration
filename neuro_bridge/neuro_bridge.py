"""Neuro-sama <-> The Witcher 3 bridge for the modNeuroProbe mod.

Neuro API (websocket, VedalAI/neuro-sdk)  <->  this script  <->  the game's debug port (rw3d protocol)

Run:
    1. Start the game with  bin\\x64_dx12\\witcher3.exe -net -debugscripts  (the debug port, 37001).
    2. python neuro_bridge.py         (Neuro's address: env NEURO_SDK_WS_URL, default ws://localhost:8000)
    python neuro_bridge.py --selftest checks the packet codec and the action table offline.

How it works:
    - Each Neuro action is one neuro_* exec command of the mod. The argument types are read from the
      mod's own exec signatures, so the schema always matches the scripts.
    - The debug port only returns what a command logs, so the bridge polls neuro_poll(after) about
      once a second: new notifications (numbered, never sent twice) plus one state line
      (player, combat, dialogue, menus...). The state picks which actions are registered.
    - A command's own notifications become its action/result; everything else becomes context.
"""
import asyncio, json, os, re, struct, sys, time

GAME = "The Witcher 3"
WS_URL = os.environ.get("NEURO_SDK_WS_URL", "ws://localhost:8000")
W3_HOST = os.environ.get("W3_HOST", "127.0.0.1")
W3_PORT = int(os.environ.get("W3_PORT", "37001"))
POLL_SECS = 1.0
IDLE_FORCE_SECS = 120.0     # exploring with no action for this long: ask her what to do next
HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPTS = os.environ.get("NEURO_PROBE_SCRIPTS",
                         os.path.join(HERE, "..", "mods", "modNeuroProbe", "content", "scripts", "local"))


def log(*a):
    print(time.strftime("%H:%M:%S"), *a, flush=True)


# Levers, doors and quest objects only react to the real interact key (native code), so the mod
# asks for it in the state line and this presses it in the focused game window. E = scan code 0x12.
INTERACT_SCAN = int(os.environ.get("W3_INTERACT_SCAN", "0x12"), 16)


async def press_key(scan, hold=0.08):
    if os.name != "nt":
        return
    import ctypes
    down, up = 0x0008, 0x0008 | 0x0002     # KEYEVENTF_SCANCODE, + KEYEVENTF_KEYUP
    ctypes.windll.user32.keybd_event(0, scan, down, 0)
    await asyncio.sleep(hold)
    ctypes.windll.user32.keybd_event(0, scan, up, 0)
    log("pressed scan code 0x%02x" % scan)


# ------------------------------------------------------------------ rw3d wire protocol
# Packet: DE AD, u16 BE total length (including head, length and tail), items, BE EF.
# Items are tagged: Int32 81 32 + i32 BE, StringUTF8 AC 08 + (81 16 + i16 BE byte count) + bytes.
# (SpontanCombust/rusty_witcher_debugger, crates/net/src/protocol)

def p_utf8(s):
    b = s.encode("utf-8")
    return b"\xAC\x08\x81\x16" + struct.pack(">h", len(b)) + b

def p_i32(v):
    return b"\x81\x32" + struct.pack(">I", v & 0xFFFFFFFF)

def packet(*items):
    body = b"".join(items)
    return b"\xDE\xAD" + struct.pack(">H", len(body) + 6) + body + b"\xBE\xEF"

def parse_items(body):
    out, i = [], 0
    while i < len(body):
        tag = body[i:i + 2]
        i += 2
        if tag == b"\x81\x08":
            out.append(struct.unpack(">b", body[i:i + 1])[0]); i += 1
        elif tag == b"\x81\x16":
            out.append(struct.unpack(">h", body[i:i + 2])[0]); i += 2
        elif tag == b"\x81\x32":
            out.append(struct.unpack(">i", body[i:i + 4])[0]); i += 4
        elif tag == b"\x71\x32":
            out.append(struct.unpack(">I", body[i:i + 4])[0]); i += 4
        elif tag == b"\x81\x64":
            out.append(struct.unpack(">q", body[i:i + 8])[0]); i += 8
        elif tag == b"\xAC\x08":
            n = struct.unpack(">h", body[i + 2:i + 4])[0]; i += 4
            out.append(body[i:i + n].decode("utf-8", "replace")); i += n
        elif tag == b"\x9C\x16":
            n = struct.unpack(">h", body[i + 2:i + 4])[0]; i += 4
            out.append(body[i:i + 2 * n].decode("utf-16-be", "replace")); i += 2 * n
        else:
            out.append(tag)     # unknown tag: keep the bytes, like rw3d does
    return out

MAGIC1, MAGIC2 = 0x12345678, 0x81160008
EXEC_OK = "Spam: Command executed without errors"
EXEC_FAIL = "Warn: Failed to process command"


class Game:
    """One debug-port connection; exec() is serialised so replies match requests in order."""

    def __init__(self):
        self.reader = self.writer = None
        self.lock = asyncio.Lock()
        self.replies = asyncio.Queue()
        self.task = None

    @property
    def up(self):
        return self.writer is not None

    async def connect(self):
        self.reader, self.writer = await asyncio.wait_for(asyncio.open_connection(W3_HOST, W3_PORT), 3)
        for ns in ("Config", "Remote", "ScriptCompiler", "ScriptDebugger", "ScriptProfiler", "scripts", "Utility"):
            self.writer.write(packet(p_utf8("BIND"), p_utf8(ns)))
        await self.writer.drain()
        self.replies = asyncio.Queue()
        self.task = asyncio.create_task(self.read_loop())

    async def read_loop(self):
        try:
            while True:
                head = await self.reader.readexactly(4)
                if head[:2] != b"\xDE\xAD":
                    raise ConnectionError("bad packet head")
                n = struct.unpack(">H", head[2:])[0]
                rest = await self.reader.readexactly(n - 4)
                if rest[-2:] != b"\xBE\xEF":
                    raise ConnectionError("bad packet tail")
                items = parse_items(rest[:-2])
                if len(items) >= 3 and items[0] == MAGIC1 and (items[1] & 0xFFFFFFFF) == MAGIC2:
                    await self.replies.put(items[2] if isinstance(items[2], str) else "")
        except Exception as e:
            log("game connection lost:", e)
        finally:
            self.close()

    def close(self):
        if self.writer:
            try:
                self.writer.close()
            except Exception:
                pass
        self.reader = self.writer = None
        self.replies.put_nowait(None)   # wakes a waiting exec

    async def reload(self):
        """Recompile the scripts. On 5.02 a fresh game drops all script log output until a hot
        reload (seen in testing); the debug-port replies are this bridge's only way to read it."""
        async with self.lock:
            if self.up:
                self.writer.write(packet(p_utf8("scripts"), p_utf8("reload")))
                await self.writer.drain()

    async def exec(self, cmd, timeout=10.0):
        """Run one console command. Returns its log text, or None if the game didn't answer."""
        async with self.lock:
            if not self.up:
                return None
            while not self.replies.empty():
                self.replies.get_nowait()
            self.writer.write(packet(p_utf8("Remote"), p_i32(MAGIC1), p_i32(MAGIC2), p_utf8(cmd)))
            await self.writer.drain()
            try:
                return await asyncio.wait_for(self.replies.get(), timeout)
            except asyncio.TimeoutError:
                return None


# ------------------------------------------------------------------ actions
# name: (situations, description, enums, flags)  flags: g = Geralt only, c = Ciri only
# Situations: E exploring, C combat, T time held for a threat, D dialogue choices, L loot window,
# S shop, ST stash, G Gwent match, K Gwent deck screen, M other menu, X dead, B letter, U tutorial.
SIGNS = ["igni", "aard", "quen", "yrden", "axii"]
DIRS = ["left", "right", "forward", "back"]
STYLES = ["auto", "direct", "road", "explore"]
FACTIONS = ["northern", "nilfgaard", "scoiatael", "monsters", "skellige"]
ROWS = ["close", "ranged", "siege"]

ACTIONS = {
    # exploring
    "nearby": ("E", "List people, enemies, doors and objects around you, with ids for walk_to and talk. range in metres (optional).", {}, ""),
    "walk_to": ("E", "Walk to something from nearby, by its id.", {}, ""),
    "walk_name": ("E", "Walk to the nearest person or thing whose name contains text, e.g. merchant.", {}, ""),
    "walk_ahead": ("E", "Walk straight ahead (metres optional).", {}, ""),
    "places": ("E", "List map places nearby (villages, camps, caves) as p<number>. Use the number with go.", {}, ""),
    "go": ("E", "Travel to place p<id> from places. rs: auto, direct, road or explore (optional).", {"rs": STYLES}, ""),
    "explore": ("E", "Walk to the nearest place on the map not visited yet.", {}, ""),
    "stop": ("EC", "Stop walking, fighting or whatever you are doing.", {}, ""),
    "unstuck": ("E", "Wiggle free when stuck on terrain, then retry the last walk.", {}, ""),
    "resume_walk": ("E", "Continue the walk a fight interrupted (same destination, talk or loot at the end).", {}, ""),
    "dive": ("E", "Dive under water (while swimming).", {}, ""),
    "surface": ("E", "Swim back up for air.", {}, ""),
    "containers": ("E", "List chests, bodies and other lootable containers nearby, with ids.", {}, ""),
    "loot": ("E", "Walk to container id and open it.", {}, ""),
    "talk": ("E", "Walk to person id from nearby and talk to them.", {}, ""),
    "talk_name": ("E", "Find and talk to someone by name or role, e.g. blacksmith or innkeeper.", {}, ""),
    "quests": ("E", "List your quests and the tracked objective.", {}, ""),
    "track": ("E", "Track quest id from quests.", {}, ""),
    "follow_quest": ("E", "Travel to the tracked quest objective. rs as in go (optional).", {"rs": STYLES}, ""),
    "signposts": ("E", "List discovered signposts and harbors for fast travel.", {}, ""),
    "fast_travel": ("E", "Fast travel to signpost ft<id>; stand at a signpost first.", {}, ""),
    "board": ("E", "Read the nearest notice board.", {}, ""),
    "take_notice": ("E", "Take notice n from the notice board (often starts a contract).", {}, ""),
    "senses": ("EC", "Use witcher senses to highlight clues and tracks nearby.", {}, ""),
    "investigate": ("E", "Walk to clue id and examine it.", {}, ""),
    "follow_trail": ("E", "Follow a trail of clues or footprints, clue to clue.", {}, ""),
    "read": ("E", "Read book or letter id from the inventory (shown on screen for chat).", {}, ""),
    "bestiary": ("EC", "Bestiary tips on a monster (weaknesses), by name.", {}, ""),
    "meditate": ("E", "Meditate for hours (0 = until morning): heals, refills potions.", {}, "g"),
    "save": ("E", "Save the game.", {}, ""),
    "stash_open": ("E", "Open the stash (stand next to one).", {}, "g"),
    "more": ("ECTDLSSTGKMBU", "Show the next page of the last long list.", {}, ""),
    "objects": ("E", "List levers, doors, items and other usable objects nearby, with ids.", {}, ""),
    "use": ("E", "Walk to object id from objects and use it (pull, open, pick up, examine).", {}, ""),
    "interact": ("EC", "Use whatever the game prompts for right in front of you.", {}, ""),
    "sneak": ("E", "Sneak (true): walk slowly and hear who is looking your way. false to stop.", {}, ""),
    # horse
    "call_horse": ("E", "Whistle for your horse.", {}, ""),
    "mount": ("E", "Get on your horse (call it first if it's far). Then go, follow_quest and walks ride.", {}, ""),
    "dismount": ("E", "Get off the horse.", {}, ""),
    "gallop": ("E", "While riding: true for full speed (tires the horse), false for a normal gallop.", {}, ""),
    # supplies and gear
    "eat": ("EMC", "Eat or drink item id from inventory: HP refills over a while.", {}, "g"),
    "oil": ("EM", "Put blade oil id on a sword (sword: steel or silver, optional).", {"sword": ["steel", "silver"]}, "g"),
    "rune": ("EM", "Socket rune id into sword item id (glyphs into armor). Permanent.", {}, "g"),
    "quickslot": ("EM", "Put potion, food or drink id into quick slot 1-4 (drink uses these).", {}, "g"),
    "crafts": ("E", "What the blacksmith or armorer next to you can make from your diagrams.", {}, "g"),
    "craft": ("E", "Have item id from crafts made (costs materials and crowns).", {}, "g"),
    # character (exploring or in a menu)
    "inventory": ("EMSST", "List items: gear, alchemy, ingredients, junk, books, all, or part of a name.", {}, "g"),
    "equip": ("EM", "Equip item id from inventory.", {}, "g"),
    "drop": ("EM", "Drop item id (qty optional).", {}, "g"),
    "repair": ("EMS", "Repair item id with a repair kit.", {}, "g"),
    "skills": ("EM", "Skill points, slots and skills you can learn.", {}, "g"),
    "skill_info": ("EM", "Details of skill id.", {}, "g"),
    "learn": ("EM", "Learn skill id, optionally putting it in slot.", {}, "g"),
    "slot_skill": ("EM", "Put skill id in slot.", {}, "g"),
    "alchemy": ("EM", "Potions and oils you can brew (which = all lists every recipe).", {"which": ["all"]}, "g"),
    "brew": ("EM", "Brew recipe id from alchemy.", {}, "g"),
    "mutagens": ("EM", "Mutagen slots and the mutagens you have.", {}, "g"),
    "slot_mutagen": ("EM", "Put mutagen id in slot.", {}, "g"),
    "remove_mutagen": ("EM", "Take the mutagen out of slot.", {}, "g"),
    "potions": ("EMC", "Potions in the quick slots, charges and toxicity.", {}, "g"),
    # combat
    "combat": ("CT", "Your HP, stamina, weapon and every enemy with ids.", {}, ""),
    "threat": ("T", "Answer the held-time prompt: 1 fight, 2 run away, 3 ignore them.", {}, ""),
    "attack": ("CT", "Attack enemy id until it dies (heavy for heavy attacks).", {}, ""),
    "auto_next": ("C", "After a kill, attack the next enemy automatically (true/false).", {}, ""),
    "dodge": ("CT", "Quick dodge left, right, forward or back.", {"dir": DIRS}, ""),
    "roll": ("CT", "Roll (Ciri: dash) left, right, forward or back.", {"dir": DIRS}, ""),
    "guard": ("CT", "Raise (true) or lower (false) your guard to parry.", {}, ""),
    "sign": ("ECT", "Cast a sign at the nearest enemy: igni (fire), aard (push), quen (shield), yrden (trap), axii (stun).", {"sign": SIGNS}, "g"),
    "sign_at": ("CT", "Cast sign at enemy id.", {"sign": SIGNS}, "g"),
    "shoot": ("CT", "Shoot enemy id with the crossbow (knocks flying enemies down).", {}, "g"),
    "retreat": ("CT", "Run away from the enemies.", {}, ""),
    "draw": ("ECT", "Draw a sword: steel (people), silver (monsters), or leave empty for the right one.", {"kind": ["steel", "silver", "auto"]}, ""),
    "drink": ("CT", "Drink the potion in quick slot n (1-4).", {}, "g"),
    "blink": ("CT", "Ciri: teleport to strike enemy id and every enemy near it (-1 = nearest).", {}, "c"),
    "charge": ("CT", "Ciri: charged lunge at enemy id (-1 = nearest).", {}, "c"),
    # dialogue
    "choices": ("D", "Show the dialogue options again.", {}, ""),
    "choose": ("D", "Pick dialogue option index.", {}, ""),
    "haggle": ("D", "Name a price when bargaining (amount).", {}, ""),
    "haggle_safe": ("D", "Accept the bargaining offer that can't go wrong.", {}, ""),
    # loot window
    "take": ("L", "Take item n from the open container.", {}, ""),
    "take_all": ("L", "Take everything from the open container.", {}, ""),
    "close_loot": ("L", "Close the container.", {}, ""),
    # shop and stash
    "shop": ("S", "What the merchant sells that you can afford (filter optional, all for everything).", {}, "g"),
    "buy": ("S", "Buy shop item id (qty optional).", {}, "g"),
    "sell": ("S", "Sell item id (qty optional).", {}, "g"),
    "sell_junk": ("S", "Sell all junk.", {}, "g"),
    "stash": ("ST", "Put item id into the stash (qty optional).", {}, "g"),
    "unstash": ("ST", "Take item id out of the stash (qty optional).", {}, "g"),
    "close_menu": ("SSTKMB", "Close the open menu or letter.", {}, ""),
    # gwent
    "gwent_board": ("G", "The Gwent board, your hand and a hint.", {}, ""),
    "gwent_play": ("G", "Play hand card h (row close, ranged or siege for agile cards).", {"row": ROWS}, ""),
    "gwent_decoy": ("G", "Play decoy h to take back board card b.", {}, ""),
    "gwent_pass": ("G", "Pass the round.", {}, ""),
    "gwent_keep": ("G", "Keep your starting hand.", {}, ""),
    "gwent_rules": ("GK", "Gwent rules: abilities, factions or decks.", {"topic": ["abilities", "factions", "decks"]}, ""),
    "gwent_decks": ("K", "Your Gwent decks.", {}, ""),
    "gwent_deck": ("K", "One faction's deck in detail.", {"faction": FACTIONS}, ""),
    "gwent_select": ("K", "Use the faction's deck.", {"faction": FACTIONS}, ""),
    "gwent_add": ("K", "Add collection card id to the deck.", {}, ""),
    "gwent_remove": ("K", "Remove deck card id.", {}, ""),
    "gwent_leader": ("K", "Pick leader id.", {}, ""),
    "gwent_first": ("K", "Go first (true) or second (false) when you may choose.", {}, ""),
    "gwent_start": ("K", "Start the match with this deck.", {}, ""),
    # other
    "continue": ("X", "Load the last checkpoint after dying.", {}, ""),
    "tutorial_continue": ("U", "Close the tutorial message.", {}, ""),
}
FORCE_LOUD = ("Time is held", "Timed choice", "was defeated", "Geralt died", "Ciri died", "Level up",
              "Reminder:", "Tutorial:", "Combat started", "Combat over", "winds up an attack", "LOW HP",
              "switched to Ciri", "Back to Geralt", "New alchemy formula", "Received ")


def read_signatures(folder):
    """exec function neuro_x( a : int, optional b : name )  ->  {"x": [("a", "int", True), ("b", "name", False)]}"""
    sigs = {}
    for f in sorted(os.listdir(folder)):
        if not f.endswith(".ws"):
            continue
        text = open(os.path.join(folder, f), encoding="utf-8", errors="replace").read()
        for m in re.finditer(r"^exec function neuro_(\w+)\(\s*([^)]*?)\s*\)", text, re.M):
            params = []
            for p in filter(None, (x.strip() for x in m.group(2).split(","))):
                opt = p.startswith("optional ")
                pn, pt = (x.strip() for x in p.replace("optional ", "").split(":"))
                params.append((pn, pt, not opt))
            sigs[m.group(1)] = params
    return sigs


JTYPE = {"int": "integer", "float": "number", "bool": "boolean", "name": "string", "string": "string"}


def build_catalog(sigs):
    cat = {}
    for n, (sit, desc, enums, flags) in ACTIONS.items():
        if n not in sigs:
            raise SystemExit("action %s has no exec function neuro_%s in the mod" % (n, n))
        props, req = {}, []
        for pn, pt, r in sigs[n]:
            s = {"type": JTYPE[pt]}
            if pn in enums:
                s["enum"] = enums[pn]
            props[pn] = s
            if r:
                req.append(pn)
        a = {"name": n, "description": desc}
        if props:
            a["schema"] = {"type": "object", "properties": props, "required": req}
        cat[n] = {"action": a, "params": sigs[n], "sit": sit, "flags": flags}
    return cat


def command(entry, name, data):
    """Neuro's JSON arguments -> 'neuro_x(1, igni)'. Raises ValueError with a message for Neuro."""
    args, given = [], []
    for pn, pt, req in entry["params"]:
        if pn in data and data[pn] is not None and data[pn] != "":
            given.append(pn)
    last = max((i for i, (pn, _, _) in enumerate(entry["params"]) if pn in given), default=-1)
    for i, (pn, pt, req) in enumerate(entry["params"]):
        if i > last:
            if req:
                raise ValueError("missing %s" % pn)
            break
        v = data.get(pn)
        if v is None or v == "":
            if req:
                raise ValueError("missing %s" % pn)
            v = {"int": 0, "float": 0.0, "bool": False}.get(pt)
            if v is None:
                raise ValueError("give %s too" % pn)
        if pt == "int":
            if isinstance(v, bool) or float(v) != int(float(v)):
                raise ValueError("%s must be a whole number" % pn)
            args.append(str(int(float(v))))
        elif pt == "float":
            args.append(repr(float(v)))
        elif pt == "bool":
            if isinstance(v, str):
                v = v.lower() in ("true", "1", "yes")
            args.append("true" if v else "false")
        elif pt == "name":
            v = re.sub(r"[^A-Za-z0-9_]", "", str(v).replace(" ", "_")).lower()
            enum = entry["action"].get("schema", {}).get("properties", {}).get(pn, {}).get("enum")
            if enum and v not in enum:
                raise ValueError("%s must be one of %s" % (pn, ", ".join(enum)))
            args.append(v)
        else:
            args.append('"' + re.sub(r'["()\\]', "", str(v)) + '"')
    return "neuro_%s(%s)" % (name, ", ".join(args))


def clean(text):
    text = text.replace("<br>", "\n")
    text = re.sub(r"<[^>]+>", "", text)
    return re.sub(r"\bneuro_", "", text).strip()


def situation(st):
    if not st:
        return ""
    if st.get("alive") == "false":
        return "X"
    if st.get("choices") == "true":
        return "D"
    if st.get("scene") == "true":
        return ""           # a cutscene or dialogue line: nothing to do but watch
    for key, sit in (("book", "B"), ("tutorial", "U"), ("gwent", "G"), ("deck", "K"),
                     ("shop", "S"), ("stash", "ST"), ("loot", "L")):
        if st.get(key) == "true":
            return sit
    if st.get("menu", "none") != "none":
        return "M"
    if st.get("threat") == "true":
        return "T"
    if st.get("combat") == "true":
        return "C"
    return "E"


def wanted(cat, st):
    sit = situation(st)
    if not sit:
        return set()
    ciri = st.get("player") == "ciri"
    out = set()
    for n, e in cat.items():
        sits = re.findall(r"ST|[A-Z]", e["sit"])
        if sit not in sits:
            continue
        if ("g" in e["flags"] and ciri) or ("c" in e["flags"] and not ciri):
            continue
        out.add(n)
    return out


# ------------------------------------------------------------------ the bridge

class Bridge:
    def __init__(self, cat):
        self.cat = cat
        self.game = Game()
        self.ws = None
        self.last_seq = 0
        self.state = {}
        self.registered = set()
        self.force_names = set()        # the action force waiting for an answer
        self.last_action = time.time()
        self.prev = {}
        self.part_seq, self.part = 0, ""    # a long notification arriving in chunks
        self.turn = asyncio.Lock()          # a command and the polls that collect its output
        self.reloaded = 0.0

    # -- game side
    def notes(self, reply):
        """Whole new notifications in a poll reply, the state line, and whether more are waiting.
        Lines: NEURO|time|out|seq|offset|length|text  and  NEURO|time|state|k=v,..."""
        new, state = [], None
        for line in (reply or "").split("\n"):
            i = line.find("NEURO|")
            if i < 0:
                continue
            parts = line[i:].split("|", 6)
            if len(parts) == 7 and parts[2] == "out" and all(p.isdigit() for p in parts[3:6]):
                seq, off, total = int(parts[3]), int(parts[4]), int(parts[5])
                if seq <= self.last_seq:
                    continue
                if seq != self.part_seq or off != len(self.part):
                    if off != 0:
                        continue        # a chunk of something we don't have the start of
                    self.part_seq, self.part = seq, ""
                self.part += parts[6]
                if len(self.part) >= total:
                    new.append(clean(self.part))
                    self.last_seq, self.part_seq, self.part = seq, 0, ""
            elif len(parts) >= 4 and parts[2] == "state":
                state = dict(kv.split("=", 1) for kv in "|".join(parts[3:]).split(",") if "=" in kv)
        more = bool(state) and int(state.get("out", "0") or 0) > len(new)
        return new, state, more

    async def drain(self):
        """Poll until the outbox is empty. Returns (notifications, state); state None if no answer."""
        got, st = [], None
        for _ in range(20):
            reply = await self.game.exec("neuro_poll(%d, %d)" % (self.last_seq, len(self.part)))
            if reply is None:
                break
            if reply.startswith(EXEC_FAIL):
                log("neuro_poll failed: the mod's scripts didn't compile, or the game is loading")
                break
            if reply.startswith(EXEC_OK):
                # the command ran but logged nothing: script logging is off until a hot reload
                if time.time() - self.reloaded > 600:
                    self.reloaded = time.time()
                    log("no script log output: hot-reloading the scripts once (takes a minute)")
                    await self.game.reload()
                break
            new, s, more = self.notes(reply)
            if s and s.get("seq", "").isdigit() and int(s["seq"]) < self.last_seq:
                log("probe restarted (seq %s < %d): numbering from 0" % (s["seq"], self.last_seq))
                self.last_seq, self.part_seq, self.part = 0, 0, ""
                continue
            got += new
            st = s or st
            if not more:
                break
        return got, st

    async def poll(self):
        async with self.turn:
            new, st = await self.drain()
        if new:
            await self.context("\n".join(new), silent=not any(k in t for t in new for k in FORCE_LOUD))
        if st:
            await self.on_state(st, new)

    async def on_state(self, st, new):
        want = wanted(self.cat, st)
        gone, add = self.registered - want, want - self.registered
        if gone:
            await self.send("actions/unregister", {"action_names": sorted(gone)})
        if add:
            await self.send("actions/register", {"actions": [self.cat[n]["action"] for n in sorted(add)]})
        self.registered = want
        if self.force_names and not (self.force_names & want):
            self.force_names = set()    # the moment passed (dialogue over, fight ended)
        prev, self.prev, self.state = self.prev, st, st
        text = "\n".join(new)
        if st.get("threat") == "true" and prev.get("threat") != "true":
            await self.force("Enemies attack and time is held for you.",
                             "Fight (threat 1), run (threat 2), ignore them (threat 3), or act directly.",
                             ["threat", "attack", "retreat", "sign", "combat"], "high", text)
        elif st.get("choices") == "true" and prev.get("choices") != "true":
            await self.force("A dialogue is waiting for your answer.", "Pick an option with choose.",
                             ["choose", "haggle", "haggle_safe", "choices"],
                             "critical" if "Timed choice" in text else "medium", text)
        elif st.get("tutorial") == "true" and prev.get("tutorial") != "true":
            await self.force("A tutorial explains a game mechanic.", "Read it, then tutorial_continue.",
                             ["tutorial_continue"], "low", text)
        elif situation(st) == "E" and time.time() - self.last_action > IDLE_FORCE_SECS:
            self.last_action = time.time()
            await self.force("You are exploring and haven't done anything for a while.",
                             "What next? A main or side quest, a contract from a notice board, an unexplored "
                             "place, someone to talk to, or Gwent: whatever you like, the main story can wait.",
                             ["quests", "explore", "places", "board", "nearby", "follow_quest", "talk_name"], "low", "")
        if st.get("press") == "interact":
            await press_key(INTERACT_SCAN)
        elif st.get("press") == "dismount":
            await press_key(INTERACT_SCAN, 0.4)     # E too, held: input.settings binds it with State=Duration

    async def game_loop(self):
        while True:
            if not self.game.up:
                try:
                    await self.game.connect()
                    log("connected to the game on port", W3_PORT)
                    # start from now: the probe's backlog is old news to Neuro
                    self.last_seq, self.part_seq, self.part = 0, 0, ""
                    _, st, _ = self.notes(await self.game.exec("neuro_poll(0, 0)"))
                    if st and st.get("seq", "").isdigit():
                        self.last_seq, self.part_seq, self.part = int(st["seq"]), 0, ""
                except Exception:
                    await self.unregister_all("The game isn't running or its debug port is closed.")
                    await asyncio.sleep(3)
                    continue
            await self.poll()
            await asyncio.sleep(POLL_SECS)

    # -- Neuro side
    async def send(self, cmd, data=None):
        if not self.ws:
            return
        msg = {"command": cmd, "game": GAME}
        if data is not None:
            msg["data"] = data
        try:
            await self.ws.send(json.dumps(msg))
        except Exception as e:
            log("send failed:", e)

    async def context(self, message, silent=True):
        log("context%s: %s" % ("" if silent else " (loud)", message[:160].replace("\n", " / ")))
        await self.send("context", {"message": message, "silent": silent})

    async def force(self, state, query, names, priority, ctx):
        names = [n for n in names if n in self.registered]
        if not names or self.force_names:
            return
        self.force_names = set(names)
        log("force", names, priority)
        data = {"query": query, "action_names": names, "priority": priority, "ephemeral_context": False}
        data["state"] = (state + "\n" + ctx).strip()
        await self.send("actions/force", data)

    async def unregister_all(self, why):
        if self.registered:
            await self.send("actions/unregister", {"action_names": sorted(self.registered)})
            await self.context(why, silent=True)
            self.registered = set()
            self.prev = {}

    async def on_action(self, d):
        aid, name = d.get("id", ""), d.get("name", "")
        self.last_action = time.time()
        if name in self.force_names:
            self.force_names = set()
        if name not in self.registered:
            return await self.result(aid, False, "%s isn't possible right now" % name)
        try:
            args = json.loads(d.get("data") or "{}")
            if not isinstance(args, dict):
                raise ValueError("arguments must be an object")
            cmd = command(self.cat[name], name, args)
        except (ValueError, TypeError) as e:
            return await self.result(aid, False, "%s: %s" % (name, e))
        log("action", name, "->", cmd)
        async with self.turn:
            reply = await self.game.exec(cmd)
            new, st = ([], None) if reply is None or reply.startswith(EXEC_FAIL) else await self.drain()
        if reply is None:
            return await self.result(aid, True, "The game didn't answer (loading?). Try again in a moment.")
        if reply.startswith(EXEC_FAIL):
            return await self.result(aid, False, "The game refused the command (its scripts may be broken).")
        # success means "the game ran it"; refusals come back as text, so a force isn't retried in a loop
        await self.result(aid, True, "\n".join(new) or "Done.")
        if st:
            await self.on_state(st, [])

    async def result(self, aid, ok, message):
        log("result", "ok" if ok else "FAIL", message[:160].replace("\n", " / "))
        await self.send("action/result", {"id": aid, "success": ok, "message": message})

    async def neuro_loop(self):
        import websockets
        while True:
            try:
                async with websockets.connect(WS_URL) as ws:
                    self.ws = ws
                    log("connected to Neuro at", WS_URL)
                    await self.send("startup")
                    self.registered, self.prev, self.force_names = set(), {}, set()
                    await self.context("Neuro plays The Witcher 3 as Geralt of Rivia. Notifications describe what "
                                       "happens; actions do things. Numbers in lists are ids for actions. It's an "
                                       "open world: side quests, monster contracts, treasure, horse rides and Gwent "
                                       "are as much the game as the main story, so do what looks fun.", True)
                    async for raw in ws:
                        try:
                            msg = json.loads(raw)
                        except ValueError:
                            continue
                        c = msg.get("command")
                        if c == "action":
                            asyncio.create_task(self.on_action(msg.get("data") or {}))
                        elif c == "actions/reregister_all":
                            names, self.registered = self.registered, set()
                            if names:
                                await self.send("actions/register", {"actions": [self.cat[n]["action"] for n in sorted(names)]})
                                self.registered = names
            except Exception as e:
                log("Neuro connection:", e)
            self.ws = None
            await asyncio.sleep(3)

    async def run(self):
        await asyncio.gather(self.game_loop(), self.neuro_loop())


# ------------------------------------------------------------------ self-test

def selftest():
    # byte layouts from rw3d's own source and tests
    assert packet(p_utf8("BIND"), p_utf8("Remote")).hex() == "dead001cac0881160004" + b"BIND".hex() + "ac0881160006" + b"Remote".hex() + "beef"
    assert len(p_utf8("Gaderypoluki")) == 18
    pk = packet(p_utf8("Remote"), p_i32(MAGIC1), p_i32(MAGIC2), p_utf8("neuro_poll(3)"))
    assert struct.unpack(">H", pk[2:4])[0] == len(pk)
    assert parse_items(pk[4:-2]) == ["Remote", MAGIC1, MAGIC2 - (1 << 32), "neuro_poll(3)"]
    cat = build_catalog(read_signatures(SCRIPTS))
    assert command(cat["sign"], "sign", {"sign": "Igni"}) == "neuro_sign(igni)"
    assert command(cat["go"], "go", {"id": 3}) == "neuro_go(3)"
    assert command(cat["go"], "go", {"id": 3, "rs": "road"}) == "neuro_go(3, road)"
    assert command(cat["walk_name"], "walk_name", {"text": 'the "merchant"'}) == 'neuro_walk_name("the merchant")'
    assert command(cat["attack"], "attack", {"id": 2, "heavy": True}) == "neuro_attack(2, true)"
    for bad in ({}, {"id": 1.5}):
        try:
            command(cat["loot"], "loot", bad)
            raise AssertionError("accepted %r" % bad)
        except ValueError:
            pass
    b = Bridge(cat)
    new, st, more = b.notes("x\nNEURO|1.1|state|seq=5,player=ciri,alive=true,combat=true,threat=false,scene=false,"
                            "choices=false,menu=none,out=2\nNEURO|1.0|out|5|0|26|Hi<br>neuro_drink(2) heals")
    assert new == ["Hi\ndrink(2) heals"] and b.last_seq == 5 and st["player"] == "ciri" and more
    assert b.notes("NEURO|1.2|out|5|0|2|Hi")[0] == []           # already delivered
    # a long one in two chunks, then a chunk without its start (ignored)
    assert b.notes("NEURO|1|out|6|0|10|abcde")[0] == [] and b.part == "abcde"
    assert b.notes("NEURO|1|out|6|5|10|fghij\nNEURO|1|out|8|3|9|xyz")[0] == ["abcdefghij"] and b.last_seq == 6
    w = wanted(cat, st)
    assert "blink" in w and "drink" not in w and "attack" in w and "walk_to" not in w
    w = wanted(cat, dict(st, player="geralt", combat="false"))
    assert "walk_to" in w and "skills" in w and "blink" not in w
    assert wanted(cat, dict(st, scene="true")) == set()
    assert wanted(cat, dict(st, choices="true", scene="true")) == {"choose", "choices", "haggle", "haggle_safe", "more"}
    print("selftest ok:", len(cat), "actions")


if __name__ == "__main__":
    if "--selftest" in sys.argv:
        selftest()
    else:
        cat = build_catalog(read_signatures(SCRIPTS))
        log("%d actions, Neuro at %s, game at %s:%d" % (len(cat), WS_URL, W3_HOST, W3_PORT))
        try:
            asyncio.run(Bridge(cat).run())
        except KeyboardInterrupt:
            pass
