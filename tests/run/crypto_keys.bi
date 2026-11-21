// std.crypto's key encodings and RSA verification: RFC 8410's Ed25519
// PEM examples (10.1 and both of 10.3); P-256 and X25519 keys (RFC 6979's
// and RFC 7748's) as OpenSSL 3 writes them in PKCS#8, SEC1 and
// SubjectPublicKeyInfo, which must parse and re-encode byte for byte; and
// RSA keys of 2048 and 1025 bits (an EMSA-PSS encoding one byte shorter
// than the modulus) with PKCS#1 v1.5 and PSS signatures made by OpenSSL 3
// over SHA-256, -384 and -512.
import std.crypto;
import std.encoding.hex;

fn h(str s) : List<u8> { hex.decode(s).expect("hex") }

const ED_PRIVATE = "-----BEGIN PRIVATE KEY-----\nMC4CAQAwBQYDK2VwBCIEINTuctv5E1hK1bbY8fdp+K06/nwoy/HU++CXqI9EdVhC\n-----END PRIVATE KEY-----\n";
const ED_PRIVATE_V2 = "-----BEGIN PRIVATE KEY-----\nMHICAQEwBQYDK2VwBCIEINTuctv5E1hK1bbY8fdp+K06/nwoy/HU++CXqI9EdVhC\noB8wHQYKKoZIhvcNAQkJFDEPDA1DdXJkbGUgQ2hhaXJzgSEAGb9ECWmEzf6FQbrB\nZ9w7lshQhqowtrbLDFw4rXAxZuE=\n-----END PRIVATE KEY-----\n";
const ED_PUBLIC = "-----BEGIN PUBLIC KEY-----\nMCowBQYDK2VwAyEAGb9ECWmEzf6FQbrBZ9w7lshQhqowtrbLDFw4rXAxZuE=\n-----END PUBLIC KEY-----\n";
const P256_PKCS8 = "-----BEGIN PRIVATE KEY-----\nMIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQgya+p2EW6dRZrXCFX\nZ7HWk05Qw9s26JsSe4piKxIPZyGhRANCAARg/tS6JVqdMclh63TGNW1owEm4kjth\n+mzmaWIuYPKftnkD/hAIuLyZpBrp6VYovGTy8bIMLX6fUXejwpTURiKZ\n-----END PRIVATE KEY-----\n";
const P256_SEC1 = "-----BEGIN EC PRIVATE KEY-----\nMHcCAQEEIMmvqdhFunUWa1whV2ex1pNOUMPbNuibEnuKYisSD2choAoGCCqGSM49\nAwEHoUQDQgAEYP7UuiVanTHJYet0xjVtaMBJuJI7Yfps5mliLmDyn7Z5A/4QCLi8\nmaQa6elWKLxk8vGyDC1+n1F3o8KU1EYimQ==\n-----END EC PRIVATE KEY-----\n";
const P256_SPKI = "-----BEGIN PUBLIC KEY-----\nMFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEYP7UuiVanTHJYet0xjVtaMBJuJI7\nYfps5mliLmDyn7Z5A/4QCLi8maQa6elWKLxk8vGyDC1+n1F3o8KU1EYimQ==\n-----END PUBLIC KEY-----\n";
const X25519_PKCS8 = "-----BEGIN PRIVATE KEY-----\nMC4CAQAwBQYDK2VuBCIEIHcHbQpzGKV9PBbBclGyZkXfTC+H68CZKrF3+6UduSwq\n-----END PRIVATE KEY-----\n";
const X25519_SPKI = "-----BEGIN PUBLIC KEY-----\nMCowBQYDK2VuAyEAhSDwCYkwp1R0i33ctD73Wg2/Og0mOBr066SpjqqbTmo=\n-----END PUBLIC KEY-----\n";
const RSA2048_SPKI = "-----BEGIN PUBLIC KEY-----\nMIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAuR1AJfE2UdQsPPTRYN+9\nNifEwZkZZez+nlgLQp9z6kUl9p2nmbgOP087CVho9Thup9X++CDbEGSRndOQ1QWD\n3Gvu98pHKjRuGaKbeAi38XkEywIktGCVtGzHtLHfihEq+6Bqo5sN6c43exeBizXm\nDR49rEtZ/IoPAi/kJPPKYonVID7e+1bhhSK3vAJGJEqwr8vIhmRMtULVDif1CjCu\nM1trfnnabcQwu1AXnC2GHq+cILei/kmcSjybHqCOgi1yEFQKFyycXSzwSedf8nMQ\nFY5ELJqTKOwE+/hd5xUChw+VTTgwaeZLDpQ2SsJDl7on8oj2WvvHfQQRK2BAPJ6R\nWQIDAQAB\n-----END PUBLIC KEY-----\n";
const RSA2048_PKCS1 = "-----BEGIN RSA PUBLIC KEY-----\nMIIBCgKCAQEAuR1AJfE2UdQsPPTRYN+9NifEwZkZZez+nlgLQp9z6kUl9p2nmbgO\nP087CVho9Thup9X++CDbEGSRndOQ1QWD3Gvu98pHKjRuGaKbeAi38XkEywIktGCV\ntGzHtLHfihEq+6Bqo5sN6c43exeBizXmDR49rEtZ/IoPAi/kJPPKYonVID7e+1bh\nhSK3vAJGJEqwr8vIhmRMtULVDif1CjCuM1trfnnabcQwu1AXnC2GHq+cILei/kmc\nSjybHqCOgi1yEFQKFyycXSzwSedf8nMQFY5ELJqTKOwE+/hd5xUChw+VTTgwaeZL\nDpQ2SsJDl7on8oj2WvvHfQQRK2BAPJ6RWQIDAQAB\n-----END RSA PUBLIC KEY-----\n";
const RSA1025_SPKI = "-----BEGIN PUBLIC KEY-----\nMIGfMA0GCSqGSIb3DQEBAQUAA4GNADCBiQKBgQGXJQpM8uwdTfFY1rwduAmJumwo\nS38zOduXhUmCnRdauIIWbU0SBdEJqt871qUFmvrIki4sFaJ46OS+/fdan41UYlVV\nbzTYtA1z/9RpQvUNS9lWPTkBtzwEdpgm0z1xO4RUFIFTjnymTLn3MdGUicdG+BLa\noMCzEngDZNMQxlXHQQIDAQAB\n-----END PUBLIC KEY-----\n";
const RSA1025_PKCS1 = "-----BEGIN RSA PUBLIC KEY-----\nMIGJAoGBAZclCkzy7B1N8VjWvB24CYm6bChLfzM525eFSYKdF1q4ghZtTRIF0Qmq\n3zvWpQWa+siSLiwVonjo5L7991qfjVRiVVVvNNi0DXP/1GlC9Q1L2VY9OQG3PAR2\nmCbTPXE7hFQUgVOOfKZMufcx0ZSJx0b4EtqgwLMSeANk0xDGVcdBAgMBAAE=\n-----END RSA PUBLIC KEY-----\n";
const SIG2048_V15_SHA256 = "7eb897ee2064b1b2430dc6b2e5efe46bfce88043c29643af4cc04b50aaccff437c9f9ecdfafbb170d35c6f6b4a96354e963bd2fe2551069faf462892e16aad7235546af2ca49a7f3935d948f58819da83a275ebc1e08bf925244d6163e303223f426029123c3c5c3858fb7d12b4defe3865f740d28a3fe25c665ad39ff766034073e567e4876199305addd129f0895a3eb88032c7a2773a9f0e6438fc34a0cede8d8897809c0ba3c87b6018ba4170abe403dd88f358f432c7b7f6e0cc3fd918e9566d8b95b751608eba935648d9bd5961198d293a10068c97d83524b43eb93f7635e199aa5983dd49c281e6467fa89cf12174f27f8359ba1ba00508c1b769c5f";
const SIG2048_PSS_SHA256 = "659fe65cd2ed8091886149a5f9fef1d54d5edac140fdffa72871d443ec2cc0ebf0bdce78b9e29cbe4fc94b9ac436058b25b75c9c247b05feda40926686081b27d4be8739bfadc89e02533486d47d5f27b430f919d3b29ea865c19a07b80951eb94690947d84607d5e587de0a96dbde2c48c40b53935c7b32d92672dcc58cb345f4a9a4dba4c3e266cf9097baf2f9054fd5050f4c1b01263f197742a94f8894052675ab182edd7a38812c7c32a1aa0a8f72d45521b57c21716198c66f488655b902ffbc053179f3b4dc9d5c1d5c4789c64f46a46e09a9d5f3f863611773638f3a54fe7ca41150071e4e431d28c5051012f6b635d5a57b852643cc8e1db62ddccf";
const SIG2048_V15_SHA384 = "2d8f009975e16203ef15edc45246b4a2277f0a2a22447950e21dadc8db6f5013b8005fae1c7a9b5ac3a0ea04c78d05a19b6f151605a29f6acc26d721520271252809be903ff4b2c662f33f808661fb8a24912388fc7390a28090860da5c995565f284f01c2995f52030c4e57559da7790956791fbdb9dcf6b6e10dad822dc22a354956e7113974ade98df7e25b419cb374a93682ab294f434f461378ca709766efc5614d10b6fa21456beeac702c98dac32fd83d804dc374a5996802bcd109036d4c40fe39e17587ca0221f4e4a67f3ec785555660956d262e08e6adb968771174c76811d9ef6db7bc2f26bd24c8283316d7bbdc07cdc42e84ad91e866281ae9";
const SIG2048_PSS_SHA384 = "3f3cdf518a2dc8e0d57591674afbc357aaa51072f5e3c3c2c54696e45b2d464933f3f5475064a777988ee7314fe0e922f425d6b2153fab44c7de837afa27616627932beae702817c93a0dabc1527e18e7558e2df12d086d1f0d3c14bf66e836093ccc47e5280e2a73f4c597788011cff0a72fb9e76de57f500d24c90ad07347ff82cbcd4105e2561328d8117eb26fa73a087c1fb613c2ad88de6f04729efb4da0faa61812085f6ac6474fcd5f207d1dc0e5fa6b2f3acbc3890b5025e39b008e37edd88a9ec11c3650ef14b631baff99c2fa4e25ee1b4142cee6093f1f6b834f5b4ca0803038d73d13674d15521f8695b6165db679cf8eaac5b0f4c511c2d58bb";
const SIG2048_V15_SHA512 = "af2444d6aa8e25f6ded3167169f7685757d04c373d06ce723d55f7996270cd6aff647ddd79e6ac9f197b011111e74c70e4912176e272e349703af7f482dfb253a091bab5e806e853c29e7432987322198a29efba5aab5194a3cb73b7546ed926bc53069bc0650d4cf50eba4ac9c0b27b73810aa24ba138eac9475ecb5a49ca124f5fccc2f291408cf22a0febfbb50be0c37313c0709648835a8180e1706aca2e276f02e751dbaf87f46c7b7737690fa2933212f6a9755d0119ebbbf9a9f08576764b449ac1b8e22b00fa355d21f2e5122c5da89683e0ecdec3958050434cbee1e3e481bb8af0f7f16a461df948adf148da543c2e563ec765f15f204024791582";
const SIG2048_PSS_SHA512 = "05b1c69458638546999bd53b56b617fcb9e13771bd85f7f3408d9f70987c2693c0ecd22e7fa59ce3548e7b435d3102380d9e27e30b1a189be0d859aca72d4d67d268dc71f9a2841a0d219f4dafa6b6e5a426b8ac12b33fe87c0a5953fd122b9994dcd3b7231b376995b0a8d6997d9e6b4ca61738db577a0069fcb20e5019c6ca1ad926e5405f12adeab4bd581a0665532ad379cd4ab05a6e5d550f13f790bc5e1a30df4700a2a2e134f280393585ff7787614490b62433ae178d79258e67225ef2e8bb8c3dbc9c05d6745a26db9675312e0fb8a300234fbfafa252564945477690d641a7b71fd8868b30ba2ecd69e8347a7383c5cb2257416e9d9b709efb1afd";
const SIG2048_PSS_SHA256_SALT0 = "38de92bfd92be7696fe82505f4d024dc6b137da2f8c9d49b3f21cdd7a0c75487411a230eb0b7a73f11b46b1db89c527c3bdc15c22f895795f31d4abb72e88986f1793886e36c7d496985cfbb765503dd03d972d43f4ef5ce6df781ba4d60c1cb8c0402349b1c11ed3017e10a3aaf6afefdc14fca62428bff18f3734444e55b6abe39ab91d48493be9d30185b07a4f3353df053f4e8d3e472140124e124fc1ede640c4899f6527e573874cad3ec2de4fda2ffea07a7501884d3c05a3228173abd8f2758c6b9f07d9eb91347e2443478b6082352d17b467d102fb8ded571b5ba9fb06b314dc195f67d4f4d1c10949c6859443f1347cabbe77016254cc8a023736d";
const SIG2048_PSS_SHA256_SALTMAX = "48ac80384926b89dcc8290192c6d1bc47c4ff1990f212d7645b883682469356c1924980e81869ab70c39b9aaf4653ef21ab19bb1b3f0164992bb6c5a9eef73402a8013bd25434f4c06f715f106922a660c60e3b23dff316c7593cebed030817974bb7c6e4a8e76780b3d71b4e9a31d46a40cf5e7aad78809eab1a7e315aa523cc5e46aca7bf3947181ff7702925fb3fd22e902a059ec0a721ff6044ac18efc11ee222ded625e3610a2b5712f65579c753562dcc82eaddf791afc73b271803c867e152c4124a55e6ba1680d14680d5de0a5bfe6d1c26559c1150c653f631265fbdac7569f2cf9967fa3649f8cbb4d5ee3ab3741a51a189b0e39c75bcedbfa013f";
const SIG1025_V15_SHA256 = "00b16cdee5a913cb0c964955bacc13e83d60fb136379b492306d78e0d7d4af1ca772c73bce635b8b137a574a46a22d2778b2bf8559d5f0dc52ac0964e2b6c381db826d9d5d831ec726ae2acfa7de665656fb1b901da4001cc966c5b1e82808bdce90603addf12e20cd75468692b268b6c5ae0cd80b4a64c89352c2e947c9d5182b";
const SIG1025_PSS_SHA256 = "01064267a2064b89e10faf4f897101bad6e8613d574ca758c601bd60ef46c10b112e2d1eda34d63767d4b2b493f6d25177a8908b542280b48f67afb037448a1199f433ef1ae1dbc11adf5864a6cfd0630c3fbd1770154a2483692a8e01488eab2eb7d1b2cf1c52a720ea78fdb6a00385de81bba15132954f5447efedbbafa6e938";
const SIG1025_V15_SHA384 = "007699835584100cb2f7f1f05a9d4dad2f9ae32f7f76bda8b18d5ec4b5d52a77f8fdb33677f6aea376c81e66d5321827a578e2e3bfb2f8065f0e66826b1112bd62acc18fc7bb97126cc1a7243d58a68a6470f12d51aef6d3fa06d38a36093adf0f7ce37100db82df8399008f3a9911bf9d847de29302098905e243ecf6f3572140";
const SIG1025_PSS_SHA384 = "0073cb80c93ccfb00621c3226415583328a4ed71c627a7d3e2424bc8cfbad36f31ed6c0402684250574f0493969914a8ca90590676e3a764405564996e58b2b9c1a99e45fe59824bf66f6aaa7dd10e112a4ab14f8f990e9ef6bd18ea31d22d11dcb5529d30f08fa4cc74ba327aefcd8f5f3e507e5d58fbca663f03741fb45bd098";
const SIG1025_V15_SHA512 = "00d4d2910e822f8dc9b357a60a27ad200b49234c7f3b872335b8278bea56ee782fd46ed9f80774ec0161afc29ba82ed1334363b91c40066120c28cde5c456639710cd553cf06de93cdeefa0aa46b9a2ced2191a7ae258c4daa9f765370fd81817d72d98c72c86ef751d861175cf897d084cbfba347dc0e045006392b84ad5abc91";
const SIG1025_PSS_SHA256_SALT0 = "00ada3b386870fedc3d1d3489421bf2712288d8b5b2c45844ef15d0cb126fa0af58c3253d88c8bd7e2fa1de5b79ec48dac941a32ec8d7d4ebe5349750e2dcbd277603fbfbd80ed95af53099302e04644250f9de15aeab8a883dcb98bd57e12cc1e8b09e1a33a81d070080961ed51c049328165b2534b803547104824611d496391";
const SIG1025_PSS_SHA256_SALTMAX = "0049c477981c90441d0e3254eff4ce5d4f045dde1fb136f7ef4c9db4b8c0cf31cdf0c7db62070340abe54a774a57172ed6c7a4272bae3c9effebe6daa16e034fead8f5e4cd3d7b9eb88d70e5386d6c805034fe6aa2fbef5896b99dbfe252dd1ebb5a6cc67b3db11260512f1e869421a7c28c6cec0334bf76735a92d9fe25ce2036";

