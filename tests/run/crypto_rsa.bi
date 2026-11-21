// std.crypto's RSA signing: private keys of 2048 and 1025 bits written by
// OpenSSL 3 in PKCS#1 and PKCS#8 (the 1025-bit one also with its primes
// swapped, so q > p and the two have different limb counts) must parse,
// re-encode byte for byte, and make the same deterministic PKCS#1 v1.5
// signatures OpenSSL made; PSS signatures (random salts) must verify.
import std.crypto;
import std.encoding.hex;
import std.encoding.pem;

fn h(str s) : List<u8> { hex.decode(s).expect("hex") }

fn der(str text) : List<u8> { pem.decode(text).expect("pem").bytes }

const RSA2048_PRIVATE = "-----BEGIN RSA PRIVATE KEY-----\nMIIEowIBAAKCAQEA11dNRGDL07NyoV6L6FV49+4gx9UCrcPcHm0XHdhg6FKH9zVP\nnEJDDRx5U2tzxNyxkMBVP+zsnWZNfBYiUMrMHrh4FvtiyzwkoH43sHNRno0T9VkP\n9bdRZ1Z/nWfmQUNtJ0zKKwNo+Z+c7J0gOtxv0nhQCD04nWceKR3ofAgkgE2g+Yqw\nVoJzqF3Eze2ezd1W1iLkD9RkArHYHNXwExUMnikFIWLn64SD04h+QQGQ+sixHJAC\nA8uRyNrx0G+t5BToAdyje0EdbPw/mWcox+Il/il3LWDz6plRklc2Ea0/4ObpJC4f\nj9zS+wiXlAPqSjXyEKKJMi4J4FXE2zmFgTzkWwIDAQABAoIBAB9GMJSTskaGs0k4\nX/1YHH91eBFNoFv4LAnHMipFeJ2FDvYaKfu5q99FmWFCI8gdfTRWmor0L9EUQICa\n/lTZfxefFuHPlKOLko40hoX72Yi7WICzdJvtCceGSnZj1o736exhPKNOlXpbcgDz\nOPETfrIEgysPKR/DECBMla0dyZ9QYrNFS0p6HSKxAzi8qbcgQsF0OEqtDTC45Qch\nYc2xe9qXUFKjKPOzk4wGXB1t7Dwx/w2Afy/6LUhJNv3dJq+SR2FATtoc0pPy13rh\nDc5VkUpQmS3tadJyicMOXFrqmdDP3M9oVsw3hjpiT7nOUpjfHclkIhc6ACkEKPbi\n36qhwhECgYEA7EZ5ucrfeCvYTGUoJm7jfiJCjwbmW8nK6z1Q5ZYI5i+XCChf8zlo\nhfdZW+E9T2NXlRRkB0A0i8R1WGUW/V0VMufAtD0JSQXA/94xLK8aIxU7nNUtyX8c\nNMhmlxfs0HcXh1q75AOkHn+uQyPLPr4XzsB7AOl8rt6hHfkP837NIr8CgYEA6VFu\ntXZZx+CgNSzLpOrIvKFmLO9lWSH76USxZRm2GANv927wdlAxNMsUnFP8J+3hcvl/\nm9xaCtiYnUNtp2q7T6lQYTf8o5epG/dxyK/0uSnAoHMGyxpOQNdG+Wu2hIQR04ZI\nKT5EXbdsxx8Zung42vK37RvhhD0H0OvZdT5gkWUCgYACFXUJYHKsGqbjtZivDhdP\ni3nOzR7G/HafsIDAJZyaexz343NFL+JuHApbtxbVVmj1VaK0NarA+NCYIPwc6+89\n7bFTZZ5pWHWlTA5e+IRgftVxwqeOuWJETOgquPlLtWEtvm0dy7Js2m9tBCnMudx3\n5FaxYV3KJQiCvSmY2itw/QKBgQCdXtu5cbZk5tGojCpfdi0nbgWo0WAempl7YWX1\ntz3nPIpM7nsqkjReU4v3VX6CwCSMlFTKH/przmRBzrUrcwYcWStqJ4U0Ipthzajl\noCkEq3DNyEgQvhGCErJAkbJt91a+wZfymZkrTQkF1ahY6bYPmB8Owvt9YlzfQfVO\n61/fMQKBgDdet9i73lw+jhPa2EG+zxhkZTV02sYAkhAC4GrrUyeRi+nljS7+anJd\nLPF+54w5k8NXhtJvMFuJgo1Kfa0xyDY2nNSmPtqtSeFNFGsMdZGckVXQKOel6+Ht\ngHJiGoj875qfoG8yCIQ6p5RpTNsm2jx6GVeNVb7+2zRgcS/+2eFF\n-----END RSA PRIVATE KEY-----\n";
const RSA2048_PKCS8 = "-----BEGIN PRIVATE KEY-----\nMIIEvQIBADANBgkqhkiG9w0BAQEFAASCBKcwggSjAgEAAoIBAQDXV01EYMvTs3Kh\nXovoVXj37iDH1QKtw9webRcd2GDoUof3NU+cQkMNHHlTa3PE3LGQwFU/7OydZk18\nFiJQysweuHgW+2LLPCSgfjewc1GejRP1WQ/1t1FnVn+dZ+ZBQ20nTMorA2j5n5zs\nnSA63G/SeFAIPTidZx4pHeh8CCSATaD5irBWgnOoXcTN7Z7N3VbWIuQP1GQCsdgc\n1fATFQyeKQUhYufrhIPTiH5BAZD6yLEckAIDy5HI2vHQb63kFOgB3KN7QR1s/D+Z\nZyjH4iX+KXctYPPqmVGSVzYRrT/g5ukkLh+P3NL7CJeUA+pKNfIQookyLgngVcTb\nOYWBPORbAgMBAAECggEAH0YwlJOyRoazSThf/Vgcf3V4EU2gW/gsCccyKkV4nYUO\n9hop+7mr30WZYUIjyB19NFaaivQv0RRAgJr+VNl/F58W4c+Uo4uSjjSGhfvZiLtY\ngLN0m+0Jx4ZKdmPWjvfp7GE8o06VeltyAPM48RN+sgSDKw8pH8MQIEyVrR3Jn1Bi\ns0VLSnodIrEDOLyptyBCwXQ4Sq0NMLjlByFhzbF72pdQUqMo87OTjAZcHW3sPDH/\nDYB/L/otSEk2/d0mr5JHYUBO2hzSk/LXeuENzlWRSlCZLe1p0nKJww5cWuqZ0M/c\nz2hWzDeGOmJPuc5SmN8dyWQiFzoAKQQo9uLfqqHCEQKBgQDsRnm5yt94K9hMZSgm\nbuN+IkKPBuZbycrrPVDllgjmL5cIKF/zOWiF91lb4T1PY1eVFGQHQDSLxHVYZRb9\nXRUy58C0PQlJBcD/3jEsrxojFTuc1S3Jfxw0yGaXF+zQdxeHWrvkA6Qef65DI8s+\nvhfOwHsA6Xyu3qEd+Q/zfs0ivwKBgQDpUW61dlnH4KA1LMuk6si8oWYs72VZIfvp\nRLFlGbYYA2/3bvB2UDE0yxScU/wn7eFy+X+b3FoK2JidQ22nartPqVBhN/yjl6kb\n93HIr/S5KcCgcwbLGk5A10b5a7aEhBHThkgpPkRdt2zHHxm6eDja8rftG+GEPQfQ\n69l1PmCRZQKBgAIVdQlgcqwapuO1mK8OF0+Lec7NHsb8dp+wgMAlnJp7HPfjc0Uv\n4m4cClu3FtVWaPVVorQ1qsD40Jgg/Bzr7z3tsVNlnmlYdaVMDl74hGB+1XHCp465\nYkRM6Cq4+Uu1YS2+bR3Lsmzab20EKcy53HfkVrFhXcolCIK9KZjaK3D9AoGBAJ1e\n27lxtmTm0aiMKl92LSduBajRYB6amXthZfW3Pec8ikzueyqSNF5Ti/dVfoLAJIyU\nVMof+mvOZEHOtStzBhxZK2onhTQim2HNqOWgKQSrcM3ISBC+EYISskCRsm33Vr7B\nl/KZmStNCQXVqFjptg+YHw7C+31iXN9B9U7rX98xAoGAN1632LveXD6OE9rYQb7P\nGGRlNXTaxgCSEALgautTJ5GL6eWNLv5qcl0s8X7njDmTw1eG0m8wW4mCjUp9rTHI\nNjac1KY+2q1J4U0Uawx1kZyRVdAo56Xr4e2AcmIaiPzvmp+gbzIIhDqnlGlM2yba\nPHoZV41Vvv7bNGBxL/7Z4UU=\n-----END PRIVATE KEY-----\n";
const RSA1025_PRIVATE = "-----BEGIN RSA PRIVATE KEY-----\nMIICXQIBAAKBgQHJIuTpJEpeQOfEXPM2JTPvALxTwgiWM/o2QyoK2n3yYq2Iyibp\ng51eUtFw1+yl9lIn3je/3ph2LtcSwvgdeIC6uPp/VNOkeDcybuG8kTIij/b7xr83\nW66yOLphmgZ9LgUzEOTONMmQNrtIwx2YYOeeDA2J6NGXd+MhErUL+PigTwIDAQAB\nAoGBAZbLxojyEnvtplHHpWb5lE2Ligu/D4Uam/7NpgwigxG/Xk3sFtSWmuPlLxwM\nCjtmB5YS2emUXHhPFnVLqyAOq/z5B27t52Op1bw/FN57lSBBqyAjvjx+Tgn7mtkZ\nsy+I6nijj8r2QY5ysPRMB1vlEg3ySxbYIUW88qObZWEoWEcBAkEB4WMUii5STty9\njhc3+ZBO3m2kBHzzll6Bz3qbDBwzE+z0MWZPb8ra3AeaKjEE4nWvlcqA9lbk+DmV\n12ywDEtPVwJBAPMagfHy2fy2yVj0hzBfnYON1G1+mBDWgkK9eO086dRPKT/1ICOL\nS2yLMnA1O5PgCz0NaCtVIcGBFk1LCwafM8kCQHGLDzMwjdVwF33GWDuTICcysTcl\nycaz7+ZiQuPuWtXeVBK60Q3LSSgQ2voMqdxIaevo4dY41LT/0CoJxtR/hu0CQQDY\nw1YCqov8be9yxfaVB2ynlJtJVou418wmPlPJFXtZt4wMX0Fc8CM8kZFTw+Nvo2Hh\n+kZb/PiwVa3RFYyrRuEhAkAveHE5XKLUjItwHTR4f06M1hiLYgU3wOWXRIbwov9P\n+g0cDRBZKvw7K5nRtzCekc0mGZOWvntPzLoJemTN2F7r\n-----END RSA PRIVATE KEY-----\n";
const RSA1025_SWAPPED = "-----BEGIN RSA PRIVATE KEY-----\nMIICXgIBAAKBgQHJIuTpJEpeQOfEXPM2JTPvALxTwgiWM/o2QyoK2n3yYq2Iyibp\ng51eUtFw1+yl9lIn3je/3ph2LtcSwvgdeIC6uPp/VNOkeDcybuG8kTIij/b7xr83\nW66yOLphmgZ9LgUzEOTONMmQNrtIwx2YYOeeDA2J6NGXd+MhErUL+PigTwIDAQAB\nAoGBAZbLxojyEnvtplHHpWb5lE2Ligu/D4Uam/7NpgwigxG/Xk3sFtSWmuPlLxwM\nCjtmB5YS2emUXHhPFnVLqyAOq/z5B27t52Op1bw/FN57lSBBqyAjvjx+Tgn7mtkZ\nsy+I6nijj8r2QY5ysPRMB1vlEg3ySxbYIUW88qObZWEoWEcBAkEA8xqB8fLZ/LbJ\nWPSHMF+dg43UbX6YENaCQr147Tzp1E8pP/UgI4tLbIsycDU7k+ALPQ1oK1UhwYEW\nTUsLBp8zyQJBAeFjFIouUk7cvY4XN/mQTt5tpAR885Zegc96mwwcMxPs9DFmT2/K\n2twHmioxBOJ1r5XKgPZW5Pg5lddssAxLT1cCQQDYw1YCqov8be9yxfaVB2ynlJtJ\nVou418wmPlPJFXtZt4wMX0Fc8CM8kZFTw+Nvo2Hh+kZb/PiwVa3RFYyrRuEhAkBx\niw8zMI3VcBd9xlg7kyAnMrE3JcnGs+/mYkLj7lrV3lQSutENy0koENr6DKncSGnr\n6OHWONS0/9AqCcbUf4btAkEA2yFyNg+6br9vPVVqMD9xDST3xAhfjCSWuC8UeHfe\nO+wiHoUgK51H/ZzgdDZeVhD8H0NNZlY3o9EgMKIreqfmew==\n-----END RSA PRIVATE KEY-----\n";
const PRIV2048_V15_SHA256 = "31caecff049439491a43f461b81c6722edc1aea296b95d1330c993b2b543bfc35912fa1d6a477428b2f8422f5af8be637d7bcfdf966ef1880fdcb2931dce95b32246bcc2edee632d9a55d4db26ed668e3fc5d671d0137890b03db21b4f10bbcea6a900c709db29eb82b97bd29dd7ea2fb55dab364c304dda614142dd43a9c754994db984a32cc4ae65a42644b20eedf602b5310d2f8342a8bcadea16fa9b9e2c70ee54281dae326832bdf27851faa2244c9473189c5cb0bb08f7816224bd385162bd11b01e1a786ebee82af320c6f2557873b8c72fd4963b5c01e387af3ab7a702769effe29ee3052271ae2f5984099101bbcdcd04fcd4657b2faf3558fcf400";
const PRIV2048_V15_SHA512 = "be1d976c0826c79eae5e56556d84d113ed7432c0248e02bd1bf6b4180edd8e2db038e1227c05dcb51ed09166ae554c2a8b926d421e0b0d8aec5930508c84544ae365e5954284dda7f5abea91a86facfb7ecafb288db1439e35ad448d725c263e29e5f6c8f03fc5584dfd457ec9468333585d157049bce66806846f65218858c21764d3459837fc765bd990639665f59ce96add71b529bdbf1ee9541222bf0ab76518fee7f6db2bf5a689e5828278523785e38c01c4ef1c9cef49c07638c6a4c26568b84d593f7f4869789a5f1ec7fc97626a3d5201b7c11510fab72b031e3b7065ddfaebaf036d235a00e7c5f86439f4f0b27394928ff9bb587cdd317f1d38fb";
const PRIV1025_V15_SHA256 = "01bfe8df703d449e49ca8cfba6f081e644ba3b186ef2e731e5e02222233fd8031b309bb56e48316350747ad2680b1786284e81db06ac15191793e407843e669828cb815d70a9e5fd5584f3501ca645806a1d22c4b1832a44daa4c522caf3f4bf84878631354e355f5f817f34f1052d461879e1aee6b9a2dd2c68f4436ba8443828";
const PRIV1025_V15_SHA512 = "012dab0396a584a494acb16e5865b37816f957e92ecd2d9904a6fea43589ec0cf153d1c34db893559cf30875d0e7fa19c1dde8c7b75dcfa20c9741aa430c3ebbd092cb46fbc0ada2b1af06af1a013504428fc216cec453f3e5c74ef702fb9b30d2a5ada6bd6f58323d53bd5ed9174d0250e7758f562b48fd1722ef47867108fe5b";

