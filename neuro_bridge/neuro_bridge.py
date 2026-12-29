"""Neuro-sama <-> The Witcher 3 bridge for the modNeuroProbe mod.

Neuro API (websocket, VedalAI/neuro-sdk)  <->  this script  <->  the game (TW3SE's pipe)

Run:
    1. Start the game (from Steam, no launch options). modNeuroProbe needs TW3SE (the script extender).
    2. python neuro_bridge.py         (Neuro's address: env NEURO_SDK_WS_URL, default ws://localhost:8000)
    python neuro_bridge.py --selftest checks the message codec and the action table offline.
    python w3.py "neuro_status()"     runs one command by hand (also: reload, watch, walktest).

How it works:
    - Each Neuro action is one neuro_* exec command of the mod. The argument types are read from the
      mod's own exec signatures, so the schema always matches the scripts.
    - TW3SE opens \\\\.\\pipe\\tw3se: "exec <command>" runs one, "events <n>" gives the lines scripts sent
      (TW3SE_Emit) after line n. One question per connection, so there is no connection to lose.
    - The bridge polls neuro_poll(after): new notifications (numbered, never sent twice) plus one state
      line (player, combat, dialogue, menus...). The state picks which actions are registered.
    - The bridge also services paused menus and prioritizes low-health recovery.
    - A command's own notifications become its action/result; everything else becomes context.
"""
import asyncio, json, math, os, re, sys, time

GAME = "The Witcher 3"
WS_URL = os.environ.get("NEURO_SDK_WS_URL", "ws://localhost:8000")
PIPE = os.environ.get("W3_PIPE", r"\\.\pipe\tw3se")
POLL_SECS = 1.0             # idle: nothing is happening that she'd need to hear about at once
POLL_FAST_SECS = 0.3        # walking, fighting, a scene: walk ends, hits and lines reach her ~0.5 s sooner
IDLE_FORCE_SECS = 120.0     # exploring with no action for this long: ask her what to do next
HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPTS = os.environ.get("NEURO_PROBE_SCRIPTS",
                         os.path.join(HERE, "..", "mods", "modNeuroProbe", "content", "scripts", "local"))


def repeat_note(last, key, msg):
    """(new last, note): the note when the same call got the same answer as the time before. A test
    model tried to eat its steel sword 5 times in a row, refused the same way each time."""
    n = last[2] + 1 if last and last[0] == key and last[1] == msg else 1
    note = ("\n(The same %s gave the same answer %d times in a row: try something different.)" % (key[0], n)
            if n >= 2 else "")
    return (key, msg, n), note


def blen(s):
    """Length as the game counts it: its StrLen/StrMid work in UTF-8 bytes ("Sile" with an accent is 5),
    so a notification with an accented name never looked complete when counted in characters. Replies are
    decoded with surrogateescape, so a chunk cut inside a letter keeps its raw bytes."""
    return len(s.encode("utf-8", "surrogateescape"))


def unescape(s):
    """Text with raw bytes (surrogateescape) back to proper text, once the pieces are joined."""
    return s.encode("utf-8", "surrogateescape").decode("utf-8", "replace")


def log(*a):
    a = [unescape(x) if isinstance(x, str) else x for x in a]
    print(time.strftime("%H:%M:%S"), *a, flush=True)
    journal("log", msg=" ".join(str(x) for x in a))


# ------------------------------------------------------------------ session journal
# One JSON line per event in logs/bridge_<time>.jsonl: what the game told Neuro, what she did and got
# back (command, reply, time taken), forces, key presses, state changes and the mod's debug lines
# (routes, guide, snags, hits, autosaves). "wall" is the clock time, to line it up with llm_neuro's log.
JOURNAL = None          # opened by main; the self-test runs without one
SHOT_DIR = None
SHOTS = os.environ.get("NEURO_SHOTS", "1") != "0"
last_shot = 0.0


def journal(kind, **kw):
    if JOURNAL:
        JOURNAL.write(json.dumps({"wall": round(time.time(), 2), "type": kind, **kw}, ensure_ascii=False) + "\n")
        JOURNAL.flush()


def screenshot(reason):
    """The game window as a small JPEG in logs/shots, at most one every 15 s, and only while the game is
    in front, so nothing else on the screen is ever captured. Shows afterwards where Geralt got stuck or
    died. NEURO_SHOTS=0 turns it off."""
    global last_shot
    if not JOURNAL or not SHOT_DIR or not SHOTS or os.name != "nt" or time.time() - last_shot < 15:
        return
    if not game_in_front():
        return
    last_shot = time.time()
    try:
        import ctypes, ctypes.wintypes
        from PIL import ImageGrab
        user32 = ctypes.windll.user32
        user32.SetProcessDPIAware()             # window coordinates in real pixels, as the grab uses
        r = ctypes.wintypes.RECT()
        user32.GetWindowRect(user32.GetForegroundWindow(), ctypes.byref(r))
        img = ImageGrab.grab(bbox=(r.left, r.top, r.right, r.bottom), all_screens=True)
        img.thumbnail((960, 960))
        name = time.strftime("%H%M%S_") + re.sub(r"\W+", "_", reason)[:40] + ".jpg"
        img.convert("RGB").save(os.path.join(SHOT_DIR, name), quality=70)
        journal("shot", file=name, reason=reason)
    except Exception as e:
        journal("shot_failed", reason=reason, error=str(e))


def shot_reason(message):
    """What about this message is worth a screenshot, or ''."""
    low = message.lower()
    if "geralt died" in low or "was defeated" in low:
        return "death"
    if "ended: ok=false" in low or "no route to" in low or "couldn't reach" in low or "got stuck" in low:
        return "walk_failed"
    if low.startswith("warning"):
        return "warning"
    return ""


# Orders that send Geralt somewhere. While he walks, a different one needs saying twice within 20 s:
# a test model re-targeted every 7 s (four clues in a row), and the guide needs ~5 s to set off, so
# Geralt never arrived anywhere. Emergency moves (retreat, escape_hazard, unstuck) aren't held.
TRAVEL = {"walk_to", "walk_ahead", "go", "explore", "loot", "loot_sweep", "talk",
          "follow_quest", "fast_travel", "board", "investigate", "follow_trail", "stash_open", "use", "resume_walk",
          "follow"}
CHANGE_SECS = 20.0

STATE_KEYS = ("alive", "player", "combat", "threat", "scene", "choices", "loot", "shop", "stash", "gwent",
              "deck", "book", "tutorial", "menu", "popup", "swarm", "task", "stance", "skillpts", "mutslot", "canbrew",
              "swim", "horse", "resume", "more", "noticeboard", "signpost", "crafter", "stashnear")


# Levers, doors and quest objects only react to the real interact key (native code), so the mod
# asks for it in the state line and this presses it in the focused game window. E = scan code 0x12.
INTERACT_SCAN = int(os.environ.get("W3_INTERACT_SCAN", "0x12"), 16)


def game_in_front():
    """keybd_event types into whatever window is in front: an alt-tabbed Enter would send a Discord
    message or run a terminal command. The game's window title starts with "The Witcher 3"."""
    import ctypes
    user32 = ctypes.windll.user32
    buf = ctypes.create_unicode_buffer(256)
    user32.GetWindowTextW(user32.GetForegroundWindow(), buf, 256)
    return buf.value.startswith("The Witcher 3")


