require "../packet"

class Rosegold::Clientbound::AddEntityMotion < Rosegold::Clientbound::Packet
  include Rosegold::Packets::ProtocolMapping
  packet_ids({778_u32 => 0x02_u32, 779_u32 => 0x02_u32})

  property entity_id : UInt64
  property impulse : Vec3d

  def initialize(@entity_id, @impulse); end

  def self.read(packet)
    entity_id = packet.read_var_int.to_u64
    x, y, z = packet.read_lp_vec3
    new(entity_id, Vec3d.new(x, y, z))
  end

  def write : Bytes
    Minecraft::IO::Memory.new.tap do |buffer|
      buffer.write self.class.packet_id_for_protocol(Client.protocol_version)
      buffer.write entity_id.to_u32
      buffer.write_lp_vec3(impulse.x, impulse.y, impulse.z)
    end.to_slice
  end

  def callback(client)
    if entity_id == client.player.entity_id
      client.physics.add_pending_impulse(impulse)
    elsif entity = client.dimension.entities[entity_id]?
      entity.velocity += impulse
    end
  end
end
