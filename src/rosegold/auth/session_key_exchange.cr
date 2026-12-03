require "openssl_ext"
require "openssl/hmac"

lib LibCrypto
  fun rosegold_obj_txt2nid = OBJ_txt2nid(name : LibC::Char*) : LibC::Int
  fun rosegold_pkey_ctx_new_id = EVP_PKEY_CTX_new_id(id : LibC::Int, engine : Engine) : EVP_PKEY_CTX
  fun rosegold_pkey_keygen_init = EVP_PKEY_keygen_init(ctx : EVP_PKEY_CTX) : LibC::Int
  fun rosegold_pkey_keygen = EVP_PKEY_keygen(ctx : EVP_PKEY_CTX, key : EvpPKey**) : LibC::Int
  fun rosegold_pkey_new_raw_private_key = EVP_PKEY_new_raw_private_key(id : LibC::Int, engine : Engine, key : UInt8*, length : LibC::SizeT) : EvpPKey*
  fun rosegold_i2d_pubkey = i2d_PUBKEY(key : EvpPKey*, output : UInt8**) : LibC::Int
  fun rosegold_crypto_memcmp = CRYPTO_memcmp(a : Void*, b : Void*, length : LibC::SizeT) : LibC::Int
end

module Rosegold::Auth
  class SessionKeyExchange
    class Error < Exception
    end

    enum Side
      A
      B
    end

    class KeyPair
      @key : LibCrypto::EvpPKey*

      def initialize
        @key = Pointer(LibCrypto::EvpPKey).null
        context = LibCrypto.rosegold_pkey_ctx_new_id(self.class.curve_id, nil)
        raise Error.new("X25519 key generation is unavailable") if context.null?
        begin
          raise Error.new("X25519 key generation failed") unless LibCrypto.rosegold_pkey_keygen_init(context) == 1 && LibCrypto.rosegold_pkey_keygen(context, pointerof(@key)) == 1
        ensure
          LibCrypto.evp_pkey_ctx_free(context)
        end
      end

      def initialize(private_key : Bytes)
        @key = Pointer(LibCrypto::EvpPKey).null
        raise Error.new("X25519 private keys must contain 32 bytes") unless private_key.size == 32
        @key = LibCrypto.rosegold_pkey_new_raw_private_key(self.class.curve_id, nil, private_key, private_key.size)
        raise Error.new("X25519 private key import failed") if @key.null?
      end

      def finalize
        LibCrypto.evp_pkey_free(@key) unless @key.null?
      end

      def self.curve_id : Int32
        id = LibCrypto.rosegold_obj_txt2nid("X25519")
        raise Error.new("X25519 is unavailable in this OpenSSL provider") if id == 0
        id
      end

      def public_key : Bytes
        self.class.encode_public_key(@key)
      end

      def shared_secret(peer_public_key : Bytes) : Bytes
        peer = self.class.decode_public_key(peer_public_key)
        context = LibCrypto.evp_pkey_ctx_new(@key, nil)
        begin
          raise Error.new("X25519 agreement is unavailable") if context.null?
          raise Error.new("X25519 agreement initialization failed") unless LibCrypto.evp_pkey_derive_init(context) == 1 && LibCrypto.evp_pkey_derive_set_peer(context, peer) == 1
          secret = Bytes.new(32)
          length = LibC::SizeT.new(secret.size)
          raise Error.new("X25519 agreement failed (invalid or low-order peer key)") unless LibCrypto.evp_pkey_derive(context, secret, pointerof(length)) == 1 && length == 32
          secret
        ensure
          LibCrypto.evp_pkey_ctx_free(context) unless context.null?
          LibCrypto.evp_pkey_free(peer)
        end
      end

      def self.normalize_public_key(encoded : Bytes) : Bytes
        key = decode_public_key(encoded)
        begin
          encode_public_key(key)
        ensure
          LibCrypto.evp_pkey_free(key)
        end
      end

      protected def self.decode_public_key(encoded : Bytes) : LibCrypto::EvpPKey*
        expected_curve = curve_id
        cursor = encoded.to_unsafe
        key = LibCrypto.d2i_pubkey(nil, pointerof(cursor), encoded.size)
        raise Error.new("Invalid X25519 DER public key") if key.null?
        unless cursor == encoded.to_unsafe + encoded.size && LibCrypto.evp_pkey_id(key) == expected_curve
          LibCrypto.evp_pkey_free(key)
          raise Error.new("Expected a complete X25519 DER public key")
        end
        key
      end

      protected def self.encode_public_key(key : LibCrypto::EvpPKey*) : Bytes
        length = LibCrypto.rosegold_i2d_pubkey(key, nil)
        raise Error.new("X25519 public key encoding failed") unless length > 0
        bytes = Bytes.new(length)
        cursor = bytes.to_unsafe
        raise Error.new("X25519 public key encoding failed") unless LibCrypto.rosegold_i2d_pubkey(key, pointerof(cursor)) == length
        bytes
      end
    end

    getter public_key : Bytes

    def initialize(@own_name : String, @protocol_version : Int32, @salt : Int64, @authentication_requested : Bool, @side : Side = Side::B, @key_pair : KeyPair = KeyPair.new)
      @public_key = @key_pair.public_key
    end

    def create_session_keys(peer_public_key : Bytes, peer_name : String) : SessionKeys
      peer_public_key = KeyPair.normalize_public_key(peer_public_key)
      shared_secret = @key_pair.shared_secret(peer_public_key)
      a_name, b_name = @side.a? ? {@own_name, peer_name} : {peer_name, @own_name}
      a_key, b_key = @side.a? ? {@public_key, peer_public_key} : {peer_public_key, @public_key}
      SessionKeys.new(@protocol_version, @salt, @authentication_requested, @side, a_name, b_name, a_key, b_key, shared_secret)
    end
  end

  class SessionKeys
    getter inbound_key : Bytes
    getter outbound_key : Bytes
    getter inbound_iv : Bytes
    getter outbound_iv : Bytes
    getter authentication_digest : String
    getter integrity_digest : Bytes

    def initialize(protocol_version : Int32, salt : Int64, authentication_requested : Bool, side : SessionKeyExchange::Side, a_name : String, b_name : String, a_key : Bytes, b_key : Bytes, shared_secret : Bytes)
      extract_salt = IO::Memory.new
      extract_salt.write_bytes(salt, IO::ByteFormat::BigEndian)
      [3195254534265565831_i64, 8302438179253405948_i64, 6794457759077931664_i64].each { |value| extract_salt.write_bytes(value, IO::ByteFormat::BigEndian) }
      prk = hmac(extract_salt.to_slice, shared_secret)
      auth_params = "a=#{a_name};b=#{b_name}"
      connection_params = "#{auth_params};protocol=#{protocol_version}"
      a_to_b = expand(prk, "a_to_b;#{connection_params}", 16)
      b_to_a = expand(prk, "b_to_a;#{connection_params}", 16)
      auth_key = expand(prk, "authenticate;#{auth_params}", 32)
      integrity_key = expand(prk, "verify;#{auth_params}", 32)
      authentication_input = IO::Memory.new
      authentication_input.write(a_key)
      authentication_input.write_byte(43)
      authentication_input.write(b_key)
      @authentication_digest = base32hex(hmac(auth_key, authentication_input.to_slice)[0, 25])
      integrity_input = IO::Memory.new
      integrity_input.write_bytes(protocol_version, IO::ByteFormat::BigEndian)
      integrity_input.write_byte(43)
      integrity_input.write_bytes(salt, IO::ByteFormat::BigEndian)
      integrity_input.write_byte(43)
      integrity_input.write_byte(authentication_requested ? 1_u8 : 2_u8)
      integrity_input.write_byte(43)
      integrity_input.write(a_name.to_slice)
      integrity_input.write_byte(43)
      integrity_input.write(a_key)
      integrity_input.write_byte(43)
      integrity_input.write(b_name.to_slice)
      integrity_input.write_byte(43)
      integrity_input.write(b_key)
      @integrity_digest = hmac(integrity_key, integrity_input.to_slice)
      server_iv, client_iv = stream_ivs(@integrity_digest)
      @inbound_key, @outbound_key = side.b? ? {a_to_b, b_to_a} : {b_to_a, a_to_b}
      @inbound_iv, @outbound_iv = side.b? ? {server_iv, client_iv} : {client_iv, server_iv}
    end

    def verify_integrity!(digest : Bytes) : Nil
      unless digest.size == @integrity_digest.size && LibCrypto.rosegold_crypto_memcmp(digest, @integrity_digest, digest.size) == 0
        raise SessionKeyExchange::Error.new("Session key integrity verification failed")
      end
    end

    private def hmac(key : Bytes, input : Bytes) : Bytes
      output = Bytes.new(32)
      result = LibCrypto.hmac(OpenSSL::Algorithm::SHA256.to_evp, key, key.size, input, input.size, output, out length)
      raise SessionKeyExchange::Error.new("Session HMAC-SHA256 failed") if result.null? || length != 32
      output
    end

    private def expand(prk : Bytes, context : String, size : Int32) : Bytes
      hmac(prk, (context + "\u0001").to_slice)[0, size]
    end

    private def base32hex(bytes : Bytes) : String
      alphabet = "0123456789ABCDEFGHIJKLMNOPQRSTUV"
      String.build do |output|
        buffer = 0_u32
        bits = 0
        bytes.each do |byte|
          buffer = (buffer << 8) | byte
          bits += 8
          while bits >= 5
            bits -= 5
            output << alphabet[((buffer >> bits) & 31).to_i]
          end
        end
      end
    end

    private def stream_ivs(digest : Bytes) : {Bytes, Bytes}
      # Minecraft StreamCryptoUtils requires java.util.Random seeded by signed Arrays.hashCode bytes.
      hash = 1_i32
      digest.each { |byte| hash = (hash &* 31) &+ byte.to_i8!.to_i32 }
      state = (hash.to_i64.to_u64! ^ 0x5DEECE66D_u64) & ((1_u64 << 48) - 1)
      ivs = Array(Bytes).new(2) do
        Bytes.new(16).tap do |initialization_vector|
          4.times do |word|
            state = (state &* 0x5DEECE66D_u64 &+ 11) & ((1_u64 << 48) - 1)
            value = (state >> 16).to_u32
            4.times { |byte| initialization_vector[word * 4 + byte] = (value >> (byte * 8)).to_u8! }
          end
        end
      end
      {ivs[0], ivs[1]}
    end
  end
end
