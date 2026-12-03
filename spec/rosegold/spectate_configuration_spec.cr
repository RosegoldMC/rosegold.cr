require "../spec_helper"

class SpectateConfigurationClient < Rosegold::Client
  def spawned?
    true
  end
end

class SpectateConfigurationConnection < Rosegold::Spectate::Connection
  property? test_world_ready : Bool = false

  def world_ready?
    client_ready? && test_world_ready?
  end
end

Spectator.describe "Spectate configuration" do
  after_each { Rosegold::Client.reset_protocol_version! }

  def write_spectator_packet(io, packet)
    bytes = packet.write
    io.write bytes.size
    io.write bytes
    io.flush
  end

  def read_spectator_packet(io)
    bytes = Bytes.new(io.read_var_int)
    io.read_fully(bytes)
    Minecraft::IO::Memory.new(bytes)
  end

  def configuration_bot
    bot = SpectateConfigurationClient.new("127.0.0.1", 25565, offline: {uuid: "00000000-0000-0000-0000-000000000000", username: "Bot"})
    bot.post_effects = ["minecraft:blur"]
    bot.registries["minecraft:dimension_type"] = Rosegold::Clientbound::RegistryData.new("minecraft:dimension_type")
    bot
  end

  {% for wait_for_registries in [false, true] %}
    it "does not send player post effects during configuration (wait={{wait_for_registries}})" do
      Rosegold::Client.protocol_version = 777_u32
      bot = configuration_bot
      server = Rosegold::Spectate::Server.new
      server.client = bot unless {{wait_for_registries}}
      tcp = TCPServer.new("127.0.0.1", 0)
      socket = TCPSocket.new("127.0.0.1", tcp.local_address.port)
      socket.read_timeout = 2.seconds
      io = Minecraft::IO::Wrap.new(socket)
      connection = SpectateConfigurationConnection.new(tcp.accept, server)
      spawn { connection.handle_client }

      write_spectator_packet(io, Rosegold::Serverbound::Handshake.new(777_u32, "localhost", tcp.local_address.port.to_u16, 2_u32))
      write_spectator_packet(io, Rosegold::Serverbound::LoginStart.new("Spectator"))
      expect(read_spectator_packet(io).read_var_int).to eq(Rosegold::Clientbound::LoginSuccess[777_u32])
      write_spectator_packet(io, Rosegold::Serverbound::LoginAcknowledged.new)
      expect(read_spectator_packet(io).read_var_int).to eq(Rosegold::Clientbound::KnownPacks[777_u32])
      write_spectator_packet(io, Rosegold::Serverbound::KnownPacks.new([] of NamedTuple(namespace: String, id: String, version: String)))

      if {{wait_for_registries}}
        expect(read_spectator_packet(io).read_var_int).to eq(Rosegold::Clientbound::ConfigurationKeepAlive[777_u32])
        server.client = bot
      end

      packet_ids = [] of UInt32
      loop do
        id = read_spectator_packet(io).read_var_int
        packet_ids << id
        break if id == Rosegold::Clientbound::FinishConfiguration[777_u32]
      end
      expect(packet_ids).not_to contain(Rosegold::Clientbound::ConfigurationPostEffects[777_u32])
      expect(packet_ids).to contain(Rosegold::Clientbound::RegistryData[777_u32])

      write_spectator_packet(io, Rosegold::Serverbound::FinishConfiguration.new)
      expect(read_spectator_packet(io).read_var_int).to eq(Rosegold::Clientbound::Login[777_u32])
    ensure
      connection.try(&.close)
      socket.try(&.close)
      tcp.try(&.close)
    end
  {% end %}

  it "replays cached player post effects after the play login" do
    Rosegold::Client.protocol_version = 777_u32
    server = Rosegold::Spectate::Server.new
    server.client = configuration_bot
    tcp = TCPServer.new("127.0.0.1", 0)
    socket = TCPSocket.new("127.0.0.1", tcp.local_address.port)
    socket.read_timeout = 2.seconds
    io = Minecraft::IO::Wrap.new(socket)
    connection = SpectateConfigurationConnection.new(tcp.accept, server)
    connection.test_world_ready = true
    spawn { connection.handle_client }

    write_spectator_packet(io, Rosegold::Serverbound::Handshake.new(777_u32, "localhost", tcp.local_address.port.to_u16, 2_u32))
    write_spectator_packet(io, Rosegold::Serverbound::LoginStart.new("Spectator"))
    read_spectator_packet(io)
    write_spectator_packet(io, Rosegold::Serverbound::LoginAcknowledged.new)
    read_spectator_packet(io)
    write_spectator_packet(io, Rosegold::Serverbound::KnownPacks.new([] of NamedTuple(namespace: String, id: String, version: String)))
    until read_spectator_packet(io).read_var_int == Rosegold::Clientbound::FinishConfiguration[777_u32]
    end
    write_spectator_packet(io, Rosegold::Serverbound::FinishConfiguration.new)

    expect(read_spectator_packet(io).read_var_int).to eq(Rosegold::Clientbound::Login[777_u32])
    packet = read_spectator_packet(io)
    expect(packet.read_var_int).to eq(Rosegold::Clientbound::PostEffects[777_u32])
    expect(Rosegold::Clientbound::PostEffects.read(packet).post_effects).to eq(["minecraft:blur"])
  ensure
    connection.try(&.close)
    socket.try(&.close)
    tcp.try(&.close)
  end

  it "replays cached player post effects after a deferred configuration" do
    Rosegold::Client.protocol_version = 777_u32
    server = Rosegold::Spectate::Server.new
    tcp = TCPServer.new("127.0.0.1", 0)
    socket = TCPSocket.new("127.0.0.1", tcp.local_address.port)
    socket.read_timeout = 2.seconds
    io = Minecraft::IO::Wrap.new(socket)
    connection = SpectateConfigurationConnection.new(tcp.accept, server)
    connection.test_world_ready = true
    spawn { connection.handle_client }

    write_spectator_packet(io, Rosegold::Serverbound::Handshake.new(777_u32, "localhost", tcp.local_address.port.to_u16, 2_u32))
    write_spectator_packet(io, Rosegold::Serverbound::LoginStart.new("Spectator"))
    read_spectator_packet(io)
    write_spectator_packet(io, Rosegold::Serverbound::LoginAcknowledged.new)
    read_spectator_packet(io)
    write_spectator_packet(io, Rosegold::Serverbound::KnownPacks.new([] of NamedTuple(namespace: String, id: String, version: String)))
    expect(read_spectator_packet(io).read_var_int).to eq(Rosegold::Clientbound::ConfigurationKeepAlive[777_u32])
    server.client = configuration_bot
    until read_spectator_packet(io).read_var_int == Rosegold::Clientbound::FinishConfiguration[777_u32]
    end
    write_spectator_packet(io, Rosegold::Serverbound::FinishConfiguration.new)

    expect(read_spectator_packet(io).read_var_int).to eq(Rosegold::Clientbound::Login[777_u32])
    packet = read_spectator_packet(io)
    expect(packet.read_var_int).to eq(Rosegold::Clientbound::PostEffects[777_u32])
    expect(Rosegold::Clientbound::PostEffects.read(packet).post_effects).to eq(["minecraft:blur"])
  ensure
    connection.try(&.close)
    socket.try(&.close)
    tcp.try(&.close)
  end

  it "replays cached player post effects after leaving the lobby" do
    Rosegold::Client.protocol_version = 777_u32
    server = Rosegold::Spectate::Server.new
    server.client = configuration_bot
    tcp = TCPServer.new("127.0.0.1", 0)
    socket = TCPSocket.new("127.0.0.1", tcp.local_address.port)
    socket.read_timeout = 2.seconds
    io = Minecraft::IO::Wrap.new(socket)
    connection = SpectateConfigurationConnection.new(tcp.accept, server)
    spawn { connection.handle_client }

    write_spectator_packet(io, Rosegold::Serverbound::Handshake.new(777_u32, "localhost", tcp.local_address.port.to_u16, 2_u32))
    write_spectator_packet(io, Rosegold::Serverbound::LoginStart.new("Spectator"))
    read_spectator_packet(io)
    write_spectator_packet(io, Rosegold::Serverbound::LoginAcknowledged.new)
    read_spectator_packet(io)
    write_spectator_packet(io, Rosegold::Serverbound::KnownPacks.new([] of NamedTuple(namespace: String, id: String, version: String)))
    until read_spectator_packet(io).read_var_int == Rosegold::Clientbound::FinishConfiguration[777_u32]
    end
    write_spectator_packet(io, Rosegold::Serverbound::FinishConfiguration.new)
    expect(read_spectator_packet(io).read_var_int).to eq(Rosegold::Clientbound::Login[777_u32])
    connection.test_world_ready = true

    until read_spectator_packet(io).read_var_int == Rosegold::Clientbound::Respawn[777_u32]
    end
    expect(read_spectator_packet(io).read_var_int).to eq(Rosegold::Clientbound::UnloadChunk[777_u32])
    packet = read_spectator_packet(io)
    expect(packet.read_var_int).to eq(Rosegold::Clientbound::PostEffects[777_u32])
    expect(Rosegold::Clientbound::PostEffects.read(packet).post_effects).to eq(["minecraft:blur"])
  ensure
    connection.try(&.close)
    socket.try(&.close)
    tcp.try(&.close)
  end

  {% for change in [:replace, :detach] %}
  {% for cached in [true, false] %}
    it "disconnects when the bot changes before the play login ({{change.id}}, cached={{cached}})" do
      Rosegold::Client.protocol_version = 777_u32
      bot_a = configuration_bot
      bot_b = configuration_bot
      bot_b.post_effects = ["minecraft:creeper"]
      server = Rosegold::Spectate::Server.new
      server.attach_client(bot_a) if {{cached}}
      tcp = TCPServer.new("127.0.0.1", 0)
      socket = TCPSocket.new("127.0.0.1", tcp.local_address.port)
      socket.read_timeout = 2.seconds
      io = Minecraft::IO::Wrap.new(socket)
      connection = SpectateConfigurationConnection.new(tcp.accept, server)
      connection.test_world_ready = true
      server.connections << connection
      spawn { connection.handle_client }

      write_spectator_packet(io, Rosegold::Serverbound::Handshake.new(777_u32, "localhost", tcp.local_address.port.to_u16, 2_u32))
      write_spectator_packet(io, Rosegold::Serverbound::LoginStart.new("Spectator"))
      read_spectator_packet(io)
      write_spectator_packet(io, Rosegold::Serverbound::LoginAcknowledged.new)
      read_spectator_packet(io)
      write_spectator_packet(io, Rosegold::Serverbound::KnownPacks.new([] of NamedTuple(namespace: String, id: String, version: String)))
      unless {{cached}}
        expect(read_spectator_packet(io).read_var_int).to eq(Rosegold::Clientbound::ConfigurationKeepAlive[777_u32])
        server.attach_client(bot_a)
      end
      until read_spectator_packet(io).read_var_int == Rosegold::Clientbound::FinishConfiguration[777_u32]
      end
      {% if change == :replace %}
        server.attach_client(bot_b)
      {% else %}
        server.detach_client
      {% end %}
      write_spectator_packet(io, Rosegold::Serverbound::FinishConfiguration.new)

      expect { read_spectator_packet(io) }.to raise_error(IO::EOFError)
      expect(connection.connected?).to be_false
    ensure
      server.try(&.stop)
      socket.try(&.close)
      tcp.try(&.close)
    end
  {% end %}
  {% end %}
end
