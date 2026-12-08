require "json"
require "set"

module PacketIds
  class InputError < Exception
  end

  record Mapping, name : String, state : String, direction : String, ids : Hash(UInt32, UInt32), vanilla_name : String? = nil

  private KNOWN_RENAMES = {
    "Rosegold::Clientbound::EncryptionRequest" => {778_u32, "minecraft:hello", "minecraft:key"},
    "Rosegold::Clientbound::SetCompression"    => {778_u32, "minecraft:login_compression", "minecraft:setup_compression"},
  }

  class Report
    getter protocol : UInt32
    getter packets = {} of {String, String, String} => UInt32
    @names = {} of {String, String, UInt32} => String

    def initialize(@protocol : UInt32, directory : String)
      load(directory)
    end

    private def load(directory : String) : Nil
      path = File.join(directory, "packets.json")
      root = JSON.parse(File.read(path)).as_h
      expected_states = %w(handshake status login configuration play)
      raise InputError.new("#{path}: expected states #{expected_states.join(", ")}") unless root.keys.sort! == expected_states.sort
      root.each do |state, flows|
        directions = flows.as_h
        expected = state == "handshake" ? ["serverbound"] : %w(clientbound serverbound)
        raise InputError.new("#{path}/#{state}: unexpected directions") unless directions.keys.sort! == expected.sort
        directions.each do |direction, entries|
          entries.as_h.each do |name, entry|
            id = entry["protocol_id"].as_i64
            raise InputError.new("#{path}/#{state}/#{direction}/#{name}: invalid ID") unless 0 <= id <= UInt32::MAX
            raise InputError.new("#{path}: invalid resource name #{name.inspect}") unless name.matches?(/\A[a-z0-9_.-]+:[a-z0-9_.\/-]+\z/)
            key = {state, direction, id.to_u32}
            raise InputError.new("#{path}/#{state}/#{direction}: duplicate ID #{id}") if @names.has_key?(key)
            @names[key] = name
            packets[{state, direction, name}] = id.to_u32
          end
        end
      end
    rescue ex : File::Error | JSON::ParseException | TypeCastError | KeyError
      raise InputError.new("#{path}: #{ex.message}")
    end

    def name(mapping : Mapping, id : UInt32) : String?
      @names[{mapping.state, mapping.direction, id}]?
    end

    def id(mapping : Mapping, name : String) : UInt32?
      packets[{mapping.state, mapping.direction, name}]?
    end
  end

  def self.check(mappings : Array(Mapping), reports : Array(Report), output : IO) : Bool
    valid = true
    mappings.sort_by(&.name).each do |mapping|
      unless reports.any? { |report| mapping.ids.has_key?(report.protocol) }
        output.puts "Not covered #{mapping.name}: no mapping for supplied protocols; resource-name coverage unverified."
        next
      end
      names = [] of {UInt32, String}
      reports.each do |report|
        next unless id = mapping.ids[report.protocol]?
        name = report.name(mapping, id)
        unless name
          output.puts "MISMATCH #{mapping.name}: #{report.protocol} #{mapping.state}/#{mapping.direction} 0x#{id.to_s(16)} is absent"
          valid = false
          next
        end
        names << {report.protocol, name}
        if expected = mapping.vanilla_name
          unless expected == name
            output.puts "MISMATCH #{mapping.name}: #{report.protocol} expected #{expected}, found #{name}"
            valid = false
          end
        end
      end
      if source = names.first?
        reports.each do |report|
          next if mapping.ids.has_key?(report.protocol)
          name = name_in_protocol(mapping, source[0], source[1], report.protocol)
          if id = report.id(mapping, name)
            output.puts "MISSING #{mapping.name}: #{report.protocol} has #{mapping.state}/#{mapping.direction}/#{name} at 0x#{id.to_s(16).rjust(2, '0')}"
            valid = false
          else
            output.puts "Version-only #{mapping.name}: #{report.protocol} has no #{mapping.state}/#{mapping.direction}/#{name}."
          end
        end
      end
      if names.map(&.[1]).uniq!.size > 1
        description = "#{mapping.name}: #{names.map { |protocol, name| "#{protocol}=#{name}" }.join(", ")}"
        if known_rename?(mapping, names)
          output.puts "Reviewed rename #{description}"
        else
          output.puts "MISMATCH #{description}"
          valid = false
        end
      end
    end
    reports.each do |report|
      count = mappings.count(&.ids.has_key?(report.protocol))
      output.puts "Checked #{count} mappings for protocol #{report.protocol}."
    end
    output.puts(valid ? "Packet names and IDs match supplied reports." : "Packet mapping check failed.")
    valid
  end

  private def self.known_rename?(mapping : Mapping, names : Array({UInt32, String})) : Bool
    return false unless mapping.state == "login" && mapping.direction == "clientbound"
    return false unless rename = KNOWN_RENAMES[mapping.name]?
    boundary, before, after = rename
    names.all? { |protocol, name| name == (protocol < boundary ? before : after) }
  end

  private def self.name_in_protocol(mapping : Mapping, source : UInt32, name : String, target : UInt32) : String
    if known_rename?(mapping, [{source, name}])
      boundary, before, after = KNOWN_RENAMES[mapping.name]
      target < boundary ? before : after
    else
      name
    end
  end

  def self.propose(mappings : Array(Mapping), from : Report, to : Report, output : IO) : Nil
    proposal = IO::Memory.new
    missing = [] of String
    removed = [] of String
    implemented = Set({String, String, String}).new
    mappings.each do |mapping|
      if id = mapping.ids[to.protocol]?
        if name = to.name(mapping, id)
          implemented << {mapping.state, mapping.direction, name}
        end
      end
    end
    proposal.puts "Proposed mappings for #{to.protocol} (review before editing):"
    mappings.sort_by(&.name).each do |mapping|
      unless id = mapping.ids[from.protocol]?
        missing << mapping.name
        next
      end
      name = from.name(mapping, id) || raise InputError.new("#{mapping.name}: #{from.protocol} ID 0x#{id.to_s(16)} is absent from #{mapping.state}/#{mapping.direction}")
      if next_id = to.id(mapping, name)
        proposal.puts "#{mapping.name}: #{to.protocol}_u32 => 0x#{next_id.to_s(16).rjust(2, '0')}_u32 (#{mapping.state}/#{mapping.direction}/#{name})"
        implemented << {mapping.state, mapping.direction, name}
      else
        removed << "#{mapping.name}: #{mapping.state}/#{mapping.direction}/#{name}"
      end
    end
    proposal.puts "Renamed or removed names (no match):"
    removed.each { |entry| proposal.puts "  #{entry}" }
    proposal.puts "  (none)" if removed.empty?
    proposal.puts "New vanilla packets Rosegold does not implement:"
    added = to.packets.keys.reject { |key| from.packets.has_key?(key) || implemented.includes?(key) }.sort!
    added.each { |key| proposal.puts "  #{key.join('/')}" }
    proposal.puts "  (none)" if added.empty?
    proposal.puts "Classes with no #{from.protocol} mapping:"
    missing.each { |name| proposal.puts "  #{name}" }
    proposal.puts "  (none)" if missing.empty?
    output << proposal.to_s
  end
end
