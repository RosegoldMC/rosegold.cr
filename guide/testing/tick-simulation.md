# Fixed-tick simulation specs

`SpecSupport::TickSimulation` runs a client against loaded synthetic chunks without opening a socket. Each `step` calls the production `Client#tick_frame`, including interaction processing before physics, tick events, and `ClientTickEnd`. It does not start a ticker fiber or wait between frames.

Run the focused suite from the repository root:

```sh
crystal spec spec/control/tick_simulation_spec.cr spec/models/sneak_edge_spec.cr spec/control/item_cooldown_spec.cr
```

## Adding a regression

Require `spec/support/tick_simulation`, create a fresh simulation for each example, and select the protocol around the example. `SpecSupport::ProtocolSelection.with_protocol` restores both the previous version and its explicit-selection flag, including when an assertion fails. Protocol selection is class-wide, so simulations for different protocols cannot run concurrently.

The fixture starts in PLAY with physics enabled, full health and food, feet at `(8.5, 1.0, 8.5)`, and 1 empty loaded chunk at chunk coordinates `(0, 0)`. Set the blocks that should support or obstruct the player. The initial on-ground flag is only setup state; later frames run real ground detection.

For example:

```crystal
require "../support/tick_simulation"

Spectator.describe "Walking into a wall" do
  let(simulation) { SpecSupport::TickSimulation.new }

  around_each do |example|
    SpecSupport::ProtocolSelection.with_protocol(Rosegold::Client::LATEST_PROTOCOL) { example.run }
  end

  it "stops against the wall while keeping its feet on the floor" do
    (7..11).each do |x|
      simulation.set_block(Rosegold::Vec3i.new(x, 0, 8), "stone")
    end
    simulation.set_block(Rosegold::Vec3i.new(10, 1, 8), "stone")
    simulation.set_block(Rosegold::Vec3i.new(10, 2, 8), "stone")
    simulation.player.look = Rosegold::Look::EAST
    simulation.movement.keys.press(:forward)

    simulation.step(20)

    expect(simulation.player.feet.x).to be > 9.0
    expect(simulation.player.feet.x).to be <= 9.7
    expect(simulation.player.feet.y).to be_close(1.0, 1.0e-6)
  end
end
```

Keep fixtures away from chunk borders unless the border is what you are testing. Unloaded chunks are solid to physics. Call `load_empty_chunk(x, z)` before using another chunk; it replaces any existing chunk at those chunk coordinates. `set_block(position, name)` resolves the block's first state through the active protocol's `MCData`. It checks that the cell is loaded and in bounds and that the requested state was installed (an all-air section can ignore an air-to-air replacement). For blocks with properties, resolve the required state through `MCData` and write it through `simulation.world`.

Queue nonblocking input through `simulation.input`, like `start_digging`, `stop_digging`, and `tap_using_hand`, or press keys through `simulation.movement.keys`. Then call `step(n)`. Each call accepts 0 through 1,000 frames. A frame uses the client's normal frozen-tick rules if the test changes its ticking state.

Assert on `simulation.player`, authoritative `simulation.world` state, and `simulation.sent_packets`. The packet array preserves the order of direct sends and queued replies, which the harness captures immediately without spawning a fiber. Clear it between phases of a test. Inject server results by invoking the relevant clientbound packet's callback, like so:

```crystal
Rosegold::Clientbound::BlockChange.new(position, simulation.state("air")).callback(simulation)
simulation.step(3)
```

The simulation specs cover a staged dig's release-and-tap ordering and a predicted break that must leave authoritative collision intact until a server update arrives. The sneak-edge specs exercise cardinal and diagonal edge prevention, ordinary walking off an edge, and inward movement using production physics.

## Limits

Use this layer for bounded tick-driven behavior. Blocking operations such as `move`, `wait_tick`, and workflows that wait for server replies cannot complete while the example owns the only stepping fiber. Controls that require a live PLAY session are also unsupported. To set a fixture's facing, assign `simulation.player.look` directly as above. Event handlers run synchronously too, so they must not wait for another tick.

The harness does not advance a fake clock. Wall-clock deadlines, authentication, packet serialization, network delivery, and server acceptance are outside its coverage. Captured packets are outgoing packet objects, and injected callbacks bypass parsing. A fresh simulation has separate input, chunks, pending predictions, and packet capture; reuse within an example only when that retained state is part of the regression.

These specs preserve the production tick order, but they cannot establish vanilla parity. Keep packet specs and the live-server integration matrix for their respective checks.
