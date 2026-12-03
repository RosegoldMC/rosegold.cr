require "../packet"

class Rosegold::Clientbound::KnownPacks < Rosegold::Clientbound::Packet
  include Rosegold::Packets::ProtocolMapping

  packet_ids({
           772_u32 => 0x0E_u32, # MC 1.21.8
           774_u32 => 0x0E_u32, # MC 1.21.11
           773_u32 => 0x0E_u32, # MC 1.21.9
           775_u32 => 0x0E_u32, # MC 26.1
           776_u32 => 0x0E_u32, # MC 26.2
           777_u32 => 0x0F_u32,
    1073742175_u32 => 0x0F_u32,
  })

  class_getter state = ProtocolState::CONFIGURATION

  property known_packs : Array(NamedTuple(namespace: String, id: String, version: String))

  def initialize(@known_packs = [] of NamedTuple(namespace: String, id: String, version: String))
  end

  def self.read(packet)
    # Read number of known packs
    pack_count = packet.read_var_int

    # Read each known pack
    known_packs = Array(NamedTuple(namespace: String, id: String, version: String)).new(pack_count) do
      namespace = packet.read_var_string
      id = packet.read_var_string
      version = packet.read_var_string
      {namespace: namespace, id: id, version: version}
    end

    self.new(known_packs)
  end

  def write : Bytes
    Minecraft::IO::Memory.new.tap do |buffer|
      buffer.write self.class.packet_id_for_protocol(Client.protocol_version)
      buffer.write known_packs.size
      known_packs.each do |pack|
        buffer.write pack[:namespace]
        buffer.write pack[:id]
        buffer.write pack[:version]
      end
    end.to_slice
  end

  def callback(client)
    Log.debug { "Received known packs from server: #{known_packs.size} packs" }
    # Store the known packs in the client for later use
    client.known_packs = known_packs.dup
    Log.trace { "Stored #{known_packs.size} known packs in client" }

    # Empty response forces ViaBackwards to send full translated NBT data
    response = Rosegold::Serverbound::KnownPacks.new
    client.send_packet! response
  end
end
