require "http/client"
require "json"
require "../../../minecraft/digest"
require "../packet"

class Rosegold::Serverbound::EncryptionResponse < Rosegold::Serverbound::Packet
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
    encryption_request : Rosegold::Clientbound::EncryptionRequest,
    shared_secret : Bytes,
    uuid : String,
    access_token : String

  def initialize(
    @encryption_request : Rosegold::Clientbound::EncryptionRequest,
    @uuid : String,
    @access_token : String,
    @cache_reused : Bool = false,
    @session_public_key : Bytes? = nil,
    @integrity_digest : Bytes? = nil,
    @authentication_digest : String? = nil,
  )
    @shared_secret = Random::Secure.random_bytes(16)
  end

  def to_s(io : ::IO) : Nil
    io << "EncryptionResponse"
  end

  def inspect(io : ::IO) : Nil
    to_s(io)
  end

  def digest
    if value = @authentication_digest
      return value
    end
    Minecraft::Digest.hexdigest do |digest|
      digest << encryption_request.server_id
      digest << shared_secret
      digest << encryption_request.public_key
    end
  end

  def send_join_request!
    response = send_join_request
    return if response.status_code == 204

    rejected = response.status_code == 401 || response.status_code == 403
    Minecraft::Auth.invalidate_access_token(access_token) if rejected
    failure = Minecraft::Auth.failure("session_join", response, "Minecraft session join failed (HTTP #{response.status_code})")
    failure.refresh_cached_token = @cache_reused && rejected && failure.retry_after.nil?
    raise failure
  rescue error : IO::Error | Socket::Error | OpenSSL::SSL::Error
    raise Minecraft::AuthenticationError.new("Minecraft session join is temporarily unavailable", phase: "session_join", transient: true)
  end

  private def send_join_request
    HTTP::Client.post(
      "https://sessionserver.mojang.com/session/minecraft/join",
      headers: HTTP::Headers{
        "Content-Type" => "application/json",
      },
      body: {
        "accessToken":     access_token,
        "selectedProfile": uuid,
        "serverId":        digest,
      }.to_json
    )
  end

  def write : Bytes
    if encryption_request.should_authenticate
      send_join_request!
    end

    if Client.protocol_version == 1073742175_u32
      public_key = @session_public_key || raise "Missing X25519 public key"
      signature = @integrity_digest || raise "Missing login integrity digest"
      raise "Invalid X25519 public key length" unless 1 <= public_key.size <= 128
      raise "Invalid login integrity digest length" unless signature.size == 32
      return Minecraft::IO::Memory.new.tap do |buffer|
        buffer.write self.class.packet_id_for_protocol(Client.protocol_version)
        buffer.write public_key.size.to_u32
        buffer.write public_key
        buffer.write signature
      end.to_slice
    end

    OpenSSL::PKey::RSA.new(IO::Memory.new("-----BEGIN PUBLIC KEY-----\n" + Base64.encode(encryption_request.public_key) + "-----END PUBLIC KEY-----\n")).try do |key|
      Minecraft::IO::Memory.new.tap do |buffer|
        buffer.write self.class.packet_id_for_protocol(Client.protocol_version)

        key.public_encrypt(shared_secret).try do |encrypted_secret|
          buffer.write encrypted_secret.size.to_u32
          buffer.write encrypted_secret
        end

        key.public_encrypt(encryption_request.verify_token).try do |encrypted_nonce|
          buffer.write encrypted_nonce.size.to_u32
          buffer.write encrypted_nonce
        end
      end.to_slice
    end
  end
end
