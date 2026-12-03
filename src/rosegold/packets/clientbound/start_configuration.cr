require "../packet"

class Rosegold::Clientbound::StartConfiguration < Rosegold::Clientbound::Packet
  include Rosegold::Packets::ProtocolMapping

  packet_ids({
           772_u32 => 0x6F_u32, # MC 1.21.8
           774_u32 => 0x74_u32, # MC 1.21.11
           773_u32 => 0x74_u32, # MC 1.21.9
           775_u32 => 0x76_u32, # MC 26.1
           776_u32 => 0x76_u32, # MC 26.2
           777_u32 => 0x78_u32,
    1073742175_u32 => 0x79_u32,
  })

  class_getter state = ProtocolState::PLAY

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
    # Must ack while still in PLAY: send_packet! drops PLAY-state packets once the
    # state leaves PLAY, so flipping to CONFIGURATION first would swallow this ack
    # and stall the server switch.
    client.send_packet! Rosegold::Serverbound::AcknowledgeConfiguration.new
    Log.info { "Sent AcknowledgeConfiguration packet" }

    # Pause physics to prevent falling during transfer
    client.physics.pause
    Log.info { "Paused physics during configuration transition" }

    client.set_protocol_state(ProtocolState::CONFIGURATION)
    Log.info { "Start configuration received, transitioning to CONFIGURATION state" }
  end
end
