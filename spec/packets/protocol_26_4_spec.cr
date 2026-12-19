require "../spec_helper"

class Protocol264MotionSpecClient < Rosegold::Client
  def initialize
    super("localhost")
    self.current_protocol_state = Rosegold::ProtocolState::PLAY
    player.entity_id = 42_u64
    player.feet = Rosegold::Vec3d.new(8.0, 5.0, 8.0)
    data = Minecraft::IO::Memory.new
    (dimension.world_height >> 4).times { Rosegold::Section.empty.write(data) }
    dimension.load_chunk(Rosegold::Chunk.new(0, 0, Minecraft::IO::Memory.new(data.to_slice), dimension))
    physics.paused = false
  end

  def connected?
    true
  end

  def movement
    physics
  end

  def self.detect_release(version : UInt32 = 778_u32)
    Rosegold::Client.detected_protocol_version = version
  end

  def send_packet!(packet : Rosegold::Serverbound::Packet)
  end

  def queue_packet(packet : Rosegold::Serverbound::Packet)
    send_packet!(packet)
  end
end

private class Protocol264SpectateSpecConnection < Rosegold::Spectate::Connection
  getter sent = [] of Rosegold::Clientbound::Packet

  def start_relay
    self.spectate_state = Rosegold::Spectate::State::SPECTATING
    setup_raw_packet_relay
    setup_configuration_commands_listener
  end

  def join_from_lobby(version : UInt32)
    @handshake_protocol = version
    transition_to_spectating
  end

  def world_ready?
    true
  end

  def send_packet(packet : Rosegold::Clientbound::Packet)
    sent << packet
  end
end

Spectator.describe "Queued player motion" do
  it "resolves a relative correction after queued absolute motion and clears impulses on world reset" do
    client = Protocol264MotionSpecClient.new
    client.movement.pending_velocity = Rosegold::Vec3d.new(0.5, 1.0, 3.0)
    Rosegold::Clientbound::AddEntityMotion.new(42_u64, Rosegold::Vec3d.new(0.25, 0.5, 1.0)).callback(client)
    correction = Rosegold::Clientbound::SynchronizePlayerPosition.new(8.0, 5.0, 8.0, 0.0_f32, 0.0_f32, 0x60, 1_u32, 0.25, 0.5, 2.0)

    correction.callback(client)
    expect(client.player.velocity).to eq(Rosegold::Vec3d.new(1.0, 2.0, 2.0))

    Rosegold::Clientbound::AddEntityMotion.new(42_u64, Rosegold::Vec3d.new(5.0, 0.0, 0.0)).callback(client)
    client.reset_mining_session
    correction.callback(client)
    expect(client.player.velocity.x).to eq(1.25)
  end

  it "rotates a queued X impulse into Z for a west-facing correction without applying it twice" do
    client = Protocol264MotionSpecClient.new
    client.player.look = Rosegold::Look::SOUTH
    Rosegold::Clientbound::AddEntityMotion.new(42_u64, Rosegold::Vec3d.new(1.0, 0.0, 0.0)).callback(client)
    correction = Rosegold::Clientbound::SynchronizePlayerPosition.new(8.0, 5.0, 8.0, 90.0_f32, 0.0_f32, 0x1e0, 1_u32)

    correction.callback(client)
    expect(client.player.look).to eq(Rosegold::Look::WEST)
    expect(client.player.velocity.x).to be_close(0.0, 1e-6)
    expect(client.player.velocity.y).to eq(0.0)
    expect(client.player.velocity.z).to be_close(1.0, 1e-6)

    client.movement.synchronize_velocity { |velocity| velocity }
    expect(client.player.velocity.x).to be_close(0.0, 1e-6)
    expect(client.player.velocity.z).to be_close(1.0, 1e-6)
  end

  it "rotates by clamped pitch before yaw and adds only the selected components" do
    client = Protocol264MotionSpecClient.new
    client.player.look = Rosegold::Look::SOUTH
    client.movement.pending_velocity = Rosegold::Vec3d.new(0.0, 1.0, 0.0)
    correction = Rosegold::Clientbound::SynchronizePlayerPosition.new(8.0, 5.0, 8.0, 90.0_f32, 120.0_f32, 0x160, 1_u32, 0.25, 1.0, 2.5)

    correction.callback(client)
    expect(client.player.look).to eq(Rosegold::Look::WEST.down)
    expect(client.player.velocity.x).to be_close(-0.75, 1e-6)
    expect(client.player.velocity.y).to be_close(1.0, 1e-6)
    expect(client.player.velocity.z).to eq(2.5)
  end
