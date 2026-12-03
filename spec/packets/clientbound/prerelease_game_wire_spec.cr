require "../../support/protocol_selection"

Spectator.describe "26.4-pre-3 gameplay wire changes" do
  it "decodes PLAY Login without a seed or debug flag and sets the local player ID" do
    SpecSupport::ProtocolSelection.with_protocol(1073742175_u32) do
      payload = ("0000002a0101136d696e6563726166743a6f766572776f726c64140806000100" +
                 "02136d696e6563726166743a6f766572776f726c6401000100073f0100").hexbytes
      io = Minecraft::IO::Memory.new(payload + Bytes[0x7E])
      packet = Rosegold::Clientbound::Login.read(io)
      expect(packet.entity_id).to eq(42)
      expect(packet.dimension_names).to eq(["minecraft:overworld"])
      expect(packet.dimension_type).to eq(2_u32)
      expect(packet.dimension_name).to eq("minecraft:overworld")
      expect(packet.hashed_seed).to eq(0_i64)
      expect(packet.is_debug?).to be_false
      expect(packet.gamemode).to eq(1_u8)
      expect(packet.previous_gamemode).to eq(-1_i8)
      expect(packet.is_flat?).to be_true
      expect(packet.portal_cooldown).to eq(7_u32)
      expect(packet.sea_level).to eq(63_u32)
      expect(packet.online_mode?).to be_true
      expect(packet.enforces_secure_chat?).to be_false
      expect(io.read_byte).to eq(0x7E_u8)
      expect(packet.write).to eq(Bytes[0x33] + payload)

      client = Rosegold::Client.new("localhost")
      packet.callback(client)
      expect(client.player.entity_id).to eq(42_u64)
      expect(client.player.creative_mode?).to be_true
    end
  end

  it "decodes the offset previous mode and trailing data flags in Respawn" do
    SpecSupport::ProtocolSelection.with_protocol(1073742175_u32) do
      payload = ("01146d696e6563726166743a7468655f6e657468657203020001" +
                 "136d696e6563726166743a6f766572776f726c64000000000000000082013f03").hexbytes
      io = Minecraft::IO::Memory.new(payload + Bytes[0x7E])
      packet = Rosegold::Clientbound::Respawn.read(io)
      expect(packet.dimension_name).to eq("minecraft:the_nether")
      expect(packet.gamemode).to eq(3_u8)
      expect(packet.previous_gamemode).to eq(1_i8)
      expect(packet.hashed_seed).to eq(0_i64)
      expect(packet.is_debug?).to be_false
      expect(packet.is_flat?).to be_false
      expect(packet.death_dimension_name).to eq("minecraft:overworld")
      expect(packet.death_location).to eq(Rosegold::Vec3i::ORIGIN)
      expect(packet.portal_cooldown).to eq(130_u32)
      expect(packet.data_kept).to eq(3_u8)
      expect(io.read_byte).to eq(0x7E_u8)
      expect(packet.write).to eq(Bytes[0x55] + payload)
    end
  end

  it "retains the seed, signed previous mode and debug flag on stable Respawn" do
    SpecSupport::ProtocolSelection.with_protocol(777_u32) do
      payload = "01146d696e6563726166743a7468655f6e6574686572000000000000002a03ff010000003f01".hexbytes
      io = Minecraft::IO::Memory.new(payload + Bytes[0x7E])
      packet = Rosegold::Clientbound::Respawn.read(io)
      expect(packet.hashed_seed).to eq(42_i64)
      expect(packet.previous_gamemode).to eq(-1_i8)
      expect(packet.is_debug?).to be_true
      expect(io.read_byte).to eq(0x7E_u8)
      expect(packet.write).to eq(Bytes[0x54] + payload)
    end
  end

  it "opens the jukebox, crafting and enchanting menus at their prerelease registry IDs" do
    SpecSupport::ProtocolSelection.with_protocol(1073742175_u32) do
      client = Rosegold::Client.new("localhost")
      title = Rosegold::Chat.new("Test")
      jukebox = Rosegold::MenuFactory.create(client, 1_u8, title, 8_u32)
      expect(jukebox).to be_a(Rosegold::ChestMenu)
      expect(jukebox.container_size).to eq(27)
      expect(Rosegold::MenuFactory.create(client, 2_u8, title, 13_u32)).to be_a(Rosegold::CraftingMenu)
      expect(Rosegold::MenuFactory.create(client, 3_u8, title, 14_u32)).to be_a(Rosegold::EnchantmentMenu)
    end

    SpecSupport::ProtocolSelection.with_protocol(777_u32) do
      client = Rosegold::Client.new("localhost")
      title = Rosegold::Chat.new("Test")
      expect(Rosegold::MenuFactory.create(client, 1_u8, title, 8_u32)).to be_a(Rosegold::AnvilMenu)
      expect(Rosegold::MenuFactory.create(client, 2_u8, title, 12_u32)).to be_a(Rosegold::CraftingMenu)
      expect(Rosegold::MenuFactory.create(client, 3_u8, title, 13_u32)).to be_a(Rosegold::EnchantmentMenu)
    end
  end

  it "shifts swap hands after cancel use without shifting release use on the prerelease" do
    action = Rosegold::Serverbound::PlayerAction
    {
             772_u32 => {0x28_u32, 5_u32, 6_u32},
             777_u32 => {0x29_u32, 6_u32, 7_u32},
      1073742175_u32 => {0x29_u32, 6_u32, 8_u32},
    }.each do |protocol, (packet_id, release_id, swap_id)|
      SpecSupport::ProtocolSelection.with_protocol(protocol) do
        release = Minecraft::IO::Memory.new(action.new(:finish_using_hand).write)
        swap = Minecraft::IO::Memory.new(action.new(:swap_hands).write)
        expect(release.read_var_int).to eq(packet_id)
        expect(swap.read_var_int).to eq(packet_id)
        expect(release.read_var_int).to eq(release_id)
        expect(swap.read_var_int).to eq(swap_id)
      end
    end
  end

  it "preserves the flag before the relative steps and leaves rotation aligned" do
    SpecSupport::ProtocolSelection.with_protocol(1073742175_u32) do
      payload = "2a0501021000f800000005000008001000".hexbytes
      with_angles = payload + Bytes[0x40, 0x20]
      io = Minecraft::IO::Memory.new(with_angles + Bytes[0x7E])
      packet = Rosegold::Clientbound::EntityPositionAndRotation.read(io)
      delta = packet.position_delta || raise "Missing relative movement"
      expect(delta.start_immediately?).to be_true
      expect(delta.steps.map(&.ticks)).to eq([2_u32, 5_u32])
      expect(delta.steps.first.delta_y).to eq(-2048_i16)
      expect(delta.resolve_position(Rosegold::Vec3d.new(0.0, 0.0, 0.0))).to eq(Rosegold::Vec3d.new(1.0, 0.0, 1.0))
      expect(packet.on_ground?).to be_true
      expect(packet.yaw).to eq(90.0_f32)
      expect(packet.pitch).to eq(45.0_f32)
      expect(io.read_byte).to eq(0x7E_u8)
      expect(packet.write).to eq(Bytes[0x38] + with_angles)

      io = Minecraft::IO::Memory.new(payload + Bytes[0x7E])
      relative = Rosegold::Clientbound::EntityPosition.read(io)
      expect(relative.position_delta.try(&.start_immediately?)).to be_true
      expect(io.read_byte).to eq(0x7E_u8)
      expect(relative.write).to eq(Bytes[0x37] + payload)
    end
  end
end
