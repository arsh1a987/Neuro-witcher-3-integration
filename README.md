# Neuro plays The Witcher 3

A script mod plus a small Python bridge that let Neuro-sama play **The Witcher 3: Wild Hunt Remastered (patch 5.02)** through the [Neuro game SDK](https://github.com/VedalAI/neuro-sdk) API. Neuro picks high-level actions such as walking to someone, following the quest, fighting, looting, talking or brewing. The mod does the physical part in game and reports back what happened.

## What's in here

| Path | What it is |
|---|---|
| `mods/modNeuroProbe/content/scripts/local/*.ws` | The WitcherScript mod: actions, state, walking and pathfinding, combat, menus, Gwent |
| `neuro_bridge/neuro_bridge.py` | Connects Neuro's websocket API to the game's script debug port (rw3d protocol, port 37001) |
| `neuro_bridge/mock_neuro.py` | A stand-in for Neuro, for testing the bridge without her: you type the actions |
| `neuro_bridge/llm_neuro.py` | A stand-in for Neuro driven by a local LLM (LM Studio), which logs every decision and result |
| `neuro_bridge/llm_log_report.py` | Summary of an `llm_neuro.py` session: success rates per action, failures and their reasons, repeats |
| [`ACTIONS.md`](ACTIONS.md) | Every action Neuro can be offered, with its arguments and when she gets it |

## What she's offered

The bridge registers only the actions that fit the moment: about 39 while exploring, 19 in a fight, a handful in a dialogue, shop or menu. The situation decides (exploring, combat, dialogue, loot window...), and some actions also wait for a condition: horse actions while riding, `dive` while swimming, `fast_travel` at a signpost, skills while skill points are free, alchemy while something can be brewed, and so on. Some things happen without her: tutorials close themselves after she has had time to read them, quest updates and level-ups save the game when it's safe, and the next enemy is attacked after a kill. `status` gives her her bearings in one call: the objective and where it is, HP, the three people or things that matter most around her (with ids), and anything urgent. The full list is in [ACTIONS.md](ACTIONS.md).

## Requirements

- The Witcher 3: Wild Hunt Remastered, patch **5.02** (PC).
- **[TW3SE](https://www.nexusmods.com/witcher3/mods/13837)**, the Witcher 3 Script Extender, 1.4.4 or later. The mod imports `TW3SE_Lua`, so it doesn't compile without it. Walking uses it to spawn a hidden guide NPC (see below).
- Python 3.10+ and the `websockets` package (`pip install websockets`) for the bridge.

## Install

1. Copy `mods/modNeuroProbe` into `<game>\mods\`.
2. Copy `neuro_bridge` into the game folder, next to `mods` (the bridge reads the mod's scripts from `..\mods\modNeuroProbe`). Or set `NEURO_PROBE_SCRIPTS` to the scripts folder.
3. Install TW3SE as its page describes.

## Run

1. Start the game with the script debug port open:
   ```
   bin\x64_dx12\witcher3.exe -net -debugscripts
   ```
2. Start the bridge (Neuro's API address defaults to `ws://localhost:8000`, set `NEURO_SDK_WS_URL` to change it):
   ```
   python neuro_bridge\neuro_bridge.py
   ```
   `python neuro_bridge\neuro_bridge.py --selftest` checks the bridge offline.
3. Without Neuro: run `python neuro_bridge\mock_neuro.py` first, then append actions to `neuro_bridge\mock_actions.txt`, one per line, e.g. `walk_to {"id": 3}`.

A freshly started game sends no script log output until one hot reload. The bridge does that reload by itself when its polls come back empty.

**Keep the game window focused.** An unfocused game pauses. A few things also need a real key press, which the bridge sends to the focused window when the mod asks for it: E for levers and other objects that only react to the interact key, and Enter to confirm Gwent card choices.

### Testing with a local model

`llm_neuro.py` plays Neuro's part with any model LM Studio serves, so the whole loop can be tested without her:

1. In LM Studio, load an instruct model that fits in GPU memory **next to the game**. A 27B model was far too slow (under 2 tokens/s) sharing a 24 GB card with the game; Qwen 3.5 9B (Q4_K_M, 6.5 GB) answers in about 4 s per move.
2. `python neuro_bridge\llm_neuro.py --minutes 5 --max-actions 20` (set `--url` if LM Studio's server isn't on `http://localhost:1235/v1`).
3. `python neuro_bridge\neuro_bridge.py` in a second window.
4. Afterwards, `python neuro_bridge\llm_log_report.py` summarises the newest log in `neuro_bridge\llm_sessions\`.

**Logs for debugging.** The bridge always writes a journal to `neuro_bridge/logs/bridge_<time>.jsonl`: every message sent to Neuro, every action with the console command, reply and time taken, forces, key presses (sent or skipped), state changes (situation, HP, position), and the mod's own debug lines (routes, the guide, snags, hits, autosaves). At deaths, failed walks, warnings and critical forces it saves a screenshot of the game window to `logs/shots` (only when the game is in front; `NEURO_SHOTS=0` turns that off). `llm_neuro.py` adds its own log and a `.prompts.jsonl` file with every prompt and raw reply. All of them carry clock times, and the report lines them up.

Each result is rated **ok** (the game did it), **refused** (the game ran it but said no, e.g. "can't reach") or **rejected** (the bridge couldn't run it). The runner turns the model's reasoning off (`reasoning_effort: none`); with reasoning on, Qwen 3.5 spent its whole token budget thinking and never answered. Its prompt holds no game rules on purpose: those belong in the action descriptions and game messages, which Neuro sees too.

## How walking works

The engine on 5.02 only plans routes for NPCs, and only when they follow the player. Player move orders go in straight lines, NPC move-to-point orders are ignored, and the game's own player move AI (`CAIMoveToPoint`, even vanilla `MovePlayerFwd`) doesn't move Geralt outside cutscenes. So walking uses a **hidden guide** as a route query:

1. A hidden, peaceful NPC is placed near the destination and set to follow Geralt. The engine plans its navmesh route to him.
2. As soon as it moves, its whole planned path is read at once (`GetPathPointInDistance`, sampled every 0.5 m, sent back as corners only). The guide doesn't have to walk it: a route takes about 0.25 s.
3. The path is reversed, and Geralt walks it with a virtual stick, so the game's own collision, climbing and doors apply.

Around that:
- **Three guides:** two helper guides start from the outermost spots around the goal at the same time as the main one, and the first path that reaches Geralt wins. A spot among furniture (behind a bar counter) never gets a path, and trying spots one by one cost up to 12 s.
- **Warm guides:** the guides are spawned once, a few seconds after each load, so the first walk doesn't wait about 5 s for a new NPC's AI to start.
- **Stuck on a route:** the engine is asked again from where Geralt stands, twice, before the grid planner takes over.
- **Leaving buildings:** a guide follows Geralt out of a building but not into one, so from indoors he leaves by the nearest door first.
- **Other floors:** a person, clue or container keeps its real height, so a walk never settles for the floor above or below it, and "no route" names the level difference.
- **Long trips:** they go in 110 m hops.
- **Changing course:** while Geralt walks, an order to go somewhere else has to be sent twice within 20 s (the bridge holds the first one). A test model re-targeted every few seconds and never arrived anywhere.
- **Ladders:** a goal a level up or down with no route on this level: Geralt walks to the ladder that leads there and climbs it, then the route is asked for again. The mod mounts the ladder itself, the way the interact key would, with no key press from outside.
- **Cutscenes:** a walk stands still while a scene plays, then carries on from wherever the scene left Geralt.

**Following someone** (`follow`, by id or by name): for escorts, chases and "follow me". Geralt keeps close behind along the path the person actually takes, straight to them when the line is clear, up ladders and low ledges where their path goes, a jump at gaps (the game's own jump), sprinting to catch up and waiting close by when they stop. It ends on any other order, a fight, or when they are gone. Written for Ciri's run along the Kaer Morhen walls; that run itself isn't fully tested yet.
- **Arriving:** a walk only counts as arrived with no wall between him and the goal.
- **Steering:** short rays around him (whiskers) steer him off walls; doors in front are opened ahead of time.
- **Getting stuck:** he tries, in order, the door, a vault, then a sidestep.
- **Fallback:** a grid planner over navmesh probes takes over if the guide can't find a way.

Short walks (under 30 m, outdoors, with a clear navmesh line) skip the guide and go straight, if TW3SE's `world.walk` also finds the line walkable (floors, slopes, steps, water, clearance). When it says no, the reason goes to the script log.

Walks end with a result Neuro can act on: `ok`, or a reason such as `blocked`, `locked_door`, `no_route`, `timed_out`, `interrupted` or `interrupted_combat`. A walk interrupted by a fight can be continued with `resume_walk`.

## Fighting

- **Stances:** `stance` sets how Geralt fights: aggressive, defensive (light attacks, steps aside from attacks) or signs (keeps distance, casts the equipped sign). An optional sign makes aggressive and defensive cast it too whenever stamina allows; without one, Neuro gets a "stamina full" note and casts herself.
- **Targets and items:** she picks targets, signs, potions, the crossbow (`shoot`) and bombs (`bomb`, by name or whatever is ready).
- **What she's told:** the combat readout shows each enemy's state (knocked down, burning, Axii'd...), whether Quen is up, and bombs with charges. Kills mention finishers, much stronger enemies, contract monsters and close calls. A target she can't reach gets a hint to shoot it.
- **Damage with no attacker:** bees, fire, poison and bleeding bring a warning every 10 s while they last.
  - **Bees:** the bridge makes her close any open window and run from the nearest beehive (`escape_hazard`); signs can't target a hive.
  - **Low HP:** below 35% HP, while something is still hurting him, the bridge makes her drink a healing potion (or eat, or stop).
- **Enemies that hit too hard:** a single blow worth 40% or more of his health brings a warning (don't trade blows: Quen, dodge, crossbow, bombs or retreat), and the enemy is tagged `[Hits hard]` in the combat readout.

## Staying alive over a long run

- **Message boxes:** the game's yes/no and ok/cancel boxes would otherwise wait for a key press. Neuro gets the text and options, and the bridge makes her answer with `popup_choose(n)`.
- **Autosave:** a quick save every 3 minutes while nothing is going on (no fight, scene, menu, swimming or damage over time, HP over 30%). It reuses the single quick-save slot; other saves aren't touched.
- **Dying at the same spot:** deaths within 40 m and 15 minutes of each other count as the same place, whatever killed him. From the second one she gets advice, and from the third, `load_older` loads the save before the last one in case the checkpoint itself is the trap. This is on top of the existing advice for losing to the same enemy again.
- **Stalled quests:** if the tracked objective hasn't changed for 15 minutes, she gets ideas for moving it on (Witcher Senses, talking to people, another quest).

## Looting, gear and messages

- **Loot sweep:** `loot_sweep` takes everything free to take within 12 m, one container after another, with the game's loot window shown for each. It skips locked containers and anything that would be stealing, picks herbs without a window, and stops for fights or any other command.
- **Arriving:** after a walk she gets a summary of what's within 8 m: people and their trade, closed doors, notice boards, signposts, clues, containers and herbs.
- **On the way:** while walking she hears about enemies that haven't noticed Geralt, undiscovered places, and containers worth a detour (a quest item, or something that isn't a book or junk and is worth 20+ crowns). `nearby(0, containers)` lists every container.
- **Gear:** the inventory and the equip message show how each piece compares with what's worn ("+18 vs worn").
- **Dialogue:** subtitles aren't sent, since Neuro hears the game's audio. Dialogue choices, books, notices and tutorials are.
- **Fewer stale messages:** messages that only matter while current (wind-up warnings, the scouting list, the stamina cue) replace an older one still waiting in the queue, so she never reads a backlog of them.
- **Skills, mutagens and alchemy only when there's something to do:** skill actions are offered while skill points are free, mutagen actions while an open mutagen slot could take a spare mutagen, and alchemy while something can be brewed. Alchemy no longer opens the game's menu: its list names the ingredients each recipe uses. The skill tree still opens so chat sees it.

## What chat sees

- **Camera:** while Geralt explores, the camera turns to where he faces. The game's own auto-centre didn't react to the mod's virtual stick (the camera kept one heading for a whole walk); the mod now reports its stick the way a real one is, and nudges the camera itself. `neuro_camera_follow(false)` in the console turns the nudge off. Recommended game settings: *Auto camera centre* on, exploration camera *Modern* (over the shoulder).
- **Arriving:** at a clue, notice board, stash, object or loot, the camera turns to it.
- **Fights:** the camera locks on to the enemy she attacks, and lets go when the fight ends. It's a camera lock only: a full target lock would change how Geralt moves and dodges.
- **Captions:** her messages no longer pop up on screen. Instead, the first line of each action's result shows as "Neuro: ..." for 5 s.
- **Dialogue:** her pick stays highlighted for about a second before the line plays.
- **Where she's going:** a walk of 20 m or more puts a waypoint on its goal (the minimap shows the way) and removes it at the end. It never replaces a waypoint that's already set.

## Gwent

Deck building, playing cards, decoys, passing, and a `gwent_hint` when she asks for one.

**Card choices:** the redraw at the start, a medic's revive and some leader abilities open a pick-a-card window. She chooses with `gwent_pick(c)`: the mod selects the card and the bridge presses Enter, because script can't confirm the window itself. Scorch and the leader's ability (`gwent_ability`) are confirmed the same way.

## Known limits

- **Pockets:** a goal in a pocket of furniture now gets its route from a helper guide outside it, but if Geralt himself stands in one, the planner still has to get him out.
- **Turning on the spot:** when Geralt turns without walking, the camera stays put, as in the base game.
- **Tested area:** almost all testing so far has been in White Orchard, against one enemy at a time. Kaer Morhen, cities, boss fights and Ciri sections are barely tested or untested.
