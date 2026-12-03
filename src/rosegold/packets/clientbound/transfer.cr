require "../packet"

module Rosegold::Clientbound::TransferProperties
  def self.read(packet) : Hash(String, String)
    properties = {} of String => String
    if Client.protocol_version == 1073742175_u32
      packet.read_var_int.times do
        key = packet.read_var_string
        properties[key] = packet.read_var_string
      end
    end
    properties
  end

  def self.write(packet, properties : Hash(String, String)) : Nil
    return unless Client.protocol_version == 1073742175_u32

    packet.write properties.size
    properties.each do |key, value|
      packet.write key
      packet.write value
    end
  end
end

class Rosegold::Clientbound::Transfer < Rosegold::Clientbound::Packet
  include Rosegold::Packets::ProtocolMapping

  packet_ids({
           772_u32 => 0x0B_u32, # MC 1.21.8
           774_u32 => 0x0B_u32, # MC 1.21.11
           773_u32 => 0x0B_u32, # MC 1.21.9
           775_u32 => 0x0B_u32, # MC 26.1
           776_u32 => 0x0B_u32, # MC 26.2
           777_u32 => 0x0C_u32,
    1073742175_u32 => 0x0C_u32,
  })

  class_getter state = ProtocolState::CONFIGURATION

  property host : String
  property port : UInt32
  getter properties : Hash(String, String)

  def initialize(@host : String, @port : UInt32, @properties = {} of String => String); end

  def self.read(packet)
    host = packet.read_var_string
    port = packet.read_var_int
    self.new(host, port, TransferProperties.read(packet))
  end

  def write : Bytes
    Minecraft::IO::Memory.new.tap do |buffer|
      buffer.write self.class.packet_id_for_protocol(Client.protocol_version)
      buffer.write host
      buffer.write port
      TransferProperties.write(buffer, properties)
    end.to_slice
  end

  def callback(client)
    Log.info { "Received transfer request to #{host}:#{port}" }

    begin
      client.transfer_to(host, port)
      Log.info { "Server transfer to #{host}:#{port} completed successfully" }
    rescue e
      Log.error do
        "Server transfer to #{host}:#{port} failed (#{e.class}): #{e.message}\nBacktrace:\n#{e.backtrace.join("\n") if e.responds_to?(:backtrace)}"
      end
      raise e
    end
  end
end

class Rosegold::Clientbound::PlayTransfer < Rosegold::Clientbound::Packet
  include Rosegold::Packets::ProtocolMapping

  packet_ids({
           772_u32 => 0x7A_u32, # MC 1.21.8
           774_u32 => 0x7F_u32, # MC 1.21.11
           773_u32 => 0x7F_u32, # MC 1.21.9
           775_u32 => 0x81_u32, # MC 26.1
           776_u32 => 0x81_u32, # MC 26.2,
    1073742175_u32 => 0x85_u32,
  })

  class_getter state = ProtocolState::PLAY

  property host : String
  property port : UInt32
  getter properties : Hash(String, String)

  def initialize(@host : String, @port : UInt32, @properties = {} of String => String); end

  def self.read(packet)
    host = packet.read_var_string
    port = packet.read_var_int
    self.new(host, port, TransferProperties.read(packet))
  end

  def write : Bytes
    Minecraft::IO::Memory.new.tap do |buffer|
      buffer.write self.class.packet_id_for_protocol(Client.protocol_version)
      buffer.write host
      buffer.write port
      TransferProperties.write(buffer, properties)
    end.to_slice
  end

  def callback(client)
    client.connection.disconnect "Transferred to #{host}:#{port}"
  end
end
