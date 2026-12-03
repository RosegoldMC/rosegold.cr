require "option_parser"
require "./report"

module VersionAudit
  def self.run(args : Array(String), output : IO = STDOUT, errors : IO = STDERR) : Int32
    before_label = ""
    after_label = ""
    format = "markdown"
    help = false
    parser = OptionParser.new do |options|
      options.banner = "Usage: crystal run script/version_audit.cr -- --from-version VERSION --to-version VERSION [--format json|markdown] BEFORE_REPORTS AFTER_REPORTS"
      options.on("--from-version VERSION", "Label for the baseline reports") { |value| before_label = value }
      options.on("--to-version VERSION", "Label for the target reports") { |value| after_label = value }
      options.on("--format FORMAT", "Output format: markdown (default) or json") { |value| format = value }
      options.on("-h", "--help", "Show usage") { help = true }
    end
    paths = args.dup
    parser.parse(paths)
    if help
      output.puts parser
      return 0
    end
    if paths.size != 2 || before_label.empty? || after_label.empty?
      raise InputError.new("provide --from-version, --to-version and exactly 2 report directories; use --help for usage")
    end
    unless {"json", "markdown"}.includes?(format)
      raise InputError.new("--format must be json or markdown")
    end
    report = compare(Snapshot.new(paths[0], before_label), Snapshot.new(paths[1], after_label))
    if format == "json"
      output.puts report.to_pretty_json
    else
      markdown(report, output)
    end
    0
  rescue ex : InputError | OptionParser::Exception
    errors.puts "Version audit failed: #{ex.message}"
    1
  end
end
