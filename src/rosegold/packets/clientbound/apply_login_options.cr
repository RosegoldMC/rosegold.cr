require "../packet"

class Rosegold::Clientbound::ApplyLoginOptions < Rosegold::Clientbound::Packet
  include Rosegold::Packets::ProtocolMapping
  packet_ids({778_u32 => 0x06_u32, 779_u32 => 0x06_u32})
  class_getter state = ProtocolState::LOGIN

  property options : UInt8

  def initialize(@options); end

  def self.read(packet)
    new(packet.read_byte)
  end

  def write : Bytes
    Minecraft::IO::Memory.new.tap do |buffer|
      buffer.write self.class.packet_id_for_protocol(Client.protocol_version)
      buffer.write options
    end.to_slice
  end

  def callback(client)
    client.apply_login_options(options, Serverbound::LoginOptionsApplied.new)
  end
end
