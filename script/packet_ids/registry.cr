require "./report"

module PacketIds
  record RegistryMapping, protocol : UInt32, name : String, entries : Hash(UInt32, String)

  class RegistryReport
    getter protocol : UInt32
    @registries : Hash(String, JSON::Any)

    def initialize(@protocol : UInt32, directory : String)
      @registries = load(directory)
    end

    private def load(directory : String) : Hash(String, JSON::Any)
      path = File.join(directory, "registries.json")
      JSON.parse(File.read(path)).as_h
    rescue ex : File::Error | JSON::ParseException | TypeCastError
      raise InputError.new("#{path}: #{ex.message}")
    end

    def entries(registry : String) : Hash(UInt32, String)
      entries = {} of UInt32 => String
      @registries[registry]["entries"].as_h.each do |name, entry|
        id = entry["protocol_id"].as_i64
        raise InputError.new("#{registry}/#{name}: invalid ID") unless 0 <= id <= UInt32::MAX
        raise InputError.new("#{registry}: invalid resource name #{name.inspect}") unless name.matches?(/\A[a-z0-9_.-]+:[a-z0-9_.\/-]+\z/)
        raise InputError.new("#{registry}: duplicate ID #{id}") if entries.has_key?(id.to_u32)
        entries[id.to_u32] = name
      end
      entries
    rescue ex : TypeCastError | KeyError
      raise InputError.new("Protocol #{protocol} registry #{registry}: #{ex.message}")
    end
  end

  def self.check_registries(mappings : Array(RegistryMapping), reports : Array(RegistryReport), output : IO) : Bool
    valid = true
    reports.each do |report|
      selected = mappings.select { |mapping| mapping.protocol == report.protocol }
      raise InputError.new("No registry tables for protocol #{report.protocol}") if selected.empty?
      selected.sort_by(&.name).each do |mapping|
        entries = report.entries(mapping.name)
        (mapping.entries.keys | entries.keys).sort!.each do |id|
          actual = mapping.entries[id]?
          expected = entries[id]?
          next if actual == expected
          valid = false
          if actual && expected
            output.puts "MISMATCH #{report.protocol} #{mapping.name} ID #{id}: expected #{expected}, found #{actual}"
          elsif expected
            output.puts "MISSING #{report.protocol} #{mapping.name} ID #{id}: #{expected}"
          else
            output.puts "EXTRA #{report.protocol} #{mapping.name} ID #{id}: #{actual}"
          end
        end
        output.puts "Checked #{mapping.entries.size} entries for protocol #{report.protocol} #{mapping.name}."
      end
    end
    output.puts(valid ? "Registry names and IDs match supplied reports." : "Registry mapping check failed.")
    valid
  end
end