def tell_active():
    """The game opens its pause menu when its window loses the focus, and again each time that's closed. Told
    that it's active (WM_ACTIVATEAPP, WM_ACTIVATE, WM_SETFOCUS) it runs on behind other windows; nothing comes
    to the front, and the keyboard and mouse stay with the window in use."""
    if os.name == "nt":
        import ctypes
        user32 = ctypes.windll.user32
        hwnd = user32.FindWindowW("W2ViewportClass", None)
        for message, wparam in ((0x1C, 1), (0x06, 1), (0x07, 0)):
            user32.PostMessageW(hwnd, message, wparam, 0)


async def press_key(scan, hold=0.08):
    if os.name != "nt":
        return
    if not game_in_front():
        log("key press skipped: the game window isn't in front (scan code 0x%02x)" % scan)
        journal("key", scan="0x%02x" % scan, sent=False)
        return
    journal("key", scan="0x%02x" % scan, sent=True)
    import ctypes
    down, up = 0x0008, 0x0008 | 0x0002     # KEYEVENTF_SCANCODE, + KEYEVENTF_KEYUP
    ctypes.windll.user32.keybd_event(0, scan, down, 0)
    await asyncio.sleep(hold)
    ctypes.windll.user32.keybd_event(0, scan, up, 0)
    log("pressed scan code 0x%02x" % scan)


# ------------------------------------------------------------------ the game's side: TW3SE's pipe
EXEC_FAIL = "error "        # how TW3SE's answer to a refused command starts


class Answer(asyncio.Protocol):
    """Collects one answer; TW3SE closes the pipe after it."""

    def __init__(self):
        self.data, self.done = b"", asyncio.get_running_loop().create_future()

    def data_received(self, data):
        self.data += data

    def connection_lost(self, exc):
        if not self.done.done():
            self.done.set_result(self.data)


class Game:
    """Runs console commands and returns the lines the scripts sent meanwhile, one command at a time."""

    def __init__(self):
        self.lock = asyncio.Lock()
        self.seq = 0            # the last script line read
        self.up = False

    async def ask(self, line, timeout):
        """One question to TW3SE. OSError when the game isn't running, TimeoutError when it's busy."""
        async def talk():
            transport, answer = await asyncio.get_running_loop().create_pipe_connection(Answer, PIPE)
            try:
                transport.write(line.encode("utf-8", "surrogateescape") + b"\n")
                return (await answer.done).decode("utf-8", "surrogateescape").rstrip("\n")
            finally:
                transport.close()
        return await asyncio.wait_for(talk(), timeout)

    async def lines(self, timeout=3.0):
        """The script lines since the last read (an answer holds ~3800 bytes: ask until it's empty)."""
        out = []
        while True:
            head, _, body = (await self.ask("events %d" % self.seq, timeout)).partition("\n")
            self.seq = int(head.split()[1])
            if " lost " in head:
                log("script lines lost:", head)
            if not body:
                return out
            out += body.split("\n")

    async def connect(self):
        """From now on: older lines are old news. Raises OSError while the game isn't running."""
        self.seq = int((await self.ask("events", 3.0)).split()[1])
        self.up = True

    async def exec(self, cmd, timeout=10.0):
        """Run one console command. Returns the script lines it caused, an EXEC_FAIL answer, or None if the
        game didn't answer (closed, or loading)."""
        async with self.lock:
            if not self.up:
                return None
            try:
                answer = await self.ask("exec " + cmd.replace("\n", " ").replace("\r", " "), timeout)
                if answer.startswith(EXEC_FAIL):
                    return answer
                return "\n".join(await self.lines())
            except asyncio.TimeoutError:
                log("the game didn't answer in %.0f s:" % timeout, cmd[:100])
            except OSError as e:
                log("game connection lost:", e)
                self.up = False
            return None


# ------------------------------------------------------------------ actions
# name: (situations, description, enums, flags)  flags: g = Geralt only, c = Ciri only
# Situations: E exploring, C combat, T time held for a threat, D dialogue choices, L loot window,
# S shop, ST stash, G Gwent match, K Gwent deck screen, M other menu, X dead, B letter, U tutorial,
# P a game message box waiting for an answer.
SIGNS = ["igni", "aard", "quen", "yrden", "axii"]
DIRS = ["left", "right", "forward", "back"]
STYLES = ["auto", "explore"]
STANCES = ["aggressive", "defensive", "signs"]
FACTIONS = ["northern", "nilfgaard", "scoiatael", "monsters", "skellige"]
ROWS = ["close", "ranged", "siege"]

