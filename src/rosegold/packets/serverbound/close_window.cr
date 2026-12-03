require "../packet"

class Rosegold::Serverbound::CloseWindow < Rosegold::Serverbound::Packet
  include Rosegold::Packets::ProtocolMapping
  packet_ids({
           772_u32 => 0x12_u32, # MC 1.21.8
           774_u32 => 0x12_u32, # MC 1.21.11
           773_u32 => 0x12_u32, # MC 1.21.9
           775_u32 => 0x13_u32, # MC 26.1
           776_u32 => 0x13_u32, # MC 26.2
           777_u32 => 0x13_u32,
    1073742175_u32 => 0x13_u32,
  })

  property window_id : UInt16

  def initialize(@window_id : UInt16); end

  def write : Bytes
    Minecraft::IO::Memory.new.tap do |buffer|
      buffer.write self.class.packet_id_for_protocol(Client.protocol_version)
      buffer.write window_id
    end.to_slice
  end
end
