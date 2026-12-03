require "spectator"
require "../../src/rosegold/auth/session_key_exchange"

module SessionKeyExchangeSpec
  A_PRIVATE = "77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a".hexbytes
  B_PRIVATE = "5dab087e624a8a4b79e17f8b83800ee66f3bb1292618b6fd1c2f8b27ff88e0eb".hexbytes
  A_PUBLIC  = "302a300506032b656e0321008520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a".hexbytes
  B_PUBLIC  = "302a300506032b656e032100de9edb7d7b7dc1b4d35b61c2ece435373f8343c85b78674dadfc7e146f882b4f".hexbytes
  PROTOCOL  =             1073742135
  SALT      = -81985529216486896_i64

  def self.exchange(side : Rosegold::Auth::SessionKeyExchange::Side, authenticated : Bool = true, protocol : Int32 = PROTOCOL, salt : Int64 = SALT)
    key = Rosegold::Auth::SessionKeyExchange::KeyPair.new(side.a? ? A_PRIVATE : B_PRIVATE)
    name = side.a? ? "vector-server" : "vector-client-é"
    Rosegold::Auth::SessionKeyExchange.new(name, protocol, salt, authenticated, side, key)
  end

  def self.client_keys(authenticated : Bool = true, protocol : Int32 = PROTOCOL, salt : Int64 = SALT)
    exchange(Rosegold::Auth::SessionKeyExchange::Side::B, authenticated, protocol, salt).create_session_keys(A_PUBLIC, "vector-server")
  end
end

