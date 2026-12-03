require "../packet"

class Rosegold::Serverbound::LoginAcknowledged < Rosegold::Serverbound::Packet
  include Rosegold::Packets::ProtocolMapping

  # LoginAcknowledged is only required for protocol 767+ (MC 1.21+)
  packet_ids({
           772_u32 => 0x03_u32, # MC 1.21.8
           774_u32 => 0x03_u32, # MC 1.21.11
           773_u32 => 0x03_u32, # MC 1.21.9
           775_u32 => 0x03_u32, # MC 26.1
           776_u32 => 0x03_u32, # MC 26.2
           777_u32 => 0x03_u32,
    1073742175_u32 => 0x03_u32,
  })

  class_getter state = Rosegold::ProtocolState::LOGIN

  def initialize; end

  def self.read(packet)
    self.new
  end

  def write : Bytes
    Minecraft::IO::Memory.new.tap do |buffer|
      # Use protocol-aware packet ID
      buffer.write self.class.packet_id_for_protocol(Client.protocol_version)
    end.to_slice
  end

  def callback(client)
    # After sending LoginAcknowledged, we're now in CONFIGURATION state
    # Send ClientInformation packet to configure the client
    client.send_packet! Rosegold::Serverbound::ClientInformation.new
    Log.debug { "Sent ClientInformation during configuration phase" }
  end
end
