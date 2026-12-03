require "../packet"

class Rosegold::Clientbound::ChunkBatchFinished < Rosegold::Clientbound::Packet
  include Rosegold::Packets::ProtocolMapping
  packet_ids({
           772_u32 => 0x0B_u32, # MC 1.21.8
           774_u32 => 0x0B_u32, # MC 1.21.11
           773_u32 => 0x0B_u32, # MC 1.21.9
           775_u32 => 0x0B_u32, # MC 26.1
           776_u32 => 0x0B_u32, # MC 26.2
           777_u32 => 0x0B_u32,
    1073742175_u32 => 0x0C_u32,
  })

  property batch_size : Int32

  def initialize(@batch_size : Int32); end

  def write : Bytes
    Minecraft::IO::Memory.new.tap do |buffer|
      buffer.write self.class.packet_id_for_protocol(Client.protocol_version)
      buffer.write batch_size
    end.to_slice
  end

  def self.read(io)
    batch_size = io.read_var_int.to_i32
    self.new(batch_size)
  end

  def callback(client)
    # Calculate elapsed time since batch start
    start_time = client.chunk_batch_start_time
    return unless start_time

    end_time = Time.utc
    duration_ms = (end_time - start_time).total_milliseconds

    # Calculate milliseconds per chunk
    millis_per_chunk = batch_size > 0 ? duration_ms / batch_size : 0.0

    # Add this sample to the client's batch timing history
    client.add_chunk_batch_sample(millis_per_chunk, batch_size)

    # Calculate desired chunks per tick (25 / millisPerChunk)
    # Use 25 instead of 50 to use only half bandwidth
    chunks_per_tick = millis_per_chunk > 0 ? 25.0 / millis_per_chunk : 25.0

    # Send acknowledgment to server
    client.send_packet! Rosegold::Serverbound::ChunkBatchReceived.new(chunks_per_tick.to_f32)

    # Reset batch start time
    client.chunk_batch_start_time = nil
  end
end
