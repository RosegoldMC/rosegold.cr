require "../spec_helper"
require "../support/auth_http"

private class LoginOptionsIO < IO
  include Minecraft::IO

  getter input = IO::Memory.new
  getter output = IO::Memory.new
  getter? closed = false

  def read(slice : Bytes) : Int32
    input.read(slice)
  end

  def write(slice : Bytes) : Nil
    output.write(slice)
  end

  def close
    @closed = true
  end
end

private class LoginOptionsClient < Rosegold::Client
  def initialize(io : LoginOptionsIO, version : UInt32)
    super("localhost")
    @connection = Rosegold::Connection::Client.new(io, Rosegold::ProtocolState::LOGIN, version, self)
    self.current_protocol_state = Rosegold::ProtocolState::LOGIN
    player.username = "TestBot"
  end

  def receive
    read_packet
  end

  def self.with_prerelease(&)
    previous = Rosegold::Client.protocol_version
    explicit = Rosegold::Client.protocol_version_explicit?
    begin
      Rosegold::Client.protocol_version = 1073742175_u32
      yield
    ensure
      Rosegold::Client.reset_protocol_version!
      if explicit
        Rosegold::Client.protocol_version = previous
      else
        Rosegold::Client.detected_protocol_version = previous
      end
    end
  end
end

private def login_options_cipher(key, iv, encrypt)
  cipher = OpenSSL::Cipher.new("aes-128-cfb8")
  encrypt ? cipher.encrypt : cipher.decrypt
  cipher.key = key
  cipher.iv = iv
  cipher
end

private def login_compressed_frame(payload)
  compressed = IO::Memory.new
  Compress::Zlib::Writer.open(compressed, &.write(payload))
  frame = Minecraft::IO::Memory.new
  frame.write(payload.size.to_u32)
  frame.write(compressed.to_slice)
  result = Minecraft::IO::Memory.new
  result.write(frame.size.to_u32)
  result.write(frame.to_slice)
  result.to_slice
end

