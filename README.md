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

Each result is rated **ok** (the game did it), **refused** (the game ran it but said no, e.g. "can't reach") or **rejected** (the bridge couldn't run it). The runner turns the model's reasoning off (`reasoning_effort: none`); with reasoning on, Qwen 3.5 spent its whole token budget thinking and never answered. Its prompt holds no game rules on purpose: those belong in the action descriptions and game messages, which Neuro sees too.

## How walking works

The engine on 5.02 only plans routes for NPCs, and only when they follow the player. Player move orders go in straight lines, and NPC move-to-point orders are ignored. So walking uses a **hidden guide**:

1. A hidden, peaceful NPC is placed near the destination and set to follow Geralt. The engine walks it along a real navmesh route to him.
2. Geralt heads toward it over open ground and joins its footsteps wherever he reaches them.
3. The footsteps are reversed and trimmed to corners, and Geralt walks them with a virtual stick, so the game's own collision, climbing and doors apply.

Around that:
- **Leaving buildings:** a guide follows Geralt out of a building but not into one, so from indoors he leaves by the nearest door first.
- **Long trips:** they go in 110 m hops.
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
- **Gear:** the inventory and the equip message show how each piece compares with what's worn ("+18 vs worn").
- **Dialogue:** subtitles aren't sent, since Neuro hears the game's audio. Dialogue choices, books, notices and tutorials are.
- **Fewer stale messages:** messages that only matter while current (wind-up warnings, the scouting list, the stamina cue) replace an older one still waiting in the queue, so she never reads a backlog of them.

## Gwent

Deck building, playing cards, decoys, passing, and a `gwent_hint` when she asks for one.

**Card choices:** the redraw at the start, a medic's revive and some leader abilities open a pick-a-card window. She chooses with `gwent_pick(c)`: the mod selects the card and the bridge presses Enter, because script can't confirm the window itself. Scorch and the leader's ability (`gwent_ability`) are confirmed the same way.

## Known limits

- **Pockets:** spots the guide won't enter and the planner can't leave, such as behind a bar counter, aren't handled. Normal walks don't end up there.
- **Speed:** each leg starts with a short wait while the guide finds the way.
- **Tested area:** almost all testing so far has been in White Orchard, against one enemy at a time. Cities, boss fights and Ciri sections are untested.
