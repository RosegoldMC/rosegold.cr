require "../packet"

class Rosegold::Clientbound::BlockChange < Rosegold::Clientbound::Packet
  include Rosegold::Packets::ProtocolMapping
  packet_ids({
           772_u32 => 0x08_u32, # MC 1.21.8
           774_u32 => 0x08_u32, # MC 1.21.11
           773_u32 => 0x08_u32, # MC 1.21.9
           775_u32 => 0x08_u32, # MC 26.1
           776_u32 => 0x08_u32, # MC 26.2
           777_u32 => 0x08_u32,
    1073742175_u32 => 0x09_u32,
  })

  property \
    location : Vec3i,
    block_state : UInt16

  def initialize(@location, @block_state); end

  def self.read(packet)
    self.new(
      packet.read_bit_location,
      packet.read_var_int.to_u16
    )
  end

  def callback(client)
    client.dimension.set_block_state location, block_state
  end
end
