require "json"
require "set"
require "digest/sha256"

module VersionAudit
  class InputError < Exception
  end

  def self.object(value : JSON::Any, context : String) : Hash(String, JSON::Any)
    value.as_h? || raise InputError.new("#{context}: expected an object")
  end

  def self.canonical(value : JSON::Any) : JSON::Any
    case raw = value.raw
    when Hash
      JSON::Any.new(raw.keys.sort!.to_h { |key| {key, canonical(raw[key])} })
    when Array
      JSON::Any.new(raw.map { |entry| canonical(entry) })
    else
      value
    end
  end

  def self.json(value) : JSON::Any
    JSON.parse(value.to_json)
  end

  class Snapshot
    getter label : String
    getter records = {} of String => Hash(String, JSON::Any)
    getter sources = {} of String => String

    def initialize(@root : String, @label : String)
      raise InputError.new("version label must not be empty") if @label.strip.empty?
      raise InputError.new("#{@root}: report directory does not exist") unless Dir.exists?(@root)
      load_packets
      registries = load_registries
      load_blocks(registries)
      load_items(registries)
    end

    private def read(relative : String) : JSON::Any
      path = File.join(@root, relative)
      content = File.read(path)
      sources[relative] = Digest::SHA256.hexdigest(content)
      pull = JSON::PullParser.new(content)
      value = parse_value(pull)
      unless pull.kind.eof?
        raise JSON::ParseException.new("expected end of input", *pull.location)
      end
      value
    rescue ex : File::Error | JSON::ParseException
      raise InputError.new("#{path}: #{ex.message}")
    end

    private def parse_value(pull : JSON::PullParser) : JSON::Any
      case pull.kind
      when .begin_object?
        members = {} of String => JSON::Any
        pull.read_object do |key, location|
          if members.has_key?(key)
            raise JSON::ParseException.new("duplicate JSON member #{key.inspect}", *location)
          end
          members[key] = parse_value(pull)
        end
        JSON::Any.new(members)
      when .begin_array?
        entries = [] of JSON::Any
        pull.read_array { entries << parse_value(pull) }
        JSON::Any.new(entries)
      when .eof?
        raise JSON::ParseException.new("expected a JSON value", *pull.location)
      else
        JSON::Any.new(pull)
      end
    end

    private def obj(value : JSON::Any, context : String)
      VersionAudit.object(value, "#{@root}/#{context}")
    end

    private def field(value : JSON::Any, key : String, context : String) : JSON::Any
      obj(value, context)[key]? || raise InputError.new("#{@root}/#{context}: missing #{key}")
    end

    private def identifier(name : String, context : String)
      unless name.matches?(/\A[a-z0-9_.-]+:[a-z0-9_.\/-]+\z/) && name.split(':', 2)[1].split('/').none? { |part| part == "." || part == ".." || part.empty? }
        raise InputError.new("#{@root}/#{context}: invalid resource name #{name.inspect}")
      end
    end

    private def number(value : JSON::Any, context : String) : Int64
      id = value.as_i64?
      raise InputError.new("#{@root}/#{context}: expected a nonnegative integer") unless id && id >= 0
      id
    end

    private def unique_id(ids : Set(Int64), value : JSON::Any, context : String)
      id = number(value, context)
      raise InputError.new("#{@root}/#{context}: duplicate ID #{id}") unless ids.add?(id)
    end

    private def add(domain : String, key : String, value : JSON::Any)
      entries = records[domain] ||= {} of String => JSON::Any
      raise InputError.new("#{@root}: duplicate #{domain} key #{key}") if entries.has_key?(key)
      entries[key] = VersionAudit.canonical(value)
    end

    private def load_packets
      root = obj(read("packets.json"), "packets.json")
      states = %w(handshake status login configuration play)
      unless root.keys.sort! == states.sort
        raise InputError.new("#{@root}/packets.json: expected states #{states.join(", ")}")
      end
      root.each do |state, flows|
        directions = obj(flows, "packets.json/#{state}")
        expected = state == "handshake" ? ["serverbound"] : %w(clientbound serverbound)
        unless directions.keys.sort! == expected.sort
          raise InputError.new("#{@root}/packets.json/#{state}: expected directions #{expected.join(", ")}")
        end
        directions.each do |direction, packets|
          entries = obj(packets, "packets.json/#{state}/#{direction}")
          raise InputError.new("#{@root}/packets.json/#{state}/#{direction}: empty packet list") if entries.empty?
          ids = Set(Int64).new
          entries.each do |name, packet|
            context = "packets.json/#{state}/#{direction}/#{name}"
            identifier(name, context)
            id = field(packet, "protocol_id", context)
            unique_id(ids, id, context)
            add("packets", "#{state}/#{direction}/#{name}", packet)
          end
        end
      end
    end

    private def load_registries : Hash(String, JSON::Any)
      root = obj(read("registries.json"), "registries.json")
      %w(minecraft:item minecraft:block minecraft:data_component_type).each do |required|
        raise InputError.new("#{@root}/registries.json: missing #{required}") unless root.has_key?(required)
      end
      registry_ids = Set(Int64).new
      root.each do |name, registry|
        context = "registries.json/#{name}"
        identifier(name, context)
        definition = obj(registry, context)
        unique_id(registry_ids, field(registry, "protocol_id", context), context)
        entries = obj(field(registry, "entries", context), context)
        ids = Set(Int64).new
        entries.each do |entry_name, entry|
          identifier(entry_name, context)
          unique_id(ids, field(entry, "protocol_id", "#{context}/#{entry_name}"), "#{context}/#{entry_name}")
          add("registry_entries", "#{name}/#{entry_name}", entry)
        end
        if default = definition["default"]?
          unless default.as_s? && entries.has_key?(default.as_s)
            raise InputError.new("#{@root}/#{context}: default must name a registry entry")
          end
        end
        metadata = definition.reject { |key, _| key == "entries" }
        add("registries", name, JSON::Any.new(metadata))
      end
      root
    end

    private def load_blocks(registries : Hash(String, JSON::Any))
      blocks = obj(read("blocks.json"), "blocks.json")
      registered = registries["minecraft:block"]["entries"].as_h
      if blocks.empty? || blocks.keys.sort! != registered.keys.sort!
        raise InputError.new("#{@root}/blocks.json: block names must match minecraft:block registry")
      end
      ids = Set(Int64).new
      blocks.each do |name, block|
        context = "blocks.json/#{name}"
        definition = obj(block, context)
        properties = definition["properties"]? || VersionAudit.json({} of String => String)
        allowed = obj(properties, context)
        allowed.each do |property, values|
          list = values.as_a?
          if list.nil? || list.empty? || !list.all?(&.as_s?) || list.uniq.size != list.size
            raise InputError.new("#{@root}/#{context}/#{property}: expected unique string property values")
          end
        end
        states = field(block, "states", context).as_a?
        count_error = "#{@root}/#{context}: state count must match property combinations"
        raise InputError.new(count_error) unless states
        expected_count = 1
        allowed.each_value do |values|
          options = values.as_a.size
          raise InputError.new(count_error) if expected_count > states.size // options
          expected_count *= options
        end
        raise InputError.new(count_error) unless states.size == expected_count
        defaults = 0
        states.each do |state|
          state_obj = obj(state, context)
          props = state_obj["properties"]? || VersionAudit.json({} of String => String)
          values = obj(props, context)
          unless values.keys.sort! == allowed.keys.sort! && values.all? { |key, value| value.as_s? && allowed[key].as_a.includes?(value) }
            raise InputError.new("#{@root}/#{context}: state properties do not match declared values")
          end
          unique_id(ids, field(state, "id", context), context)
          default = state_obj["default"]?
          if default && default.as_bool?.nil?
            raise InputError.new("#{@root}/#{context}: default must be boolean")
          end
          is_default = default.try(&.as_bool) || false
          defaults += 1 if is_default
          normalized = state_obj.dup
          normalized["properties"] = props
          normalized["default"] = VersionAudit.json(is_default)
          add("block_states", "#{name}#{VersionAudit.canonical(props).to_json}", JSON::Any.new(normalized))
        end
        raise InputError.new("#{@root}/#{context}: expected exactly one default state") unless defaults == 1
        add("blocks", name, JSON::Any.new(definition.reject { |key, _| key == "states" }))
      end
    end

    private def item_report_paths(directory : String, prefix : String, paths : Array(String)) : Nil
      Dir.open(File.join(directory, prefix)) do |entries|
        entries.each_child do |entry|
          relative = prefix.empty? ? entry : "#{prefix}/#{entry}"
          path = File.join(directory, relative)
          info = File.info(path, follow_symlinks: false)
          if info.directory?
            item_report_paths(directory, relative, paths)
          elsif info.file? && entry.ends_with?(".json")
            paths << relative
          end
        end
      end
    rescue ex : File::Error
      raise InputError.new("#{File.join(directory, prefix)}: #{ex.message}")
    end

    private def load_items(registries : Hash(String, JSON::Any))
      item_root = "minecraft/components/item"
      directory = File.join(@root, item_root)
      unless Dir.exists?(directory)
        raise InputError.new("#{directory}: required item component report directory is missing")
      end
      paths = [] of String
      item_report_paths(directory, "", paths)
      raise InputError.new("#{directory}: item component report directory is empty") if paths.empty?
      items = registries["minecraft:item"]["entries"].as_h
      component_types = registries["minecraft:data_component_type"]["entries"].as_h
      reported = Set(String).new
      paths.sort!.each do |path|
        relative = "#{item_root}/#{path}"
        name = "minecraft:#{path.rchop(".json")}"
        identifier(name, relative)
        raise InputError.new("#{directory}/#{path}: item is absent from minecraft:item registry") unless items.has_key?(name)
        root = read(relative)
        components = obj(field(root, "components", relative), relative)
        components.each_key do |component|
          unless component_types.has_key?(component)
            raise InputError.new("#{directory}/#{path}: unknown component #{component}")
          end
        end
        reported << name
        add("item_defaults", name, VersionAudit.json({"status" => "reported", "report" => root}))
      end
      items.each_key do |name|
        identifier(name, "registries.json/minecraft:item")
        unless name.starts_with?("minecraft:")
          raise InputError.new("#{@root}/registries.json: only vanilla minecraft:item namespace is supported")
        end
        unless reported.includes?(name)
          add("item_defaults", name, VersionAudit.json({"status" => "not_reported", "components" => nil}))
        end
      end
    end
  end

  WARNINGS = [
    "Packet and data-component binary layouts are UNVERIFIED, including packets and components whose names and IDs are unchanged. Report equality does not establish protocol compatibility.",
    "Item component reports are sparse. A not_reported item is unknown, not an empty component map; missing individual files cannot be distinguished from intentionally omitted empty defaults.",
    "Registry payload schemas, entity metadata, interaction behavior, hardness, collision and outline shapes are not verified by these reports.",
    "Version labels are supplied by the caller. File hashes identify the consumed bytes, not their authenticity or Minecraft version. Only the documented vanilla report schema is validated.",
  ]

  TASKS = [
    "Verify target-version packet bodies and component stream codecs against decompiled source before changing src/rosegold/packets or src/rosegold/inventory/slot.cr; packet ID changes require explicit approval.",
    "Regenerate and validate data in the pinned minecraft-data shard, review carry-forward values and deltas, and regenerate block outlines separately. Do not infer runtime values from this audit.",
    "Review entity metadata and interactions against target-version source and add focused regression specs.",
    "Coordinate versions.cr, exact-version entrypoints, README, the CI version matrix and slim-build coverage only after support is verified.",
    "Run focused packet/component specs, affected slim builds and the live integration version matrix. This offline audit runs none of those checks.",
  ]

  def self.compare(before : Snapshot, after : Snapshot) : JSON::Any
    changes = [] of JSON::Any
    domains = (before.records.keys | after.records.keys).sort
    domains.each do |domain|
      old = before.records[domain]? || {} of String => JSON::Any
      current = after.records[domain]? || {} of String => JSON::Any
      (old.keys | current.keys).sort.each do |key|
        left = old[key]?
        right = current[key]?
        next if left == right
        changes << json({"domain" => domain, "key" => key, "change" => left.nil? ? "added" : (right.nil? ? "removed" : "changed"), "before" => left, "after" => right})
      end
    end
    canonical(json({
      "schema_version" => 1,
      "compatibility"  => "unverified",
      "before"         => {"label" => before.label, "files_sha256" => before.sources},
      "after"          => {"label" => after.label, "files_sha256" => after.sources},
      "changes"        => changes,
      "warnings"       => WARNINGS,
      "manual_tasks"   => TASKS,
    }))
  end

  def self.markdown(report : JSON::Any, io : IO)
    io.puts "# Minecraft version audit"
    io.puts
    io.puts "Before: #{report["before"]["label"].to_json}"
    io.puts "After: #{report["after"]["label"].to_json}"
    io.puts
    io.puts "Compatibility: **UNVERIFIED**"
    io.puts
    report["warnings"].as_a.each { |warning| io.puts "- #{warning.as_s}" }
    io.puts
    io.puts "## Changes"
    changes = report["changes"].as_a
    io.puts "#{changes.size} observed changes."
    changes.group_by(&.["domain"].as_s).each do |domain, entries|
      io.puts
      io.puts "### #{domain} (#{entries.size})"
      entries.each do |change|
        io.puts
        io.puts "#{change["change"].as_s}: #{change["key"].to_json}"
        io.puts "    before: #{change["before"].to_json}"
        io.puts "    after:  #{change["after"].to_json}"
      end
    end
    io.puts
    io.puts "## Manual verification"
    report["manual_tasks"].as_a.each { |task| io.puts "- [ ] #{task.as_s}" }
    io.puts
    io.puts "## Source provenance"
    %w(before after).each do |side|
      io.puts
      io.puts "#{side}: #{report[side]["label"].to_json}"
      io.puts
      report[side]["files_sha256"].as_h.each { |path, hash| io.puts "    #{hash.as_s}  #{path}" }
    end
  end
end
