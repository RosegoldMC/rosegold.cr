require "../packet"

class Rosegold::Clientbound::MultiBlockChange < Rosegold::Clientbound::Packet
  include Rosegold::Packets::ProtocolMapping
  packet_ids({
           772_u32 => 0x4d_u32, # MC 1.21.8 (Update Section Blocks)
           774_u32 => 0x52_u32, # MC 1.21.11
           773_u32 => 0x52_u32, # MC 1.21.9
           775_u32 => 0x54_u32, # MC 26.1
           776_u32 => 0x54_u32, # MC 26.2
           777_u32 => 0x56_u32,
    1073742175_u32 => 0x57_u32,
  })

  property \
    section_x : Int32,
    section_y : Int32,
    section_z : Int32,
    block_states : Array(Tuple(Int32, Int32, Int32, UInt16))

  def initialize(@section_x, @section_y, @section_z, @block_states); end

  def self.read(packet)
    section_pos_bits = packet.read_long
    # here ordered LSB to MSB; use arithmetic shift to preserve sign
    section_y = (section_pos_bits << 44 >> 44).to_i32 # 20 bits
    section_z = (section_pos_bits << 22 >> 42).to_i32 # 22 bits
    section_x = (section_pos_bits >> 42).to_i32       # 22 bits

    block_states = Array(Tuple(Int32, Int32, Int32, UInt16)).new packet.read_var_int do
      long = packet.read_var_long

      # Extract relative position within section (0-15)
      rel_y = (long & 0xf).to_i32
      rel_z = ((long >> 4) & 0xf).to_i32
      rel_x = ((long >> 8) & 0xf).to_i32

      # Convert to absolute world coordinates
      x = section_x * 16 + rel_x
      y = section_y * 16 + rel_y
      z = section_z * 16 + rel_z

      block_state = (long >> 12).to_u16
      {x, y, z, block_state}
    end

    self.new(
      section_x,
      section_y,
      section_z,
      block_states
    )
  end

  def callback(client)
    block_states.each do |coord_x, coord_y, coord_z, block_state_value|
      client.dimension.set_block_state coord_x, coord_y, coord_z, block_state_value
    end
  end
end