ACTIONS = {
    # exploring
    "status": ("E", "One glance: the objective and where it is, your HP, the three people or things that matter most "
                    "around (with ids for walk_to, talk, follow) and anything urgent. Start here when unsure.", {}, ""),
    "nearby": ("E", "List what's around you with ids for walk_to, talk, follow, use and loot: people (default), objects "
                    "(levers, doors, items) or containers (chests, bodies). range in metres (optional).",
               {"kind": ["people", "objects", "containers"]}, ""),
    "walk_to": ("E", "Walk to something: an id from nearby, or a name (the nearest whose name contains it, e.g. merchant).", {}, ""),
    "walk_ahead": ("E", "Walk straight ahead (metres optional).", {}, ""),
    "places": ("E", "List map places nearby (villages, camps, caves) as p<number>. Use the number with go.", {}, ""),
    "go": ("E", "Travel to place p<id> from places. rs: explore = swimming is fine (optional).", {"rs": STYLES}, ""),
    "explore": ("E", "Walk to the nearest place on the map not visited yet.", {}, ""),
    "stop": ("ECL", "Stop walking, fighting or whatever you are doing.", {}, ""),
    "escape_hazard": ("ECT", "Run away from the nearest beehive while bee-swarm damage is active.", {}, "g"),
    "unstuck": ("E", "Wiggle free when stuck on terrain, then retry the last walk.", {}, ""),
    "resume_walk": ("E", "Continue the walk a fight interrupted (same destination, talk or loot at the end).", {}, ""),
    "dive": ("E", "Dive under water (while swimming).", {}, ""),
    "surface": ("E", "Swim back up for air.", {}, ""),
    "loot": ("E", "Walk to container id and open it.", {}, ""),
    "loot_sweep": ("E", "Loot every container and body within radius metres (default 12, max 15), nearest first, taking everything; skips locked ones and anything that would be stealing. One summary of the haul at the end; a fight or any other command stops it.", {}, ""),
    "talk": ("E", "Walk to someone and talk to them: an id from nearby, or a name or role (e.g. blacksmith, innkeeper).", {}, ""),
    "follow": ("E", "Follow someone closely along their own path (escorts, chases, 'follow me', climbing and jumping where "
                    "they do): an id from nearby, or a name within 60 m (e.g. Ciri, even when nearby doesn't list her). "
                    "Keeps going until stop() or another order; dist: how close (m).", {}, ""),
    "quests": ("E", "List your quests and the tracked objective.", {}, ""),
    "track": ("E", "Track quest id from quests.", {}, ""),
    "follow_quest": ("E", "Travel to the tracked quest objective. rs as in go (optional).", {"rs": STYLES}, ""),
    "fast_travel": ("E", "Fast travel to signpost ft<id>; stand at a signpost first.", {}, ""),
    "board": ("E", "Read the nearest notice board.", {}, ""),
    "take_notice": ("E", "Take notice n from the notice board (often starts a contract).", {}, ""),
    "senses": ("EC", "Use witcher senses to highlight clues and tracks nearby.", {}, ""),
    "investigate": ("E", "Walk to clue id and examine it.", {}, ""),
    "follow_trail": ("E", "Follow a trail of clues or footprints, clue to clue.", {}, ""),
    "read": ("E", "Read book or letter id from the inventory (shown on screen for chat).", {}, ""),
    "bestiary": ("EC", "Bestiary tips on a monster (weaknesses), by name.", {}, ""),
    "meditate": ("E", "Meditate for hours (0 = until morning): heals, refills potions.", {}, "g"),
    "stash_open": ("E", "Open the stash (stand next to one).", {}, "g"),
    "more": ("ECTDLSSTGKMBU", "Show the next page of the last long list.", {}, ""),
    "use": ("E", "Walk to object id from objects and use it (pull, open, pick up, examine).", {}, ""),
    "interact": ("EC", "Use whatever the game prompts for right in front of you.", {}, ""),
    "sneak": ("E", "Sneak (true): walk slowly and hear who is looking your way. false to stop.", {}, ""),
    # horse
    "call_horse": ("E", "Whistle for your horse.", {}, ""),
    "mount": ("E", "Get on your horse (call it first if it's far). Then go, follow_quest and walks ride.", {}, ""),
    "dismount": ("E", "Get off the horse.", {}, ""),
    "gallop": ("E", "While riding: true for full speed (tires the horse), false for a normal gallop.", {}, ""),
    # supplies and gear
    "eat": ("EMC", "Eat a FOOD item by its inventory id. Do not use for potions; use drink with the quick-slot number shown by potions.", {}, "g"),
    "oil": ("EM", "Put blade oil id on a sword (sword: steel or silver, optional).", {"sword": ["steel", "silver"]}, "g"),
    "rune": ("EM", "Socket rune id into sword item id (glyphs into armor). Permanent.", {}, "g"),
    "quickslot": ("EM", "Put an item from inventory into quick slot 1-4. The number in potions is the slot number used by drink, not the inventory id.", {}, "g"),
    "crafts": ("E", "What the blacksmith or armorer next to you can make from your diagrams.", {}, "g"),
    "craft": ("E", "Have item id from crafts made (costs materials and crowns).", {}, "g"),
    # character (exploring or in a menu)
    "inventory": ("EMSST", "List items: gear, alchemy, ingredients, junk, books, all, or part of a name.", {}, "g"),
    "equip": ("EM", "Equip item id from inventory.", {}, "g"),
    "equip_best": ("EM", "Put on the best gear Geralt can wear in every slot (swords, armor, gloves, trousers, boots, crossbow) at once.", {}, "g"),
    "drop": ("EM", "Drop item id (qty optional).", {}, "g"),
    "repair": ("EMS", "Repair item id with a repair kit.", {}, "g"),
    "skills": ("EM", "Skill points, slots and skills you can learn.", {}, "g"),
    "skill_info": ("EM", "Details of skill id.", {}, "g"),
    "learn": ("EM", "Learn skill id, optionally putting it in slot.", {}, "g"),
    "slot_skill": ("EM", "Put skill id in slot.", {}, "g"),
    "alchemy": ("EM", "Potions and oils you can brew (which = all lists every recipe).", {"which": ["all"]}, "g"),
    "brew": ("EM", "Brew recipe id from alchemy, only ones marked 'can brew' ('already have it' potions refill when meditating).", {}, "g"),
    "mutagens": ("EM", "Mutagen slots and the mutagens you have.", {}, "g"),
    "slot_mutagen": ("EM", "Put mutagen id in slot.", {}, "g"),
    "remove_mutagen": ("EM", "Take the mutagen out of slot.", {}, "g"),
    "potions": ("EMC", "List potion quick slots and charges. Use the slot number (1-4) with drink; these are not inventory ids.", {}, "g"),
    # combat
    "combat": ("CT", "Your HP, stamina, weapon and every enemy with ids.", {}, ""),
    "threat": ("T", "Answer the held-time prompt: 1 fight, 2 run away, 3 ignore them.", {}, ""),
    "attack": ("CT", "Attack enemy id until it dies (heavy for heavy attacks). Someone who isn't hostile needs force=true.", {}, ""),
    "stance": ("ECT", "How Geralt fights from now on: aggressive (presses the attack), defensive (light attacks, steps aside when an attack comes) or signs (keeps distance, casts the equipped sign whenever stamina allows). Optional sign: aggressive/defensive also cast that sign whenever stamina allows (without one you get a 'stamina full' note and cast yourself). You still pick targets and potions.", {"style": STANCES, "sign": SIGNS}, "g"),
    "dodge": ("CT", "Quick dodge left, right, forward or back.", {"dir": DIRS}, ""),
    "roll": ("CT", "Roll (Ciri: dash) left, right, forward or back.", {"dir": DIRS}, ""),
    "guard": ("CT", "Raise (true) or lower (false) your guard to parry.", {}, ""),
    "sign": ("ECT", "Cast a sign at the nearest enemy: igni (fire), aard (push), quen (shield), yrden (trap), axii (stun).", {"sign": SIGNS}, "g"),
    "sign_at": ("CT", "Cast sign at enemy id.", {"sign": SIGNS}, "g"),
    "shoot": ("CT", "Shoot enemy id with the crossbow (knocks flying enemies down).", {}, "g"),
    "bomb": ("CT", "Throw a bomb at enemy id. Optional bomb: which one by name, e.g. samum or dancing_star (default: whatever bomb is ready).", {}, "g"),
    "retreat": ("CT", "Run away from the enemies.", {}, ""),
    "draw": ("CT", "Draw a sword: steel (people), silver (monsters), or leave empty for the right one.", {"kind": ["steel", "silver", "auto"]}, ""),
    "drink": ("ECT", "Drink a potion using its quick-slot number n (1-4) from potions. Never pass an inventory id.", {}, "g"),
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
    "gwent_board": ("G", "The Gwent board and your hand.", {}, ""),
    "gwent_hint": ("G", "A tip for your next Gwent move, if you want one.", {}, ""),
    "gwent_play": ("G", "Play hand card h (row close, ranged or siege for agile cards).", {"row": ROWS}, ""),
    "gwent_decoy": ("G", "Play decoy h to take back board card b.", {}, ""),
    "gwent_pass": ("G", "Pass the round.", {}, ""),
    "gwent_ability": ("G", "Use your leader's once-a-match ability.", {}, ""),
    "gwent_keep": ("G", "Keep your starting hand.", {}, ""),
    "gwent_pick": ("G", "In a pick-a-card window: choose card c. In the opening redraw, c is the hand number h and that card goes back for a new one (2 redraws at most); after a medic, it's the card to revive.", {}, ""),
    "gwent_choices": ("G", "List the cards in the open pick-a-card window (redraw, medic revive, leader).", {}, ""),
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
    "load_older": ("X", "Load the save before the last one, when Geralt keeps dying at the same spot.", {}, ""),
    "popup_choose": ("P", "Answer the game's message box: option n from its list.", {}, ""),
}
FORCE_LOUD = ("Time is held", "Timed choice", "was defeated", "Geralt died", "Ciri died", "Level up",
              "Reminder:", "Tutorial:", "Combat started", "Combat over", "winds up an attack", "LOW HP",
              "switched to Ciri", "Back to Geralt", "New alchemy formula", "Received ", "Quest failed")


