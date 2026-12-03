require "../../support/protocol_selection"

module ContainerParserCorpus
  SEED      = 0x418_c0ffee_u64
  CASES     =               24
  MAX_BYTES =              512
  VALUES    = [0_u32, 1_u32, 127_u32, 128_u32, 16383_u32, 16384_u32]

  class Stack
    getter count : UInt32
    getter item_id : UInt32
    getter additions : Array(String)
    getter removals : Array(String)
    getter value : UInt32
    getter color : Int32
    getter nested : Stack?

    def initialize(@count, @item_id, @additions = [] of String, @removals = [] of String,
                   @value = 0_u32, @color = 0x123456, @nested = nil)
    end
  end

  def self.component_id(name : String, protocol : UInt32) : UInt32
    Rosegold::DataComponentTypes.id_for(name, protocol) || raise "Missing #{name} for protocol #{protocol}"
  end

  def self.write_stack(io, stack : Stack, protocol : UInt32) : Nil
    io.write stack.count
    return if stack.count == 0

    io.write stack.item_id
    io.write stack.additions.size.to_u32
    io.write stack.removals.size.to_u32
    stack.additions.each do |name|
      io.write component_id(name, protocol)
      case name
      when "damage", "repair_cost"
        io.write stack.value
      when "dyed_color"
        io.write_full stack.color
      when "bundle_contents"
        io.write 1_u32
        child = stack.nested || raise "Missing corpus bundle contents"
        write_stack(io, child, protocol)
      else
        raise "Missing corpus component body for #{name}"
      end
    end
    stack.removals.each { |name| io.write component_id(name, protocol) }
  end

  def self.stack(random, item_ids, case_index : Int32, position : Int32, nested : Bool) : Stack
    return Stack.new(0_u32, 0_u32) if (case_index + position) % 5 == 0

    count = [1_u32, 2_u32, 64_u32][random.rand(3)]
    item_id = item_ids[random.rand(item_ids.size)]
    value = VALUES[(case_index + position) % VALUES.size]
    color = random.rand(0x1000000)
    if nested
      child = Stack.new(2_u32, item_ids[random.rand(item_ids.size)])
      return Stack.new(count, item_id, ["bundle_contents", "repair_cost"], ["custom_data"], value, color, child)
    end

    case (case_index + position) % 4
    when 0
      Stack.new(count, item_id)
    when 1
      Stack.new(count, item_id, ["damage"], [] of String, value)
    when 2
      Stack.new(count, item_id, ["dyed_color"], ["repair_cost"], value, color)
    else
      Stack.new(count, item_id, [] of String, ["damage", "dyed_color", "repair_cost"])
    end
  end
end