Spectator.describe "Login connection options" do
  it "posts the prerelease authentication digest to the session fixture" do
    request = Rosegold::Clientbound::EncryptionRequest.new("server", "public-key", Bytes.empty, true)
    response = Rosegold::Serverbound::EncryptionResponse.new(request, "synthetic-profile", "synthetic-token", authentication_digest: "independent-prerelease-digest")
    AuthSpec.transport = ->(method : String, url : String) do
      expect(method).to eq("POST")
      expect(url).to eq("https://sessionserver.mojang.com/session/minecraft/join")
      HTTP::Client::Response.new(204)
    end

    response.send_join_request!

    body = JSON.parse(AuthSpec.last_body || raise "No session join request body")
    expect(body["serverId"].as_s).to eq("independent-prerelease-digest")
    expect(body["selectedProfile"].as_s).to eq("synthetic-profile")
    expect(body["accessToken"].as_s).to eq("synthetic-token")
  ensure
    AuthSpec.reset
  end

  it "does not inspect credentials or legacy key material in SEND logs" do
    request = Rosegold::Clientbound::EncryptionRequest.new("server", "public-key", Bytes.empty)
    [nil, "sensitive-digest"].each do |authentication_digest|
      response = Rosegold::Serverbound::EncryptionResponse.new(request, "sensitive-profile", "sensitive-token", authentication_digest: authentication_digest)
      response.shared_secret = "sensitive-secret".to_slice
      expect("[LOGIN] SEND #{response}").to eq("[LOGIN] SEND EncryptionResponse")
      expect(response.inspect).to eq("EncryptionResponse")
    end
  end

  it "acknowledges using old framing before enabling compression, including threshold zero" do
    [0_u32, 256_u32].each do |threshold|
      io = LoginOptionsIO.new
      connection = Rosegold::Connection::Client.new(io, Rosegold::ProtocolState::LOGIN, 1073742175_u32)
      connection.apply_login_options(Rosegold::Serverbound::RawPacket.new(Bytes[5]), threshold)
      expect(io.output.to_slice).to eq(Bytes[1, 5])
      expect(connection.inbound_compression_threshold).to eq(threshold)
      expect(connection.outbound_compression_threshold).to eq(threshold)
      connection.send_packet(Rosegold::Serverbound::RawPacket.new(Bytes[7, 8]))
      frame = Minecraft::IO::Memory.new(io.output.to_slice[2..])
      frame.read_var_int
      if threshold == 0
        expect(frame.read_var_int).to eq(2_u32)
        decoded = Bytes.new(2)
        Compress::Zlib::Reader.new(frame).read_fully(decoded)
        expect(decoded).to eq(Bytes[7, 8])
      else
        expect(frame.read_var_int).to eq(0_u32)
        expect(frame.read_byte).to eq(7_u8)
        expect(frame.read_byte).to eq(8_u8)
      end
    end
  end

  it "uses directional keys and leaves the acknowledgement unencrypted" do
    inbound_key = Bytes.new(16, 0x11_u8)
    inbound_iv = Bytes.new(16, 0x22_u8)
    outbound_key = Bytes.new(16, 0x33_u8)
    outbound_iv = Bytes.new(16, 0x44_u8)
    io = LoginOptionsIO.new
    connection = Rosegold::Connection::Client.new(io, Rosegold::ProtocolState::LOGIN, 1073742175_u32)
    connection.apply_login_options(Rosegold::Serverbound::RawPacket.new(Bytes[5]), nil, {inbound_key, inbound_iv, outbound_key, outbound_iv})
    expect(io.output.to_slice).to eq(Bytes[1, 5])
    connection.send_packet(Rosegold::Serverbound::RawPacket.new(Bytes[7, 8]))
    expect(login_options_cipher(outbound_key, outbound_iv, false).update(io.output.to_slice[2..])).to eq(Bytes[2, 7, 8])
    encrypted = login_options_cipher(inbound_key, inbound_iv, true).update(Bytes[2, 9, 10])
    io.input.write(encrypted)
    io.input.rewind
    expect(connection.read_raw_packet).to eq(Bytes[9, 10])
  end

  it "handles a compression barrier after an encrypted login acknowledgement" do
    key = Bytes.new(16, 0x55_u8)
    iv = Bytes.new(16, 0x66_u8)
    io = LoginOptionsIO.new
    connection = Rosegold::Connection::Client.new(io, Rosegold::ProtocolState::LOGIN, 1073742175_u32)
    connection.apply_login_options(Rosegold::Serverbound::RawPacket.new(Bytes[5]), nil, {key, iv, key, iv})
    connection.apply_login_options(Rosegold::Serverbound::RawPacket.new(Bytes[3]), 0_u32)
    connection.send_packet(Rosegold::Serverbound::RawPacket.new(Bytes[7, 8]))
    decrypted = login_options_cipher(key, iv, false).update(io.output.to_slice[2..])
    expect(decrypted[0, 2]).to eq(Bytes[1, 3])
    expect(decrypted[2..]).to eq(login_compressed_frame(Bytes[7, 8]))
    io.input.write(login_options_cipher(key, iv, true).update(login_compressed_frame(Bytes[9, 10])))
    io.input.rewind
    expect(connection.read_raw_packet).to eq(Bytes[9, 10])
  end

  it "keeps the all-version default on 26.3" do
    expect(Rosegold::Client::SUPPORTED_PROTOCOLS).to contain(1073742175_u32)
    expect(Rosegold::Client::LATEST_PROTOCOL).to eq(777_u32)
  end

  it "negotiates prerelease keys and compression across coalesced frames" do
    LoginOptionsClient.with_prerelease do
      io = LoginOptionsIO.new
      version = Rosegold::Client.protocol_version
      client = LoginOptionsClient.new(io, version)
      server = Rosegold::Auth::SessionKeyExchange.new("", version.to_i32, -1_i64, false, Rosegold::Auth::SessionKeyExchange::Side::A)
      challenge = Minecraft::IO::Memory.new
      challenge.write 1_u32
      challenge.write_full(-1_i64)
      challenge.write ""
      challenge.write server.public_key.size.to_u32
      challenge.write server.public_key
      challenge.write false
      io.input.write_byte(challenge.size.to_u8)
      io.input.write(challenge.to_slice)
      io.input.rewind
      client.receive

      response = Minecraft::IO::Memory.new(io.output.to_slice)
      expect(response.read_var_int).to eq((response.size - response.pos).to_u32)
      expect(response.read_var_int).to eq(1_u32)
      client_key = response.read_var_bytes
      signature = Bytes.new(32)
      response.read_fully(signature)
      expect(response.pos).to eq(response.size)
      server_keys = server.create_session_keys(client_key, "TestBot")
      server_keys.verify_integrity!(signature)
      key_response_end = io.output.size

      finished = Minecraft::IO::Memory.new
      finished.write 2_u32
      finished.write UUID.new("00000000-0000-0000-0000-000000000001")
      finished.write "TestBot"
      finished.write 0_u32
      finished.write UUID.new("00000000-0000-0000-0000-000000000002")
      finished.write 2_u8
      cipher = login_options_cipher(server_keys.outbound_key, server_keys.outbound_iv, true)
      io.input.clear
      io.input.write(Bytes[2, 6, 1])
      io.input.write(cipher.update(Bytes[2, 3, 0]))
      io.input.write(cipher.update(Bytes[finished.size.to_u8]))
      io.input.write(cipher.update(finished.to_slice))
      io.input.write(cipher.update(login_compressed_frame(Bytes[0x15, 0x00])))
      io.input.rewind

      client.receive
      expect(io.output.to_slice[key_response_end, 2]).to eq(Bytes[1, 5])
      client.receive
      expect(client.pending_login_compression).to eq(0_u32)
      expect(client.connection.inbound_compression_threshold).to be_nil
      client.receive
      expect(client.current_protocol_state).to eq(Rosegold::ProtocolState::CONFIGURATION)
      expect(client.pending_login_compression).to be_nil
      expect(client.pending_login_encryption).to be_nil
      expect(client.player.uuid).to eq(UUID.new("00000000-0000-0000-0000-000000000001"))
      acknowledgement = login_options_cipher(server_keys.inbound_key, server_keys.inbound_iv, false).update(io.output.to_slice[(key_response_end + 2)..])
      expect(acknowledgement).to eq(Bytes[1, 3])
      expect(client.connection.read_raw_packet).to eq(Bytes[0x15, 0x00])
    end
  end

  it "rejects option activation without a staged compression threshold" do
    LoginOptionsClient.with_prerelease do
      io = LoginOptionsIO.new
      client = LoginOptionsClient.new(io, Rosegold::Client.protocol_version)
      io.input.write(Bytes[2, 6, 2])
      io.input.rewind
      expect { client.receive }.to raise_error(IO::Error, "Login compression threshold was not provided")
      expect(io.output.to_slice).to be_empty
      expect(client.connected?).to be_falsey
    end
  end

  it "keeps legacy threshold zero uncompressed" do
    io = LoginOptionsIO.new
    connection = Rosegold::Connection::Client.new(io, Rosegold::ProtocolState::LOGIN, 777_u32)
    connection.compression_threshold = 0_u32
    connection.send_packet(Rosegold::Serverbound::RawPacket.new(Bytes[7, 8]))
    expect(io.output.to_slice).to eq(Bytes[2, 7, 8])
  end
end
