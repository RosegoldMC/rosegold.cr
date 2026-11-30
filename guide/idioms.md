# Rosegold idioms for JsMacros users

Rosegold is not a JavaScript client API in Crystal syntax. Keep the useful shape of a macro, but let Rosegold own the protocol, tick loop, physics, and inventory transactions.

This guide compares a small, common slice of JsMacros with Rosegold. It is not a complete conversion catalogue. The JsMacros calls below were checked against [grepsedawk/JsMacros commit e293c63](#jsmacros-sources); Rosegold examples are checked against this repository's public `Bot` API.

This guide describes the server-independent core. Server libraries, such as the
[CivMC facade](https://github.com/RosegoldMC/civmc.cr), choose which of these
operations they expose; check their docs, not this guide, for their rules.
Recipes that call `block_at`, `world`, `entities` or `estimated_break_ticks`
do not compile against rosegold-civmc; start at its agent guide
(`lib/rosegold-civmc/guide/agents.md`, or
[on GitHub](https://github.com/RosegoldMC/civmc.cr/blob/main/guide/agents.md)).
Coding agents should start with [Rosegold for coding agents](agents.md).

## Start with a bot, and always close it

JsMacros scripts run inside an already-connected client. A Rosegold script owns its connection, so establish its lifetime at the top level:

```crystal
require "rosegold"

server = ENV.fetch("ROSEGOLD_SERVER", "localhost:25565")
bot = Rosegold::Bot.new(server)

begin
  bot.join_game
  # Script work goes here.
ensure
  bot.disconnect("Script finished") if bot.connected?
end
```

`join_game` waits until player and world state are ready. The block form disconnects only when the block returns normally; if it raises, the connection stays open. Keep the `ensure` either way. The script reads as a sequence because actions that need ticks wait internally.

## Mapping the useful parts

| JsMacros idiom | Rosegold idiom | Semantic difference |
| --- | --- | --- |
| `Player.getPlayer().getPos()` | `bot.location` | Rosegold exposes the bot's feet position as `Rosegold::Vec3d`. |
| `player.lookAt(x, y, z)` | `bot.look_at(target)` | Use a `Vec3d`; it waits for the look update to be sent. |
| `KeyBind.pressKeyBind("key.forward")` plus `Client.waitTick()` | `bot.move_to { |feet| ... }`, or `bot.keys.press`/`release` | Prefer an intent and completion over manually holding keys. Directional input is available when a custom movement loop needs it; Rosegold movement is straight-line, not pathfinding. |
| `Client.waitTick()` or `Client.waitTick(n)` | `bot.wait_tick` or `bot.wait_ticks(n)` | Both express game-tick timing. Rosegold waits for its client tick event. (rosegold-civmc returns `nil` every time.) |
| `Chat.say(message)` | `bot.chat(message)` | Both send chat or a slash command. `bot.chat` returns whether sending succeeded, not whether the server accepted it. |
| `player.interact()` / `interactions.interactItem(...)` | `bot.use_hand` | Rosegold queues one tap for the next tick with automatic hand fallback (main first, off hand only when the previous local result permits, both hand attempts are part of the same click and tick) unless you pass `hand: :main_hand` or `:off_hand`; same-tick taps coalesce, and an active use or a staged break drops it. It does not mean the server accepted the action. (rosegold-civmc defaults to `:main_hand`, no fallback.) |
| Middle-click on a block | `bot.pick_block` (or `bot.pick_block(Vec3i)` / `bot.pick_block(look)` to aim first) | Picks only the block the crosshair hits. Sends nothing on air, an entity, or a hit out of reach. `pick_item_from_block(pos)` uses the given position without checking the crosshair. |
| `interactions.interactBlock(x, y, z, face, ...)` | `bot.place_block_against(block, BlockFace::Top)` | Pass a configured `Vec3i` and top-level `BlockFace`; Rosegold aims at that face before use. |
| `KeyBind.pressKeyBind("key.attack")` and release (or `key.use`) | `bot.start_digging` / `bot.stop_digging` (or `start_using_hand` / `stop_using_hand`) | A held button. Release in `ensure`; the release is processed on the next tick. See [Use, mine, and place](#use-mine-and-place). |
| `player.attack()` | `bot.attack` | Taps the attack button at the current aim, or a configured `Vec3d`/ `Look`. There is no public entity-target API. |
| `player.openInventory().findItem(...)` / slot clicks | `bot.inventory.pick!`, `count`, `throw_all_of` | Prefer item intent. Rosegold selects matching stacks and tracks the synchronized menu. |
| open-screen inventory clicks | `bot.open_container_handle { |container| ... }` | The handle offers `withdraw` and `deposit`, reports a menu-observed transfer after each tick, and closes in `ensure`. |
| enchanting-table offer click | `bot.enchant(item, option: 0..2)` | The bot performs one chosen, server-confirmed offer. It does not discover a table, predict seeds, or choose an offer for you. |
| manual recipe-book or grid clicks | `bot.craft`, `craft_all`, `craft_pattern` | `craft` uses the received recipe registry. Its count is crafting rounds, not guaranteed output item count. |
| JsMacros event listener | `bot.on`, `once`, `wait_for` | Keep the handler short. Start a fiber for operations that wait for ticks. |

## Move and look with intent

Use local offsets for small routes. They stay meaningful after a reconnect or a server-side teleport, unlike a copied absolute route.

```crystal
bot.move_to do |feet|
  feet.plus(4.0, 0.0, 0.0)
end

bot.look do |look|
  look.with_yaw(look.yaw + 90)
end

bot.start_jump
bot.move_to { |feet| feet.plus(0.0, 0.0, 4.0) }
```

`move_to` walks horizontally: it steers toward the target's x/z and finishes when
the feet are within a small horizontal distance, whatever the target's y. It
does not climb or descend to a target height; gravity, steps, and jumps decide
that. The `Vec3i` and `Int` `(x, z)` overloads center x/z at +0.5; the `Float`
`(x, z)` overload is exact.

Use `Rosegold::Vec3i` for a configured block position and `Rosegold::Vec3d` for an exact point:

```crystal
target_block = Rosegold::Vec3i.new(configured_x, configured_y, configured_z)
bot.move_to(target_block) # centers x/z and keeps the current feet y

target = Rosegold::Vec3d.new(configured_x.to_f64, configured_y.to_f64, configured_z.to_f64)
bot.look_at(target)
```

There is no built-in pathfinder. A wall produces `Rosegold::Physics::MovementStuck`; decide the recovery policy in your script rather than hiding it behind a key loop.

For a deliberately custom short movement loop, directional input is public too:

```crystal
bot.keys.press(Rosegold::MovementKeys::Key::Forward)
begin
  bot.wait_ticks(5)
ensure
  bot.keys.release_all
end
```

## Use, mine, and place

JsMacros exposes several variants of direct interaction. Rosegold keeps the public surface around the vanilla action and a supplied target.

```crystal
# Use the currently held item at the current aim.
bot.use_hand

# Mine for a duration chosen by the script.
bot.dig(20)

# Aim at a known block face, then place or use the held item.
support = Rosegold::Vec3i.new(configured_x, configured_y, configured_z)
bot.place_block_against(support, BlockFace::Top)
```

`bot.attack` taps the attack button at the current or supplied aim. Core scripts
can query entities with `entities`, `entity`, and `nearest_entity`, but there is
no attack-by-entity helper.

A held action is a start, a bounded wait, and a stop in `ensure`. This is the
Rosegold equivalent of releasing a held key even when a surrounding workflow
fails:

```crystal
bot.start_digging
begin
  bot.wait_ticks(20)
ensure
  bot.stop_digging
end

bot.start_using_hand
begin
  bot.wait_ticks(5)
ensure
  bot.stop_using_hand
end
```

Both stop calls are processed on the next tick, not immediately. A `use_hand`
tap issued right after `stop_digging` still sees the staged break and is
dropped, so wait one tick first. A held use retries by itself and needs no tap.

Do not send FINISH or other dig packets yourself. Holding attack lets
`Interactions` accumulate break progress and send FINISH at full progress.

`dig(ticks)` is the same hold for a fixed length, without the `ensure`: it
performs `ticks` tick waits and then releases. An individual wait can time out
after one second. A refused hold never starts, and a manual grant or a session
reset ends it early. It does not release at the break; the held attack moves on
to whatever is under the crosshair, with the timing described under
[Confirm a mined block](#confirm-a-mined-block-core-only-not-on-rosegold-civmc). Choosing the
number is your job, and a hold that is too short leaves the block unbroken.
`estimated_break_ticks(name)` helps (core only; not on rosegold-civmc). Pass the exact bare block name, for
example `bot.estimated_break_ticks("deepslate")`, with these limits:

- It computes from the block name you pass, which is an assumption. It uses the
  bot's live held item, effects, and ground state, but it never looks at the
  world, so the name may not match what is actually under the crosshair.
- It is a client-side estimate in `Int32` ticks from float progress sums. A held
  dig can need a tick more, and a previous break's delay is not included.
  `buffer_ticks` absorbs some of that and some server variance.
- The server decides when a break completes.

### Confirm a mined block (core only; not on rosegold-civmc)

On rosegold-civmc, the held tool's durability drop (`Slot#damage`) is a break signal it may observe after the server's slot update; it does not show which block broke.

An intended result is not a harvest proof. A broken block does not show that a
drop was collected, and an unchanged block does not show the server refused.
For a known target, read received state with a bounded wait and report what you
saw:

```crystal
enum MineResult
  Cleared
  Changed
  Unchanged
  Unknown
end

def mine_known_block(bot : Rosegold::Bot, target : Rosegold::Vec3i, expected : String, max_ticks : Int32) : MineResult
  raise ArgumentError.new("max_ticks must be positive") if max_ticks <= 0

  world = bot.world
  before = bot.block_at(target)
  return MineResult::Unknown unless before
  raise "Expected #{expected} at target, found #{before.name}" unless before.name == expected

  limit = Math.min(bot.estimated_break_ticks(expected).to_i64 + 20, max_ticks.to_i64)
  bot.look_at(target.centered_3d)
  return MineResult::Unknown unless bot.connected? && bot.world.same?(world)

  bot.start_digging
  begin
    limit.times do
      return MineResult::Unknown unless bot.wait_tick && bot.connected? && bot.world.same?(world)
      current = bot.block_at(target)
      return MineResult::Unknown unless current
      return MineResult::Cleared if current.name == "air"
      return MineResult::Changed if current.name != expected
    end
  ensure
    bot.stop_digging if bot.connected?
  end
  MineResult::Unchanged
end
```

Points to keep when you adapt it:

- `block_at` returns `nil` for an unloaded or unknown position. That is not air.
  Air is a known snapshot named `"air"`.
- `max_ticks` must be positive. It caps the hold even when unusual mining
  modifiers make the estimate very long.
- `Unchanged` means the block still matched when the bound ended. It is a timeout,
  not a refusal: the server may still apply the break afterward. Decide whether
  to wait longer, read again later, or give up. Do not replay blindly.
- `Cleared` and `Changed` describe what was received, not what caused it. Another
  player or a server rule can replace the block, and neither result shows that
  an item was collected. Check inventory counts if that matters.
- `wait_tick` returns `nil` after one second without a tick (rosegold-civmc returns `nil` every time), so the loop's
  tick count is a bound on attempts, not a wall-clock guarantee. The recipe
  returns `Unknown` on `nil`.
- A respawn can replace the world without disconnecting. If the world changes
  while aiming or waiting for a tick, the recipe returns `Unknown`.
- The target must be in reach and unobstructed under the crosshair. If the aim
  is blocked, the hold acts on whatever is under the crosshair instead.
- The hold can continue into the next block. `block_at` reads authoritative
  state, so the loop sees the break only after the server's update, and the
  `ensure` release is processed a tick later. Until then the held attack keeps
  going on whatever is under the crosshair.
- When a held attack moves on depends on how the block broke. An instant
  survival break (full damage on the first tick) sets no delay, so it can start
  on whatever non-air block is under the crosshair on the next eligible tick.
  After a staged survival break, and between creative breaks, it waits five
  eligible ticks first: ticks with a non-air block under the crosshair, a game
  mode that allows mining, and no miss wait, active item use, or piercing
  weapon.
- A fresh survival press on air or nothing starts a ten-tick miss wait. The held
  attack starts only after that wait expires and a non-air block is under the
  crosshair while the game mode allows mining; re-aiming early does not skip
  it.
- Mining uses the main-hand item, so select it first (for example
  `bot.inventory.pick!`). `place_block_against` also uses the main hand, but
  `use_hand` and `start_using_hand` with no hand can fall back to the off hand.
- The `ensure` releases the hold, and the release is processed on the next tick.
  Wait one tick before a following `use_hand`.

## Inventory and containers

Start with item names or slot predicates, not slot numbers:

```crystal
bot.inventory.pick!("diamond_pickaxe")
bot.inventory.pick! { |slot| slot.name.ends_with?("_axe") }

tools = bot.inventory.count { |slot| slot.name.ends_with?("_pickaxe") }
puts "pickaxes: #{tools}"
```

`pick!` raises when nothing matches. That makes a missing supply explicit, while `pick` returns `false` for a branch where absence is normal.

Predicates can also preserve item identity beyond an item name. The stable
conveniences cover damage, durability, enchantments, and the component patch:

```crystal
bot.inventory.pick! do |slot|
  slot.name == configured_item &&
    slot.enchantments.fetch("efficiency", 0) >= 4 &&
    slot.components_to_add.has_key?("custom_data")
end
```

Use component data as an item-identity constraint, not as a reason to fall back
to raw GUI clicks. For comparing two known stacks during a lower-level menu
workflow, `Menu#same_item_same_components?` keeps the full component patch in
the comparison.

For a known, reachable container, aim first and keep the whole transaction inside the handle block:

```crystal
container_block = Rosegold::Vec3i.new(configured_x, configured_y, configured_z)
bot.look_at(container_block + BlockFace::Top)

bot.open_container_handle do |container|
  taken = container.withdraw("cobblestone", 64)
  stored = container.deposit("dirt", 64)
  puts "took #{taken}, stored #{stored}"
end
```

`withdraw` and `deposit` shift-click whole stacks until their count threshold is met. A result can be short when the source or destination is constrained, and can exceed the requested threshold when the last stack is larger. The result is calculated from the local menu after a tick, not a server acknowledgement. The handle closes even if the block raises.

### Choose one enchanting offer

Enchanting still starts from a known table. Put it in reach, aim at it, and begin with no open container, an empty cursor, the item and lapis in inventory, and room for the returned item:

```crystal
enchanted = bot.enchant("diamond_pickaxe", option: 2)
puts enchanted.enchantments
```

Offer indexes are zero-based: `0`, `1`, and `2`. `enchant` has a five-second timeout for the entire workflow. It opens the table, supplies one matching item and lapis, waits for offers, chooses the requested option, waits for the server result, collects the item, and closes the table. Its returned `Slot` is the actual synchronized item, not a local click result. Normal items expose their result through `Slot#enchantments`; enchanted books use `Slot#stored_enchantments`.

Do not treat the offer clue as a full result prediction. Each offer has an `index`, `required_level`, `level_cost`, `lapis_cost`, and possibly an `enchantment_name` and `enchantment_level`; the latter pair is only what the server displays. The third offer may require 30 levels to select but consume three levels and three lapis. Rosegold does not predict the seed, select the best offer, retry a timeout, discover a table, or route to one. A timeout does not reverse an offer that the server already applied. After an opening timeout, a late table response is closed; another enchant attempt is rejected until the pending opening settles by response, use acknowledgement, or disconnect.

For a lower-level workflow, `open_container_handle` exposes the already aimed table as `handle.as_enchantment`. Its `offers` are a non-atomic cache: the server updates each property separately. Disabled or incomplete entries are `nil`. `EnchantmentMenu#enchant(option, timeout)` selects one after the caller has loaded the item and lapis. This is useful when the script, rather than Rosegold, owns the selection policy.

Like other menu operations, moving item stacks is optimistic. There is no per-click acknowledgement promise; trust the resulting slot's synchronized enchantments for the result.

## Craft from the server's recipe data

```crystal
bot.craft("torch", 4)
bot.craft_all("stick")

table = Rosegold::Vec3i.new(configured_x, configured_y, configured_z)
bot.craft("diamond_pickaxe", table: table)
```

Use `craft_pattern` only when a custom or modded recipe is absent from the received recipe book. A three-by-three recipe needs the configured crafting-table position. Neither API discovers a table for you.

Crafting completion is an inventory predicate, not a successful packet queue.
Give slot updates a bounded wait before deciding the result:

```crystal
before = bot.inventory.count(configured_result)
bot.craft(configured_result, 1)

deadline = Time.instant + 2.seconds
until bot.inventory.count(configured_result) > before
  raise "Craft did not add #{configured_result}" if Time.instant >= deadline
  bot.wait_tick
end
```

## Events should schedule work, not do it

Handlers run synchronously in the emitting fiber, including for ticks. Chat logging is fine in a handler. Eating, movement, or any action that waits for ticks belongs in a spawned fiber, with a guard to prevent duplicate work:

```crystal
eating = false

bot.on Rosegold::Event::HealthChanged do |event|
  next if event.food >= 12 || eating

  eating = true
  spawn do
    begin
      bot.eat!
    rescue ex
      Log.warn { "Eating failed: #{ex.message}" }
    ensure
      eating = false
    end
  end
end

bot.on Rosegold::Clientbound::PlayerChatMessage do |event|
  puts "#{event.network_name}: #{event.message}"
end
```

For one response to a request, register before sending and match the response
your workflow expects. `wait_for(SystemChatMessage)` alone can be satisfied by
an unrelated server message:

```crystal
matched = false
handler_id = bot.on Rosegold::Clientbound::SystemChatMessage do |event|
  matched ||= event.message.to_s == configured_response
end

begin
  bot.chat(configured_command)
  deadline = Time.instant + 5.seconds
  until matched
    raise "Timed out waiting for command confirmation" if Time.instant >= deadline
    bot.wait_tick
  end
ensure
  bot.off(Rosegold::Clientbound::SystemChatMessage, handler_id)
end
```

`wait_for` still fits when any event of a type is sufficient. Its block is only
the trigger: it runs after the listener is registered, and the first event of
that type satisfies the wait, whatever its content. Use an explicit handler and
predicate when the event's content decides whether the action completed. On
timeout, `wait_for` returns `nil` (no block) or raises (with a block). Neither
replays the action; `run_command_with_confirmation` does replay, so use it only
for commands that are safe to repeat.

Long-running work should remain interruptible. Check the conditions your script is allowed to observe between ticks:

```crystal
1200.times do
  break unless bot.connected?
  break if bot.dead?

  bot.wait_tick
end
```

Use `Bot.run` for automatic reconnection. It creates a fresh bot per session and
handles network backoff, authentication cooldowns, and `Retry-After`:

```crystal
Rosegold::Bot.run(server) do |bot|
  while bot.connected?
    bot.wait_tick
  end
end
```

The block runs again only after the new player has spawned. Call
`bot.disconnect("Finished")` or finish the block while connected to stop.
Re-establish script-owned invariants before taking another action; an
interrupted workflow may already have changed server state.

## World access and remaining gaps

| JsMacros facility | Rosegold core equivalent |
| --- | --- |
| `World.getEntities` | `bot.entities`, `bot.entity(id)`, or `bot.nearest_entity(max_distance: ...)` |
| Block state inspection | `bot.block_at(position)` returns a detached snapshot, or `nil` for unknown/unloaded state. |
| Block-name searches | `bot.find_blocks(name, radius: ..., center: ..., limit: ...)` searches loaded blocks, nearest first. |
| Direct world and client access | `bot.world` and `bot.client` expose live core objects. |
| Attack-by-entity and target overrides | No direct helper; the existing attack DSL uses aim and vanilla reach/occlusion. |
| GUI screens and HUD drawing | No headful GUI client API; the spectator bridge supplies a human viewer. |
| Pathfinding libraries | No built-in pathfinder. `move_to` remains straight-line movement. |

A server library may expose less than the core. Supply already known target
positions as configuration when it does, and read its own documentation for
what it allows.

See [universal API and server libraries](universal-api.md) for query semantics.

## JsMacros sources

These are the primary-source paths used for the comparison, pinned to [commit e293c634bb103362ca08ae8765a9f97fd9e55c41](https://github.com/grepsedawk/JsMacros/tree/e293c634bb103362ca08ae8765a9f97fd9e55c41):

- [`Player` library](https://github.com/grepsedawk/JsMacros/blob/e293c634bb103362ca08ae8765a9f97fd9e55c41/src/client/java/xyz/wagyourtail/jsmacros/client/api/library/impl/FPlayer.java)
- [`Client` library and tick waits](https://github.com/grepsedawk/JsMacros/blob/e293c634bb103362ca08ae8765a9f97fd9e55c41/src/client/java/xyz/wagyourtail/jsmacros/client/api/library/impl/FClient.java)
- [`Chat` library](https://github.com/grepsedawk/JsMacros/blob/e293c634bb103362ca08ae8765a9f97fd9e55c41/src/client/java/xyz/wagyourtail/jsmacros/client/api/library/impl/FChat.java)
- [key-binding library](https://github.com/grepsedawk/JsMacros/blob/e293c634bb103362ca08ae8765a9f97fd9e55c41/src/client/java/xyz/wagyourtail/jsmacros/client/api/library/impl/FKeyBind.java)
- [player look and interaction helper](https://github.com/grepsedawk/JsMacros/blob/e293c634bb103362ca08ae8765a9f97fd9e55c41/src/client/java/xyz/wagyourtail/jsmacros/client/api/helper/world/entity/ClientPlayerEntityHelper.java)
- [interaction-manager helper](https://github.com/grepsedawk/JsMacros/blob/e293c634bb103362ca08ae8765a9f97fd9e55c41/src/client/java/xyz/wagyourtail/jsmacros/client/api/helper/InteractionManagerHelper.java)
- [inventory class](https://github.com/grepsedawk/JsMacros/blob/e293c634bb103362ca08ae8765a9f97fd9e55c41/src/client/java/xyz/wagyourtail/jsmacros/client/api/classes/inventory/Inventory.java)
- [world library, including block-search APIs](https://github.com/grepsedawk/JsMacros/blob/e293c634bb103362ca08ae8765a9f97fd9e55c41/src/client/java/xyz/wagyourtail/jsmacros/client/api/library/impl/FWorld.java)