def is_npc_line(t):
    """NPC speech (mod Speech()): never loud, whatever the NPC happens to say."""
    return t.startswith("[Dialogue]") or " says: " in t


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


def caption(msg):
    """The first line of an action's result, as chat sees it on screen ('' for a list or a bare 'Done.').
    Cleaned like a string argument: the console drops quotes and brackets, and a ' breaks the command."""
    line = msg.replace("<br>", "\n").split("\n")[0].strip()
    line = re.sub(r"[\"'()\\]", "", line)[:100].strip()
    # a list line ("82: Vesemir ...", "[3] Swallow") is some other notification that came in the same poll
    return "" if not line or line.endswith(":") or line == "Done." or re.match(r"\[?\d+[\]:]", line) else line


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
            if not math.isfinite(float(v)):
                raise ValueError("%s must be a number" % pn)     # "inf" can't be parsed by the console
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
            args.append('"' + re.sub(r"[\"'()\\]", "", str(v)) + '"')
    return "neuro_%s(%s)" % (name, ", ".join(args))


def clean(text):
    text = text.replace("<br>", "\n")
    text = re.sub(r"<[^>]+>", "", text)
    return re.sub(r"\bneuro_", "", text).strip()


def poll_secs(st):
    """Poll fast while something is going on (a walk, a fight, a scene), slowly when Geralt stands idle."""
    busy = (st.get("task", "NeuroProbe_Idle") != "NeuroProbe_Idle"
            or any(st.get(k) == "true" for k in ("combat", "threat", "scene", "choices")))
    return POLL_FAST_SECS if busy else POLL_SECS


def situation(st):
    if not st:
        return ""
    if st.get("alive") == "false":
        return "X"
    if st.get("popup", "none") not in ("none", ""):
        return "P"          # a message box blocks everything until it's answered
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


# Offered only when they have something to do, from the mod's state line: skills while skill points are
# free, mutagens while an open slot could take a spare mutagen, alchemy while something can be brewed.
# A state without the field (an older mod) leaves them on.
# Also: water, horse, travel and list actions only when they apply ("!horse": only when NOT riding).
GATED = {"skills": "skillpts", "skill_info": "skillpts", "learn": "skillpts", "slot_skill": "skillpts",
         "mutagens": "mutslot", "slot_mutagen": "mutslot", "remove_mutagen": "mutslot",
         "alchemy": "canbrew", "brew": "canbrew",
         "dive": "swim", "surface": "swim", "dismount": "horse", "gallop": "horse",
         "mount": "!horse", "call_horse": "!horse", "escape_hazard": "swarm", "fast_travel": "signpost",
         "crafts": "crafter", "craft": "crafter", "take_notice": "noticeboard", "stash_open": "stashnear",
         "resume_walk": "resume", "more": "more"}


