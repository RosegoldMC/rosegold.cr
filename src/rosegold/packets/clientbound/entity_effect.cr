require "../packet"

class Rosegold::Clientbound::EntityEffect < Rosegold::Clientbound::Packet
  include Rosegold::Packets::ProtocolMapping
  packet_ids({
           772_u32 => 0x7D_u32, # MC 1.21.8
           774_u32 => 0x82_u32, # MC 1.21.11
           773_u32 => 0x82_u32, # MC 1.21.9
           775_u32 => 0x84_u32, # MC 26.1
           776_u32 => 0x84_u32, # MC 26.2
           777_u32 => 0x87_u32,
    1073742175_u32 => 0x88_u32,
  })

  property \
    entity_id : UInt64,
    effect_id : UInt32,
    amplifier : UInt32,
    duration : UInt32,
    flags : UInt8

  def initialize(@entity_id, @effect_id, @amplifier, @duration, @flags); end

  def self.read(packet)
    entity_id = packet.read_var_int.to_u64
    effect_id = packet.read_var_int
    amplifier = packet.read_var_int
    duration = packet.read_var_int
    flags = packet.read_byte

    self.new(entity_id, effect_id, amplifier, duration, flags)
  end

  def write : Bytes
    Minecraft::IO::Memory.new.tap do |buffer|
      buffer.write self.class.packet_id_for_protocol(Client.protocol_version)
      buffer.write entity_id.to_u32
      buffer.write effect_id
      buffer.write amplifier
      buffer.write duration
      buffer.write flags
    end.to_slice
  end

  def callback(client)
    entity = client.dimension.entities[entity_id]?
    effect = Rosegold::EntityEffect.new(effect_id, amplifier, duration, flags)

    if client.player.entity_id == entity_id
      if existing_effect = client.player.effects.find { |active_effect| active_effect.effect == effect.effect }
        existing_effect.amplifier = amplifier
        existing_effect.duration = duration
        existing_effect.flags = flags
        return
      end

      client.player.effects << effect
      return
    end

    if entity.nil?
      Log.warn { "Received entity effect packet for unknown entity ID #{entity_id}" }
      return
    end

    if existing_effect = entity.effects.find { |active_effect| active_effect.effect == effect.effect }
      existing_effect.amplifier = amplifier
      existing_effect.duration = duration
      existing_effect.flags = flags
      return
    end

    entity.effects << effect
  end
end
