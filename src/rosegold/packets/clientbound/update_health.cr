require "../packet"

class Rosegold::Clientbound::UpdateHealth < Rosegold::Clientbound::Packet
  include Rosegold::Packets::ProtocolMapping

  packet_ids({
           772_u32 => 0x61_u32, # MC 1.21.8
           774_u32 => 0x66_u32, # MC 1.21.11
           773_u32 => 0x66_u32, # MC 1.21.9
           775_u32 => 0x68_u32, # MC 26.1
           776_u32 => 0x68_u32, # MC 26.2
           777_u32 => 0x6A_u32,
    1073742175_u32 => 0x6B_u32,
  })

  property \
    health : Float32,
    food : UInt32,
    saturation : Float32

  def initialize(@health, @food, @saturation); end

  def self.read(packet)
    self.new(
      packet.read_float,
      packet.read_var_int,
      packet.read_float
    )
  end

  def write : Bytes
    Minecraft::IO::Memory.new.tap do |buffer|
      buffer.write self.class.packet_id_for_protocol(Client.protocol_version)
      buffer.write health
      buffer.write food
      buffer.write saturation
    end.to_slice
  end

  def callback(client)
    Log.debug { "health=#{health/2}❤ food=#{food*5}% saturation=#{saturation}" }

    old_health = client.player.health

    client.player.health = health
    client.player.food = food
    client.player.saturation = saturation

    if health != old_health
      client.emit_event Event::HealthChanged.new(old_health, health, food, saturation)
    end

    if health <= 0 && old_health > 0
      client.emit_event Event::Died.new
    end
  end
end
