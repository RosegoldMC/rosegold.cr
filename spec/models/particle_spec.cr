require "../support/protocol_selection"

Spectator.describe Rosegold::Particle do
  around_each do |example|
    SpecSupport::ProtocolSelection.with_protocol { example.run }
  end

  private def write_particle(io, particle, source = nil) : Nil
    io.write particle.id

    case particle.codec
    when "simple"
    when "block_state", "shriek"
      io.write 1_u32
    when "color", "geyser"
      io.write_full 0x11223344_u32
    when "sculk_charge", "power", "bubble_column_up", "water_current_down"
      io.write_full 1.5_f32
    when "dust", "spell", "geyser_base"
      io.write_full 0x11223344_u32
      io.write_full 1.5_f32
    when "dust_color_transition"
      io.write_full 0x11223344_u32
      io.write_full 0x55667788_u32
      io.write_full 1.5_f32
    when "trail"
      3.times { io.write_full 1.5_f64 }
      io.write_full 0x11223344_u32
      io.write 20_u32
    when "vibration"
      source ||= Rosegold::Particle.registry.position_sources.first
      io.write source.id
      case source.codec
      when "block_pos"
        io.write Rosegold::Vec3i.new(1, 64, -2)
      when "entity_id_offset"
        io.write 42_u32
        io.write_full 1.5_f32
      else
        raise "No particle fixture for position source #{source.codec}"
      end
      io.write 20_u32
    when "item_stack"
      if Rosegold::Client.protocol_version >= 775_u32
        io.write 1_u32
        io.write 2_u32
      else
        io.write 2_u32
        io.write 1_u32
      end
      io.write 1_u32
      io.write 1_u32
      io.write(Rosegold::DataComponentTypes.id_for("unbreakable", Rosegold::Client.protocol_version) || raise "Missing unbreakable")
      io.write(Rosegold::DataComponentTypes.id_for("custom_data", Rosegold::Client.protocol_version) || raise "Missing custom_data")
    else
      raise "No particle fixture for #{particle.codec}"
    end
  end

  private def expect_particle_capture(expected : Bytes, context : String) : Nil
    reader = Minecraft::IO::Memory.new
    reader.write expected
    reader.write_byte 0xA5_u8
    reader.pos = 0

    expect(Rosegold::Particle.read(reader)).to eq(expected), context
    expect(reader.pos).to eq(expected.size), context
    expect(reader.read_byte).to eq(0xA5_u8), context
  end

  sample(Rosegold::Client::SUPPORTED_PROTOCOLS) do |protocol|
    it "captures every generated particle ID and list entry for protocol #{protocol}" do
      Rosegold::Client.protocol_version = protocol
      registry = Rosegold::Particle.registry
      expect(registry.schema).to eq(1_u32)
      expect(registry.particles).not_to be_empty
      list = Minecraft::IO::Memory.new
      list.write registry.particles.size.to_u32

      registry.particles.each_with_index do |particle, index|
        context = "protocol=#{protocol} particle=#{particle.name} id=#{particle.id} codec=#{particle.codec}"
        expect(particle.id).to eq(index.to_u32), context
        io = Minecraft::IO::Memory.new
        write_particle(io, particle)
        expected = io.to_slice.dup
        expect_particle_capture(expected, context)
        list.write expected
      end

      expected_list = list.to_slice.dup
      list.write_byte 0xA5_u8
      list.pos = 0
      expect(Rosegold::Particle.read_list(list)).to eq(expected_list)
      expect(list.pos).to eq(expected_list.size)
      expect(list.read_byte).to eq(0xA5_u8)

      expect_prerelease_water_particles(registry) if protocol == 1073742175_u32
    end

    it "captures every generated vibration source for protocol #{protocol}" do
      Rosegold::Client.protocol_version = protocol
      registry = Rosegold::Particle.registry
      expect(registry.position_sources).not_to be_empty
      vibration = registry.particles.find { |particle| particle.codec == "vibration" } || raise "Missing vibration particle"

      registry.position_sources.each_with_index do |source, index|
        context = "protocol=#{protocol} vibration source=#{source.name} id=#{source.id} codec=#{source.codec}"
        expect(source.id).to eq(index.to_u32), context
        io = Minecraft::IO::Memory.new
        write_particle(io, vibration, source)
        expect_particle_capture(io.to_slice.dup, context)
      end
    end
  end

  sample(Rosegold::Client::SUPPORTED_PROTOCOLS) do |protocol|
    it "rejects truncated payloads for every non-simple codec family on protocol #{protocol}" do
      Rosegold::Client.protocol_version = protocol

      Rosegold::Particle.registry.particles.group_by(&.codec).each do |codec, particles|
        next if codec == "simple"

        io = Minecraft::IO::Memory.new
        write_particle(io, particles.first)
        payload = io.to_slice

        expect { Rosegold::Particle.read(Minecraft::IO::Memory.new(payload[0, payload.size - 1])) }
          .to raise_error(IO::EOFError), "protocol=#{protocol} codec=#{codec}"
      end
    end
  end

  private def expect_prerelease_water_particles(registry) : Nil
    expect(registry.particles[83].name).to eq("minecraft:current_down")
    expect(registry.particles[83].codec).to eq("water_current_down")
    expect_particle_capture(Bytes[0x53, 0xc0, 0x10, 0x00, 0x00], "current_down -2.25")

    expect(registry.particles[84].name).to eq("minecraft:bubble_column_up")
    expect(registry.particles[84].codec).to eq("bubble_column_up")
    expect_particle_capture(Bytes[0x54, 0x3f, 0xc0, 0x00, 0x00], "bubble_column_up 1.5")
  end

  it "captures a particle list and rejects malformed particle identifiers and lengths" do
    Rosegold::Client.protocol_version = 775_u32
    simple = Rosegold::Particle.registry.particles.find { |particle| particle.codec == "simple" } || raise "Missing simple particle"
    dust = Rosegold::Particle.registry.particles.find { |particle| particle.codec == "dust" } || raise "Missing dust particle"

    list = Minecraft::IO::Memory.new
    list.write 2_u32
    write_particle(list, simple)
    write_particle(list, dust)
    expected = list.to_slice.dup
    expect(Rosegold::Particle.read_list(Minecraft::IO::Memory.new(expected)).hexstring).to eq(expected.hexstring)

    empty = Minecraft::IO::Memory.new
    empty.write 0_u32
    expect(Rosegold::Particle.read_list(Minecraft::IO::Memory.new(empty.to_slice)).hexstring).to eq("00")

    unknown_particle = Minecraft::IO::Memory.new
    unknown_particle.write UInt32::MAX
    expect { Rosegold::Particle.read(Minecraft::IO::Memory.new(unknown_particle.to_slice)) }.to raise_error(/Unknown particle/)

    invalid_length = Minecraft::IO::Memory.new
    invalid_length.write UInt32::MAX
    expect { Rosegold::Particle.read_list(Minecraft::IO::Memory.new(invalid_length.to_slice)) }.to raise_error(/Invalid particle list length/)
  end

  it "rejects an unknown vibration position source and an empty legacy item particle" do
    Rosegold::Client.protocol_version = 772_u32
    vibration = Rosegold::Particle.registry.particles.find { |particle| particle.codec == "vibration" } || raise "Missing vibration particle"
    invalid_source = Minecraft::IO::Memory.new
    invalid_source.write vibration.id
    invalid_source.write UInt32::MAX
    expect { Rosegold::Particle.read(Minecraft::IO::Memory.new(invalid_source.to_slice)) }.to raise_error(/Unknown particle position source/)

    item = Rosegold::Particle.registry.particles.find { |particle| particle.codec == "item_stack" } || raise "Missing item particle"
    empty_item = Minecraft::IO::Memory.new
    empty_item.write item.id
    empty_item.write 0_u32
    expect { Rosegold::Particle.read(Minecraft::IO::Memory.new(empty_item.to_slice)) }.to raise_error(/Empty item particle/)
  end
end