def gated_off(name, st):
    """Hidden because the state says it doesn't apply now. A field the state doesn't carry leaves it on."""
    g = GATED.get(name)
    if not g:
        return False
    v = st.get(g.lstrip("!"))
    if v is None:
        return False
    on = v not in ("0", "false")
    return on if g.startswith("!") else not on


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
        if gated_off(n, st):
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
        self.reset_forces()
        self.last_action = time.time()
        self.prev = {}
        self.part_seq, self.part = 0, ""    # a long notification arriving in chunks
        self.dbg = []                       # the mod's debug lines from the last poll, for the journal
        self.trip = None                    # (name, args) of the last travel order
        self.change = None                  # (name and args, time) of a held change of course
        self.jprev, self.jpos_at = {}, 0.0  # last journaled state, and when position was last written
        self.turn = asyncio.Lock()          # a command and the polls that collect its output
        self.menu_tick_error_at = 0.0
        self.in_front = True                # was the game's window in front at the last look
        self.unfocused_at = 0.0             # when it stopped being, for the pause menu that opens then
        self.neuro_generation = 0

    def reset_forces(self):
        """Pending force and what each forcing rule last did: at start-up and on every reconnect."""
        self.force_names = set()        # the action force waiting for an answer
        self.force_priority = 0
        self.low_hp_stage = self.low_hp_diagnostic_stage = self.swarm_stage = self.popup_seen = ""
        self.last_call = None           # (name and command, answer, times in a row)
        self.last_hp, self.hp_drop_at = None, 0.0     # for "is something still hurting him"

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
                if seq != self.part_seq or off != blen(self.part):
                    if off != 0:
                        continue        # a chunk of something we don't have the start of
                    self.part_seq, self.part = seq, ""
                self.part += parts[6]
                if blen(self.part) >= total:
                    new.append(clean(unescape(self.part)))
                    self.last_seq, self.part_seq, self.part = seq, 0, ""
            elif len(parts) >= 4 and parts[2] == "state":
                state = dict(kv.split("=", 1) for kv in "|".join(parts[3:]).split(",") if "=" in kv)
            elif len(parts) >= 4 and parts[2] not in ("out", "notify", "subtitle_removed"):
                self.dbg.append("|".join(parts[1:]))       # routes, hits, snags...: for the journal only
        more = bool(state) and int(state.get("out", "0") or 0) > len(new)
        return new, state, more

    async def drain(self):
        """Poll until the outbox is empty. Returns (notifications, state); state None if no answer."""
        got, st = [], None
        for _ in range(20):
            reply = await self.game.exec("neuro_poll(%d, %d)" % (self.last_seq, blen(self.part)))
            if reply is None:
                break
            if reply.startswith(EXEC_FAIL):
                log("neuro_poll failed (the mod isn't loaded, or its scripts didn't compile):", reply[:120])
                break
            new, s, more = self.notes(reply)
            for d in self.dbg:
                journal("dbg", line=d)
            self.dbg.clear()
            if s and s.get("seq", "").isdigit() and int(s["seq"]) < self.last_seq:
                log("probe restarted (seq %s < %d): numbering from 0" % (s["seq"], self.last_seq))
                self.last_seq, self.part_seq, self.part = 0, 0, ""
                continue
            got += new
            if s and not s.get("press") and st and st.get("press"):
                s = dict(s, press=st["press"])
            st = s or st
            if not more:
                break
        return got, st

    async def run_unfocused(self, front, st):
        """Keep the game going when its window isn't in front. A pause menu the player opened stays."""
        if self.in_front and not front:
            if not st.get("menu", "none").startswith("CommonIngameMenu"):
                self.unfocused_at = time.time()
            tell_active()
        elif not front and time.time() - self.unfocused_at < 5 and st.get("menu", "none").startswith("CommonIngameMenu"):
            log("the game paused because its window lost the focus: going on")
            tell_active()
            await self.game.exec("neuro_close_menu()")
        self.in_front = front

    async def poll(self):
        async with self.turn:
            new, st = await self.drain()
        if new:
            await self.context("\n".join(new), silent=not any(k in t for t in new if not is_npc_line(t) for k in FORCE_LOUD))
        if st:
            await self.on_state(st, new)

    def journal_state(self, st):
        """The state fields that changed since the last line (and where Geralt is, every 30 s anyway)."""
        snap = {k: st.get(k) for k in STATE_KEYS}
        snap["sit"] = situation(st)
        try:
            snap["hp"] = round(float(st.get("hp", "")) * 20) / 20      # steps of 5 %
        except ValueError:
            snap["hp"] = None
        changed = {k: v for k, v in snap.items() if self.jprev.get(k) != v}
        if changed or time.time() - self.jpos_at > 30:
            self.jpos_at = time.time()
            journal("state", pos=st.get("pos"), goal=st.get("goal"), route=st.get("route"), **changed)
        self.jprev = snap

    async def on_state(self, st, new):
        self.journal_state(st)
        for m in new:
            why = shot_reason(m)
            if why:
                await asyncio.to_thread(screenshot, why)
                break
        want = wanted(self.cat, st)
        gone, add = self.registered - want, want - self.registered
        if gone:
            await self.send("actions/unregister", {"action_names": sorted(gone)})
        if add:
            await self.send("actions/register", {"actions": [self.cat[n]["action"] for n in sorted(add)]})
        self.registered = want
        if self.force_names and not (self.force_names & want):
            self.force_names = set()    # the moment passed (dialogue over, fight ended)
            self.force_priority = 0
        prev, self.prev, self.state = self.prev, st, st
        text = "\n".join(new)
        emergency_forced = False
        hp = None
        try:
            if st.get("hp") is not None:
                hp = float(st["hp"])
                if hp < 0.0 or hp > 1.0:
                    raise ValueError("outside 0..1")
        except (TypeError, ValueError):
            log("invalid vitality in probe state:", st.get("hp"))
        if hp is not None:
            if self.last_hp is not None and hp < self.last_hp - 0.005:
                self.hp_drop_at = time.time()
            self.last_hp = hp
        # force healing only while something still hurts him; low HP after a won fight is her call
        hurting = (st.get("combat") == "true" or st.get("swarm") == "true"
                   or time.time() - self.hp_drop_at < 8.0)
        if hp is not None and st.get("alive") == "true" and hp < 0.35 and hurting:
            sit = situation(st)
            stage = ("loot" if sit == "L" else
                     "tutorial" if sit == "U" else
                     "menu" if sit in ("M", "S", "ST", "B") else "heal")
            stage += "-critical" if hp < 0.15 else "-low"
            if stage != self.low_hp_stage:
                priority = "critical"
                if sit == "L":
                    query = "Geralt has critical damage while looting. Close the loot window immediately; do not keep looting."
                    actions = ["close_loot"]
                elif sit in ("M", "S", "ST", "B"):
                    query = "Geralt has critical damage while a menu is open. Close it immediately so he can heal."
                    actions = ["close_menu"]
                elif st.get("player") == "ciri":
                    query = "Ciri has critical damage. In combat, roll back or retreat; otherwise stop moving."
                    actions = ["roll", "retreat", "stop"]
                else:
                    slot = st.get("heal", "0")
                    if slot not in ("1", "2", "3", "4"):
                        match = re.search(r"(?:neuro_)?drink\(([1-4])\)\s+heals", text, re.I)
                        slot = match.group(1) if match else "0"
                    if slot in ("1", "2", "3", "4"):
                        query = ("Geralt is at %d%% vitality. Drink the healing potion in quick slot %s now "
                                 "by calling drink with n=%s. This is a quick-slot number, not an inventory id. "
                                 "Do not use eat, change gear, or loot." % (round(hp * 100), slot, slot))
                        actions = ["drink"]
                    else:
                        query = ("Geralt is at %d%% vitality with no ready healing potion. Stop and use food "
                                 "only with its inventory id; do not mistake a potion slot for an inventory id."
                                 % round(hp * 100))
                        actions = ["eat", "stop"]
                emergency_forced = await self.force(
                    "Emergency vitality recovery: Geralt at %d%% HP." % round(hp * 100),
                    query, actions, priority, text)
                if emergency_forced:
                    self.low_hp_stage = stage
                    self.low_hp_diagnostic_stage = ""
                elif stage != self.low_hp_diagnostic_stage:
                    available = sorted(set(actions) & self.registered)
                    log("low HP force not sent", round(hp * 100), "%", "situation", sit,
                        "available", available, "pending priority", self.force_priority)
                    self.low_hp_diagnostic_stage = stage
        elif hp is not None and hp >= 0.45:
            self.low_hp_stage = ""
            self.low_hp_diagnostic_stage = ""
        if st.get("swarm") != "true":
            self.swarm_stage = ""

        popup = st.get("popup", "none")
        if popup in ("none", ""):
            self.popup_seen = ""
        if emergency_forced:
            pass
        elif popup not in ("none", "") and popup != self.popup_seen:
            if await self.force("A game message box is waiting for an answer.",
                                "Answer it with popup_choose (the options are in the message box text).",
                                ["popup_choose"], "high", text):
                self.popup_seen = popup
        elif st.get("swarm") == "true":
            sit = situation(st)
            if sit == "L":
                stage = "loot"
                query = "Bee-swarm damage is active. Close the loot window now, then escape the hive."
                actions = ["close_loot"]
            elif sit in ("M", "S", "ST", "B"):
                stage = "menu"
                query = "Bee-swarm damage is active. Close the menu now, then escape the hive."
                actions = ["close_menu"]
            elif sit in ("D", "", "X"):
                stage = "waiting"
                actions = []
                query = ""
            else:
                stage = "escape"
                query = ("Bee-swarm damage is active. Use escape_hazard now to route away from the hive. "
                         "Do not cast signs or continue looting.")
                actions = ["escape_hazard"]
            if stage != self.swarm_stage and actions:
                if await self.force("Environmental hazard: bee swarm is damaging Geralt.",
                                    query, actions, "critical", text):
                    self.swarm_stage = stage
            elif stage == "waiting":
                self.swarm_stage = stage
        elif st.get("threat") == "true" and prev.get("threat") != "true":
            await self.force("Enemies attack and time is held for you.",
                             "Fight (threat 1), run (threat 2), ignore them (threat 3), or act directly.",
                             ["threat", "attack", "retreat", "sign", "combat"], "high", text)
        elif st.get("choices") == "true" and prev.get("choices") != "true":
            await self.force("A dialogue is waiting for your answer.", "Pick an option with choose.",
                             ["choose", "haggle", "haggle_safe", "choices"],
                             "critical" if "Timed choice" in text else "medium", text)
        elif (situation(st) == "E" and st.get("task") == "NeuroProbe_Idle"
              and time.time() - self.last_action > IDLE_FORCE_SECS):
            self.last_action = time.time()
            await self.force("You are exploring and haven't done anything for a while.",
                             "What next? A main or side quest, a contract from a notice board, an unexplored "
                             "place, someone to talk to, or Gwent: whatever you like, the main story can wait.",
                             ["status", "quests", "explore", "places", "board", "nearby", "follow_quest", "talk"], "low", "")
        if st.get("press") == "interact":
            await press_key(INTERACT_SCAN)
        elif st.get("press") == "dismount":
            await press_key(INTERACT_SCAN, 0.4)     # E too, held: input.settings binds it with State=Duration
        elif st.get("press") == "enter":
            await press_key(0x1C, 0.1)              # Enter: confirms a Gwent card window the mod selected in

    async def game_loop(self):
        while True:
            if not self.game.up:
                try:
                    await self.game.connect()
                    log("connected to the game")
                    # start from now: the probe's backlog is old news to Neuro
                    self.last_seq, self.part_seq, self.part = 0, 0, ""
                    self.state = {}
                    self.reset_forces()
                    _, st, _ = self.notes(await self.game.exec("neuro_poll(0, 0)"))
                    if st and st.get("seq", "").isdigit():
                        self.last_seq, self.part_seq, self.part = int(st["seq"]), 0, ""
                    await self.game.exec("neuro_quests()")
                except Exception as e:
                    if type(e) is not FileNotFoundError or self.registered:     # no pipe: the game isn't started yet
                        log("game connection:", e)
                    self.game.up = False
                    await self.unregister_all("The game isn't running.")
                    await asyncio.sleep(3)
                    continue
            try:
                if os.name == "nt":
                    await self.run_unfocused(game_in_front(), self.state)
                await self.poll()
            except Exception as e:      # whatever went wrong: start over instead of ending the bridge
                log("poll failed:", e)
                self.game.up = False
            await asyncio.sleep(poll_secs(self.state))

    async def menu_tick_loop(self):
        while True:
            await asyncio.sleep(0.25)
            st = self.state
            menu_open = (st.get("menu", "none") != "none" or st.get("popup", "none") not in ("none", "") or
                         any(st.get(k) == "true" for k in ("choices", "loot", "shop", "stash",
                                                            "gwent", "deck", "book", "tutorial")))
            if not self.game.up or not menu_open:
                continue
            try:
                async with self.turn:
                    reply = await self.game.exec("neuro_menu_tick()", timeout=2.0)
                if reply is None or reply.startswith(EXEC_FAIL):
                    if time.time() - self.menu_tick_error_at > 10:
                        log("menu tick failed:", "no reply" if reply is None else reply[:120])
                        self.menu_tick_error_at = time.time()
            except Exception as e:
                if time.time() - self.menu_tick_error_at > 10:
                    log("menu tick failed:", e)
                    self.menu_tick_error_at = time.time()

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
        journal("context", message=message, silent=silent)
        await self.send("context", {"message": message, "silent": silent})

    async def force(self, state, query, names, priority, ctx):
        names = [n for n in names if n in self.registered]
        rank = {"low": 0, "medium": 1, "high": 2, "critical": 3}.get(priority, 1)
        if not self.ws or not names or (self.force_names and self.force_priority >= rank):
            return False
        self.force_names = set(names)
        self.force_priority = rank
        log("force", names, priority)
        journal("force", names=names, priority=priority, query=query)
        if priority == "critical":
            await asyncio.to_thread(screenshot, "force_" + names[0])
        data = {"query": query, "action_names": names, "priority": priority, "ephemeral_context": False}
        data["state"] = (state + "\n" + ctx).strip()
        await self.send("actions/force", data)
        return True

    async def unregister_all(self, why):
        if self.registered:
            await self.send("actions/unregister", {"action_names": sorted(self.registered)})
            await self.context(why, silent=True)
            self.registered = set()
            self.prev = {}

    async def on_action(self, d, generation=None):
        if generation is not None and generation != self.neuro_generation:
            return
        aid, name = d.get("id", ""), d.get("name", "")
        self.last_action = time.time()
        if name in self.force_names:
            self.force_names = set()
            self.force_priority = 0
        if name not in self.registered:
            return await self.result(aid, False, "%s isn't possible right now" % name)
        try:
            args = json.loads(d.get("data") or "{}")
            if not isinstance(args, dict):
                raise ValueError("arguments must be an object")
            cmd = command(self.cat[name], name, args)
        except (ValueError, TypeError, OverflowError) as e:
            return await self.result(aid, False, "%s: %s" % (name, e))
        if name in TRAVEL:
            key = (name, json.dumps(args, sort_keys=True))
            if self.state.get("task") == "NeuroProbe_Walk" and key != self.trip and not (
                    self.change and self.change[0] == key and time.time() - self.change[1] < CHANGE_SECS):
                self.change = (key, time.time())
                last = "%s %s" % self.trip if self.trip else "a walk"
                journal("travel_held", name=name, args=args, trip=last, goal=self.state.get("goal"))
                return await self.result(aid, True, "%s: not while Geralt is still on the way (last order: %s, %s m left). "
                                         "Send the same %s again within %d s to change course, or stop first."
                                         % (name, last, self.state.get("goal", "?"), name, CHANGE_SECS))
            self.change = None
            self.trip = key
        log("action", name, "->", cmd)
        t0 = time.time()
        async with self.turn:
            if generation is not None and generation != self.neuro_generation:
                return
            try:
                reply = await self.game.exec(cmd)
                new, st = ([], None) if reply is None or reply.startswith(EXEC_FAIL) else await self.drain()
            except Exception as e:      # she waits for a result whatever happened here
                log("action failed:", name, repr(e))
                reply, new, st = None, [], None
        if generation is not None and generation != self.neuro_generation:
            return
        if reply is None:
            return await self.result(aid, True, "The game didn't answer (loading?). Try again in a moment.")
        if reply.startswith(EXEC_FAIL):
            return await self.result(aid, False, "The game refused the command (the mod isn't loaded, or its scripts are broken).")
        # success means "the game ran it"; refusals come back as text, so a force isn't retried in a loop
        journal("action", id=aid, name=name, args=args, cmd=cmd, ms=round((time.time() - t0) * 1000))
        msg = "\n".join(new) or "Done."
        self.last_call, note = repeat_note(self.last_call, (name, cmd), msg)
        if name == "choose":
            note = ""       # every menu is new ("Done." each time); the mod marks repeated options [Asked before]
        await self.result(aid, True, msg + note)
        cap = caption(msg)
        if cap:
            async with self.turn:
                await self.game.exec('neuro_caption("%s")' % cap)
        if st:
            await self.on_state(st, new)

    async def result(self, aid, ok, message):
        log("result", "ok" if ok else "FAIL", message[:160].replace("\n", " / "))
        journal("result", id=aid, ok=ok, message=message)
        await self.send("action/result", {"id": aid, "success": ok, "message": message})

    async def neuro_loop(self):
        import websockets
        retry = 1.0

        def action_done(task):
            if task.cancelled():
                return
            error = task.exception()
            if error:
                log("action task failed:", error)

        while True:
            action_tasks = set()

            def task_finished(task):
                action_tasks.discard(task)
                action_done(task)

            try:
                async with websockets.connect(WS_URL) as ws:
                    self.ws = ws
                    self.neuro_generation += 1
                    generation = self.neuro_generation
                    retry = 1.0
                    log("connected to Neuro at", WS_URL)
                    await self.send("startup")
                    self.registered, self.prev = set(), {}
                    self.reset_forces()
                    await self.context("Neuro plays The Witcher 3 as Geralt of Rivia. Notifications describe what "
                                       "happens; actions do things. Numbers in lists are ids for actions. It's an "
                                       "open world: side quests, monster contracts, treasure, horse rides and Gwent "
                                       "are as much the game as the main story, so do what looks fun. Use the "
                                       "tracked quest as the navigation goal; a letter or dialogue may be background "
                                       "story, not the current objective.", True)
                    async for raw in ws:
                        try:
                            msg = json.loads(raw)
                        except ValueError:
                            continue
                        c = msg.get("command")
                        if c == "action":
                            task = asyncio.create_task(self.on_action(msg.get("data") or {}, generation))
                            action_tasks.add(task)
                            task.add_done_callback(task_finished)
                        elif c == "actions/reregister_all":
                            names, self.registered = self.registered, set()
                            if names:
                                await self.send("actions/register", {"actions": [self.cat[n]["action"] for n in sorted(names)]})
                                self.registered = names
            except Exception as e:
                log("Neuro connection:", e)
            finally:
                self.neuro_generation += 1
                if action_tasks:
                    await asyncio.gather(*action_tasks, return_exceptions=True)
            self.ws = None
            await asyncio.sleep(retry)
            retry = min(retry * 2.0, 30.0)

    async def run(self):
        await asyncio.gather(self.game_loop(), self.neuro_loop(), self.menu_tick_loop())


