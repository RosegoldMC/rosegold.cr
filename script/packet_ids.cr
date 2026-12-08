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
    Rosegold::Spectate::Server::UNIMPLEMENTED_FORWARDED.map do |name, ids|
      vanilla = SPECTATE_NAMES[name]? || name
      Mapping.new("spectate/#{name}", "play", "clientbound", ids, "minecraft:#{vanilla}")
    end
  end

  def self.registry_mappings : Array(RegistryMapping)
    Rosegold::DataComponentTypes::PROTOCOL_MAP.map do |protocol, entries|
      namespaced = entries.transform_values { |name| "minecraft:#{name}" }
      RegistryMapping.new(protocol, "minecraft:data_component_type", namespaced)
    end
  end

  private SPECTATE_NAMES = {
    "explosion"                    => "explode",
    "set_title_subtitle"           => "set_subtitle_text",
    "set_cooldown"                 => "cooldown",
    "world_particles"              => "level_particles",
    "scoreboard_objective"         => "set_objective",
    "scoreboard_score"             => "set_score",
    "scoreboard_display_objective" => "set_display_objective",
    "teams"                        => "set_player_team",
    "set_title_time"               => "set_titles_animation",
    "action_bar"                   => "set_action_bar_text",
    "playerlist_header"            => "tab_list",
    "entity_sound_effect"          => "sound_entity",
    "entity_head_rotation"         => "rotate_head",
    "entity_status"                => "entity_event",
    "initialize_world_border"      => "initialize_border",
    "world_border_center"          => "set_border_center",
    "world_border_lerp_size"       => "set_border_lerp_size",
    "world_border_size"            => "set_border_size",
    "world_border_warning_delay"   => "set_border_warning_delay",
    "world_border_warning_reach"   => "set_border_warning_distance",
    "world_event"                  => "level_event",
    "block_action"                 => "block_event",
    "tile_entity_data"             => "block_entity_data",
    "experience"                   => "set_experience",
    "collect"                      => "take_item_entity",
    "attach_entity"                => "set_entity_link",
    "entity_teleport"              => "teleport_entity",
  }
end

exit PacketIds.run(ARGV, PacketIds.mappings + PacketIds.spectate_mappings, Rosegold::Client::SUPPORTED_PROTOCOLS.to_a, registry_mappings: PacketIds.registry_mappings)
