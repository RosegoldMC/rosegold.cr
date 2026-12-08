require "spectator"
require "../../script/packet_ids/cli"

Spectator.describe PacketIds do
  let(before) { File.expand_path("../fixtures/packet_ids/before", __DIR__) }
  let(after) { File.expand_path("../fixtures/packet_ids/after", __DIR__) }
  let(reports) { [PacketIds::Report.new(777_u32, before), PacketIds::Report.new(778_u32, after)] }
  let(keep) { PacketIds::Mapping.new("Keep", "play", "clientbound", {777_u32 => 0_u32, 778_u32 => 2_u32}) }
  let(output) { IO::Memory.new }
  let(errors) { IO::Memory.new }

  it "proposes IDs by scoped resource name, with removed, new and unmapped lists" do
    removed = PacketIds::Mapping.new("Removed", "play", "clientbound", {777_u32 => 1_u32})
    added = PacketIds::Mapping.new("NewClass", "play", "clientbound", {778_u32 => 1_u32})
    serverbound = PacketIds::Mapping.new("ServerKeep", "play", "serverbound", {777_u32 => 0_u32})
    args = ["--from-protocol", "777", "--from-reports", before, "--to-protocol", "778", "--to-reports", after]

    expect(PacketIds.run(args.dup, [keep, removed, added, serverbound], [777_u32, 778_u32], output, errors)).to eq(0)
    expect(output.to_s).to contain("Keep: 778_u32 => 0x02_u32")
    expect(output.to_s).to contain("ServerKeep: 778_u32 => 0x00_u32")
    expect(output.to_s).to contain("Removed: play/clientbound/minecraft:removed")
    expect(output.to_s).to contain("play/clientbound/minecraft:added")
    expect(output.to_s).not_to contain("play/clientbound/minecraft:implemented")
    expect(output.to_s).to contain("Classes with no 777 mapping:\n  NewClass")
    expect(errors.to_s).to be_empty
  end

  it "checks all supplied protocols and accepts an ID shift for the same resource name" do
    args = ["--check", "777", "--reports", before, "--check", "778", "--reports", after]
    expect(PacketIds.run(args.dup, [keep], [777_u32, 778_u32], output, errors)).to eq(0)
    expect(output.to_s).to contain("Checked 1 mappings for protocol 777.")
    expect(output.to_s).to contain("Checked 1 mappings for protocol 778.")
  end

  it "accepts only the two reviewed login renames across the 778 boundary" do
    from = File.expand_path("../fixtures/packet_ids/rename_before", __DIR__)
    to = File.expand_path("../fixtures/packet_ids/rename_after", __DIR__)
    encryption = PacketIds::Mapping.new("Rosegold::Clientbound::EncryptionRequest", "login", "clientbound", {777_u32 => 1_u32, 778_u32 => 1_u32})
    compression = PacketIds::Mapping.new("Rosegold::Clientbound::SetCompression", "login", "clientbound", {777_u32 => 3_u32, 778_u32 => 3_u32})
    args = ["--check", "777", "--reports", from, "--check", "778", "--reports", to]
    expect(PacketIds.run(args.dup, [encryption, compression], [777_u32, 778_u32], output, errors)).to eq(0)
    expect(output.to_s).to contain("Reviewed rename Rosegold::Clientbound::EncryptionRequest")
    expect(output.to_s).to contain("Reviewed rename Rosegold::Clientbound::SetCompression")

    unlisted = encryption.copy_with(name: "OtherClass")
    expect(PacketIds.run(args.dup, [unlisted], [777_u32, 778_u32], IO::Memory.new, errors)).to eq(1)
    unknown = encryption.copy_with(ids: {777_u32 => 1_u32, 778_u32 => 0_u32})
    expect(PacketIds.run(args.dup, [unknown], [777_u32, 778_u32], IO::Memory.new, errors)).to eq(1)
    reversed = [PacketIds::Report.new(778_u32, from), PacketIds::Report.new(777_u32, to)]
    expect(PacketIds.check([encryption, compression], reversed, IO::Memory.new)).to be_false
  end

  it "rejects a missing mapping when the packet exists in another supplied protocol" do
    [
      keep.copy_with(ids: {777_u32 => 0_u32}),
      keep.copy_with(ids: {778_u32 => 2_u32}),
    ].each do |mapping|
      result = IO::Memory.new
      args = ["--check", "777", "--reports", before, "--check", "778", "--reports", after]
      expect(PacketIds.run(args.dup, [mapping], [777_u32, 778_u32], result, errors)).to eq(1)
      expect(result.to_s).to contain("MISSING Keep:")
      expect(result.to_s).to contain("play/clientbound/minecraft:keep at 0x0")
    end
  end

  it "allows version-only packets absent from the other protocol report" do
    removed = PacketIds::Mapping.new("Removed", "play", "clientbound", {777_u32 => 1_u32})
    added = PacketIds::Mapping.new("Added", "play", "clientbound", {778_u32 => 0_u32})
    args = ["--check", "777", "--reports", before, "--check", "778", "--reports", after]
    expect(PacketIds.run(args.dup, [removed, added], [777_u32, 778_u32], output, errors)).to eq(0)
    expect(output.to_s).to contain("Version-only Removed: 778 has no play/clientbound/minecraft:removed.")
    expect(output.to_s).to contain("Version-only Added: 777 has no play/clientbound/minecraft:added.")
  end

  it "reports classes with no mapping in any supplied protocol as unverified" do
    legacy = keep.copy_with(name: "Legacy", ids: {776_u32 => 0_u32})
    unmapped = keep.copy_with(name: "Unmapped", ids: {} of UInt32 => UInt32)
    args = ["--check", "777", "--reports", before, "--check", "778", "--reports", after]
    expect(PacketIds.run(args.dup, [keep, legacy, unmapped], [777_u32, 778_u32], output, errors)).to eq(0)
    ["Legacy", "Unmapped"].each do |name|
      expect(output.to_s).to contain("Not covered #{name}: no mapping for supplied protocols; resource-name coverage unverified.")
    end
  end

  it "uses reviewed rename boundaries when checking missing mappings" do
    from = File.expand_path("../fixtures/packet_ids/rename_before", __DIR__)
    to = File.expand_path("../fixtures/packet_ids/rename_after", __DIR__)
    args = ["--check", "777", "--reports", from, "--check", "778", "--reports", to]
    encryption = PacketIds::Mapping.new("Rosegold::Clientbound::EncryptionRequest", "login", "clientbound", {777_u32 => 1_u32})
    expect(PacketIds.run(args.dup, [encryption], [777_u32, 778_u32], output, errors)).to eq(1)
    expect(output.to_s).to contain("MISSING Rosegold::Clientbound::EncryptionRequest: 778 has login/clientbound/minecraft:key at 0x01")
    reverse = encryption.copy_with(ids: {778_u32 => 1_u32})
    result = IO::Memory.new
    expect(PacketIds.run(args.dup, [reverse], [777_u32, 778_u32], result, errors)).to eq(1)
    expect(result.to_s).to contain("777 has login/clientbound/minecraft:hello at 0x01")
  end

  it "fails on reused IDs which resolve to different names" do
    wrong = keep.copy_with(ids: {777_u32 => 0_u32, 778_u32 => 0_u32})
    expect(PacketIds.check([wrong], reports, output)).to be_false
    expect(output.to_s).to contain("777=minecraft:keep, 778=minecraft:added")
  end

  it "does not resolve an ID from a different state or direction" do
    wrong = keep.copy_with(state: "login")
    expect(PacketIds.check([wrong], reports, output)).to be_false
    expect(output.to_s).to contain("login/clientbound 0x0 is absent")
    wrong = keep.copy_with(direction: "serverbound")
    expect(PacketIds.check([wrong], reports, output)).to be_false
    expect(output.to_s).to contain("play/serverbound 0x2 is absent")
  end

  it "checks a hand-maintained spectate name even when only one report is supplied" do
    wrong = keep.copy_with(vanilla_name: "minecraft:other")
    expect(PacketIds.check([wrong], [reports.last], output)).to be_false
    expect(output.to_s).to contain("expected minecraft:other, found minecraft:keep")
  end

  it "returns nonzero for a mismatch and rejects incomplete or mixed CLI modes" do
    args = ["--check", "777", "--reports", before, "--check", "778", "--reports", after]
    wrong = keep.copy_with(ids: {777_u32 => 0_u32, 778_u32 => 0_u32})
    expect(PacketIds.run(args.dup, [wrong], [777_u32, 778_u32], output, errors)).to eq(1)
    [
      [] of String,
      ["--check", "777"],
      ["--reports", before],
      ["--check", "999", "--reports", before],
      ["--check", "777", "--reports", before, "--check", "777", "--reports", after],
      ["--check", "777", "--reports", before, "--to-protocol", "778"],
      ["--from-protocol", "-1"],
      ["--unknown"],
    ].each do |invalid|
      expect(PacketIds.run(invalid, [keep], [777_u32, 778_u32], IO::Memory.new, errors)).to eq(1)
    end
    expect(PacketIds.run(["--help"], [keep], [777_u32], IO::Memory.new, errors)).to eq(0)
  end

  it "rejects positional arguments before and after the option terminator" do
    args = ["--check", "777", "--reports", before]
    [["unexpected"], ["--", "unexpected"], ["--", "--check", "778", "--reports", after]].each do |extra|
      result = IO::Memory.new
      diagnostic = IO::Memory.new
      expect(PacketIds.run(args + extra, [keep], [777_u32, 778_u32], result, diagnostic)).to eq(1)
      expect(result.to_s).to be_empty
      expect(diagnostic.to_s).to contain("Unexpected arguments:")
    end
  end

  it "checks exact registry names and IDs for each supplied protocol" do
    tables = [
      PacketIds::RegistryMapping.new(777_u32, "minecraft:data_component_type", {0_u32 => "minecraft:custom_data", 1_u32 => "minecraft:max_stack_size"}),
      PacketIds::RegistryMapping.new(778_u32, "minecraft:data_component_type", {0_u32 => "minecraft:new_component", 1_u32 => "minecraft:custom_data", 2_u32 => "minecraft:max_stack_size"}),
    ]
    args = ["--registries", "--check", "777", "--reports", before, "--check", "778", "--reports", after]
    expect(PacketIds.run(args.dup, [keep], [777_u32, 778_u32], output, errors, tables)).to eq(0)
    expect(output.to_s).to contain("Checked 2 entries for protocol 777 minecraft:data_component_type.")
    expect(output.to_s).to contain("Checked 3 entries for protocol 778 minecraft:data_component_type.")
    expect(output.to_s).to contain("Registry names and IDs match supplied reports.")
    expect(errors.to_s).to be_empty
  end

  it "fails registry checks on missing, extra and swapped entries" do
    [
      {0_u32 => "minecraft:custom_data"},
      {0_u32 => "minecraft:custom_data", 1_u32 => "minecraft:max_stack_size", 2_u32 => "minecraft:extra"},
      {0_u32 => "minecraft:max_stack_size", 1_u32 => "minecraft:custom_data"},
    ].zip(["MISSING", "EXTRA", "MISMATCH"]).each do |entries, diagnostic|
      tables = [PacketIds::RegistryMapping.new(777_u32, "minecraft:data_component_type", entries)]
      result = IO::Memory.new
      args = ["--registries", "--check", "777", "--reports", before]
      expect(PacketIds.run(args.dup, [keep], [777_u32], result, errors, tables)).to eq(1)
      expect(result.to_s).to contain("#{diagnostic} 777 minecraft:data_component_type ID")
    end
  end

  it "rejects registry proposal mode and absent runtime tables or reports" do
    [
      ["--registries"],
      ["--registries", "--from-protocol", "777", "--from-reports", before, "--to-protocol", "778", "--to-reports", after],
      ["--registries", "--check", "777", "--reports", before],
      ["--registries", "--check", "777", "--reports", File.join(before, "missing")],
    ].each do |args|
      expect(PacketIds.run(args.dup, [keep], [777_u32], IO::Memory.new, errors)).to eq(1)
    end
  end

  it "rejects reports with duplicate IDs in the same state and direction" do
    directory = File.expand_path("../fixtures/packet_ids/duplicate", __DIR__)
    expect { PacketIds::Report.new(778_u32, directory) }.to raise_error(PacketIds::InputError, /duplicate ID/)
  end

  it "emits no partial proposal when a later baseline ID is absent" do
    absent = keep.copy_with(name: "LaterMissing", ids: {777_u32 => 99_u32})
    args = ["--from-protocol", "777", "--from-reports", before, "--to-protocol", "778", "--to-reports", after]
    expect(PacketIds.run(args.dup, [keep, absent], [777_u32], output, errors)).to eq(1)
    expect(output.to_s).to be_empty
    expect(errors.to_s).to contain("LaterMissing: 777 ID 0x63 is absent from play/clientbound")
  end

  it "rejects missing reports without proposing partial changes" do
    args = ["--from-protocol", "777", "--from-reports", before, "--to-protocol", "778", "--to-reports", File.join(after, "missing")]
    expect(PacketIds.run(args.dup, [keep], [777_u32], output, errors)).to eq(1)
    expect(output.to_s).to be_empty
    expect(errors.to_s).to contain("Packet IDs failed:")
  end
end
