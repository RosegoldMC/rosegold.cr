require "../packet"

class Rosegold::Clientbound::PlayerInfoRemove < Rosegold::Clientbound::Packet
  include Rosegold::Packets::ProtocolMapping
  packet_ids({
           772_u32 => 0x3E_u32, # MC 1.21.8
           774_u32 => 0x43_u32, # MC 1.21.11
           773_u32 => 0x43_u32, # MC 1.21.9
           775_u32 => 0x45_u32, # MC 26.1
           776_u32 => 0x45_u32, # MC 26.2
           777_u32 => 0x46_u32,
    1073742175_u32 => 0x47_u32,
  })

  property uuids : Array(UUID)

  def initialize(@uuids); end

  def self.read(packet)
    count = packet.read_var_int
    uuids = Array(UUID).new(count.to_i32) { packet.read_uuid }
    self.new(uuids)
  end

  def write : Bytes
    Minecraft::IO::Memory.new.tap do |buffer|
      buffer.write self.class.packet_id_for_protocol(Client.protocol_version)
      buffer.write uuids.size
      uuids.each { |uuid| buffer.write uuid }
    end.to_slice
  end

  def callback(client)
    Log.debug { "Removing #{uuids.size} players from player list" }
    uuids.each do |uuid|
      if removed_player = client.player_list.delete(uuid)
        Log.debug { "  Removed player: #{removed_player.name} (#{uuid})" }
        client.emit_event Rosegold::Event::PlayerLeft.new(removed_player)
      end
    end
  end
end