fn kind(view crypto.PublicKey k) : str {
    match k {
        Ed25519(b) => "Ed25519 {b:hex}",
        X25519(b) => "X25519 {b:hex}",
        P256(p) => "P-256 {p.encodeCompressed():hex}",
        P384(p) => "P-384 {p.encode():hex}",
        Rsa(r) => "RSA {r.bits()} bits, e = {r.exponent()}",
    }
}

fn rsaChecks(str name, view crypto.RsaPublicKey key, List<str> v15, List<str> pss) {
    let msg = "Bismuth signs with RSA".bytes();
    let hashes = [crypto.Hash.Sha256, crypto.Hash.Sha384, crypto.Hash.Sha512];
    for i in 0..v15.len() {
        let sig = h(v15[i]);
        var bad = sig;
        bad[10] = bad[10] ^ 4;
        print("{name} pkcs1v15 {hashes[i].name()}: {key.verifyPkcs1v15(hashes[i], msg, sig)} tampered {key.verifyPkcs1v15(hashes[i], msg, bad)} other message {key.verifyPkcs1v15(hashes[i], "x".bytes(), sig)} as pss {key.verifyPss(hashes[i], msg, sig)}");
    }
    for i in 0..pss.len() {
        let sig = h(pss[i]);
        var bad = sig;
        bad[sig.len() - 1] = bad[sig.len() - 1] ^ 1;
        print("{name} pss {hashes[i].name()}: {key.verifyPss(hashes[i], msg, sig)} any salt {key.verifyPss(hashes[i], msg, sig, crypto.PSS_SALT_ANY)} tampered {key.verifyPss(hashes[i], msg, bad)} wrong hash {key.verifyPss(hashes[(i + 1) % 3], msg, sig)} as v1.5 {key.verifyPkcs1v15(hashes[i], msg, sig)}");
    }
}