fn check(str name, view crypto.RsaPrivateKey key, str v15sha256, str v15sha512) : void ! crypto.CryptoError {
    let msg = "Bismuth signs with RSA".bytes();
    let pub = key.publicKey();
    let s256 = key.signPkcs1v15(crypto.Hash.Sha256, msg)?;
    let s512 = key.signPkcs1v15(crypto.Hash.Sha512, msg)?;
    print("{name}: {key.bits()} bits");
    print("  pkcs1v15 sha-256 as openssl {crypto.constantTimeEqual(s256, h(v15sha256))} verifies {pub.verifyPkcs1v15(crypto.Hash.Sha256, msg, s256)}");
    print("  pkcs1v15 sha-512 as openssl {crypto.constantTimeEqual(s512, h(v15sha512))} verifies {pub.verifyPkcs1v15(crypto.Hash.Sha512, msg, s512)}");
    let pss = key.signPss(crypto.Hash.Sha256, msg)?;
    let pss2 = key.signPss(crypto.Hash.Sha256, msg)?;
    print("  pss sha-256 verifies {pub.verifyPss(crypto.Hash.Sha256, msg, pss)} salted {!crypto.constantTimeEqual(pss, pss2)} other message {pub.verifyPss(crypto.Hash.Sha256, "x".bytes(), pss)}");
    let pss384 = key.signPss(crypto.Hash.Sha384, msg)?;
    print("  pss sha-384 verifies {pub.verifyPss(crypto.Hash.Sha384, msg, pss384)}");
}

