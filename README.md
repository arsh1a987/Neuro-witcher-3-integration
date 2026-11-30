# Neuro plays The Witcher 3

A script mod plus a small Python bridge that let Neuro-sama play **The Witcher 3: Wild Hunt Remastered (patch 5.02)** through the [Neuro game SDK](https://github.com/VedalAI/neuro-sdk) API. Neuro picks high-level actions such as walking to someone, following the quest, fighting, looting, talking or brewing. The mod does the physical part in game and reports back what happened.

## What's in here

| Path | What it is |
|---|---|
| `mods/modNeuroProbe/content/scripts/local/*.ws` | The WitcherScript mod: actions, state, walking and pathfinding, combat, menus, Gwent |
| `neuro_bridge/neuro_bridge.py` | Connects Neuro's websocket API to the game's script debug port (rw3d protocol, port 37001) |
| `neuro_bridge/mock_neuro.py` | A stand-in for Neuro, for testing the bridge without her |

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

Walks end with a result Neuro can act on: `ok`, or a reason such as `blocked`, `locked_door`, `no_route`, `timed_out`, `interrupted` or `interrupted_combat`. A walk interrupted by a fight can be continued with `resume_walk`.

## Known limits

- **Pockets:** spots the guide won't enter and the planner can't leave, such as behind a bar counter, aren't handled. Normal walks don't end up there.
- **Speed:** each leg starts with a short wait while the guide finds the way.
