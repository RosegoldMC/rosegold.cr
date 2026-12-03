require "../packet"

class Rosegold::Serverbound::ClientStatus < Rosegold::Serverbound::Packet
  include Rosegold::Packets::ProtocolMapping
  packet_ids({
           772_u32 => 0x0B_u32, # MC 1.21.8
           774_u32 => 0x0B_u32, # MC 1.21.11
           773_u32 => 0x0B_u32, # MC 1.21.9
           775_u32 => 0x0C_u32, # MC 26.1
           776_u32 => 0x0C_u32, # MC 26.2
           777_u32 => 0x0C_u32,
    1073742175_u32 => 0x0C_u32,
  })

  enum Action
    Respawn; RequestStats
  end

  property action : Action

  def initialize(@action : Action = :respawn); end

  def write : Bytes
    Minecraft::IO::Memory.new.tap do |buffer|
      buffer.write self.class.packet_id_for_protocol(Client.protocol_version)
      buffer.write action.value
    end.to_slice
  end
end