fn main() : void ! crypto.CryptoError {
    let k2048 = crypto.RsaPrivateKey.parsePkcs1(der(RSA2048_PRIVATE))?;
    print("2048 pkcs1 re-encodes {k2048.encodePem() == RSA2048_PRIVATE}");
    let p8 = crypto.PrivateKey.parsePem(RSA2048_PKCS8)?;
    print("2048 pkcs8 re-encodes {p8.encodePem() == RSA2048_PKCS8}");
    match p8 {
        Rsa(k) => print("2048 pkcs8 and pkcs1 agree {k.encodePem() == RSA2048_PRIVATE}"),
        _ => print("wrong kind"),
    }
    check("2048", k2048, PRIV2048_V15_SHA256, PRIV2048_V15_SHA512)?;
    let k1025 = crypto.RsaPrivateKey.parsePkcs1(der(RSA1025_PRIVATE))?;
    check("1025", k1025, PRIV1025_V15_SHA256, PRIV1025_V15_SHA512)?;
    let swapped = crypto.PrivateKey.parsePem(RSA1025_SWAPPED)?;
    match swapped {
        Rsa(k) => {
            check("1025 with q > p", k, PRIV1025_V15_SHA256, PRIV1025_V15_SHA512)?;
            print("  re-encodes {k.encodePem() == RSA1025_SWAPPED}");
        },
        _ => print("wrong kind"),
    }
    // a key whose parts do not fit together
    var bad = der(RSA1025_PRIVATE);
    bad[bad.len() - 1] = bad[bad.len() - 1] ^ 1;
    print("corrupt qinv refused {crypto.RsaPrivateKey.parsePkcs1(bad).isErr()}");
}
