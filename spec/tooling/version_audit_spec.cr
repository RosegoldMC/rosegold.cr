require "spectator"
require "file_utils"
require "uuid"
require "../../script/version_audit/cli"

private def audit_edit(directory : String, relative : String, &)
  path = File.join(directory, relative)
  data = JSON.parse(File.read(path))
  yield data
  File.write(path, data.to_json)
end

private def audit_diff(baseline : String, target : String)
  VersionAudit.compare(VersionAudit::Snapshot.new(baseline, "synthetic-before"), VersionAudit::Snapshot.new(target, "synthetic-after"))
end

Spectator.describe VersionAudit do
  let(baseline) { File.expand_path("../fixtures/version_audit/base", __DIR__) }
  let(directory) { File.join(Dir.tempdir, "rosegold-version-audit-#{UUID.random}") }

  before_each { FileUtils.cp_r(baseline, directory) }
  after_each { FileUtils.rm_rf(directory) }

  it "reports unchanged inputs without claiming compatibility" do
    report = audit_diff(baseline, directory)
    expect(report["changes"].as_a).to be_empty
    expect(report["compatibility"].as_s).to eq("unverified")
    expect(report["warnings"].as_a.map(&.as_s).join).to contain("binary layouts are UNVERIFIED")
    expect(report["before"]["files_sha256"].as_h.size).to eq(4)
  end

  it "compares packet names within state and direction instead of matching reused IDs" do
    audit_edit(directory, "packets.json") do |data|
      packets = data["play"]["clientbound"].as_h
      packets["minecraft:synthetic_keep"].as_h["protocol_id"] = VersionAudit.json(2)
      packets.delete("minecraft:synthetic_remove")
      packets["minecraft:synthetic_added"] = VersionAudit.json({"protocol_id" => 1})
    end
    changes = audit_diff(baseline, directory)["changes"].as_a
    expect(changes.map(&.["change"].as_s).sort!).to eq(%w(added changed removed))
    expect(changes.all? { |change| change["key"].as_s.starts_with?("play/clientbound/") }).to be_true
  end

  it "reports registry metadata, ID shifts, additions and removals" do
    audit_edit(directory, "registries.json") do |data|
      registry = data["minecraft:synthetic_registry"]
      registry.as_h["protocol_id"] = VersionAudit.json(4)
      entries = registry.as_h["entries"].as_h
      entries["minecraft:synthetic_keep"].as_h["protocol_id"] = VersionAudit.json(2)
      entries.delete("minecraft:synthetic_remove")
      entries["minecraft:synthetic_added"] = VersionAudit.json({"protocol_id" => 1})
    end
    changes = audit_diff(baseline, directory)["changes"].as_a
    expect(changes.count { |change| change["domain"].as_s == "registries" }).to eq(1)
    expect(changes.count { |change| change["domain"].as_s == "registry_entries" }).to eq(3)
  end

  it "matches block states by properties and reports shifted IDs and default states" do
    audit_edit(directory, "blocks.json") do |data|
      states = data["minecraft:synthetic_block"]["states"].as_a
      states[0].as_h["id"] = VersionAudit.json(10)
      states[0].as_h.delete("default")
      states[1].as_h["id"] = VersionAudit.json(11)
      states[1].as_h["default"] = VersionAudit.json(true)
      states.reverse!
    end
    changes = audit_diff(baseline, directory)["changes"].as_a
    expect(changes.size).to eq(2)
    expect(changes.all? { |change| change["domain"].as_s == "block_states" && change["change"].as_s == "changed" }).to be_true
    expect(changes[0]["before"]["id"].as_i).to eq(0)
    expect(changes[0]["after"]["id"].as_i).to eq(10)
  end

  it "handles propertyless block additions and removals" do
    audit_edit(directory, "registries.json") do |data|
      registry = data["minecraft:block"]
      registry.as_h["entries"] = VersionAudit.json({"minecraft:synthetic_new" => {"protocol_id" => 0}})
      registry.as_h["default"] = VersionAudit.json("minecraft:synthetic_new")
    end
    File.write(File.join(directory, "blocks.json"), {"minecraft:synthetic_new" => {"states" => [{"id" => 0, "default" => true}]}}.to_json)
    changes = audit_diff(baseline, directory)["changes"].as_a
    expect(changes.count { |change| change["domain"].as_s == "blocks" }).to eq(2)
    expect(changes.count { |change| change["domain"].as_s == "block_states" }).to eq(3)
  end

  it "detects nested component values, removal and ordered-array changes" do
    audit_edit(directory, "minecraft/components/item/synthetic_item.json") do |data|
      components = data["components"].as_h
      components["minecraft:synthetic_component"].as_h["speed"] = VersionAudit.json(2)
      components["minecraft:synthetic_component"]["rules"].as_a.reverse!
      components.delete("minecraft:synthetic_other")
    end
    changes = audit_diff(baseline, directory)["changes"].as_a
    expect(changes.size).to eq(1)
    expect(changes[0]["domain"].as_s).to eq("item_defaults")
    expect(changes[0]["after"]["report"]["components"]["minecraft:synthetic_component"]["rules"][0].as_s).to eq("second")
  end

  it "keeps sparse item reports unknown rather than substituting empty defaults" do
    snapshot = VersionAudit::Snapshot.new(baseline, "synthetic")
    record = snapshot.records["item_defaults"]["minecraft:synthetic_unreported"]
    expect(record["status"].as_s).to eq("not_reported")
    expect(record["components"].raw).to be_nil
    File.write(File.join(directory, "minecraft/components/item/synthetic_unreported.json"), {"components" => {"minecraft:synthetic_other" => false}}.to_json)
    changes = audit_diff(baseline, directory)["changes"].as_a
    expect(changes.size).to eq(1)
    expect(changes[0]["before"]["status"].as_s).to eq("not_reported")
    expect(changes[0]["after"]["status"].as_s).to eq("reported")
  end

  it "ignores object ordering but preserves file-byte provenance" do
    Dir.glob(Path[directory].to_posix.join("**/*.json").to_s).each do |path|
      data = JSON.parse(File.read(path))
      File.write(path, JSON::Any.new(data.as_h.to_a.reverse.to_h).to_json)
    end
    report = audit_diff(baseline, directory)
    expect(report["changes"].as_a).to be_empty
    expect(report["before"]["files_sha256"]).not_to eq(report["after"]["files_sha256"])
    expect(report.to_json).to eq(audit_diff(baseline, directory).to_json)
  end

  it "rejects missing required files, empty component trees and malformed JSON" do
    %w(packets.json registries.json blocks.json minecraft/components/item/synthetic_item.json).each do |relative|
      path = File.join(directory, relative)
      original = File.read(path)
      File.delete(path)
      expect { VersionAudit::Snapshot.new(directory, "target") }.to raise_error(VersionAudit::InputError)
      File.write(path, "{")
      expect { VersionAudit::Snapshot.new(directory, "target") }.to raise_error(VersionAudit::InputError)
      File.write(path, original)
    end
    FileUtils.rm_rf(File.join(directory, "minecraft"))
    expect { VersionAudit::Snapshot.new(directory, "target") }.to raise_error(VersionAudit::InputError, /required item component/)
  end

  it "rejects partial packet state tables and invalid IDs" do
    path = File.join(directory, "packets.json")
    audit_edit(directory, "packets.json") { |data| data.as_h.delete("status") }
    expect { VersionAudit::Snapshot.new(directory, "target") }.to raise_error(VersionAudit::InputError, /expected states/)
    FileUtils.cp(File.join(baseline, "packets.json"), path)
    audit_edit(directory, "packets.json") { |data| data["play"]["clientbound"]["minecraft:synthetic_keep"].as_h["protocol_id"] = VersionAudit.json(-1) }
    expect { VersionAudit::Snapshot.new(directory, "target") }.to raise_error(VersionAudit::InputError, /nonnegative integer/)
  end

  it "rejects duplicate packet IDs" do
    audit_edit(directory, "packets.json") { |data| data["play"]["clientbound"]["minecraft:synthetic_keep"].as_h["protocol_id"] = VersionAudit.json(1) }
    expect { VersionAudit::Snapshot.new(directory, "target") }.to raise_error(VersionAudit::InputError, /duplicate ID/)
  end

  it "rejects duplicate JSON members before comparing values" do
    relative = "minecraft/components/item/synthetic_item.json"
    File.write(File.join(directory, relative), %q({"components":{"minecraft:synthetic_component":{"speed":2,"speed":1}}}))

    expect { audit_diff(baseline, directory) }.to raise_error(VersionAudit::InputError, /synthetic_item\.json:.*duplicate JSON member "speed"/)
  end

  it "reads nested item reports beneath a literal path containing brackets" do
    target = File.join(directory, "reports[26.4]")
    FileUtils.cp_r(baseline, target)
    audit_edit(target, "registries.json") do |data|
      entries = data["minecraft:item"]["entries"].as_h
      entries["minecraft:tools/hammer"] = entries.delete("minecraft:synthetic_unreported") || raise "Missing synthetic item"
    end
    relative = "minecraft/components/item/tools/hammer.json"
    FileUtils.mkdir_p(File.dirname(File.join(target, relative)))
    File.write(File.join(target, relative), %q({"components":{"minecraft:synthetic_other":false}}))

    report = audit_diff(baseline, target)
    expect(report["after"]["files_sha256"].as_h.has_key?(relative)).to be_true
    expect(report["changes"].as_a.any? { |change| change["domain"].as_s == "item_defaults" && change["key"].as_s == "minecraft:tools/hammer" }).to be_true
  end

  it "rejects invalid registry structure" do
    audit_edit(directory, "registries.json") { |data| data["minecraft:item"].as_h["entries"] = VersionAudit.json([] of String) }
    expect { VersionAudit::Snapshot.new(directory, "target") }.to raise_error(VersionAudit::InputError, /expected an object/)
  end

  it "rejects duplicate semantic block states" do
    audit_edit(directory, "blocks.json") do |data|
      data["minecraft:synthetic_block"]["states"][1]["properties"].as_h["facing"] = VersionAudit.json("north")
    end
    expect { VersionAudit::Snapshot.new(directory, "target") }.to raise_error(VersionAudit::InputError, /duplicate block_states/)
  end

  it "rejects impossible property counts without overflowing" do
    audit_edit(directory, "blocks.json") do |data|
      block = data["minecraft:synthetic_block"].as_h
      block["properties"] = VersionAudit.json((1..64).to_h { |index| {"property_#{index}", %w(false true)} })
    end

    expect { audit_diff(baseline, directory) }.to raise_error(VersionAudit::InputError, /blocks\.json.*state count must match property combinations/)
  end

  it "rejects unregistered item component reports and malformed component maps" do
    path = "minecraft/components/item/synthetic_item.json"
    audit_edit(directory, path) { |data| data.as_h["components"] = VersionAudit.json(nil) }
    expect { VersionAudit::Snapshot.new(directory, "target") }.to raise_error(VersionAudit::InputError, /expected an object/)
    FileUtils.cp(File.join(baseline, path), File.join(directory, path))
    File.write(File.join(directory, "minecraft/components/item/unknown.json"), {"components" => {"minecraft:synthetic_other" => true}}.to_json)
    expect { VersionAudit::Snapshot.new(directory, "target") }.to raise_error(VersionAudit::InputError, /absent from minecraft:item/)
  end

  it "produces deterministic JSON and readable output with unresolved tasks" do
    args = ["--from-version", "synthetic-before", "--to-version", "synthetic-after", baseline, directory]
    first = IO::Memory.new
    second = IO::Memory.new
    errors = IO::Memory.new
    expect(VersionAudit.run(args + ["--format", "json"], first, errors)).to eq(0)
    expect(VersionAudit.run(args + ["--format", "json"], second, errors)).to eq(0)
    expect(first.to_s).to eq(second.to_s)
    expect(JSON.parse(first.to_s)["schema_version"].as_i).to eq(1)
    text = IO::Memory.new
    expect(VersionAudit.run(args, text, errors)).to eq(0)
    expect(text.to_s).to contain("0 observed changes.")
    expect(text.to_s).to contain("UNVERIFIED")
    expect(text.to_s).to contain("Source provenance")
    expect(text.to_s).to contain("- [ ]")
    expect(errors.to_s).to be_empty
  end

  it "fails CLI validation without emitting a partial success report" do
    [
      [] of String,
      ["--unknown"],
      ["--from-version", "old", "--to-version", "new", "--format", "csv", baseline, directory],
      ["--from-version", "old", "--to-version", "new", baseline, File.join(directory, "missing")],
    ].each do |args|
      output = IO::Memory.new
      errors = IO::Memory.new
      expect(VersionAudit.run(args, output, errors)).to eq(1)
      expect(output.to_s).to be_empty
      expect(errors.to_s).to contain("Version audit failed:")
    end
    expect(VersionAudit.run(["--help"], IO::Memory.new, IO::Memory.new)).to eq(0)
  end
end
