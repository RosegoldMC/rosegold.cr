require "../packet"

class Rosegold::Serverbound::LoginStart < Rosegold::Serverbound::Packet
  include Rosegold::Packets::ProtocolMapping

  packet_ids({
           772_u32 => 0x00_u32, # MC 1.21.8
           774_u32 => 0x00_u32, # MC 1.21.11
           773_u32 => 0x00_u32, # MC 1.21.9
           775_u32 => 0x00_u32, # MC 26.1
           776_u32 => 0x00_u32, # MC 26.2
           777_u32 => 0x00_u32,
    1073742175_u32 => 0x00_u32,
  })

  class_getter state = Rosegold::ProtocolState::LOGIN

  property username : String
  property player_uuid : UUID?
  property protocol_version : UInt32

  def initialize(@username : String, @player_uuid : UUID? = nil, @protocol_version : UInt32 = Client.protocol_version); end

  def self.read(packet)
    username = packet.read_var_string
    # For protocol 767+, also read UUID
    player_uuid = packet.read_uuid
    self.new username, player_uuid, Client.protocol_version
  end

  def write : Bytes
    Minecraft::IO::Memory.new.tap do |buffer|
      # Use protocol-aware packet ID
      buffer.write self.class.packet_id_for_protocol(protocol_version)
      buffer.write username

      # For protocol 767+ (MC 1.21), also include UUID
      # Use provided UUID or generate a default one
      uuid = player_uuid || UUID.new("00000000-0000-0000-0000-000000000000")
      buffer.write uuid
    end.to_slice
  end
end
