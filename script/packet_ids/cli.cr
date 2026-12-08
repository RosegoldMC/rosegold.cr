require "option_parser"
require "./report"
require "./registry"

module PacketIds
  def self.run(args : Array(String), mappings : Array(Mapping), enabled : Array(UInt32), output : IO = STDOUT, errors : IO = STDERR, registry_mappings : Array(RegistryMapping) = [] of RegistryMapping) : Int32
    from_protocol = nil.as(UInt32?)
    to_protocol = nil.as(UInt32?)
    from_directory = nil.as(String?)
    to_directory = nil.as(String?)
    check_protocol = nil.as(UInt32?)
    checks = [] of {UInt32, String}
    help = false
    registries = false
    parser = OptionParser.new do |options|
      options.banner = "Usage: packet_ids --from-protocol P --from-reports DIR --to-protocol Q --to-reports DIR\n       packet_ids --check P --reports DIR [--check Q --reports DIR ...]"
      options.on("--from-protocol P", "Baseline protocol") { |value| from_protocol = value.to_u32 }
      options.on("--to-protocol Q", "Target protocol") { |value| to_protocol = value.to_u32 }
      options.on("--from-reports DIR", "Baseline vanilla reports") { |value| from_directory = value }
      options.on("--to-reports DIR", "Target vanilla reports") { |value| to_directory = value }
      options.on("--check PROTOCOL", "Check an enabled protocol") do |value|
        raise InputError.new("--check must be followed by --reports DIR") if check_protocol
        check_protocol = value.to_u32
      end
      options.on("--reports DIR", "Reports for the preceding --check") do |value|
        selected_protocol = check_protocol || raise InputError.new("--reports requires --check PROTOCOL")
        raise InputError.new("Protocol #{selected_protocol} was supplied twice") if checks.map(&.first).includes?(selected_protocol)
        checks << {selected_protocol.as(UInt32), value}
        check_protocol = nil
      end
      options.on("--registries", "Check registry tables instead of packet mappings (requires --check)") { registries = true }
      options.on("-h", "--help", "Show usage") { help = true }
      options.invalid_option { |value| raise InputError.new("Unknown option #{value}") }
      options.unknown_args do |before, after|
        values = before + after
        raise InputError.new("Unexpected arguments: #{values.join(" ")}") unless values.empty?
      end
    end
    parser.parse(args)
    if help
      output.puts parser
      return 0
    end
    raise InputError.new("--check must be followed by --reports DIR") if check_protocol
    proposing = from_protocol || to_protocol || from_directory || to_directory
    unless checks.empty?
      raise InputError.new("Cannot combine proposal and check modes") if proposing
      checks.each do |protocol, _|
        raise InputError.new("Protocol #{protocol} is not enabled in this build") unless enabled.includes?(protocol)
      end
      if registries
        reports = checks.map { |protocol, directory| RegistryReport.new(protocol, directory) }
        return check_registries(registry_mappings, reports, output) ? 0 : 1
      end
      reports = checks.map { |protocol, directory| Report.new(protocol, directory) }
      return check(mappings, reports, output) ? 0 : 1
    end
    raise InputError.new("--registries requires --check PROTOCOL --reports DIR") if registries
    source_protocol = from_protocol || raise InputError.new("Supply --from-protocol or --check")
    target_protocol = to_protocol || raise InputError.new("Supply --to-protocol")
    source_directory = from_directory || raise InputError.new("Supply --from-reports")
    target_directory = to_directory || raise InputError.new("Supply --to-reports")
    raise InputError.new("Protocol #{source_protocol} is not enabled in this build") unless enabled.includes?(source_protocol)
    propose(mappings, Report.new(source_protocol.as(UInt32), source_directory.as(String)), Report.new(target_protocol.as(UInt32), target_directory.as(String)), output)
    0
  rescue ex : InputError | OptionParser::Exception | ArgumentError
    errors.puts "Packet IDs failed: #{ex.message}"
    1
  end
end
