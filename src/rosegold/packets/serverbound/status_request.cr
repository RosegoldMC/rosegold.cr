require "../packet"

class Rosegold::Serverbound::StatusRequest < Rosegold::Serverbound::Packet
  include Rosegold::Packets::ProtocolMapping

  packet_ids(0x00_u32)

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
