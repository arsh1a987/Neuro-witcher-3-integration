# Actions

Every action the bridge can offer Neuro (110), generated from `neuro_bridge.py`. She only ever sees the ones that fit the moment: the situation (exploring, combat, a dialogue...), and for some actions a condition such as riding or standing at a signpost. Ciri gets her own set in her sections.

## Exploring

| Action | Arguments | Offered | What it does |
|---|---|---|---|
| `alchemy` | which?=all | exploring, menu; when something can be brewed; Geralt only | Potions and oils you can brew (which = all lists every recipe). |
| `bestiary` | text? | exploring, combat | Bestiary tips on a monster (weaknesses), by name. |
| `board` | - | exploring | Read the nearest notice board. |
| `brew` | id | exploring, menu; when something can be brewed; Geralt only | Brew recipe id from alchemy, only ones marked 'can brew' ('already have it' potions refill when meditating). |
| `call_horse` | - | exploring; when on foot | Whistle for your horse. |
| `craft` | id | exploring; when a blacksmith or armorer is near; Geralt only | Have item id from crafts made (costs materials and crowns). |
| `crafts` | - | exploring; when a blacksmith or armorer is near; Geralt only | What the blacksmith or armorer next to you can make from your diagrams. |
| `dismount` | - | exploring; when riding | Get off the horse. |
| `dive` | - | exploring; when swimming | Dive under water (while swimming). |
| `drink` | n | exploring, combat, enemies near; Geralt only | Drink a potion using its quick-slot number n (1-4) from potions. Never pass an inventory id. |
| `drop` | id, qty? | exploring, menu; Geralt only | Drop item id (qty optional). |
| `eat` | id | exploring, menu, combat; Geralt only | Eat a FOOD item by its inventory id. Do not use for potions; use drink with the quick-slot number shown by potions. |
| `equip` | id | exploring, menu; Geralt only | Equip item id from inventory. |
| `equip_best` | - | exploring, menu; Geralt only | Put on the best gear Geralt can wear in every slot (swords, armor, gloves, trousers, boots, crossbow) at once. |
| `escape_hazard` | - | exploring, combat, enemies near; when bees are attacking; Geralt only | Run away from the nearest beehive while bee-swarm damage is active. |
| `explore` | - | exploring | Walk to the nearest place on the map not visited yet. |
| `fast_travel` | id | exploring; when at a signpost | Fast travel to signpost ft<id>; stand at a signpost first. |
| `follow` | target, dist? | exploring | Follow someone closely along their own path (escorts, chases, 'follow me', climbing and jumping where they do): an id from nearby, or a name within 60 m (e.g. Ciri, even when nearby doesn't list her). Keeps going until stop() or another order; dist: how close (m). |
| `follow_quest` | rs?=auto\|explore | exploring | Travel to the tracked quest objective. rs as in go (optional). |
| `follow_trail` | - | exploring | Follow a trail of clues or footprints, clue to clue. |
| `gallop` | on | exploring; when riding | While riding: true for full speed (tires the horse), false for a normal gallop. |
| `go` | id, rs?=auto\|explore | exploring | Travel to place p<id> from places. rs: explore = swimming is fine (optional). |
| `interact` | - | exploring, combat | Use whatever the game prompts for right in front of you. |
| `inventory` | filter? | exploring, menu, shop, stash; Geralt only | List items: gear, alchemy, ingredients, junk, books, all, or part of a name. |
| `investigate` | id | exploring | Walk to clue id and examine it. |
| `learn` | id, slot? | exploring, menu; when skill points to spend; Geralt only | Learn skill id, optionally putting it in slot. |
| `loot` | id | exploring | Walk to container id and open it. |
| `loot_sweep` | radius? | exploring | Loot every container and body within radius metres (default 12, max 15), nearest first, taking everything; skips locked ones and anything that would be stealing. One summary of the haul at the end; a fight or any other command stops it. |
| `meditate` | hours? | exploring; Geralt only | Meditate for hours (0 = until morning): heals, refills potions. |
| `more` | - | exploring, combat, enemies near, dialogue choices, loot window, shop, stash, Gwent match, Gwent deck, menu, book or letter, tutorial; when the last list was cut short | Show the next page of the last long list. |
| `mount` | - | exploring; when on foot | Get on your horse (call it first if it's far). Then go, follow_quest and walks ride. |
| `mutagens` | - | exploring, menu; when a free mutagen slot and a spare mutagen; Geralt only | Mutagen slots and the mutagens you have. |
| `nearby` | range?, kind?=people\|objects\|containers | exploring | List what's around you with ids for walk_to, talk, follow, use and loot: people (default), objects (levers, doors, items) or containers (chests, bodies). range in metres (optional). |
| `oil` | id, sword?=steel\|silver | exploring, menu; Geralt only | Put blade oil id on a sword (sword: steel or silver, optional). |
| `places` | range? | exploring | List map places nearby (villages, camps, caves) as p<number>. Use the number with go. |
| `potions` | - | exploring, menu, combat; Geralt only | List potion quick slots and charges. Use the slot number (1-4) with drink; these are not inventory ids. |
| `quests` | - | exploring | List your quests and the tracked objective. |
| `quickslot` | id, slot | exploring, menu; Geralt only | Put an item from inventory into quick slot 1-4. The number in potions is the slot number used by drink, not the inventory id. |
| `read` | id | exploring | Read book or letter id from the inventory (shown on screen for chat). |
| `remove_mutagen` | slot | exploring, menu; when a free mutagen slot and a spare mutagen; Geralt only | Take the mutagen out of slot. |
| `repair` | id | exploring, menu, shop; Geralt only | Repair item id with a repair kit. |
| `resume_walk` | - | exploring; when a fight interrupted a walk | Continue the walk a fight interrupted (same destination, talk or loot at the end). |
| `rune` | rune, item | exploring, menu; Geralt only | Socket rune id into sword item id (glyphs into armor). Permanent. |
| `senses` | - | exploring, combat | Use witcher senses to highlight clues and tracks nearby. |
| `sign` | sign?=igni\|aard\|quen\|yrden\|axii | exploring, combat, enemies near; Geralt only | Cast a sign at the nearest enemy: igni (fire), aard (push), quen (shield), yrden (trap), axii (stun). |
| `skill_info` | id | exploring, menu; when skill points to spend; Geralt only | Details of skill id. |
| `skills` | - | exploring, menu; when skill points to spend; Geralt only | Skill points, slots and skills you can learn. |
| `slot_mutagen` | id, slot | exploring, menu; when a free mutagen slot and a spare mutagen; Geralt only | Put mutagen id in slot. |
| `slot_skill` | id, slot | exploring, menu; when skill points to spend; Geralt only | Put skill id in slot. |
| `sneak` | on | exploring | Sneak (true): walk slowly and hear who is looking your way. false to stop. |
| `stance` | style=aggressive\|defensive\|signs, sign?=igni\|aard\|quen\|yrden\|axii | exploring, combat, enemies near; Geralt only | How Geralt fights from now on: aggressive (presses the attack), defensive (light attacks, steps aside when an attack comes) or signs (keeps distance, casts the equipped sign whenever stamina allows). Optional sign: aggressive/defensive also cast that sign whenever stamina allows (without one you get a 'stamina full' note and cast yourself). You still pick targets and potions. |
| `stash_open` | - | exploring; when a stash within 40 m; Geralt only | Open the stash (stand next to one). |
| `status` | - | exploring | One glance: the objective and where it is, your HP, the three people or things that matter most around (with ids for walk_to, talk, follow) and anything urgent. Start here when unsure. |
| `stop` | - | exploring, combat, loot window | Stop walking, fighting or whatever you are doing. |
| `surface` | - | exploring; when swimming | Swim back up for air. |
| `take_notice` | n | exploring; when a notice board is open | Take notice n from the notice board (often starts a contract). |
| `talk` | target | exploring | Walk to someone and talk to them: an id from nearby, or a name or role (e.g. blacksmith, innkeeper). |
| `track` | id | exploring | Track quest id from quests. |
| `unstuck` | - | exploring | Wiggle free when stuck on terrain, then retry the last walk. |
| `use` | id | exploring | Walk to object id from objects and use it (pull, open, pick up, examine). |
| `walk_ahead` | metres? | exploring | Walk straight ahead (metres optional). |
| `walk_to` | target | exploring | Walk to something: an id from nearby, or a name (the nearest whose name contains it, e.g. merchant). |

## Combat

| Action | Arguments | Offered | What it does |
|---|---|---|---|
| `attack` | id, heavy?, force? | combat, enemies near | Attack enemy id until it dies (heavy for heavy attacks). Someone who isn't hostile needs force=true. |
| `blink` | id | combat, enemies near; Ciri only | Ciri: teleport to strike enemy id and every enemy near it (-1 = nearest). |
| `bomb` | id, bomb? | combat, enemies near; Geralt only | Throw a bomb at enemy id. Optional bomb: which one by name, e.g. samum or dancing_star (default: whatever bomb is ready). |
| `charge` | id | combat, enemies near; Ciri only | Ciri: charged lunge at enemy id (-1 = nearest). |
| `combat` | - | combat, enemies near | Your HP, stamina, weapon and every enemy with ids. |
| `dodge` | dir?=left\|right\|forward\|back | combat, enemies near | Quick dodge left, right, forward or back. |
| `draw` | kind?=steel\|silver\|auto | combat, enemies near | Draw a sword: steel (people), silver (monsters), or leave empty for the right one. |
| `guard` | enable | combat, enemies near | Raise (true) or lower (false) your guard to parry. |
| `retreat` | - | combat, enemies near | Run away from the enemies. |
| `roll` | dir?=left\|right\|forward\|back | combat, enemies near | Roll (Ciri: dash) left, right, forward or back. |
| `shoot` | id | combat, enemies near; Geralt only | Shoot enemy id with the crossbow (knocks flying enemies down). |
| `sign_at` | sign=igni\|aard\|quen\|yrden\|axii, id | combat, enemies near; Geralt only | Cast sign at enemy id. |
| `threat` | n | enemies near | Answer the held-time prompt: 1 fight, 2 run away, 3 ignore them. |

## Dialogue

| Action | Arguments | Offered | What it does |
|---|---|---|---|
| `choices` | - | dialogue choices | Show the dialogue options again. |
| `choose` | index | dialogue choices | Pick dialogue option index. |
| `haggle` | amount? | dialogue choices | Name a price when bargaining (amount). |
| `haggle_safe` | - | dialogue choices | Accept the bargaining offer that can't go wrong. |

## Loot, shop and stash

| Action | Arguments | Offered | What it does |
|---|---|---|---|
| `buy` | id, qty? | shop; Geralt only | Buy shop item id (qty optional). |
| `close_loot` | - | loot window | Close the container. |
| `close_menu` | - | shop, stash, Gwent deck, menu, book or letter | Close the open menu or letter. |
| `sell` | id, qty? | shop; Geralt only | Sell item id (qty optional). |
| `sell_junk` | - | shop; Geralt only | Sell all junk. |
| `shop` | filter? | shop; Geralt only | What the merchant sells that you can afford (filter optional, all for everything). |
| `stash` | id, qty? | stash; Geralt only | Put item id into the stash (qty optional). |
| `take` | n | loot window | Take item n from the open container. |
| `take_all` | - | loot window | Take everything from the open container. |
| `unstash` | id, qty? | stash; Geralt only | Take item id out of the stash (qty optional). |

## Gwent

| Action | Arguments | Offered | What it does |
|---|---|---|---|
| `gwent_ability` | - | Gwent match | Use your leader's once-a-match ability. |
| `gwent_add` | id | Gwent deck | Add collection card id to the deck. |
| `gwent_board` | - | Gwent match | The Gwent board and your hand. |
| `gwent_choices` | - | Gwent match | List the cards in the open pick-a-card window (redraw, medic revive, leader). |
| `gwent_deck` | faction?=northern\|nilfgaard\|scoiatael\|monsters\|skellige | Gwent deck | One faction's deck in detail. |
| `gwent_decks` | - | Gwent deck | Your Gwent decks. |
| `gwent_decoy` | h, b | Gwent match | Play decoy h to take back board card b. |
| `gwent_first` | first | Gwent deck | Go first (true) or second (false) when you may choose. |
| `gwent_hint` | - | Gwent match | A tip for your next Gwent move, if you want one. |
| `gwent_keep` | - | Gwent match | Keep your starting hand. |
| `gwent_leader` | id | Gwent deck | Pick leader id. |
| `gwent_pass` | - | Gwent match | Pass the round. |
| `gwent_pick` | c | Gwent match | In a pick-a-card window: choose card c. In the opening redraw, c is the hand number h and that card goes back for a new one (2 redraws at most); after a medic, it's the card to revive. |
| `gwent_play` | h, row?=close\|ranged\|siege | Gwent match | Play hand card h (row close, ranged or siege for agile cards). |
| `gwent_remove` | id | Gwent deck | Remove deck card id. |
| `gwent_rules` | topic?=abilities\|factions\|decks | Gwent match, Gwent deck | Gwent rules: abilities, factions or decks. |
| `gwent_select` | faction=northern\|nilfgaard\|scoiatael\|monsters\|skellige | Gwent deck | Use the faction's deck. |
| `gwent_start` | - | Gwent deck | Start the match with this deck. |

## Menus, books and popups

| Action | Arguments | Offered | What it does |
|---|---|---|---|
| `continue` | - | dead | Load the last checkpoint after dying. |
| `load_older` | - | dead | Load the save before the last one, when Geralt keeps dying at the same spot. |
| `popup_choose` | n | message box | Answer the game's message box: option n from its list. |

`?` marks an optional argument.
