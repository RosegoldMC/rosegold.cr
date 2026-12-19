# CLAUDE.md

This file is the canonical AI-facing contributor guide for this repository. Keep
task-local instructions short and point here instead of maintaining duplicate
instruction bodies.

## Common Development Commands

### Build & Run
```bash
crystal build src/rosegold.cr            # all versions + auto-detection (default)
```

By default all supported MC versions are compiled in and the protocol is auto-detected
via STATUS ping. To shrink the binary to a single version, require an exact-version
entrypoint (no flags, lives in the bot's own source); this skips auto-detection:
```crystal
require "rosegold/26.2"   # only 26.2 (proto 776) compiled in; smaller binary
```
Both paths share one source of truth: `Rosegold::ENABLED_PROTOCOLS` in
`src/rosegold/versions.cr`.

Per-version game data comes from the [minecraft-data shard](https://github.com/rosegoldmc/minecraft-data.cr)
(`lib/minecraft-data/data/<version>/`), embedded at compile time via `Minecraft::Data.load`/
`.read_asset`. The data, its schema models, and the jar-based generator live in that repo.

### Testing
```bash
# Type-check without codegen (fast)
crystal build --no-codegen src/rosegold.cr

# Run all tests
crystal spec

# Run a focused spec file
crystal spec spec/integration/interactions_spec.cr

# Packet diagnostics accept decimal, hexadecimal, or comma-separated IDs.
LOG_LEVEL=trace crystal spec spec/integration/interactions_spec.cr
LOG_PACKET=72,0x73 crystal spec
```

### Code Quality
```bash
crystal tool format
crystal run lib/ameba/src/cli.cr --
```

## Project Structure

```
src/rosegold/
├── client.cr              # Core client: connection, packet dispatch, tick loop
├── bot.cr                 # High-level bot API (movement, combat, inventory, chat)
├── chat_manager.cr        # Chat sending (signed/unsigned messages, commands)
├── spectate_server.cr     # Entry point for spectate server
├── control/
│   ├── physics.cr         # Movement, collision, gravity
│   ├── interactions.cr    # Block breaking, placing, eating, attacks
│   └── inventory.cr       # High-level pick/deposit/withdraw/throw
├── events/                # Event classes (Tick, HealthChanged, Died, etc.)
├── inventory/
│   ├── slot.cr            # Slot and DataComponent classes
│   ├── menu.cr            # Base menu with click/move logic
│   ├── menus/             # PlayerMenu, ChestMenu, CraftingMenu, FurnaceMenu, etc.
│   ├── container_handle.cr # Intent-level container operations
│   ├── recipe.cr          # RecipeRegistry + RecipeDisplayEntry
│   └── ...                # click_operation, slot_offsets, item_constants, etc.
├── packets/
│   ├── clientbound/       # Clientbound packet definitions
│   ├── serverbound/       # Serverbound packet definitions
│   └── protocol_mapping.cr # packet_ids macro for multi-version support
├── spectate/              # SpectateServer modules
│   ├── server.cr          # TCP server, forwarded packet tables
│   ├── connection.cr      # Per-spectator connection, state machine
│   ├── play_session.cr    # Spectating state, world sync setup
│   ├── lobby.cr           # Lobby state (bot not connected yet)
│   ├── packet_relay.cr    # Raw packet forwarding with entity ID remapping
│   └── ...                # handshake, configuration, world_sync, monitoring
├── world/
│   ├── dimension.cr       # Chunk storage, block lookups, entity tracking
│   ├── player.cr          # Position, health, effects, AABB constants
│   ├── chunk.cr           # Column of sections + block entities
│   ├── section.cr         # 16x16x16 paletted block/biome storage
│   ├── entity.cr          # Entity struct with metadata, passengers
│   ├── mcdata.cr          # Facade over the minecraft-data shard (per-protocol data)
│   └── ...                # vec3, aabb, look, player_list, heightmap
└── models/
    ├── event_emitter.cr   # Pub/sub: on/off/once/wait_for/emit_event
    ├── text_component.cr  # Rich text (NBT-based, MC 1.21+)
    └── block.cr           # Block properties, break speed calculation
```

## Architecture Overview

### Layered Design

```
Bot (high-level DSL: move_to, dig, craft, chat)
 └── Client (connection, packets, state, tick loop)
      ├── Physics (movement, collision, gravity)
      ├── Interactions (digging, placing, eating, attacks)
      ├── Inventory (pick, deposit, withdraw)
      ├── Dimension (chunks, entities, block state)
      ├── Player (position, health, effects)
      └── ChatManager (send messages/commands)
```

**Client** manages the TCP connection, reads/dispatches packets, runs the game tick loop (50ms = 20 TPS), and holds all game state.

**Bot** is a thin wrapper that subscribes to Client events, re-emits them, and provides the user-facing API.

### Connection Lifecycle

HANDSHAKING → LOGIN → CONFIGURATION → PLAY (→ re-CONFIGURATION → PLAY)

Protocol version auto-detected via STATUS ping (among the versions compiled in). The
authoritative protocol/version map is `Rosegold::ENABLED_PROTOCOLS` in
`src/rosegold/versions.cr`; update it, the exact-version entrypoints, README,
CI matrix, and slim-build coverage as one change. Prereleases use their exact
version ID, without a speculative release alias. Multi-version builds keep the
latest enabled stable protocol as their default and unsupported-server fallback;
a prerelease-only build uses its selected protocol. Compression is enabled during
LOGIN via SetCompression before 26.4. From 26.4 it stages a threshold;
LoginSuccess or ApplyLoginOptions activates inbound options, acknowledges with
the old outbound framing, then activates outbound options. Encryption uses
X25519 and directional keys from 26.4; earlier protocols retain RSA. `Client.protocol_version` is class-wide state, so one
process cannot safely connect to different protocol versions concurrently.

`Bot.run` owns a reconnecting session loop, yielding a fresh Bot/Client after
each successful join. Normal block completion while connected and explicit
`Bot#disconnect` stop it; network failures and remote disconnects retry with
backoff. Reconnect policy is server-independent and honors typed authentication
failures and `Retry-After`. A TCP probe checks the server before authentication;
Minecraft authentication is cached in memory until its expiry margin. Temporary
Microsoft refresh failures must never fall through to interactive login.

### Packet System

Concrete packets extend `Rosegold::Event`, so they flow through the event system.
Every concrete packet must use `packet_ids(...)`; the macro retains mappings only
for enabled protocols and registration rejects packet classes without it. A
packet supplies `self.read(io)`, `write : Bytes`, and a clientbound callback when
its direction and behavior require them. The base class supplies defaults where
appropriate.

Unknown clientbound packets and clientbound parse failures are logged and become
`RawPacket`. This compatibility fallback does not prove a protocol update is
complete.

### Event System

Events are simple data classes extending `abstract class Rosegold::Event`. Both `Client` and `Bot` extend `EventEmitter`.

**Creating events:** Add a file in `src/rosegold/events/` (auto-required via `require "./events/*"` in client.cr).

**Emitting:** Call `client.emit_event Event::Foo.new(args)` in packet callbacks or control code.

**Forwarding to Bot:** Add `subscribe Event::Foo` in `Bot#initialize` so users can listen via `bot.on`.

**Subscribing:** `bot.on(Event::Foo) { |e| ... }` returns a UUID for later removal with `off`.

Bot forwards chat packets plus Tick, HealthChanged, ExperienceChanged, Died,
PlayerJoined, PlayerLeft, SetContainerContent, SetSlot, and ContainerOpened.
Check `Bot#initialize` rather than copying this list into another guide.

### Physics Engine

Vanilla-faithful physics in `control/physics.cr`. Each tick: convert movement goals → compute input vector → apply collision (Minkowski sum + raytrace) → apply gravity/drag → sync with server.

Key constants: `GRAVITY=0.08`, `JUMP_FORCE=0.42`, `BASE_MOVEMENT_SPEED=0.1`, `SPRINT_MULTIPLIER=1.3`, `SNEAK_MULTIPLIER=0.3`, `MAX_UP_STEP=0.6`.

Epsilon tolerances for cross-platform float consistency: `EPSILON_COLLISION=1e-7`, `EPSILON_MOVEMENT=1e-6`, `EPSILON_STUCK=0.001`, `EPSILON_HORIZONTAL=0.003`.

Status effects applied: Speed (+20%/level), Slowness (-15%/level), Jump Boost (+0.1/level), Slow Falling, Levitation. Block slipperiness: ice=0.98, blue_ice=0.989, slime=0.8, default=0.6.

### Inventory System

Layered: **Slot** (item + DataComponents) → **Menu** (window with click logic) → **Inventory/ContainerHandle** (high-level API).

Menu types include PlayerMenu (46 slots), ChestMenu, CraftingMenu, FurnaceMenu,
AnvilMenu, BrewingStandMenu, EnchantmentMenu, HopperMenu, MerchantMenu, and
GenericMenu. `MenuFactory` selects and synchronizes the active menu.

Keep Bot methods thin: inventory workflows belong in `inventory/`, while
`Interactions` owns low-level world-use mechanics. `EnchantmentWorkflow` owns
the item-level table workflow; `Enchanting` confirms a loaded menu's selection.
Client owns the workflow so a cancelled opening remains tracked until its late
response, use acknowledgement, or disconnect, even after the Bot call returns.
The public Bot workflow requires an already known, in-reach table under the
crosshair; it must not discover tables, predict enchantment seeds, or choose
offers by policy. Offer clues are server display data, not a complete result
prediction. Keep the whole workflow bounded and return the server-synchronized
result rather than a local click assumption.

Crafting supports: recipe lookup, can_craft? check, auto-craft by name, craft_all, manual grid patterns.

### Interactions

On 26.4 and 26.4.1, entity-use fallback recognizes vanilla spectator use, item cooldowns,
sneaking at a plain minecart, and passing player interactions with an empty hand
or an unmodified apple. Other entity-use results stay unknown until verified.
These rules apply exactly to 26.4 and 26.4.1; a later protocol stays unknown until its
client source is reviewed.

Block breaking follows vanilla's held-attack cadence. A press starts the target;
each held tick adds `Block#break_damage` to `block_damage_progress`, sending FINISH
at full progress. A block whose first-tick damage is already full (including
zero hardness) is START-only: no FINISH or CANCEL. After a FINISH, and between
creative breaks, a held attack waits five eligible ticks before the next START;
on 26.3 a creative entity attack sets the same delay.
A fresh creative press whose target is not already predicted to be air spends
the first of those ticks at once, with no duplicate creative START. After a fresh
survival instant hit, a second same-tick START follows as in vanilla when the
cached cell is still non-air (water left by seagrass, or a refused break); that
new staged attempt can ABORT if the crosshair advances. A dry instant break that
becomes air skips the continuation. A survival miss waits ten ticks. Creative
cadence and creative tool limits follow the synchronized instabuild ability; a
game mode change resets it, and PlayerAbilities can override it.

Attack presses run before use presses, and a held attack continues after use
each tick. A tap (`use_hand`; omitted or `nil` hand means automatic) is processed on the next tick,
coalesces with other taps, and has no hold-repeat cooldown. It is dropped during
an existing active use or a staged survival break. A held use retries each tick
and, once idle, repeats every four ticks. `stop_digging` and `stop_using_hand`
take effect when the tick processes them, so an attack release followed by a use
tap in the same tick still sees the staged break; wait one tick before the tap
(a held use retries by itself). Active sustained use is released in the tick
that processes it, and local input state is predicted only for use items known
to be safe. Server-reported use lasts until the server, an item change, or a
release ends it. Vanilla clients never complete a use locally, so the expiry of an
unconfirmed prediction (a few ticks after its acknowledgement, or one second
without one) is a defensive bound, not vanilla behavior. Only active item use
pauses mining; it drops attack presses until it ends.

Native attack, dig, and use share one recent interaction prediction. Each tick
resolves one crosshair hit (block and entity reach synchronized) and reuses it,
consulting actual block state when the cached hit is used. A small set of basic,
verified placement and toggle results is predicted locally; outcomes only the
server knows stay server-only. This is selective, not a full model of buckets,
placement, shape cascades, inventory, spectator or weapon rules, custom server
rules, or a desktop hand fallback.

Predictions are a short-lived overlay. Public world reads, physics, collision,
spectate relays, and query surfaces see authoritative server state. Server block and chunk packets update that state;
a cumulative acknowledgement ends predictions up to its sequence, and chunk
loads or unloads drop their predictions. Prediction never changes what the
server accepts, and an unconfirmed block may be re-sent.
`Client#reset_mining_session` clears the overlay, pending acknowledgements,
active, held, and queued use, and mining control state (no packets) on Login, Respawn, PLAY
to CONFIGURATION, connect, and disconnect. The sequence counter keeps increasing
across resets so stale acknowledgements cannot match.

Mining reach uses the synchronized block interaction range attribute, falling
back to the mode default. Break speed uses the held item's tool data, synchronized
mining attributes, Efficiency, Haste, Conduit Power, Mining Fatigue, eyes in
water, Aqua Affinity, and being on the ground. Block tags come from the
configuration phase; PLAY tag reloads are not handled, so speed can be stale
after a datapack reload.

Block placement: `place_block_against(block, face)` → raytrace → PlayerBlockPlacement packet.

`pick_block` uses the predicted interaction view and queues a pick only for the
block under the crosshair. The aim overloads send nothing if the turn is refused
or interrupted. `pick_item_from_block(pos)` uses a raw position without a
crosshair check.

Default reach: 4.5 blocks (survival), 5.0 (creative). Default entity reach: 3.0 / 5.0. Synchronized attributes override these defaults. Unified raytrace prevents hitting entities through blocks.

Block targeting uses vanilla per-state outline shapes, separate from movement
collision. Version-matched outline tables (`blockOutlines.json`) and the
extractor (`tools/block-outlines`) live in the
[minecraft-data shard](https://github.com/rosegoldmc/minecraft-data.cr); refresh
them there whenever supported versions change. Runtime applies the outline
tables, parsed as `Minecraft::Data::BlockOutlines`, with their offsets and
held-item alternatives.
Shulker box lid animation and vanilla interaction-shape face overrides are not
modeled.

### SpectateServer

"Headless with headful feel": vanilla clients connect to `127.0.0.1:25566` by
default and see the bot's world. It uses a LOBBY (waiting) to SPECTATING (active)
state machine, raw relay with self-targeted entity-ID remapping, and polling for
world and hotbar changes. The server is unauthenticated: do not bind it to a LAN
or public interface without an authenticated access boundary.

### World State

**Dimension** stores chunks in `Hash(ChunkPos, Chunk)`. Block lookups via `dimension.block_state(x, y, z)`. Entities in `Hash(UInt64, Entity)`.

**Chunks** are columns of 16x16x16 sections using paletted containers (single/encoded/direct modes). Unloaded chunks treated as solid for physics safety.

**MCData** is a facade over the [minecraft-data shard](https://github.com/rosegoldmc/minecraft-data.cr): it embeds each enabled version's data at compile time (`Minecraft::Data.load`), selects by `Client.protocol_version`, and converts collision shapes to `AABBf`. `Rosegold::Block` is the shard's schema block reopened with break-speed/harvest logic.

## Development Guidelines

### Protocol Work
- Start version updates with the [offline version audit](guide/version-updates.md).
- **Never change packet IDs without explicit user approval.**
- **Never guess or casually renumber packet IDs.** Verify every affected state,
  ID, field layout, data component, and entity ID against target-version
  decompiled source and the pinned minecraft-data shard.
- Use `LOG_PACKET=<id>` to debug specific packets. IDs are protocol-specific.
- Failed packet parsing logs hex dump and falls back to RawPacket
- Protocol docs: `./tmp/protocol_docs/` (not committed)

### Adding a New Packet
1. Create file in `packets/clientbound/` or `packets/serverbound/`
2. Include `Rosegold::Packets::ProtocolMapping`
3. Define `packet_ids(...)` for every protocol where the packet exists, using
   target-version source. Do not add a mapping by pattern alone. Only
   handshake and status packets use the scalar `packet_ids(0x00_u32)` form,
   which applies one ID to every enabled protocol.
4. Implement serialization and callbacks required by that packet's direction.
5. Add focused parsing or serialization coverage and run the affected slim build.

### Adding a New Event
1. Create file in `src/rosegold/events/` extending `Rosegold::Event`
2. Emit via `client.emit_event` in the appropriate callback
3. Add `subscribe Event::YourEvent` in `Bot#initialize` if users need it
4. Events are auto-required via glob; no manual require needed

### Testing
- Offline workflows: [tick simulation](guide/testing/tick-simulation.md) and
  [parser corpus](guide/testing/parser-corpus.md).
- **Unit specs** (`spec/models/`, `spec/packets/`): test data classes and packet parsing, no server needed
- **Integration specs** (`spec/integration/`): connect to a real server, use `AdminBot` for test setup
- Test server: `docker compose -f spec/docker-compose.yml up` (itzg/minecraft-server, offline mode, flat world)
- `AdminBot` has op permissions: `admin.fill`, `admin.setblock`, `admin.tp`, `admin.give`, etc.
- Framework: spectator (Crystal BDD)
- CI: `.github/workflows/ci.yml` is the source of truth for Crystal version,
  integration matrix, retries, and slim builds. Read it before changing workflow
  guidance; `windows.yml` is a smaller Windows smoke suite. Ubuntu jobs refresh
  the apt package index before Crystal setup to avoid stale runner-image URLs.

### Code Style
- Write repo scripts and CI helpers in Crystal (`script/*.cr`, run with
  `crystal run script/<name>.cr -- ARGS`), not Python or Ruby. Keep shell and
  PowerShell to short workflow glue. Every CI job already installs Crystal.
- Document every public Bot/DSL method directly above its definition for Crystal docs.
- Keep implementation comments minimal: explain hidden constraints, not obvious code.
- `crystal tool format` before committing
- `property?` for Bool properties (generates `foo?` getter)
- `getter` for read-only event fields, `property` for mutable packet fields
- One event per file in `src/rosegold/events/`

## Public API and documentation maintenance

Preserve Rosegold's direct, expressive Bot DSL. Operations that wait for server
progress cooperate through ticks; event handlers run synchronously in the
emitting fiber, so handlers that wait for ticks or packets must `spawn` their
work. Prefer Bot and control-layer operations for vanilla actions. `Bot#client`
and `Bot#world` expose live state for advanced uses; query helpers return detached
snapshots. See [guide/universal-api.md](guide/universal-api.md). Agent-facing recipes live
in [guide/agents.md](guide/agents.md) and [guide/idioms.md](guide/idioms.md);
update them with the behavior they describe.

The core is server-independent. Server-specific observation restrictions, such
as CivMC's, belong to its library, e.g. [rosegold-civmc](https://github.com/RosegoldMC/civmc.cr), which composes the core
and explicitly delegates reviewed operations. New core methods must never become
automatically available through that facade. Core access does not imply that a
server permits using the information. Keep vanilla physics, reach, collision,
and occlusion intact.

Keep one press and a held use distinct in public guidance. `Bot#use_hand` queues
one use on the next eligible tick. `Bot#start_using_hand` holds use until
`#stop_using_hand`; interaction timing and release packets belong to
`Interactions`. Do not describe a tap as a start followed by an immediate
release, and do not copy timing assumptions from another protocol or server.

Omitted or `nil` `hand` on `Bot#use_hand` and `Bot#start_using_hand` delegates
to automatic fallback: main hand first, then the off hand only when the previous
local result permits it. Unknown or modded results never trigger an unproven
off-hand use. Both hand attempts are part of the same click and logical tick, and the
single held repeat interval applies once per logical use. This claims no broader
vanilla parity. Explicit `:main_hand` or `:off_hand` stays
single. Selected-action workflows (`enchant`, container helpers,
`place_block_against`, `eat!`, crafting tables) pin `:main_hand` through the
public `use_hand`/`start_using_hand`. Bot subclasses and forwarders that
override these must accept `Hand?` with a `nil` default and forward it.

When public behavior, examples, supported versions, or workflows change, update
the relevant README, examples, specs, and this guide in the same change. Keep
version claims derived from `versions.cr` and CI rather than repeating volatile
counts. Do not put credentials, player information, private deployment patterns,
or local operational history in repository documentation or agent prompts.

## Documentation Links
- Protocol docs: https://minecraft.wiki/w/Java_Edition_protocol/Packets
- Data types: https://minecraft.wiki/w/Java_Edition_protocol/Data_types
- Protocol versions: https://minecraft.wiki/w/Minecraft_Wiki:Projects/wiki.vg_merge/Protocol_version_numbers
- Use minecraft.wiki (wiki.vg is merged into it)
