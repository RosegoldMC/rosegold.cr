# Sends one command to a Minecraft server over RCON and prints the reply.
#
# Usage: crystal run script/rcon.cr -- PORT PASSWORD COMMAND
require "socket"

module RCON
  AUTH    = 3
  COMMAND = 2

  def self.write_packet(io : IO, request_id : Int32, kind : Int32, body : String) : Nil
    payload = IO::Memory.new
    payload.write_bytes(request_id, IO::ByteFormat::LittleEndian)
    payload.write_bytes(kind, IO::ByteFormat::LittleEndian)
    payload << body
    payload.write_byte(0_u8)
    payload.write_byte(0_u8)
    io.write_bytes(payload.size.to_i32, IO::ByteFormat::LittleEndian)
    io.write(payload.to_slice)
    io.flush
  end

  def self.read_packet(io : IO) : {Int32, String}
    length = io.read_bytes(Int32, IO::ByteFormat::LittleEndian)
    raise "RCON packet too short: #{length} bytes" if length < 10
    request_id = io.read_bytes(Int32, IO::ByteFormat::LittleEndian)
    io.read_bytes(Int32, IO::ByteFormat::LittleEndian) # packet type
    body = Bytes.new(length - 8)
    io.read_fully(body)
    {request_id, String.new(body[0, body.size - 2])}
  end
end

abort "Usage: crystal run script/rcon.cr -- PORT PASSWORD COMMAND" unless ARGV.size == 3

port, password, command = ARGV[0].to_i, ARGV[1], ARGV[2]
socket = TCPSocket.new("127.0.0.1", port, connect_timeout: 30.seconds)
begin
  socket.read_timeout = 30.seconds
  RCON.write_packet(socket, 1, RCON::AUTH, password)
  request_id, _ = RCON.read_packet(socket)
  abort "RCON authentication failed" if request_id == -1
  RCON.write_packet(socket, 2, RCON::COMMAND, command)
  puts RCON.read_packet(socket)[1]
ensure
  socket.close
end