fn main() : void ! crypto.CryptoError {
    // Ed25519 (RFC 8410 10.3 and 10.1)
    let ed = crypto.PrivateKey.parsePem(ED_PRIVATE)?;
    let edPub = crypto.PublicKey.parsePem(ED_PUBLIC)?;
    print("ed25519 {kind(ed.publicKey())}");
    print("        public matches {crypto.constantTimeEqual(ed.publicKey().encodeSpki(), edPub.encodeSpki())}");
    print("        re-encodes {ed.encodePem() == ED_PRIVATE} {edPub.encodePem() == ED_PUBLIC}");
    let edV2 = crypto.PrivateKey.parsePem(ED_PRIVATE_V2)?;
    print("        v2 with attributes and public key {crypto.constantTimeEqual(edV2.encodePkcs8(), ed.encodePkcs8())}");
    match ed {
        Ed25519(k) => {
            let sig = k.sign("hello".bytes());
            match edPub {
                Ed25519(p) => print("        signature verifies {crypto.ed25519Verify(p, "hello".bytes(), sig)}"),
                _ => print("        wrong kind"),
            }
        },
        _ => print("        wrong kind"),
    }

    // P-256 (RFC 6979's key) in all three forms
    let p8 = crypto.PrivateKey.parsePem(P256_PKCS8)?;
    let sec1 = crypto.PrivateKey.parsePem(P256_SEC1)?;
    let pspki = crypto.PublicKey.parsePem(P256_SPKI)?;
    print("p-256 {kind(p8.publicKey())}");
    print("      pkcs8 re-encodes {p8.encodePem() == P256_PKCS8} spki {pspki.encodePem() == P256_SPKI} {p8.publicKey().encodePem() == P256_SPKI}");
    match sec1 {
        P256(k) => {
            print("      private scalar {k.bytes():hex}");
            let back = crypto.P256Key.parseSec1(k.encodeSec1())?;
            print("      sec1 re-encodes {crypto.constantTimeEqual(back.encodeSec1(), k.encodeSec1())} {crypto.constantTimeEqual(back.bytes(), k.bytes())}");
            let der = k.signDer("sample".bytes());
            print("      der signature {der:hex}");
            let raw = crypto.ecdsaSignatureFromDer(der)?;
            print("      raw {raw:hex}");
            print("      back to der {crypto.constantTimeEqual(crypto.ecdsaSignatureToDer(raw), der)}");
            match pspki {
                P256(p) => print("      verifyDer {p.verifyDer("sample".bytes(), der)} other {p.verifyDer("other".bytes(), der)} junk {p.verifyDer("sample".bytes(), h("3000"))}"),
                _ => print("      wrong kind"),
            }
        },
        _ => print("      wrong kind"),
    }

    // X25519 (RFC 7748 6.1's Alice)
    let x = crypto.PrivateKey.parsePem(X25519_PKCS8)?;
    let xp = crypto.PublicKey.parsePem(X25519_SPKI)?;
    print("x25519 {kind(xp)}");
    print("       public matches {crypto.constantTimeEqual(x.publicKey().encodeSpki(), xp.encodeSpki())} re-encodes {x.encodePem() == X25519_PKCS8}");

    // RSA
    let r2048 = crypto.PublicKey.parsePem(RSA2048_SPKI)?;
    let r2048b = crypto.PublicKey.parsePem(RSA2048_PKCS1)?;
    let r1025 = crypto.PublicKey.parsePem(RSA1025_SPKI)?;
    print("rsa {kind(r2048)}; {kind(r1025)}");
    print("    spki and pkcs1 agree {crypto.constantTimeEqual(r2048.encodeSpki(), r2048b.encodeSpki())} spki re-encodes {r2048.encodePem() == RSA2048_SPKI} {r1025.encodePem() == RSA1025_SPKI}");
    match r2048 {
        Rsa(k) => {
            print("    pkcs1 re-encodes {k.encodePem() == RSA2048_PKCS1}");
            rsaChecks("2048", k, [SIG2048_V15_SHA256, SIG2048_V15_SHA384, SIG2048_V15_SHA512], [SIG2048_PSS_SHA256, SIG2048_PSS_SHA384, SIG2048_PSS_SHA512]);
            let msg = "Bismuth signs with RSA".bytes();
            print("2048 pss salt 0: default {k.verifyPss(crypto.Hash.Sha256, msg, h(SIG2048_PSS_SHA256_SALT0))} 0 {k.verifyPss(crypto.Hash.Sha256, msg, h(SIG2048_PSS_SHA256_SALT0), 0)} any {k.verifyPss(crypto.Hash.Sha256, msg, h(SIG2048_PSS_SHA256_SALT0), crypto.PSS_SALT_ANY)}");
            print("2048 pss longest salt: default {k.verifyPss(crypto.Hash.Sha256, msg, h(SIG2048_PSS_SHA256_SALTMAX))} any {k.verifyPss(crypto.Hash.Sha256, msg, h(SIG2048_PSS_SHA256_SALTMAX), crypto.PSS_SALT_ANY)}");
            print("2048 short signature {k.verifyPkcs1v15(crypto.Hash.Sha256, msg, h("00"))} n itself {k.verifyPkcs1v15(crypto.Hash.Sha256, msg, k.modulus())}");
        },
        _ => print("    wrong kind"),
    }
    match r1025 {
        Rsa(k) => {
            rsaChecks("1025", k, [SIG1025_V15_SHA256, SIG1025_V15_SHA384, SIG1025_V15_SHA512], [SIG1025_PSS_SHA256, SIG1025_PSS_SHA384]);
            let msg = "Bismuth signs with RSA".bytes();
            print("1025 pss longest salt any {k.verifyPss(crypto.Hash.Sha256, msg, h(SIG1025_PSS_SHA256_SALTMAX), crypto.PSS_SALT_ANY)}");
        },
        _ => print("    wrong kind"),
    }

    // malformed encodings
    print("truncated {crypto.PrivateKey.parsePkcs8(h("302e020100300506032b657004220420d4ee72dbf913584ad5b6d8f1f769f8ad3afe7c28cbf1d4fbe097a88f4475")).isErr()}");
    print("trailing {crypto.PublicKey.parseSpki(h("302a300506032b6570032100 19bf44096984cdfe8541bac167dc3b96c85086aa30b6b6cb0c5c38ad703166e1 00".replace(" ", ""))).isErr()}");
    print("unknown algorithm {crypto.PublicKey.parseSpki(h("302a300506032b6571032100 19bf44096984cdfe8541bac167dc3b96c85086aa30b6b6cb0c5c38ad703166e1".replace(" ", ""))).isErr()}");
    print("short key {crypto.PublicKey.parseSpki(h("3029300506032b6570032000 19bf44096984cdfe8541bac167dc3b96c85086aa30b6b6cb0c5c38ad703166".replace(" ", ""))).isErr()}");
    print("not pem {crypto.PrivateKey.parsePem("hello").isErr()} wrong label {crypto.PrivateKey.parsePem(ED_PUBLIC).isErr()}");
    let generated = crypto.PrivateKey.P256(crypto.P256Key.generate()?);
    let again = crypto.PrivateKey.parsePem(generated.encodePem())?;
    print("generated round trip {crypto.constantTimeEqual(again.encodePkcs8(), generated.encodePkcs8())}");
    match crypto.PrivateKey.parsePkcs8(h("302e020100300506032b657004220420d4ee72dbf913584ad5b6d8f1f769f8ad3afe7c28cbf1d4fbe097a88f4475")) {
        Ok(k) => print("parsed a truncated key"),
        Err(e) => print("error: {e}"),
    }
}
