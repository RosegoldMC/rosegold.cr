require "spectator"
require "../../src/rosegold"

Spectator.describe "Version support claims" do
  let(root) { File.expand_path("../..", __DIR__) }
  let(versions) { Rosegold::ENABLED_PROTOCOLS.values.sort! }

  it "keeps exact-version entrypoints in sync with enabled protocols" do
    paths = Dir.glob(Path[root].to_posix.join("src/rosegold/[0-9]*.cr").to_s)
    expect(paths.map { |path| File.basename(path, ".cr") }.sort!).to eq(versions)
    paths.each do |path|
      version = File.basename(path, ".cr")
      selected = File.read(path).match(/COMPILE_ONLY_VERSION = "([^"]+)"/).try(&.[1])
      expect(selected).to eq(version)
    end
  end

  it "runs the integration matrix and slim builds for every enabled version" do
    workflow = File.read(File.join(root, ".github/workflows/ci.yml")).gsub("\r\n", "\n")
    run_specs = workflow.split("  RunSpecs:", 2)[1].split("  SlimBuild:", 2)[0]
    matrix = run_specs.match!(/minecraft_version:\n((?:          - "[^"]+"\n)+)/)[1]
    expect(matrix.scan(/"([^"]+)"/).map(&.[1]).sort!).to eq(versions)
    slim = workflow.split("  SlimBuild:", 2)[1]
    glob = slim.match!(/for f in (src\/rosegold\/\[0-9\]\*\.cr); do/)[1]
    expect(Dir.glob(Path[root].to_posix.join(glob).to_s).map { |path| File.basename(path, ".cr") }.sort!).to eq(versions)
    expect(slim).to contain("crystal build --no-codegen \"$f\"")
  end

  it "lists the same entrypoints in the README" do
    readme = File.read(File.join(root, "README.md"))
    entrypoints = readme.lines.find!(&.includes?("Available entrypoints are"))
    expect(entrypoints.scan(/`([^`]+)`/).map(&.[1]).sort!).to eq(versions)
  end

  it "defaults and resets to the latest enabled stable protocol" do
    protocols = Rosegold::ENABLED_PROTOCOLS.keys.map(&.to_u32)
    stable = protocols.reject { |protocol| protocol.bit(30) == 1 }
    expected = (stable.empty? ? protocols : stable).max
    expect(Rosegold::Client::LATEST_PROTOCOL).to eq(expected)
    Rosegold::Client.protocol_version = protocols.min
    Rosegold::Client.reset_protocol_version!
    expect(Rosegold::Client.protocol_version).to eq(expected)
  ensure
    Rosegold::Client.reset_protocol_version!
  end
end
