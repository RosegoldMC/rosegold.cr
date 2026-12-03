require "../spec_helper"

module SpecSupport
end

class SpecSupport::ProtocolSelection < Rosegold::Client
  def self.with_protocol(protocol : UInt32? = nil, *, explicit : Bool = true, &)
    previous_version = Rosegold::Client.protocol_version
    previous_explicit = Rosegold::Client.protocol_version_explicit?
    begin
      select_protocol(protocol, explicit) if protocol
      yield
    ensure
      select_protocol(previous_version, previous_explicit)
    end
  end

  private def self.select_protocol(protocol : UInt32, explicit : Bool)
    if explicit
      Rosegold::Client.protocol_version = protocol
    else
      Rosegold::Client.reset_protocol_version!
      Rosegold::Client.detected_protocol_version = protocol
    end
  end
end
