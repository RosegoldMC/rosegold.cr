require "../src/rosegold"
require "./packet_ids/cli"

module PacketIds
  def self.mappings : Array(Mapping)
    mappings = [] of Mapping
    {% for base in [Rosegold::Clientbound::Packet, Rosegold::Serverbound::Packet] %}
      {% for packet in base.all_subclasses %}
        {% unless packet.abstract? || packet.name.ends_with?("::RawPacket") %}
          state = {{packet}}.state.name.downcase
          state = "handshake" if state == "handshaking"
          mappings << Mapping.new({{packet.name.stringify}}, state, {{base == Rosegold::Clientbound::Packet ? "clientbound" : "serverbound"}}, {{packet}}::PROTOCOL_PACKET_IDS)
        {% end %}
      {% end %}
    {% end %}
    mappings
  end

  def self.spectate_mappings : Array(Mapping)
    ids = Hash(String, Hash(UInt32, UInt32)).new { |hash, name| hash[name] = {} of UInt32 => UInt32 }
    Rosegold::Spectate::Server::UNIMPLEMENTED_FORWARDED.each do |protocol, packets|
      packets.each { |name, id| ids[name][protocol] = id }
    end
    ids.map { |name, by_protocol| Mapping.new("spectate/#{name}", "play", "clientbound", by_protocol, "minecraft:#{name}") }
  end

  def self.registry_mappings : Array(RegistryMapping)
    Rosegold::DataComponentTypes::PROTOCOL_MAP.map do |protocol, entries|
      namespaced = entries.transform_values { |name| "minecraft:#{name}" }
      RegistryMapping.new(protocol, "minecraft:data_component_type", namespaced)
    end
  end
end

exit PacketIds.run(ARGV, PacketIds.mappings + PacketIds.spectate_mappings, Rosegold::Client::SUPPORTED_PROTOCOLS.to_a, registry_mappings: PacketIds.registry_mappings)