end

Spectator.describe "Minecraft 26.4 game protocol" do
  before_each { Rosegold::Client.protocol_version = 778_u32 }
  after_each { Rosegold::Client.reset_protocol_version! }

  it "dispatches commands and motion in the source-defined states" do
    config = Rosegold::ProtocolState::CONFIGURATION
    play = Rosegold::ProtocolState::PLAY
    expect(config.get_clientbound_packet(0x15_u32, 778_u32)).to eq(Rosegold::Clientbound::ConfigurationCommands)
    expect(play.get_clientbound_packet(0x02_u32, 778_u32)).to eq(Rosegold::Clientbound::AddEntityMotion)
    expect(play.get_clientbound_packet(0x24_u32, 778_u32)).to eq(Rosegold::Clientbound::EntityPositionSync)
    expect(play.get_serverbound_packet(0x42_u32, 778_u32)).to eq(Rosegold::Serverbound::PlayerBlockPlacement)
    expect(config.get_clientbound_packet(0x15_u32, 779_u32)).to eq(Rosegold::Clientbound::ConfigurationCommands)
    expect(play.get_clientbound_packet(0x02_u32, 779_u32)).to eq(Rosegold::Clientbound::AddEntityMotion)
    expect(play.get_clientbound_packet(0x24_u32, 779_u32)).to eq(Rosegold::Clientbound::EntityPositionSync)
    expect(play.get_serverbound_packet(0x42_u32, 779_u32)).to eq(Rosegold::Serverbound::PlayerBlockPlacement)
    expect(play.get_clientbound_packet(0x23_u32, 777_u32)).to eq(Rosegold::Clientbound::EntityPositionSync)
  end

  it "reads position-sync head yaw before the on-ground flag" do
    payload = "2a003ff00000000000004000000000000000400800000000000041200000c12000004234000001".hexbytes
    io = Minecraft::IO::Memory.new(payload + Bytes[0x7E])
    packet = Rosegold::Clientbound::EntityPositionSync.read(io)

    expect(packet.entity_id).to eq(42)
    expect(packet.position_path.try(&.end_position)).to eq(Rosegold::Vec3d.new(1.0, 2.0, 3.0))
    expect(packet.yaw).to eq(10.0_f32)
    expect(packet.pitch).to eq(-10.0_f32)
    expect(packet.head_yaw).to eq(45.0_f32)
    expect(packet.on_ground?).to be_true
    expect(io.read_byte).to eq(0x7E_u8)
    expect(packet.write).to eq(Bytes[0x24] + payload)
  end

  it "preserves the stepped-path start flag before the rotation fields" do
    payload = "2a01013ff000000000000040000000000000004008000000000000040141200000c12000004234000001".hexbytes
    io = Minecraft::IO::Memory.new(payload + Bytes[0x7E])
    packet = Rosegold::Clientbound::EntityPositionSync.read(io)

    path = packet.position_path || raise "Missing position path"
    expect(path.start_immediately?).to be_true
    expect(path.steps.first.tick_offset).to eq(4_u32)
    expect(packet.head_yaw).to eq(45.0_f32)
    expect(io.read_byte).to eq(0x7E_u8)
    expect(packet.write).to eq(Bytes[0x24] + payload)
  end

  it "decodes the additive motion vector and preserves the packet body" do
    payload = "2af1ff7ffeffff".hexbytes
    io = Minecraft::IO::Memory.new(payload + Bytes[0x7E])
    packet = Rosegold::Clientbound::AddEntityMotion.read(io)

    expect(packet.entity_id).to eq(42_u64)
    expect(packet.impulse).to eq(Rosegold::Vec3d.new(1.0, 0.0, 0.0))
    expect(io.read_byte).to eq(0x7E_u8)
    expect(packet.write).to eq(Bytes[0x02] + payload)
  end

  it "preserves transfer query properties in configuration and play" do
    payload = "04686f7374ddc70101046e616d650576616c7565".hexbytes

    {% for type, id in {Rosegold::Clientbound::Transfer => 0x0C_u32, Rosegold::Clientbound::PlayTransfer => 0x85_u32} %}
      io = Minecraft::IO::Memory.new(payload + Bytes[0x7E])
      packet = {{type}}.read(io)
      expect(packet.host).to eq("host")
      expect(packet.port).to eq(25565_u32)
      expect(packet.properties).to eq({"name" => "value"})
      expect(io.read_byte).to eq(0x7E_u8)

      written = packet.write
      header = Minecraft::IO::Memory.new(written)
      expect(header.read_var_int).to eq({{id}})
      expect(written[header.pos..]).to eq(payload)
    {% end %}
  end

  it "applies the last absolute velocity followed by each later impulse" do
    client = Protocol264MotionSpecClient.new
    packet = Rosegold::Clientbound::AddEntityMotion
    packet.new(42_u64, Rosegold::Vec3d.new(-4.0, 0.0, 0.0)).callback(client)
    client.movement.pending_velocity = Rosegold::Vec3d.new(0.5, 0.0, 0.0)
    packet.new(42_u64, Rosegold::Vec3d.new(0.25, 0.0, 0.25)).callback(client)
    packet.new(42_u64, Rosegold::Vec3d.new(0.25, 0.0, 0.25)).callback(client)

    client.movement.tick

    expect(client.player.feet.x).to be_close(9.0, 0.0001)
    expect(client.player.feet.z).to be_close(8.5, 0.0001)
  end

  it "reads the two float particle payloads without consuming the next field" do
    [83_u8, 84_u8].each do |id|
      bytes = Bytes[id, 0x3F, 0x00, 0x00, 0x00]
      io = Minecraft::IO::Memory.new(bytes + Bytes[0x7E])
      expect(Rosegold::Particle.read(io)).to eq(bytes)
      expect(io.read_byte).to eq(0x7E_u8)
    end
  end

  it "preserves the dispense-behavior holder and a shifted sibling component" do
    payload = "010102002d0800116d696e6563726166743a64656661756c7479".hexbytes
    io = Minecraft::IO::Memory.new(payload + Bytes[0x7E])
    slot = Rosegold::Slot.read(io)

    expect(slot.components_to_add.keys).to eq(["dispense_behavior", "waxed"])
    expect(io.read_byte).to eq(0x7E_u8)
    output = Minecraft::IO::Memory.new
    slot.write(output)
    expect(output.to_slice).to eq(payload)
  end

  it "relays the shifted game packets, not the configuration Commands ID" do
    forwarded = Rosegold::Spectate::Server.forwarded_packets(778_u32)
    expect(Rosegold::Spectate::Server.forwarded_packets(779_u32)).to eq(forwarded)
    expect(forwarded[0x02_u32]).to eq("AddEntityMotion")
    expect(forwarded[0x11_u32]).to eq("commands")
    expect(forwarded[0x66_u32]).to eq("set_entity_data")
    expect(forwarded[0x87_u32]).to eq("update_attributes")
    expect(forwarded[0x15_u32]?).not_to eq("commands")
  end

  it "filters CONFIGURATION packets out of PLAY relays and sends command updates separately" do
    bot = Protocol264MotionSpecClient.new
    server = Rosegold::Spectate::Server.new
    server.attach_client(bot)
    tcp = TCPServer.new("127.0.0.1", 0)
    socket = TCPSocket.new("127.0.0.1", tcp.local_address.port)
    connection = Protocol264SpectateSpecConnection.new(tcp.accept, server)
    connection.start_relay

    update = Bytes[0x15, 0x01, 0x00, 0x00]
    bot.current_protocol_state = Rosegold::ProtocolState::CONFIGURATION
    bot.emit_event(Rosegold::Event::RawPacket.new(update))
    expect(connection.sent).to be_empty
    bot.emit_event(Rosegold::Clientbound::ConfigurationCommands.new(update[1..]))
    expect(connection.sent.map(&.write)).to eq([Bytes[0x11] + update[1..]])

    bot.current_protocol_state = Rosegold::ProtocolState::PLAY
    bot.emit_event(Rosegold::Event::RawPacket.new(update))
    expect(connection.sent.last.write).to eq(update)
  ensure
    connection.try(&.close)
    socket.try(&.close)
    tcp.try(&.close)
    server.try(&.detach_client)
  end

  it "closes a 26.3 lobby connection before sending any 26.4 packet" do
    bot = Protocol264MotionSpecClient.new
    server = Rosegold::Spectate::Server.new
    server.attach_client(bot)
    tcp = TCPServer.new("127.0.0.1", 0)
    socket = TCPSocket.new("127.0.0.1", tcp.local_address.port)
    connection = Protocol264SpectateSpecConnection.new(tcp.accept, server)

    connection.join_from_lobby(777_u32)

    expect(connection.connected?).to be_false
    expect(connection.sent).to be_empty
  ensure
    connection.try(&.close)
    socket.try(&.close)
    tcp.try(&.close)
    server.try(&.detach_client)
  end

  it "does not use the 26.3 command packet ID after negotiating 26.4" do
    Rosegold::Client.reset_protocol_version!
    Protocol264MotionSpecClient.detect_release(777_u32)
    bot = Rosegold::Client.new("localhost")
    server = Rosegold::Spectate::Server.new
    server.attach_client(bot)

    Protocol264MotionSpecClient.detect_release
    bot.current_protocol_state = Rosegold::ProtocolState::PLAY
    suggestions = Bytes[0x10, 0x01]
    bot.emit_event(Rosegold::Event::RawPacket.new(suggestions))
    expect(server.cached_commands_bytes).to be_nil

    commands = Bytes[0x11, 0x01, 0x00, 0x00]
    bot.emit_event(Rosegold::Event::RawPacket.new(commands))
    expect(server.cached_commands_bytes).to eq(commands)
  ensure
    server.try(&.detach_client)
  end

  it "caches the configuration command body independently of raw PLAY commands" do
    bot = Rosegold::Client.new("localhost")
    bot.current_protocol_state = Rosegold::ProtocolState::CONFIGURATION
    server = Rosegold::Spectate::Server.new
    server.attach_client(bot)
    payload = Bytes[0x01, 0x00, 0x00, 0x00]
    packet = Rosegold::Clientbound::ConfigurationCommands.read(Minecraft::IO::Memory.new(payload))
    packet.callback(bot)
    bot.emit_event(Rosegold::Event::RawPacket.new(Bytes[0x11, 0x00]))
    expect(server.cached_commands_bytes).to be_nil
    expect(bot.configuration_commands_payload).to eq(payload)

    bot.current_protocol_state = Rosegold::ProtocolState::PLAY
    raw = Bytes[0x11] + payload
    bot.emit_event(Rosegold::Event::RawPacket.new(raw))
    expect(server.cached_commands_bytes).to eq(raw)
  ensure
    server.try(&.detach_client)
  end
end
