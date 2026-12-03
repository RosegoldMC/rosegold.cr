require "../packet"

class Rosegold::Clientbound::HeldItemChange < Rosegold::Clientbound::Packet
  include Rosegold::Packets::ProtocolMapping
  packet_ids({
           772_u32 => 0x62_u32, # MC 1.21.8
           774_u32 => 0x67_u32, # MC 1.21.11
           773_u32 => 0x67_u32, # MC 1.21.9
           775_u32 => 0x69_u32, # MC 26.1
           776_u32 => 0x69_u32, # MC 26.2
           777_u32 => 0x6B_u32,
    1073742175_u32 => 0x6C_u32,
  })

  property hotbar_nr : UInt32

  # `hotbar_nr` ranges from 0 to 8
  def initialize(@hotbar_nr : UInt32)
    raise ArgumentError.new("Hotbar number must be between 0 and 8") unless (0..8).includes?(@hotbar_nr)
  end

  def self.read(packet)
    self.new(packet.read_var_int)
  end

  def write : Bytes
    Minecraft::IO::Memory.new.tap do |buffer|
      buffer.write self.class.packet_id_for_protocol(Client.protocol_version)
      buffer.write hotbar_nr
    end.to_slice
  end

  def callback(client)
    client.player.hotbar_selection = hotbar_nr
  end
end
