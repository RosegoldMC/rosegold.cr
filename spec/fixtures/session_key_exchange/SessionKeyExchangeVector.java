import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.security.KeyFactory;
import java.security.spec.NamedParameterSpec;
import java.security.spec.XECPrivateKeySpec;
import java.security.spec.X509EncodedKeySpec;
import java.util.Arrays;
import java.util.HexFormat;
import java.util.Random;
import javax.crypto.Cipher;
import javax.crypto.KDF;
import javax.crypto.KeyAgreement;
import javax.crypto.Mac;
import javax.crypto.SecretKey;
import javax.crypto.spec.HKDFParameterSpec;
import javax.crypto.spec.IvParameterSpec;

public class SessionKeyExchangeVector {
    static final HexFormat HEX = HexFormat.of();

    static byte[] concat(byte[]... values) {
        var output = new java.io.ByteArrayOutputStream();
        for (var value : values) output.writeBytes(value);
        return output.toByteArray();
    }

    static byte[] utf8(String value) {
        return value.getBytes(StandardCharsets.UTF_8);
    }

    static byte[] hmac(SecretKey key, byte[] input) throws Exception {
        var mac = Mac.getInstance("HmacSHA256");
        mac.init(key);
        return mac.doFinal(input);
    }

    static void print(String name, byte[] bytes) {
        System.out.println(name + "=" + HEX.formatHex(bytes));
    }

    public static void main(String[] args) throws Exception {
        byte[] aPrivate = HEX.parseHex("77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a");
        byte[] aPublic = HEX.parseHex("302a300506032b656e0321008520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a");
        byte[] bPublic = HEX.parseHex("302a300506032b656e032100de9edb7d7b7dc1b4d35b61c2ece435373f8343c85b78674dadfc7e146f882b4f");
        var factory = KeyFactory.getInstance("XDH");
        var agreement = KeyAgreement.getInstance("XDH");
        agreement.init(factory.generatePrivate(new XECPrivateKeySpec(NamedParameterSpec.X25519, aPrivate)));
        agreement.doPhase(factory.generatePublic(new X509EncodedKeySpec(bPublic)), true);
        byte[] shared = agreement.generateSecret();
        print("shared", shared);
        int protocol = args.length < 2 ? 1073742135 : Integer.parseInt(args[1]);
        long salt = args.length == 0 ? -81985529216486896L : Long.parseLong(args[0]);
        String aName = "vector-server";
        String bName = "vector-client-é";
        String authParams = "a=" + aName + ";b=" + bName;
        String connectionParams = authParams + ";protocol=" + protocol;
        byte[] saltBytes = ByteBuffer.allocate(32).putLong(salt).putLong(3195254534265565831L).putLong(8302438179253405948L).putLong(6794457759077931664L).array();
        var extract = HKDFParameterSpec.ofExtract().addIKM(shared).addSalt(saltBytes);
        var kdf = KDF.getInstance("HKDF-SHA256");
        var aToB = kdf.deriveKey("AES", extract.thenExpand(utf8("a_to_b;" + connectionParams), 16));
        var bToA = kdf.deriveKey("AES", extract.thenExpand(utf8("b_to_a;" + connectionParams), 16));
        var auth = kdf.deriveKey("HmacSHA256", extract.thenExpand(utf8("authenticate;" + authParams), 32));
        var verify = kdf.deriveKey("HmacSHA256", extract.thenExpand(utf8("verify;" + authParams), 32));
        print("a_to_b", aToB.getEncoded());
        print("b_to_a", bToA.getEncoded());
        print("auth_key", auth.getEncoded());
        print("integrity_key", verify.getEncoded());
        print("auth_hmac", hmac(auth, concat(aPublic, new byte[]{43}, bPublic)));
        byte[] common = ByteBuffer.allocate(15).putInt(protocol).put((byte)43).putLong(salt).put((byte)43).put((byte)1).array();
        byte[] digest = hmac(verify, concat(common, new byte[]{43}, utf8(aName), new byte[]{43}, aPublic, new byte[]{43}, utf8(bName), new byte[]{43}, bPublic));
        print("integrity", digest);
        var random = new Random(Arrays.hashCode(digest));
        byte[] serverIv = new byte[16];
        byte[] clientIv = new byte[16];
        random.nextBytes(serverIv);
        random.nextBytes(clientIv);
        print("server_iv", serverIv);
        print("client_iv", clientIv);
        var cipher = Cipher.getInstance("AES/CFB8/NoPadding");
        cipher.init(Cipher.ENCRYPT_MODE, aToB, new IvParameterSpec(serverIv));
        print("server_ciphertext", cipher.doFinal(utf8("Minecraft session vector\u0000é")));
        common[14] = 2;
        print("unauthenticated_integrity", hmac(verify, concat(common, new byte[]{43}, utf8(aName), new byte[]{43}, aPublic, new byte[]{43}, utf8(bName), new byte[]{43}, bPublic)));
    }
}