Spectator.describe "Bounded SetContainerContent parser corpus" do
  around_each do |example|
    SpecSupport::ProtocolSelection.with_protocol { example.run }
  end

  private def expect_stack(actual : Rosegold::Slot, expected : ContainerParserCorpus::Stack, context : String) : Nil
    expect(actual.count).to eq(expected.count), context
    expect(actual.item_id_int).to eq(expected.item_id), context
    expect(actual.components_to_add.keys.sort!).to eq(expected.additions.sort), context
    expect(actual.components_to_remove.to_a.sort).to eq(expected.removals.sort), context
    expected.additions.each do |name|
      component = actual.components_to_add[name]
      case name
      when "damage"
        expect(component.as(Rosegold::DataComponents::Damage).value).to eq(expected.value), context
      when "repair_cost"
        expect(component.as(Rosegold::DataComponents::RepairCost).cost).to eq(expected.value), context
      when "dyed_color"
        expect(component.as(Rosegold::DataComponents::DyedColor).color).to eq(expected.color), context
      when "bundle_contents"
        slots = component.as(Rosegold::DataComponents::SlotList).slots
        expect(slots.size).to eq(1), context
        child = expected.nested || raise "Missing corpus bundle contents"
        expect_stack(slots.first, child, context)
      else
        raise "Missing corpus assertion for #{name}"
      end
    end
  end

  sample(Rosegold::Client::SUPPORTED_PROTOCOLS.flat_map { |protocol| (0...ContainerParserCorpus::CASES).map { |index| {protocol, index} } }) do |entry|
    it "parses seed=#{ContainerParserCorpus::SEED} protocol=#{entry[0]} case=#{entry[1]}" do
      protocol, case_index = entry
      Rosegold::Client.protocol_version = protocol
      random = Random::PCG32.new(ContainerParserCorpus::SEED + case_index.to_u64)
      items = Rosegold::MCData.for(protocol).items
      item_ids = [items.find! { |item| item.id > 0 && item.id < 128 }.id.to_u32,
                  items.find! { |item| item.id >= 128 }.id.to_u32]
      slots = Array(ContainerParserCorpus::Stack).new(case_index % 5) do |position|
        ContainerParserCorpus.stack(random, item_ids, case_index, position, position == 0 && case_index % 3 == 0)
      end
      cursor = ContainerParserCorpus.stack(random, item_ids, case_index, 4, false)
      window_id = ContainerParserCorpus::VALUES[case_index % ContainerParserCorpus::VALUES.size]
      state_id = ContainerParserCorpus::VALUES[(case_index + 1) % ContainerParserCorpus::VALUES.size]
      context = "seed=#{ContainerParserCorpus::SEED} protocol=#{protocol} case=#{case_index}"
      wire = Minecraft::IO::Memory.new
      wire.write window_id
      wire.write state_id
      wire.write slots.size.to_u32
      slots.each { |slot| ContainerParserCorpus.write_stack(wire, slot, protocol) }
      ContainerParserCorpus.write_stack(wire, cursor, protocol)
      expected_bytes = wire.to_slice.dup
      expect(expected_bytes.size).to be <= ContainerParserCorpus::MAX_BYTES
      wire.write_byte 0xA5_u8
      wire.pos = 0

      parsed = Rosegold::Clientbound::SetContainerContent.read(wire)

      expect(parsed.window_id).to eq(window_id), context
      expect(parsed.state_id).to eq(state_id), context
      expect(parsed.slots.size).to eq(slots.size), context
      slots.each_with_index do |slot, index|
        expect(parsed.slots[index].slot_number).to eq(index), context
        expect_stack(parsed.slots[index], slot, "#{context} slot=#{index}")
      end
      expect(parsed.cursor.slot_number).to eq(-1), context
      expect_stack(parsed.cursor, cursor, "#{context} cursor")
      expect(wire.pos).to eq(expected_bytes.size), context
      expect(wire.read_byte).to eq(0xA5_u8), context

      slots.each_with_index do |slot, index|
        slot_wire = Minecraft::IO::Memory.new
        ContainerParserCorpus.write_stack(slot_wire, slot, protocol)
        expected_size = slot_wire.pos
        slot_wire.write_byte 0xA5_u8
        slot_wire.pos = 0
        expect_stack(Rosegold::Slot.read(slot_wire), slot, "#{context} direct-slot=#{index}")
        expect(slot_wire.pos).to eq(expected_size), context
        expect(slot_wire.read_byte).to eq(0xA5_u8), context
      end

      truncated = expected_bytes[0, expected_bytes.size - 1]
      expect { Rosegold::Clientbound::SetContainerContent.read(Minecraft::IO::Memory.new(truncated)) }
        .to raise_error(IO::EOFError), context
    end
  end

  sample(Rosegold::Client::SUPPORTED_PROTOCOLS) do |protocol|
    it "rejects a small slot-count overstatement for protocol #{protocol}" do
      Rosegold::Client.protocol_version = protocol
      # Raising the slot count from 1 to 2 consumes the empty cursor as slot 1.
      expect { Rosegold::Clientbound::SetContainerContent.read(Minecraft::IO::Memory.new("0000020000".hexbytes)) }
        .to raise_error(IO::EOFError)
    end
  end

  it "reads the fixed dyed-color wire anchor from the protocol 772 container fixture" do
    Rosegold::Client.protocol_version = 772_u32
    # The dyed_color fixture in set_container_content_spec.cr contains this component ID/body.
    component_wire = Minecraft::IO::Memory.new("23009d9d97a5".hexbytes)
    component = Rosegold::DataComponent.create_component(component_wire.read_var_int, component_wire).as(Rosegold::DataComponents::DyedColor)
    expect(component.color).to eq(0x009d9d97)
    expect(component_wire.pos).to eq(5)
    expect(component_wire.read_byte).to eq(0xA5_u8)
  end
end
