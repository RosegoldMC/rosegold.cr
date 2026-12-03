require "../packet"

class Rosegold::Serverbound::LoginPluginResponse < Rosegold::Serverbound::Packet
  include Rosegold::Packets::ProtocolMapping
  packet_ids({
           772_u32 => 0x02_u32, # MC 1.21.8
           774_u32 => 0x02_u32, # MC 1.21.11
           773_u32 => 0x02_u32, # MC 1.21.9
           775_u32 => 0x02_u32, # MC 26.1
           776_u32 => 0x02_u32, # MC 26.2
           777_u32 => 0x02_u32,
    1073742175_u32 => 0x02_u32,
  })
  class_getter state = Rosegold::ProtocolState::LOGIN

  property message_id : UInt32

  def initialize(@message_id); end

  def write : Bytes
    Minecraft::IO::Memory.new.tap do |buffer|
      buffer.write self.class.packet_id_for_protocol(Client.protocol_version)
      buffer.write message_id
      buffer.write false
    end.to_slice
  end
end
