class Rosegold::Clientbound::EntityRotation < Rosegold::Clientbound::Packet
  include Rosegold::Packets::ProtocolMapping
  packet_ids({
           772_u32 => 0x31_u32, # MC 1.21.8
           774_u32 => 0x36_u32, # MC 1.21.11
           773_u32 => 0x36_u32, # MC 1.21.9
           775_u32 => 0x38_u32, # MC 26.1
           776_u32 => 0x38_u32, # MC 26.2
           777_u32 => 0x39_u32,
    1073742175_u32 => 0x3A_u32,
  })

  property \
    entity_id : UInt64,
    yaw : Float32,
    pitch : Float32

  property? \
    on_ground : Bool

  def initialize(@entity_id, @yaw, @pitch, @on_ground)
  end

  def self.read(packet)
    entity_id = packet.read_var_int.to_u64
    if Client.protocol_version >= 777_u32
      on_ground = packet.read_bool
      yaw = packet.read_angle256_deg
      pitch = packet.read_angle256_deg
      return self.new(entity_id, yaw, pitch, on_ground)
    end

    yaw = packet.read_angle256_deg
    pitch = packet.read_angle256_deg
    on_ground = packet.read_bool

    self.new(entity_id, yaw, pitch, on_ground)
  end

  def write : Bytes
    Minecraft::IO::Memory.new.tap do |buffer|
      buffer.write self.class.packet_id_for_protocol(Client.protocol_version)
      buffer.write entity_id.to_u32
      if Client.protocol_version >= 777_u32
        buffer.write on_ground?
        buffer.write_angle256_deg yaw
        buffer.write_angle256_deg pitch
        next
      end
      buffer.write_angle256_deg yaw
      buffer.write_angle256_deg pitch
      buffer.write on_ground?
    end.to_slice
  end

  def callback(client)
    Log.debug { "Received entity rotation packet for entity ID #{entity_id}, yaw #{yaw}, pitch #{pitch}" }
    entity = client.dimension.entities[entity_id]?

    if entity.nil?
      Log.warn { "Received entity rotation packet for unknown entity ID #{entity_id}" }
      return
    end

    entity.yaw = yaw
    entity.pitch = pitch
    entity.on_ground = on_ground?
  end
end
