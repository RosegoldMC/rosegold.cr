require "../packet"

class Rosegold::Serverbound::StatusRequest < Rosegold::Serverbound::Packet
  include Rosegold::Packets::ProtocolMapping

  packet_ids({
           758_u32 => 0x00_u32, # MC 1.18
           767_u32 => 0x00_u32, # MC 1.21
           771_u32 => 0x00_u32, # MC 1.21.6
           772_u32 => 0x00_u32, # MC 1.21.8
           774_u32 => 0x00_u32, # MC 1.21.11
           773_u32 => 0x00_u32, # MC 1.21.9
           775_u32 => 0x00_u32, # MC 26.1
           776_u32 => 0x00_u32, # MC 26.2
           777_u32 => 0x00_u32,
    1073742175_u32 => 0x00_u32,
  })

  class_getter state = Rosegold::ProtocolState::STATUS

  def self.read(io)
    self.new
  end

  def write : Bytes
    Minecraft::IO::Memory.new.tap do |buffer|
      # Use protocol-aware packet ID (though same for all versions)
      buffer.write self.class.packet_id_for_protocol(Client.protocol_version)
    end.to_slice
  end
end
