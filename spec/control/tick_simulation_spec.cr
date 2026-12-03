require "../support/tick_simulation"

Spectator.describe "Fixed-tick client simulation" do
  alias Action = Rosegold::Serverbound::PlayerAction::Status

  let(simulation) { SpecSupport::TickSimulation.new }

  around_each do |example|
    SpecSupport::ProtocolSelection.with_protocol(Rosegold::Client::LATEST_PROTOCOL) { example.run }
  end

  def mining_actions
    simulation.sent_packets.select(Rosegold::Serverbound::PlayerAction)
  end

  def use_packets
    simulation.sent_packets.select do |packet|
      packet.is_a?(Rosegold::Serverbound::PlayerBlockPlacement) || packet.is_a?(Rosegold::Serverbound::UseItem)
    end
  end

  it "cancels a staged break before movement, drops a same-frame tap, and accepts a fresh tap next frame" do
    (7..10).each do |block_z|
      simulation.set_block(Rosegold::Vec3i.new(8, 0, block_z), "stone")
    end
    target = Rosegold::Vec3i.new(8, 2, 10)
    simulation.set_block(target, "stone")
    simulation.player.velocity = Rosegold::Vec3d.new(0.0, 0.0, 0.1)
    simulation.input.start_digging
    simulation.step

    expect(mining_actions.map(&.status)).to eq([Action::Start])
    expect(mining_actions.first.location).to eq(target)
    expect(simulation.player.feet.z).to be > 8.5
    simulation.sent_packets.clear

    simulation.input.stop_digging
    simulation.input.tap_using_hand(:main_hand)
    simulation.step

    expect(mining_actions.map(&.status)).to eq([Action::Cancel])
    expect(use_packets).to be_empty
    expect(simulation.input.block_damage_progress).to eq(0_f32)
    frame_actions = simulation.sent_packets.compact_map do |packet|
      case packet
      when Rosegold::Serverbound::PlayerAction   then :cancel
      when Rosegold::Serverbound::PlayerPosition then :move
      when Rosegold::Serverbound::ClientTickEnd  then :end
      end
    end
    expect(frame_actions).to eq([:cancel, :move, :end])

    simulation.sent_packets.clear
    simulation.input.tap_using_hand(:main_hand)
    simulation.step

    expect(mining_actions).to be_empty
    placements = simulation.sent_packets.select(Rosegold::Serverbound::PlayerBlockPlacement)
    expect(placements.map(&.location)).to eq([target])
    expect(placements.first.hand).to eq(Rosegold::Hand::MainHand)
  end

  it "keeps predicted air out of collision until a server block update removes the support" do
    support = Rosegold::Vec3i.new(8, 0, 8)
    stone = simulation.set_block(support, "stone")
    simulation.player.gamemode = 1_i8
    simulation.player.look = Rosegold::Look.new(0_f32, 90_f32)
    simulation.input.start_digging
    simulation.step
    simulation.input.stop_digging

    expect(mining_actions.map(&.status)).to eq([Action::Start])
    expect(mining_actions.first.location).to eq(support)
    expect(simulation.world.interaction_block_state(support)).to eq(simulation.state("air"))
    expect(simulation.world.block_state(support)).to eq(stone)
    expect(simulation.pending_block_operations).not_to be_empty

    simulation.step(4)

    expect(simulation.player.feet.y).to be_close(1.0, 1.0e-6)
    expect(simulation.player.on_ground?).to be_true

    Rosegold::Clientbound::BlockChange.new(support, simulation.state("air")).callback(simulation)
    simulation.step(3)

    expect(simulation.player.feet.y).to be < 1.0
    expect(simulation.player.velocity.y).to be < 0.0
    expect(simulation.player.on_ground?).to be_false
    positions = simulation.sent_packets.select(Rosegold::Serverbound::PlayerPosition)
    expect(positions.last.y).to be < 1.0
    expect(positions.last.on_ground?).to be_false
  end

  it "captures queued replies synchronously when a callback is injected" do
    Rosegold::Clientbound::KeepAlive.new(42_i64).callback(simulation)
    expect(simulation.sent_packets.select(Rosegold::Serverbound::KeepAlive).map(&.keep_alive_id)).to eq([42_i64])

    simulation.step
    expect(simulation.sent_packets.select(Rosegold::Serverbound::KeepAlive).map(&.keep_alive_id)).to eq([42_i64])
  end

  it "rejects a block state the loaded section did not install" do
    cell = Rosegold::Vec3i.new(8, 0, 8)
    expect { simulation.set_block(cell, "cave_air") }.to raise_error(ArgumentError, /Could not set cave_air/)
    expect(simulation.world.block_state(cell)).to eq(simulation.state("air"))
  end

  sample [false, true] do |explicit|
    it "restores the class-wide protocol selection even when an example raises" do
      previous = Rosegold::Client::SUPPORTED_PROTOCOLS.first
      SpecSupport::ProtocolSelection.with_protocol(previous, explicit: explicit) do
        expect do
          SpecSupport::ProtocolSelection.with_protocol do
            Rosegold::Client.protocol_version = Rosegold::Client::LATEST_PROTOCOL
            raise "Interrupted regression"
          end
        end.to raise_error(Exception, "Interrupted regression")

        expect(Rosegold::Client.protocol_version).to eq(previous)
        expect(Rosegold::Client.protocol_version_explicit?).to eq(explicit)
      end
    end
  end

  it "starts a new simulation without another client's input, predictions, or packets" do
    support = Rosegold::Vec3i.new(8, 0, 8)
    simulation.set_block(support, "stone")
    simulation.player.gamemode = 1_i8
    simulation.player.look = Rosegold::Look.new(0_f32, 90_f32)
    simulation.input.start_digging
    simulation.step
    expect(simulation.pending_block_operations).not_to be_empty

    fresh = SpecSupport::TickSimulation.new
    fresh.set_block(support, "stone")
    fresh.step(3)

    expect(fresh.world.interaction_block_state(support)).to eq(fresh.state("stone"))
    expect(fresh.pending_block_operations).to be_empty
    expect(fresh.sent_packets.select(Rosegold::Serverbound::PlayerAction)).to be_empty
    expect(fresh.player.feet).to eq(Rosegold::Vec3d.new(8.5, 1.0, 8.5))
    expect(fresh.sent_packets.select(Rosegold::Serverbound::ClientTickEnd).size).to eq(3)
  end
end
