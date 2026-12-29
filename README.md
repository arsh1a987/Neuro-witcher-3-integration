# Neuro plays The Witcher 3

A script mod plus a small Python bridge that let Neuro-sama play **The Witcher 3: Wild Hunt Remastered (patch 5.02)** through the [Neuro game SDK](https://github.com/VedalAI/neuro-sdk) API. Neuro picks high-level actions such as walking to someone, following the quest, fighting, looting, talking or brewing. The mod does the physical part in game and reports back what happened.

## What's in here

| Path | What it is |
|---|---|
| `mods/modNeuroProbe/content/scripts/local/*.ws` | The WitcherScript mod: actions, state, walking and pathfinding, combat, menus, Gwent |
| `neuro_bridge/neuro_bridge.py` | Connects Neuro's websocket API to the game, over TW3SE's command pipe |
| `neuro_bridge/w3.py` | Developer tool for the running game: run a command, reload the scripts, record a walk, run the walk tests |
| `neuro_bridge/navtrace.py` | What `w3.py` uses to record walks: speed, stops and their cause, distance to walls, a map |
| `neuro_bridge/mock_neuro.py` | A stand-in for Neuro, for testing the bridge without her: you type the actions |
| `neuro_bridge/llm_neuro.py` | A stand-in for Neuro driven by a local LLM (LM Studio), which logs every decision and result |
| `neuro_bridge/llm_log_report.py` | Summary of an `llm_neuro.py` session: success rates per action, failures and their reasons, repeats |
| [`ACTIONS.md`](ACTIONS.md) | Every action Neuro can be offered, with its arguments and when she gets it |

## What she's offered

The bridge registers only the actions that fit the moment: about 39 while exploring, 19 in a fight, a handful in a dialogue, shop or menu. The situation decides (exploring, combat, dialogue, loot window...), and some actions also wait for a condition: horse actions while riding, `dive` while swimming, `fast_travel` at a signpost, skills while skill points are free, alchemy while something can be brewed, and so on. Some things happen without her: tutorials close themselves after she has had time to read them, quest updates and level-ups save the game when it's safe, and the next enemy is attacked after a kill. `status` gives her her bearings in one call: the objective and where it is, HP, the three people or things that matter most around her (with ids), and anything urgent. The full list is in [ACTIONS.md](ACTIONS.md).

## Requirements

- The Witcher 3: Wild Hunt Remastered, patch **5.02** (PC).
- **[TW3SE](https://www.nexusmods.com/witcher3/mods/13837)**, the Witcher 3 Script Extender, 1.4.4 or later: the bridge talks to the game through its pipe, and the mod doesn't compile without it.
- **[Immersive Navigation](https://www.nexusmods.com/witcher3/mods/12595)** for patch 5.02 (4.2 or later) and the **[Witcher Native Bridge](https://www.nexusmods.com/witcher3/mods/13743)** it needs: walking gets its routes from it, and the mod doesn't compile without it. The 5.01 build loads on 5.02 but gives no routes.
- Python 3.10+ and the `websockets` package (`pip install websockets`) for the bridge.

## Install

1. Copy `mods/modNeuroProbe` into `<game>\mods\`.
2. Copy `neuro_bridge` into the game folder, next to `mods` (the bridge reads the mod's scripts from `..\mods\modNeuroProbe`). Or set `NEURO_PROBE_SCRIPTS` to the scripts folder.
3. Install TW3SE, Witcher Native Bridge and Immersive Navigation as their pages describe.

Or make the game folder itself the working copy: `.gitignore` lets in only the files of this repo.

## Run

1. Start the game, from Steam or any other way. It needs no launch options.
2. Start the bridge (Neuro's API address defaults to `ws://localhost:8000`, set `NEURO_SDK_WS_URL` to change it):
   ```
   python neuro_bridge\neuro_bridge.py
   ```
   `python neuro_bridge\neuro_bridge.py --selftest` checks the bridge offline.
3. Without Neuro: run `python neuro_bridge\mock_neuro.py` first, then append actions to `neuro_bridge\mock_actions.txt`, one per line, e.g. `walk_to {"id": 3}`.

**The game keeps running behind other windows.** Normally it opens its pause menu when its window loses the focus; the bridge tells it that it's still active and closes that menu. A pause menu you open yourself stays open. A few things still need the game in front, because they take a real key press, which the bridge only ever sends to the focused game window: E for levers and other objects that only react to the interact key, and Enter to confirm Gwent card choices.

### Testing with a local model

`llm_neuro.py` plays Neuro's part with any model LM Studio serves, so the whole loop can be tested without her:

1. In LM Studio, load an instruct model that fits in GPU memory **next to the game**. A 27B model was far too slow (under 2 tokens/s) sharing a 24 GB card with the game; Qwen 3.5 9B (Q4_K_M, 6.5 GB) answers in about 4 s per move.
2. `python neuro_bridge\llm_neuro.py --minutes 5 --max-actions 20` (set `--url` if LM Studio's server isn't on `http://localhost:1235/v1`).
3. `python neuro_bridge\neuro_bridge.py` in a second window.
4. Afterwards, `python neuro_bridge\llm_log_report.py` summarises the newest log in `neuro_bridge\llm_sessions\`.

**Logs for debugging.** The bridge always writes a journal to `neuro_bridge/logs/bridge_<time>.jsonl`: every message sent to Neuro, every action with the console command, reply and time taken, forces, key presses (sent or skipped), state changes (situation, HP, position), and the mod's own debug lines (routes, the guide, snags, hits, autosaves). At deaths, failed walks, warnings and critical forces it saves a screenshot of the game window to `logs/shots` (only when the game is in front; `NEURO_SHOTS=0` turns that off). `llm_neuro.py` adds its own log and a `.prompts.jsonl` file with every prompt and raw reply. All of them carry clock times, and the report lines them up.

Each result is rated **ok** (the game did it), **refused** (the game ran it but said no, e.g. "can't reach") or **rejected** (the bridge couldn't run it). The runner turns the model's reasoning off (`reasoning_effort: none`); with reasoning on, Qwen 3.5 spent its whole token budget thinking and never answered. Its prompt holds no game rules on purpose: those belong in the action descriptions and game messages, which Neuro sees too.

## How walking works

Script can't tell the game to walk Geralt somewhere: player move orders go in straight lines, and the game's own move AI doesn't move him outside cutscenes. But the game does work out a route for him, the line it draws on the minimap, with doors, stairs and floors in it. Immersive Navigation's plugin can ask for that route to any point:

1. The mod asks for the route to the goal. The answer takes about 30 ms and covers the next 15 m or so.
2. Geralt follows it with a virtual stick, so the game's own collision, climbing and doors apply.
3. A few metres before the end of that piece, the mod asks for the next one, until he's there.

Around that:
- **No way there:** when the route ends short of the goal, the game has no way either. The walk says `no_route` at once instead of trying other things.
- **In a nook:** pressed against furniture, off the walkable ground, there's no route from where he stands. The mod then asks from a step beside him.
- **One at a time:** the plugin holds one request, and Immersive Navigation's own guide asks every frame. That guide pauses while Neuro walks.
- **Pace:** where the game forbids sprinting (indoors), its sprint switch means "run", and without it even a full stick only walks. The mod keeps it on, and slows down before sharp turns.
- **Other floors:** a person, clue or container keeps its real height, so a walk never settles for the floor above or below it, and "no route" names the level difference.
- **Long trips:** they go in 110 m hops.
- **Changing course:** while Geralt walks, an order to go somewhere else has to be sent twice within 20 s (the bridge holds the first one). A test model re-targeted every few seconds and never arrived anywhere.
- **Ladders:** a goal a level up or down with no route on this level: Geralt walks to the ladder that leads there and climbs it, then the route is asked for again. The mod mounts the ladder itself, the way the interact key would, with no key press from outside.
- **Cutscenes:** a walk stands still while a scene plays, then carries on from wherever the scene left Geralt.

**Following someone** (`follow`, by id or by name): for escorts, chases and "follow me". Geralt keeps close behind along the path the person actually takes, straight to them when the line is clear, up ladders and low ledges where their path goes, a jump at gaps (the game's own jump), running to catch up and waiting close by when they stop. It ends on any other order, a fight, or when they are gone. Written for Ciri's run along the Kaer Morhen walls; that run itself isn't fully tested yet.
- **Arriving:** a walk only counts as arrived with no wall between him and the goal.
- **Steering:** short rays around him (whiskers) steer him off walls; doors in front are opened ahead of time.
- **Getting stuck:** he tries, in order, the door, a vault, then a sidestep.
- **Fallback:** a grid planner over navmesh probes takes over while swimming, or if the plugin gives no answer.

Walks end with a result Neuro can act on: `ok`, or a reason such as `blocked`, `locked_door`, `no_route`, `timed_out`, `interrupted` or `interrupted_combat`. A walk interrupted by a fight can be continued with `resume_walk`.

### Testing walks

`python neuro_bridge\w3.py walktest` puts Geralt on fixed starting points and walks him to fixed goals (the palace in Vizima and White Orchard so far; it teleports him, so don't save afterwards). Each walk has a time limit, and the command fails if one doesn't arrive. `python neuro_bridge\w3.py trace "neuro_walk_to(\"Barber\")"` records any other walk. Both report the average and top speed, every stop with its place and likely cause (a wall ahead, something low, a person, turning, waiting for the mod), how close he came to walls and how far he strayed from the route, and draw a map in `neuro_bridge/logs/walks`.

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
- **Autosave:** a save every 3 minutes while nothing is going on (no fight, scene, menu, swimming or damage over time, HP over 30%). It's a manual save of the mod's own, which replaces its previous one (found by file name), so there is only ever one and your other saves aren't touched. Not a quick save, because the game has one slot for that, and not an autosave, because the game drops the oldest autosave for every new one.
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
- **Dialogue:** her pick stays highlighted for half a second before the line plays.
- **Where she's going:** a walk of 20 m or more puts a waypoint on its goal (the minimap shows the way) and removes it at the end. It never replaces a waypoint that's already set.

## Gwent

Deck building, playing cards, decoys, passing, and a `gwent_hint` when she asks for one.

**Card choices:** the redraw at the start, a medic's revive and some leader abilities open a pick-a-card window. She chooses with `gwent_pick(c)`: the mod selects the card and the bridge presses Enter, because script can't confirm the window itself. Scorch and the leader's ability (`gwent_ability`) are confirmed the same way.

## Known limits

- **Turning on the spot:** when Geralt turns without walking, the camera stays put, as in the base game.
- **Tested area:** testing so far has been in White Orchard and the palace in Vizima, against one enemy at a time. Velen, cities, boss fights and Ciri sections are barely tested or untested.
