require "../packet"

class Rosegold::Clientbound::ConfigurationCommands < Rosegold::Clientbound::Packet
  include Rosegold::Packets::ProtocolMapping
  packet_ids({778_u32 => 0x15_u32, 779_u32 => 0x15_u32})
  class_getter state = ProtocolState::CONFIGURATION

  getter payload : Bytes

  def initialize(@payload); end

  def self.read(packet)
    new(packet.gets_to_end.to_slice.dup)
  end

  def callback(client)
    client.configuration_commands_payload = payload
  end

  def write : Bytes
    Minecraft::IO::Memory.new.tap do |buffer|
      buffer.write self.class.packet_id_for_protocol(Client.protocol_version)
      buffer.write payload
    end.to_slice
  end
end
