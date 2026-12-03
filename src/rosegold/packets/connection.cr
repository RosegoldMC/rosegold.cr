require "compress/zlib"
require "../../minecraft/io"
require "./packet"
require "./clientbound/*"
require "./serverbound/*"
require "../models/text_component"

abstract class Rosegold::Event; end # defined elsewhere, but otherwise it would be a module

class Rosegold::Event::Disconnected < Rosegold::Event
  getter reason : TextComponent

  def initialize(@reason); end
end

# Outcome of a guarded, non-queuing send.
enum Rosegold::SendResult
  Sent
  # Another writer was active; nothing was written.
  Busy
  # The guard declined under the write lock; nothing was written.
  Refused
end

# Something that packets can be read from and sent to.
# Can be used for client and server.
# Caller of #read_packet must update #state= appropriately.
# Useless after disconnect; create a new instance to reconnect.
class Rosegold::Connection(InboundPacket, OutboundPacket)
  alias Client = Connection(Clientbound::Packet, Serverbound::Packet)
  alias Server = Connection(Serverbound::Packet, Clientbound::Packet)

  property io : Minecraft::IO
  getter protocol_state : ProtocolState
  getter protocol_version : UInt32
  property handler : Rosegold::EventEmitter?

  getter compression_threshold : UInt32 = 0
  getter inbound_compression_threshold : UInt32?
  getter outbound_compression_threshold : UInt32?

  def compression_threshold=(threshold : UInt32)
    @compression_threshold = threshold
    @inbound_compression_threshold = threshold.positive? ? threshold : nil
    @outbound_compression_threshold = @inbound_compression_threshold
  end

  def apply_login_options(acknowledgement : OutboundPacket, compression_threshold : UInt32? = nil, encryption_keys : Tuple(Bytes, Bytes, Bytes, Bytes)? = nil)
    read_mutex.synchronize do
      write_mutex.synchronize do
        raise Rosegold::Client::NotConnected.new unless writable?
        encrypted_io = if keys = encryption_keys
                         Minecraft::EncryptedTCPSocket.new(io, "aes-128-cfb8", keys[0], keys[1], keys[2], keys[3], false)
                       end
        @io = encrypted_io if encrypted_io
        @inbound_compression_threshold = compression_threshold unless compression_threshold.nil?
        write_frame compressed_frame(acknowledgement.write)
        encrypted_io.outbound_encryption_enabled = true if encrypted_io
        unless compression_threshold.nil?
          @compression_threshold = compression_threshold
          @outbound_compression_threshold = compression_threshold
        end
      end
    end
  rescue error
    disconnect "IO Error: #{error.message}"
    raise error
  end

  property close_reason : TextComponent?
  private getter read_mutex : Mutex = Mutex.new
  private getter write_mutex : Mutex = Mutex.new
  @writers = Atomic(Int32).new(0)
  @play_ended = false
  @play_session = 0_u64
  @write_failed = false

  def initialize(@io, @protocol_state, @protocol_version, @handler = nil); end

  def io=(io)
    read_mutex.synchronize do
      write_mutex.synchronize do
        @io = io
      end
    end
  end

  def protocol_state=(state)
    if state == ProtocolState::PLAY
      @play_session += 1
      @play_ended = false
    end
    @protocol_state = state
  end

  # Identifies one PLAY session of this connection; entering PLAY again after a
  # reconfiguration starts a new one, so writes queued earlier stay refused.
  def play_session : UInt64
    @play_session
  end

  def open?
    !close_reason
  end

  def closed?
    !!close_reason
  end

  def disconnect(reason : String)
    return if @close_reason
    text_component = TextComponent.new(reason)
    Log.info { "Disconnected: #{text_component}" }
    @close_reason = text_component
    io.close
    handler.try &.emit_event Event::Disconnected.new text_component
  end

  def read_packet : InboundPacket
    Connection.decode_clientbound_packet(read_raw_packet, protocol_state, protocol_version).as(InboundPacket)
  end

  def read_raw_packet : Bytes
    raise Rosegold::Client::NotConnected.new if close_reason

    packet_bytes = Bytes.new 0
    read_mutex.synchronize do
      if @inbound_compression_threshold
        frame_len = io.read_var_int
        io.read_fully(frame_bytes = Bytes.new(frame_len))

        frame_io = Minecraft::IO::Memory.new frame_bytes
        uncompressed_data_len = frame_io.read_var_int
        if uncompressed_data_len == 0 # packet size is below compression_threshold
          uncompressed_data_len = frame_len - 1
        else # packet is in fact compressed
          frame_io = Compress::Zlib::Reader.new frame_io
        end
        frame_io.read_fully(packet_bytes = Bytes.new uncompressed_data_len)
      else
        io.read_fully(packet_bytes = Bytes.new io.read_var_int)
      end
    end
    packet_bytes
  rescue e
    disconnect "IO Error: #{e.message}"
    raise_without_backtrace e
  end

  # Protocol-aware packet decoding for clientbound packets
  def self.decode_clientbound_packet(
    packet_bytes : Bytes,
    protocol_state : ProtocolState,
    protocol_version : UInt32,
  ) : Clientbound::Packet
    Minecraft::IO::Memory.new(packet_bytes).try do |pkt_io|
      pkt_id = pkt_io.read_var_int.to_u32

      pkt_type = protocol_state.get_clientbound_packet(pkt_id, protocol_version)

      # Log specific packets based on LOG_PACKET env var (e.g., LOG_PACKET=72 or LOG_PACKET=0x72 or LOG_PACKET=72,73,74)
      if log_packet_ids = ENV["LOG_PACKET"]?
        packet_ids_to_log = log_packet_ids.split(",").compact_map do |id_str|
          cleaned = id_str.strip
          if cleaned.starts_with?("0x") || cleaned.starts_with?("0X")
            cleaned[2..].to_u32?(16)
          else
            cleaned.to_u32?
          end
        end

        if packet_ids_to_log.includes?(pkt_id)
          packet_name = pkt_type ? pkt_type.name : "Unknown (0x#{pkt_id.to_s(16).upcase})"
          packet_hex = "0x#{pkt_id.to_s(16).upcase.rjust(2, '0')}"
          Log.warn { "Logged packet #{packet_name} (#{packet_hex}) in #{protocol_state.name} state for protocol #{protocol_version}" }
          Log.warn { "Packet bytes (#{packet_bytes.size} bytes): #{packet_bytes.hexstring}" }
        end
      end

      unless pkt_type && pkt_type.responds_to? :read
        return Clientbound::RawPacket.new(packet_bytes)
      end

      begin
        result = pkt_type.read pkt_io
        result
      rescue ex
        # Log detailed error information for packet parsing failures
        packet_name = pkt_type.name
        packet_hex = "0x#{pkt_id.to_s(16).upcase.rjust(2, '0')}"

        Log.warn { "Failed to parse clientbound packet #{packet_name} (#{packet_hex}) in #{protocol_state.name} state for protocol #{protocol_version}: #{ex.message}" }
        Log.warn { "Packet bytes (#{packet_bytes.size} bytes): #{packet_bytes.hexstring}" }
        Log.warn { "Exception: #{ex.class}: #{ex.message}" }
        Log.warn { "Stack trace:\n#{ex.backtrace?.try(&.join("\n")) || "No backtrace available"}" }

        # Return a raw packet as fallback to prevent connection loss
        Clientbound::RawPacket.new(packet_bytes)
      end
    end
  end

  # Protocol-aware packet decoding for serverbound packets
  def self.decode_serverbound_packet(
    packet_bytes : Bytes,
    protocol_state : ProtocolState,
    protocol_version : UInt32,
  ) : Serverbound::Packet
    Minecraft::IO::Memory.new(packet_bytes).try do |pkt_io|
      pkt_id = pkt_io.read_var_int.to_u32

      pkt_type = protocol_state.get_serverbound_packet(pkt_id, protocol_version)

      unless pkt_type && pkt_type.responds_to? :read
        return Serverbound::RawPacket.new(packet_bytes)
      end
      pkt_type.read pkt_io
    end
  end

  def send_packet(packet : OutboundPacket)
    send_packet packet.write, packet.is_a?(Serverbound::AcknowledgeConfiguration)
  end

  # True once AcknowledgeConfiguration was written in the current PLAY session: no PLAY frame may follow it.
  def play_ended? : Bool
    @play_ended
  end

  def send_packet(packet_bytes : Bytes, ends_play : Bool = false)
    raise Rosegold::Client::NotConnected.new if close_reason

    @writers.add 1
    begin
      write_mutex.synchronize do
        raise Rosegold::Client::NotConnected.new unless writable?
        write_frame compressed_frame(packet_bytes)
        @play_ended = true if ends_play
      end
    ensure
      @writers.sub 1
    end
  rescue e : Rosegold::Client::NotConnected
    raise e
  rescue e
    disconnect "IO Error: #{e.message}"
    raise_without_backtrace e
  end

  # Builds the packet under the write lock so state captured by `build` cannot
  # go stale behind another writer; `written` runs under the lock after the
  # frame is written and is skipped if the write raises. An error from `build`
  # or `written` propagates without closing the connection; a write failure
  # closes it and raises, so delivery is unknown. `ready` is rechecked under the
  # lock. Returns false if `ready` declines, `build` returns nil, or either
  # callback leaves the connection closed or unusable. `settled` runs last
  # under the lock, even if a callback or the write raised.
  def send_packet(build : (-> Bytes) | (-> Bytes?), written : -> Nil, ready : -> Bool, settled : (-> Nil)? = nil) : Bool
    raise Rosegold::Client::NotConnected.new if close_reason
    sent = false
    failure = nil

    @writers.add 1
    begin
      write_mutex.synchronize do
        begin
          if writable? && ready.call
            next unless bytes = build.call
            frame = compressed_frame(bytes)
            next unless writable?
            begin
              write_frame frame
            rescue e
              failure = e
            end
            unless failure
              sent = true
              written.call
            end
          end
        ensure
          settled.try &.call
        end
      end
    ensure
      @writers.sub 1
    end
    if failure
      disconnect "IO Error: #{failure.message}"
      raise_without_backtrace failure
    end
    sent
  end

  # Writes only if no other writer is active and the guard still approves while
  # the write lock is held. Never waits behind a queued writer and never retries.
  # A guard that raises refuses without closing the connection. A write failure
  # closes the connection and raises; delivery is then unknown. `written` runs
  # under the lock after a successful write.
  def try_send_packet(packet : OutboundPacket, written : (-> Nil)? = nil, & : -> Bool) : SendResult
    raise Rosegold::Client::NotConnected.new if close_reason

    packet_bytes = packet.write
    result = SendResult::Busy
    begin
      if @writers.add(1) == 0
        write_mutex.synchronize do
          approved = begin
            writable? && yield && writable?
          rescue
            false
          end
          if !approved
            result = SendResult::Refused
          else
            write_frame compressed_frame(packet_bytes)
            result = SendResult::Sent
            written.try &.call
          end
        end
      end
    ensure
      @writers.sub 1
    end
    result
  rescue e
    disconnect "IO Error: #{e.message}"
    raise_without_backtrace e
  end

  # Whether the connection is open and no write to it has failed.
  def writable? : Bool
    !close_reason && !@write_failed
  end

  # A failed write marks the stream unusable while the write lock is still held,
  # so no queued writer reaches it. Callers disconnect only after releasing the
  # lock: `Disconnected` listeners run synchronously and may wait on a writer.
  private def write_frame(bytes_compressed : Bytes) : Nil
    io.write bytes_compressed.size.to_u32
    io.write bytes_compressed
    io.flush
  rescue e
    @write_failed = true
    raise e
  end

  private def compressed_frame(packet_bytes : Bytes) : Bytes
    threshold = @outbound_compression_threshold
    return packet_bytes unless threshold

    Minecraft::IO::Memory.new.tap do |buffer|
      size = packet_bytes.size

      if size >= threshold
        buffer.write size.to_u32

        Compress::Zlib::Writer.open(buffer) do |zlib|
          zlib.write packet_bytes
        end
      else
        buffer.write 0_u32
        buffer.write packet_bytes
      end
    end.to_slice
  end
end