Spectator.describe Rosegold::Auth::SessionKeyExchange do
  it "matches the RFC 7748 X25519 key agreement vector in both directions" do
    a = Rosegold::Auth::SessionKeyExchange::KeyPair.new(SessionKeyExchangeSpec::A_PRIVATE)
    b = Rosegold::Auth::SessionKeyExchange::KeyPair.new(SessionKeyExchangeSpec::B_PRIVATE)
    expect(a.public_key).to eq(SessionKeyExchangeSpec::A_PUBLIC)
    expect(b.public_key).to eq(SessionKeyExchangeSpec::B_PUBLIC)
    expected = "4a5d9d5ba4ce2de1728e3bf480350f25e07e21c947d19e3376f09b3c1e161742"
    expect(a.shared_secret(b.public_key).hexstring).to eq(expected)
    expect(b.shared_secret(a.public_key).hexstring).to eq(expected)
  end

  it "matches the independent Java 25 HKDF, authentication, integrity, and IV vectors" do
    keys = SessionKeyExchangeSpec.client_keys
    expect(keys.inbound_key.hexstring).to eq("0d30d978301f7b2ef9240e0086bb2425")
    expect(keys.outbound_key.hexstring).to eq("927be49ecd56cf537eaf4de03d595405")
    expect(keys.authentication_digest).to eq("UBJ1BHLR298S7KQ073QBHVS1C7AI9D95GM5DP25P")
    expect(keys.integrity_digest.hexstring).to eq("e63a6c68aedf2864119059d22ea259ea65749aa1665f6800fa57e188601e98f2")
    expect(keys.inbound_iv.hexstring).to eq("6dff6f1d68ab9d39a203305af6683cb8")
    expect(keys.outbound_iv.hexstring).to eq("83e4c3a9fe0242546cd43cd6d91c2dc0")
    cipher = OpenSSL::Cipher.new("AES-128-CFB8")
    cipher.encrypt
    cipher.key = keys.inbound_key
    cipher.iv = keys.inbound_iv
    ciphertext = IO::Memory.new
    ciphertext.write(cipher.update("Minecraft session vector\u0000é"))
    ciphertext.write(cipher.final)
    expect(ciphertext.to_slice.hexstring).to eq("2c39ccae638cd7d59d0817df43372232668818bcebb7dfeef10fdd")
  end

  it "matches the independent 26.4-pre-3 session transcript" do
    keys = SessionKeyExchangeSpec.client_keys(protocol: 1073742175)
    expect(keys.inbound_key.hexstring).to eq("4fd61ab98f43ab446d50e23c29b8c1df")
    expect(keys.outbound_key.hexstring).to eq("1ead3fc9f50da6db8bbbf81702cfa423")
    expect(keys.authentication_digest).to eq("UBJ1BHLR298S7KQ073QBHVS1C7AI9D95GM5DP25P")
    expect(keys.integrity_digest.hexstring).to eq("3786f45e6b1080bb90bda2e504c399372eed7b6ec49e3ec7d2297faca4a11b4a")
    expect(keys.inbound_iv.hexstring).to eq("7b7da244d2ff1e9e84a8aaa1aac4fbc8")
    expect(keys.outbound_iv.hexstring).to eq("d14381f4982eb974c0e12c771fd7c359")
    cipher = OpenSSL::Cipher.new("AES-128-CFB8")
    cipher.encrypt
    cipher.key = keys.inbound_key
    cipher.iv = keys.inbound_iv
    expect(cipher.update("Minecraft session vector\u0000é").hexstring).to eq("49480782fefd7e7f3d11a0535e27d0f923b70c340be19a987d4767")
  end

  it "sign-extends a negative Java Arrays.hashCode seed when generating IVs" do
    keys = SessionKeyExchangeSpec.client_keys(salt: 0_i64)
    expect(keys.integrity_digest.hexstring).to eq("7b78cb9b6070848838523a6a315ff6073f2c239947ac2b5a602d6f0d1892ae50")
    expect(keys.inbound_iv.hexstring).to eq("655b4cc2da4ef364a0f6c1baaab22a00")
    expect(keys.outbound_iv.hexstring).to eq("ec796f57d69ff25a8110965278e42061")
  end

  it "assigns reciprocal client and server stream keys and IVs" do
    client = SessionKeyExchangeSpec.client_keys
    server = SessionKeyExchangeSpec.exchange(Rosegold::Auth::SessionKeyExchange::Side::A).create_session_keys(SessionKeyExchangeSpec::B_PUBLIC, "vector-client-é")
    expect(client.inbound_key).to eq(server.outbound_key)
    expect(client.outbound_key).to eq(server.inbound_key)
    expect(client.inbound_iv).to eq(server.outbound_iv)
    expect(client.outbound_iv).to eq(server.inbound_iv)
    expect(client.authentication_digest).to eq(server.authentication_digest)
    expect(client.integrity_digest).to eq(server.integrity_digest)
    expect(client.inbound_key).not_to eq(client.outbound_key)
    expect(client.inbound_iv).not_to eq(client.outbound_iv)
  end

  it "binds protocol, salt, authentication flag, and peer names to the prescribed digests" do
    original = SessionKeyExchangeSpec.client_keys
    unauthenticated = SessionKeyExchangeSpec.client_keys(false)
    expect(unauthenticated.integrity_digest.hexstring).to eq("315dba16de9a738ec88952c6fd16d20526759f476fe2f984141c1bb8e41567df")
    expect(unauthenticated.authentication_digest).to eq(original.authentication_digest)
    expect(unauthenticated.inbound_key).to eq(original.inbound_key)
    changed_protocol = SessionKeyExchangeSpec.client_keys(protocol: SessionKeyExchangeSpec::PROTOCOL + 1)
    expect(changed_protocol.authentication_digest).to eq(original.authentication_digest)
    expect(changed_protocol.integrity_digest).not_to eq(original.integrity_digest)
    expect(changed_protocol.inbound_key).not_to eq(original.inbound_key)
    changed_salt = SessionKeyExchangeSpec.client_keys(salt: 1_i64)
    expect(changed_salt.authentication_digest).not_to eq(original.authentication_digest)
    expect(changed_salt.integrity_digest).not_to eq(original.integrity_digest)
    changed_name = SessionKeyExchangeSpec.exchange(Rosegold::Auth::SessionKeyExchange::Side::B).create_session_keys(SessionKeyExchangeSpec::A_PUBLIC, "another-server")
    expect(changed_name.authentication_digest).not_to eq(original.authentication_digest)
    expect(changed_name.integrity_digest).not_to eq(original.integrity_digest)
  end

  it "verifies the entire integrity signature and rejects altered or truncated values" do
    keys = SessionKeyExchangeSpec.client_keys
    expect { keys.verify_integrity!(keys.integrity_digest.dup) }.not_to raise_error
    [0, 15, 31].each do |position|
      altered = keys.integrity_digest.dup
      altered[position] ^= 1
      expect { keys.verify_integrity!(altered) }.to raise_error(Rosegold::Auth::SessionKeyExchange::Error)
    end
    [Bytes.empty, keys.integrity_digest[0, 31], Bytes.new(33)].each do |invalid|
      expect { keys.verify_integrity!(invalid) }.to raise_error(Rosegold::Auth::SessionKeyExchange::Error)
    end
  end

  it "rejects malformed, truncated, trailing, and wrong-curve DER public keys" do
    exchange = SessionKeyExchangeSpec.exchange(Rosegold::Auth::SessionKeyExchange::Side::B)
    invalid_keys = [Bytes.empty, Bytes[1, 2, 3], SessionKeyExchangeSpec::A_PUBLIC[0, 43]]
    trailing = IO::Memory.new
    trailing.write(SessionKeyExchangeSpec::A_PUBLIC)
    trailing.write_byte(0)
    invalid_keys << trailing.to_slice
    invalid_keys << "302a300506032b65700321008520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a".hexbytes
    invalid_keys << "3042300506032b656f033900".hexbytes + Bytes.new(56, 1_u8)
    invalid_keys.each do |invalid|
      expect { exchange.create_session_keys(invalid, "server") }.to raise_error(Rosegold::Auth::SessionKeyExchange::Error)
    end
  end

  it "rejects low-order X25519 agreement instead of deriving keys from an all-zero secret" do
    exchange = SessionKeyExchangeSpec.exchange(Rosegold::Auth::SessionKeyExchange::Side::B)
    [0_u8, 1_u8].each do |coordinate|
      low_order = SessionKeyExchangeSpec::A_PUBLIC.dup
      low_order[12, 32].fill(0_u8)
      low_order[12] = coordinate
      expect { exchange.create_session_keys(low_order, "server") }.to raise_error(Rosegold::Auth::SessionKeyExchange::Error)
    end
  end

  it "generates fresh provider-backed keys and agrees without deterministic private inputs" do
    client = Rosegold::Auth::SessionKeyExchange.new("client", 1, 2_i64, true)
    server = Rosegold::Auth::SessionKeyExchange.new("server", 1, 2_i64, true, Rosegold::Auth::SessionKeyExchange::Side::A)
    expect(client.public_key).not_to eq(server.public_key)
    client_keys = client.create_session_keys(server.public_key, "server")
    server_keys = server.create_session_keys(client.public_key, "client")
    expect(client_keys.integrity_digest).to eq(server_keys.integrity_digest)
    expect(client_keys.outbound_key).to eq(server_keys.inbound_key)
  end

  it "rejects incorrectly sized private key inputs" do
    [0, 31, 33].each do |size|
      expect { Rosegold::Auth::SessionKeyExchange::KeyPair.new(Bytes.new(size)) }.to raise_error(Rosegold::Auth::SessionKeyExchange::Error)
    end
  end
end
