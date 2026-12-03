require "../packet"

class Rosegold::Clientbound::SetCompression < Rosegold::Clientbound::Packet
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
  class_getter state = Rosegold::ProtocolState::LOGIN

  property \
    threshold : UInt32

  def initialize(@threshold)
  end

  def self.read(packet)
    self.new(
      packet.read_var_int,
    )
  end

  def callback(client)
    if Client.protocol_version == 1073742175_u32
      client.pending_login_compression = threshold
    else
      client.connection.compression_threshold = threshold
    end
  end
end
