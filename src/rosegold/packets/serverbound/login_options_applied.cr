require "../packet"

class Rosegold::Serverbound::LoginOptionsApplied < Rosegold::Serverbound::Packet
  include Rosegold::Packets::ProtocolMapping
  packet_ids({1073742175_u32 => 0x05_u32})
  class_getter state = ProtocolState::LOGIN

  def self.read(packet)
    new
  end

  def write : Bytes
    Minecraft::IO::Memory.new.tap do |buffer|
      buffer.write self.class.packet_id_for_protocol(Client.protocol_version)
    end.to_slice
  end
end