# ------------------------------------------------------------------ self-test

def selftest():
    cat = build_catalog(read_signatures(SCRIPTS))
    assert command(cat["sign"], "sign", {"sign": "Igni"}) == "neuro_sign(igni)"
    assert command(cat["go"], "go", {"id": 3}) == "neuro_go(3)"
    assert command(cat["go"], "go", {"id": 3, "rs": "explore"}) == "neuro_go(3, explore)"
    assert command(cat["walk_to"], "walk_to", {"target": 'the "merchant\'s"'}) == 'neuro_walk_to("the merchants")'
    assert command(cat["talk"], "talk", {"target": 12}) == 'neuro_talk("12")'
    riding = {"alive": "true", "player": "geralt", "horse": "true", "swim": "false", "signpost": "false"}
    w = wanted(cat, riding)
    assert "dismount" in w and "gallop" in w and "mount" not in w and "dive" not in w and "fast_travel" not in w, w
    w = wanted(cat, dict(riding, horse="false", signpost="true"))
    assert "mount" in w and "dismount" not in w and "fast_travel" in w, w
    assert command(cat["attack"], "attack", {"id": 2, "heavy": True}) == "neuro_attack(2, true)"
    assert command(cat["walk_ahead"], "walk_ahead", {"metres": 5}) == "neuro_walk_ahead(5.0)"
    for bad in ("inf", "nan"):
        try:
            command(cat["walk_ahead"], "walk_ahead", {"metres": bad})
            raise AssertionError("accepted %r" % bad)
        except ValueError:
            pass
    for bad in ({}, {"id": 1.5}):
        try:
            command(cat["loot"], "loot", bad)
            raise AssertionError("accepted %r" % bad)
        except ValueError:
            pass
    b = Bridge(cat)
    new, st, more = b.notes("x\nNEURO|1.1|state|seq=5,player=ciri,alive=true,hp=0.25,combat=true,threat=false,scene=false,"
                            "choices=false,menu=none,out=2\nNEURO|1.0|out|5|0|26|Hi<br>neuro_drink(2) heals")
    assert new == ["Hi\ndrink(2) heals"] and b.last_seq == 5 and st["player"] == "ciri"
    assert st["hp"] == "0.25" and more
    assert b.notes("NEURO|1.2|out|5|0|2|Hi")[0] == []           # already delivered
    # a long one in two chunks, then a chunk without its start (ignored)
    assert b.notes("NEURO|1|out|6|0|10|abcde")[0] == [] and b.part == "abcde"
    assert b.notes("NEURO|1|out|6|5|10|fghij\nNEURO|1|out|8|3|9|xyz")[0] == ["abcdefghij"] and b.last_seq == 6
    w = wanted(cat, st)
    assert "blink" in w and "drink" not in w and "attack" in w and "walk_to" not in w
    w = wanted(cat, dict(st, player="geralt", combat="false"))
    assert "walk_to" in w and "skills" in w and "drink" in w and "stop" in w and "escape_hazard" in w and "blink" not in w
    w = wanted(cat, dict(st, player="geralt", combat="false", loot="true"))
    assert "close_loot" in w and "stop" in w and "drink" not in w
    assert wanted(cat, dict(st, scene="true")) == set()
    assert wanted(cat, dict(st, choices="true", scene="true")) == {"choose", "choices", "haggle", "haggle_safe", "more"}

    class CaptureWS:
        def __init__(self):
            self.messages = []

        async def send(self, message):
            self.messages.append(json.loads(message))

    async def emergency_tests():
        b = Bridge(cat)
        b.ws = CaptureWS()
        state = {"player": "geralt", "alive": "true", "combat": "false", "threat": "false",
                 "scene": "false", "choices": "false", "loot": "false", "menu": "none",
                 "hp": "0.25", "heal": "3"}
        b.registered = wanted(cat, state)
        safe = Bridge(cat)
        safe.ws = CaptureWS()
        safe.registered = b.registered
        await safe.on_state(dict(state), [])     # 25% after the fight, nothing hurting: no force
        assert not safe.ws.messages, safe.ws.messages
        b.last_hp = 0.5                          # it just dropped: force
        await b.on_state(state, [])
        forced = b.ws.messages[-1]
        assert forced["command"] == "actions/force"
        assert forced["data"]["action_names"] == ["drink"]
        assert "n=3" in forced["data"]["query"]
        assert forced["data"]["priority"] == "critical"

        b3 = Bridge(cat)
        b3.ws = CaptureWS()
        hazard_state = dict(state, hp="0.8", swarm="true")
        b3.registered = wanted(cat, hazard_state)
        await b3.on_state(hazard_state, [])
        forced = b3.ws.messages[-1]
        assert forced["data"]["action_names"] == ["escape_hazard"]
        assert forced["data"]["priority"] == "critical"

        b4 = Bridge(cat)
        b4.ws = CaptureWS()
        loot_hazard = dict(state, hp="0.8", swarm="true", loot="true")
        b4.registered = wanted(cat, loot_hazard)
        await b4.on_state(loot_hazard, [])
        assert b4.ws.messages[-1]["data"]["action_names"] == ["close_loot"]
        loot_hazard["loot"] = "false"
        await b4.on_state(loot_hazard, [])
        assert b4.ws.messages[-1]["data"]["action_names"] == ["escape_hazard"]

        b2 = Bridge(cat)
        b2.ws = CaptureWS()
        state_without_slot = dict(state, hp="0.25")
        state_without_slot.pop("heal")
        b2.registered = wanted(cat, state_without_slot)
        b2.last_hp = 0.5
        await b2.on_state(state_without_slot, ["LOW HP: drink(3) heals"])
        forced = b2.ws.messages[-1]
        assert forced["data"]["action_names"] == ["drink"]
        assert "n=3" in forced["data"]["query"]

        state["loot"] = "true"
        state["hp"] = "0.1"
        b.registered = wanted(cat, state)
        b.force_names = set()
        b.force_priority = 0
        await b.on_state(state, [])
        forced = b.ws.messages[-1]
        assert forced["data"]["action_names"] == ["close_loot"]
        assert forced["data"]["priority"] == "critical"

        b5 = Bridge(cat)
        b5.ws = CaptureWS()
        box = dict(state, hp="0.9", loot="false", popup="12")
        b5.registered = wanted(cat, box)
        assert b5.registered == {"popup_choose"}, b5.registered
        await b5.on_state(box, [])
        assert b5.ws.messages[-1]["data"]["action_names"] == ["popup_choose"]
        n = len(b5.ws.messages)
        await b5.on_state(box, [])
        assert len(b5.ws.messages) == n          # same box: no second force

    asyncio.run(emergency_tests())
    global JOURNAL
    import io
    d = Bridge(cat)
    d.notes("NEURO|4.5|snag|wp=3;why=wall|x\nNEURO|4.6|notify|7|Hi")
    assert d.dbg == ["4.5|snag|wp=3;why=wall|x"], d.dbg
    JOURNAL = io.StringIO()
    d.journal_state({"alive": "true", "hp": "0.81", "task": "NeuroProbe_Walk", "pos": "1 2 3"})
    d.journal_state({"alive": "true", "hp": "0.79", "task": "NeuroProbe_Walk", "pos": "1 2 3"})   # same 5 % step
    d.journal_state({"alive": "true", "hp": "0.5", "task": "NeuroProbe_Walk", "pos": "9 9 3"})
    lines = [json.loads(x) for x in JOURNAL.getvalue().splitlines()]
    JOURNAL = None
    assert len(lines) == 2 and lines[1]["hp"] == 0.5 and "task" not in lines[1], lines
    assert shot_reason("Walk to Elsa ended: ok=false, reason=blocked") == "walk_failed"

    async def travel_tests():
        t = Bridge(cat)
        t.ws = CaptureWS()
        t.registered = set(cat)
        t.state = {"task": "NeuroProbe_Walk", "goal": "40"}
        t.trip = ("investigate", '{"id": 0}')
        await t.on_action({"id": "1", "name": "investigate", "data": '{"id": 2}'})
        assert "not while" in t.ws.messages[-1]["data"]["message"], t.ws.messages[-1]
        await t.on_action({"id": "2", "name": "investigate", "data": '{"id": 2}'})      # said twice: goes
        assert "not while" not in t.ws.messages[-1]["data"]["message"] and t.trip[1] == '{"id": 2}'
        t.state = {"task": "NeuroProbe_Idle"}
        await t.on_action({"id": "3", "name": "walk_to", "data": '{"target": "5"}'})    # idle: goes at once
        assert "not while" not in t.ws.messages[-1]["data"]["message"]
    asyncio.run(travel_tests())

    async def pipe_tests():
        g = Game()
        assert await g.exec("neuro_status()") is None               # not connected
        g.up, asked = True, []
        answers = {"exec a": "ok 1", "events 0": "seq 2\nNEURO|1|x|1\nNEURO|1|x|2", "events 2": "seq 2",
                   "exec b": "error 1 of 1 failed: b"}
        async def ask(line, timeout):
            asked.append(line)
            return answers[line]
        g.ask = ask
        assert await g.exec("a") == "NEURO|1|x|1\nNEURO|1|x|2" and g.seq == 2, asked
        assert (await g.exec("b")).startswith(EXEC_FAIL)
        async def gone(line, timeout):
            raise FileNotFoundError("no pipe")
        g.ask = gone
        assert await g.exec("a") is None and not g.up               # the game closed: start over
        f = Bridge(cat)
        f.ws, f.registered, f.game.up = CaptureWS(), set(cat), True
        async def boom(cmd, timeout=10.0):
            raise RuntimeError("anything")
        f.game.exec = boom
        await f.on_action({"id": "9", "name": "status", "data": "{}"})
        assert [m["data"]["id"] for m in f.ws.messages if m["command"] == "action/result"] == ["9"]
    asyncio.run(pipe_tests())

    async def focus_tests():
        global tell_active
        real, told = tell_active, []
        tell_active = lambda: told.append(1)
        try:
            for before, closes in (("none", 1), ("CommonIngameMenu/IngameMenu", 0)):    # Esc before Alt+Tab: stays
                f, ran = Bridge(cat), []
                async def run(cmd, timeout=10.0):
                    ran.append(cmd)
                f.game.exec = run
                await f.run_unfocused(True, {"menu": before})
                await f.run_unfocused(False, {"menu": before})
                await f.run_unfocused(False, {"menu": "CommonIngameMenu/IngameMenu"})
                assert ran == ["neuro_close_menu()"] * closes, (before, ran)
            assert told
        finally:
            tell_active = real
    asyncio.run(focus_tests())
    assert shot_reason("Geralt hit by Wolf, HP 80%") == ""
    assert poll_secs({"task": "NeuroProbe_Walk"}) == POLL_FAST_SECS and poll_secs({"combat": "true"}) == POLL_FAST_SECS
    assert poll_secs({"task": "NeuroProbe_Idle", "combat": "false"}) == POLL_SECS and poll_secs({}) == POLL_SECS
    assert is_npc_line("Guard says: the beast was defeated") and is_npc_line("[Dialogue] Received your letter")
    assert not is_npc_line("Wolf was defeated") and not is_npc_line("Received 30 crowns")
    assert caption("Walking 11 m to Elsa<br>On the way: x") == "Walking 11 m to Elsa"
    assert caption("Inventory (gear):\n[0] Sword") == "" and caption("Done.") == ""
    assert caption("82: Vesemir 11m [Working]") == "" and caption("[3] Swallow: can brew") == ""
    assert caption("Attacking Wolf [126] until it's dead") == "Attacking Wolf [126] until its dead"
    assert caption('Equipped "Viper" (+12) Geralt\'s') == "Equipped Viper +12 Geralts"
    explore = {"alive": "true", "player": "geralt"}
    assert {"skills", "learn", "mutagens", "alchemy", "brew"} <= wanted(cat, explore)        # older mod: all on
    gated = wanted(cat, dict(explore, skillpts="0", mutslot="0", canbrew="0"))
    assert not {"skills", "skill_info", "learn", "slot_skill", "mutagens", "slot_mutagen", "remove_mutagen",
                "alchemy", "brew"} & gated, gated
    assert "equip" in gated and "drop" in gated
    assert {"learn", "brew"} <= wanted(cat, dict(explore, skillpts="2", mutslot="0", canbrew="1"))
    s = Bridge(cat)
    raw = "S\u00edle".encode("utf-8")                   # 5 bytes, the accented i is two of them
    cut1, cut2 = raw[:2].decode("utf-8", "surrogateescape"), raw[2:].decode("utf-8", "surrogateescape")
    assert s.notes("NEURO|1|out|9|0|5|" + cut1)[0] == [] and blen(s.part) == 2
    assert s.notes("NEURO|1|out|9|2|5|" + cut2)[0] == ["S\u00edle"], s.part
    last, note = repeat_note(None, ("eat", "neuro_eat(3)"), "eat: not food")
    assert note == ""
    last, note = repeat_note(last, ("eat", "neuro_eat(3)"), "eat: not food")
    assert "2 times" in note, note
    last, note = repeat_note(last, ("eat", "neuro_eat(4)"), "eat: not food")
    assert note == ""
    print("selftest ok:", len(cat), "actions")


if __name__ == "__main__":
    if "--selftest" in sys.argv:
        selftest()
    else:
        cat = build_catalog(read_signatures(SCRIPTS))
        SHOT_DIR = os.path.join(HERE, "logs", "shots")
        os.makedirs(SHOT_DIR, exist_ok=True)
        JOURNAL = open(os.path.join(HERE, "logs", time.strftime("bridge_%Y%m%d_%H%M%S.jsonl")), "a", encoding="utf-8")
        journal("start", actions=len(cat), neuro=WS_URL, game=PIPE, shots=SHOTS)
        log("%d actions, Neuro at %s, game at %s" % (len(cat), WS_URL, PIPE))
        try:
            asyncio.run(Bridge(cat).run())
        except KeyboardInterrupt:
            pass
