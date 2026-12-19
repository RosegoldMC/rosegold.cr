require "../../support/protocol_selection"

Spectator.describe "Player spawn wire layouts" do
  # Vanilla CommonPlayerSpawnInfo and GameType codecs: extremeheat/extracted_minecraft_data, client26.2, client26.3, client26.4-rc-2.
  {% for protocol, layout in {
                               775_u32 => {0x31_u8, 0x52_u8, "000000000000002a", "01"},
                               776_u32 => {0x31_u8, 0x52_u8, "000000000000002a", "01"},
                               777_u32 => {0x32_u8, 0x54_u8, "000000000000002a", "01"},
                               778_u32 => {0x33_u8, 0x55_u8, "", ""},
                               779_u32 => {0x33_u8, 0x55_u8, "", ""},
                             } %}
    {% for previous_mode, encoding in {-1_i8 => {"ff", "00"}, 0_i8 => {"00", "01"}, 1_i8 => {"01", "02"}, 2_i8 => {"02", "03"}, 3_i8 => {"03", "04"}} %}
      {% for has_death_location in [false, true] %}
        it "reads and writes vanilla spawn fields on {{protocol}}, previous mode {{previous_mode}}, death location {{has_death_location}}" do
          protocol = {{protocol}}
          login_id, respawn_id, seed_hex, debug_hex = {{layout}}
          previous_mode = {{previous_mode}}
          legacy_hex, modern_hex = {{encoding}}
          has_death_location = {{has_death_location}}
          SpecSupport::ProtocolSelection.with_protocol(protocol) do
            previous_hex = protocol >= 777_u32 ? modern_hex : legacy_hex
            death_hex = has_death_location ? "01136d696e6563726166743a6f766572776f726c640000000000000000" : "00"
            spawn_payload = ("02136d696e6563726166743a6f766572776f726c64" + seed_hex + "03" + previous_hex + debug_hex + "01" + death_hex + "82013f").hexbytes
            login_flags = protocol >= 776_u32 ? Bytes[0x01, 0x00] : Bytes[0x00]
            login_payload = "0000002a0101136d696e6563726166743a6f766572776f726c64140806000100".hexbytes + spawn_payload + login_flags
            respawn_payload = spawn_payload + Bytes[0x03]

            login = Rosegold::Clientbound::Login.new(
              42, true, ["minecraft:overworld"], 20_u32, 8_u32, 6_u32, false, true, false,
              2_u32, "minecraft:overworld", 42_i64, 3_u8, previous_mode, true, true,
              has_death_location, has_death_location ? "minecraft:overworld" : nil,
              has_death_location ? Rosegold::Vec3i::ORIGIN : nil, 130_u32, 63_u32, false, true
            )
            respawn = Rosegold::Clientbound::Respawn.new(
              2_u32, "minecraft:overworld", 42_i64, 3_u8, previous_mode, true, true,
              has_death_location, has_death_location ? "minecraft:overworld" : nil,
              has_death_location ? Rosegold::Vec3i::ORIGIN : nil, 130_u32, 63_u32, 3_u8
            )
            expect(login.write).to eq(Bytes[login_id] + login_payload)
            expect(respawn.write).to eq(Bytes[respawn_id] + respawn_payload)

            {% for type in [Rosegold::Clientbound::Login, Rosegold::Clientbound::Respawn] %}
              {% if type == Rosegold::Clientbound::Login %}
                payload = login_payload
              {% else %}
                payload = respawn_payload
              {% end %}
              io = Minecraft::IO::Memory.new(payload + Bytes[0x7E])
              parsed = {{type}}.read(io)
              expect(parsed.dimension_type).to eq(2_u32)
              expect(parsed.dimension_name).to eq("minecraft:overworld")
              expect(parsed.hashed_seed).to eq(protocol >= 778_u32 ? 0_i64 : 42_i64)
              expect(parsed.gamemode).to eq(3_u8)
              expect(parsed.previous_gamemode).to eq(previous_mode)
              expect(parsed.is_debug?).to eq(protocol < 778_u32)
              expect(parsed.is_flat?).to be_true
              expect(parsed.has_death_location?).to eq(has_death_location)
              expect(parsed.death_dimension_name).to eq(has_death_location ? "minecraft:overworld" : nil)
              expect(parsed.death_location).to eq(has_death_location ? Rosegold::Vec3i::ORIGIN : nil)
              expect(parsed.portal_cooldown).to eq(130_u32)
              expect(parsed.sea_level).to eq(63_u32)
              {% if type == Rosegold::Clientbound::Login %}
                expect(parsed.online_mode?).to eq(protocol >= 776_u32)
                expect(parsed.enforces_secure_chat?).to be_false
              {% else %}
                expect(parsed.data_kept).to eq(3_u8)
              {% end %}
              expect(io.read_byte).to eq(0x7E_u8)
            {% end %}
          end
        end
      {% end %}
    {% end %}
  {% end %}
end
