require "../packet"

class Rosegold::Clientbound::FinishConfiguration < Rosegold::Clientbound::Packet
  include Rosegold::Packets::ProtocolMapping

  packet_ids({
           772_u32 => 0x03_u32, # MC 1.21.8
           774_u32 => 0x03_u32, # MC 1.21.11
           773_u32 => 0x03_u32, # MC 1.21.9
           775_u32 => 0x03_u32, # MC 26.1
           776_u32 => 0x03_u32, # MC 26.2
           777_u32 => 0x03_u32,
    1073742175_u32 => 0x03_u32,
  })

  class_getter state = ProtocolState::CONFIGURATION

  def initialize; end

  def self.read(packet)
    self.new
  end

  def write : Bytes
    Minecraft::IO::Memory.new.tap do |buffer|
      buffer.write self.class.packet_id_for_protocol(Client.protocol_version)
    end.to_slice
  end

  def callback(client)
    # When we receive FinishConfiguration from server, we need to acknowledge it
    # by sending our own FinishConfiguration packet, then transition to PLAY state
    client.send_packet! Rosegold::Serverbound::FinishConfiguration.new
    client.set_protocol_state(ProtocolState::PLAY)
    Log.info { "Configuration finished, transitioning to PLAY state" }
  end
end
