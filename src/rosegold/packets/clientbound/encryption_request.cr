require "../packet"
require "../../auth/session_key_exchange"

class Rosegold::Clientbound::EncryptionRequest < Rosegold::Clientbound::Packet
  include Rosegold::Packets::ProtocolMapping
  packet_ids({
           772_u32 => 0x01_u32, # MC 1.21.8
           774_u32 => 0x01_u32, # MC 1.21.11
           773_u32 => 0x01_u32, # MC 1.21.9
           775_u32 => 0x01_u32, # MC 26.1
           776_u32 => 0x01_u32, # MC 26.2
           777_u32 => 0x01_u32,
    1073742175_u32 => 0x01_u32,
  })
  class_getter state = Rosegold::ProtocolState::LOGIN

  property \
    server_id : String,
    public_key : String,
    verify_token : Bytes,
    should_authenticate : Bool? = false

  property salt : Int64

  def initialize(@server_id, @public_key, @verify_token, @should_authenticate = false, @salt = 0_i64); end

  def self.read(packet)
    if Client.protocol_version == 1073742175_u32
      salt = packet.read_long
      server_id_length = packet.read_var_int
      raise "Server ID exceeds 60 UTF-8 bytes" if server_id_length > 60
      server_id_bytes = Bytes.new(server_id_length)
      packet.read_fully(server_id_bytes)
      server_id = String.new(server_id_bytes)
      unless server_id.valid_encoding? && server_id.each_char.sum { |character| character.ord > 0xffff ? 2 : 1 } <= 20
        raise "Invalid login server ID"
      end
      length = packet.read_var_int
      raise "Invalid X25519 public key length" unless 1 <= length <= 128
      public_key = Bytes.new(length)
      packet.read_fully(public_key)
      return new(server_id, String.new(public_key), Bytes.empty, packet.read_bool, salt)
    end
    self.new(
      packet.read_var_string,
      packet.read_var_string,
      packet.read_var_bytes,
      packet.read_bool
    )
  end

  def callback(client)
    if Client.protocol_version == 1073742175_u32
      raise Auth::SessionKeyExchange::Error.new("Login encryption keys are already pending") if client.pending_login_encryption
      username = client.player.username || raise Auth::SessionKeyExchange::Error.new("Missing login username")
      exchange = Auth::SessionKeyExchange.new(username, Client.protocol_version.to_i32, salt, !!should_authenticate)
      keys = exchange.create_session_keys(public_key.to_slice, server_id)
      response = Serverbound::EncryptionResponse.new(self, client.player.uuid.to_s, client.access_token, client.authentication_cache_reused?, exchange.public_key, keys.integrity_digest, keys.authentication_digest)
      client.send_packet! response
      client.successful_auth_phases << "session_join" if should_authenticate
      client.pending_login_encryption = {keys.inbound_key, keys.inbound_iv, keys.outbound_key, keys.outbound_iv}
      return
    end
    encryption_response = Serverbound::EncryptionResponse.new self, client.player.uuid.to_s, client.access_token, client.authentication_cache_reused?

    client.send_packet! encryption_response
    client.successful_auth_phases << "session_join" if should_authenticate

    client.connection.io = Minecraft::EncryptedTCPSocket.new \
      client.connection.io,
      "aes-128-cfb8",
      encryption_response.shared_secret,
      encryption_response.shared_secret
  rescue error : Auth::SessionKeyExchange::Error
    client.disconnect(error.message || "Login key exchange failed")
    raise IO::Error.new("Login key exchange failed", cause: error)
  end
end
