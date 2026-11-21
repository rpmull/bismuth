// std.crypto.x509: certificates built in the test (P-256, Ed25519 and
// RSA keys, fixed serials and times) and a chain made by OpenSSL 3 (a
// P-384 root signing with ECDSA-SHA384, an RSA intermediate with
// pathlen 0, a leaf signed with RSA-PSS), verified at a fixed time;
// expired, not yet valid, wrong-name, bad-signature, unknown-issuer,
// non-CA, path length, key usage, extended key usage, SHA-1, critical
// extension and name constraint failures; RFC 6125 name matching; and a
// PKCS#10 request.
import std.crypto;
import std.crypto.x509;

const RSA_KEY = "-----BEGIN PRIVATE KEY-----\nMIIEvwIBADANBgkqhkiG9w0BAQEFAASCBKkwggSlAgEAAoIBAQDFLIIy5puw8CFF\n4fT31Jqk+OBYq/Iwz3bG+QMwCLLod9I+fvnszg8aaYhcIH3wVP4CF0+FAcn9xNOu\nYVEg+IdXDxoB3FC/awBje1Km/uqKHpuMNTCO6n93sTZ71d93zivBsxwl4zMASIfd\nqbW+iWuHswkrL/UbxRqhwJR4VoJdtnSLWHVirHSMkpBrf20zjEo/HZuS4BQW7FF6\nNpg7CmjqlbUsIFcIN7EZyKq7qMbK4KtWX1BJzT7dPnc7X1YEnisttK167Q1OU0DH\nztMroJlat6bMq6UgIxbVD0T2d8OZLH9RjDG9hvmZUut8STQkrXyYerRg+lyITSTX\nh2zz0V/jAgMBAAECggEAFaLiMKK0j/BxvkDiyDU4uQSkXaaUn32Mi530lxdFRpQr\nanc1hqI/7waIk49vMmmpK+KR88bz+thX4ClGpUcQVuHN2UlrRO4Bb2kvcyrC4uAj\n8nk9uFkMHr6/+0vHR1bE327/ljq9tHjBC/Zc/qkGty/SwD31eBQjbX97606W5KB4\n7AFe4x6JbKz6cuKhY6HsL86vU7DeOtmQE0xDukyubr3a67EV3fh2TpFTVJ5w0l9K\n1z7jwn0oKSVLvGzBjWvNswQvuigNlLNKQaCv6WGY0+milGadXw92TbNCafGJW9qK\nJsSu8tn98Jvnt6zLbxl40ccICsFLDWXJnZqLQdJS0QKBgQDyN0p7p3fz4pOiUHxO\n2pCIdTbP+m0E50lp+t9MIUaDiOiJbAMPqedP5HD97Wndnn7Id8YVJVd/ODXcMK7E\nvQKfo85g7zpHkgyR+r7Sbeq+tkq3uuOAXiVlKm401txw9etEH53f/Y9ZEcwEZXYw\n5Q7EO4V68Hr0hc7P6DLH0yS00wKBgQDQZQYzhjiGCB6JTEtRhw2rQ9h69B/DiJEE\n5+6xX5xkagyn14mQhPqiEOvjoL4MuWXrQFvuim6kPdZ4fIfzk30tEbDOErXBECqZ\nDcfqmNAryWCL0nbvkZodV+p6mz0oDJLo4enYGAmutiE04oNghJf6MSSBH24YTMqU\n0ZC9G33+sQKBgQDUHtvZ4tXH/htwwK+8luiQuKYiCZxD+RFwAMZhc5q/Qrzy7GbZ\n5t+uNc9Gcg6OiWlawpn0ltlDjsSMaw4DOcv8ZoYsmhUd7KeZiFBpFN3J2vcgZEks\neEajjD8rgydWveclp9KpAPPy+wUCrKCPPWprK/0/py7myfBOX3lpSl4RBQKBgQDK\noGAeOzS8hiqC328gr4uH6mkUbEhyTFiNh6KcTtX3APKbRETbA6HbcU6bvxDruF00\nGBkLYQjho8rkzlk2akM9TkU2qhSVy01QEok/PySyXpUEfzjsCgvq2jAA1O7rAQbb\nb8Z7Oiw395lkHZcWgvZu69eNwWzALfKQLxBn/9JLkQKBgQC79ZytwPnwZePqHLd4\nR4rbGlJFAzWFKZCo2KCp0HQenavrtWqDvzU0kL3xV0pUmiD1dhZLAxdEUmDQYVlB\nvt/XTNOWQfycOaGcmdFiTxa/1f9GyhfX4kV0bBlRMcUei/W6iAJmLW1anK/fjQgz\nGUsYf1Y5vG509Tlb6OsxkEq06Q==\n-----END PRIVATE KEY-----\n";
const P384_ROOT = "-----BEGIN CERTIFICATE-----\nMIICATCCAYegAwIBAgIBATAKBggqhkjOPQQDAzA5MQswCQYDVQQGEwJVUzEVMBMG\nA1UECgwMQmlzbXV0aCBUZXN0MRMwEQYDVQQDDApQLTM4NCBSb290MB4XDTI2MTEy\nMTE2NDcwNloXDTM2MTExODE2NDcwNlowOTELMAkGA1UEBhMCVVMxFTATBgNVBAoM\nDEJpc211dGggVGVzdDETMBEGA1UEAwwKUC0zODQgUm9vdDB2MBAGByqGSM49AgEG\nBSuBBAAiA2IABClugOHPSC61boQmvNdALaJK43ys/TJyn7HKNI4qmbP4aEhRAX4p\nbO4FCrjFsKxBhUwO894ZTkQ8XUR2E43VmuZcNm3DHwnGZTQyruytsOuajR1Kx1yq\n17rdFoQCftv65KNjMGEwHQYDVR0OBBYEFFil+IWv7QqU9KaFOvRH6y6137RpMB8G\nA1UdIwQYMBaAFFil+IWv7QqU9KaFOvRH6y6137RpMA8GA1UdEwEB/wQFMAMBAf8w\nDgYDVR0PAQH/BAQDAgEGMAoGCCqGSM49BAMDA2gAMGUCMA+GIlwgiXKMTxouheOP\nwNM9lrB/vrPVJ5HI/vjpDbQFeYj8iKSo3UVviNCzEiynpgIxAIJ6d4Ja193PL/Hr\nmIPuxDMduT7ON7sqcSKqnNXEgE+hl0uGX6Tn5ObWwUaT+6GGwA==\n-----END CERTIFICATE-----\n";
const RSA_INTER = "-----BEGIN CERTIFICATE-----\nMIICqzCCAjGgAwIBAgIBAjAKBggqhkjOPQQDAzA5MQswCQYDVQQGEwJVUzEVMBMG\nA1UECgwMQmlzbXV0aCBUZXN0MRMwEQYDVQQDDApQLTM4NCBSb290MB4XDTI2MTEy\nMTE2NDcwNloXDTM2MTExODE2NDcwNlowMjEVMBMGA1UECgwMQmlzbXV0aCBUZXN0\nMRkwFwYDVQQDDBBSU0EgSW50ZXJtZWRpYXRlMIIBIjANBgkqhkiG9w0BAQEFAAOC\nAQ8AMIIBCgKCAQEAxSyCMuabsPAhReH099SapPjgWKvyMM92xvkDMAiy6HfSPn75\n7M4PGmmIXCB98FT+AhdPhQHJ/cTTrmFRIPiHVw8aAdxQv2sAY3tSpv7qih6bjDUw\njup/d7E2e9Xfd84rwbMcJeMzAEiH3am1volrh7MJKy/1G8UaocCUeFaCXbZ0i1h1\nYqx0jJKQa39tM4xKPx2bkuAUFuxRejaYOwpo6pW1LCBXCDexGciqu6jGyuCrVl9Q\nSc0+3T53O19WBJ4rLbSteu0NTlNAx87TK6CZWremzKulICMW1Q9E9nfDmSx/UYwx\nvYb5mVLrfEk0JK18mHq0YPpciE0k14ds89Ff4wIDAQABo2YwZDASBgNVHRMBAf8E\nCDAGAQH/AgEAMA4GA1UdDwEB/wQEAwICBDAdBgNVHQ4EFgQU2ggN/jP/4pScjH5R\nTSI/B4utmQIwHwYDVR0jBBgwFoAUWKX4ha/tCpT0poU69EfrLrXftGkwCgYIKoZI\nzj0EAwMDaAAwZQIwDonS7MulejltfkPYzxSTKWKC0aH8EVFeQ31Bg0uUoEppFKfK\n/XCmbKq+Vh42bCz5AjEAjW/OseQDbNVYIsRpzOaDgrkDuJQDpaeq/8M0XDZ6zhWP\ndkiISGpPC9mbKv37u6JZ\n-----END CERTIFICATE-----\n";
const PSS_LEAF = "-----BEGIN CERTIFICATE-----\nMIIC3jCCAZKgAwIBAgIBAzBBBgkqhkiG9w0BAQowNKAPMA0GCWCGSAFlAwQCAQUA\noRwwGgYJKoZIhvcNAQEIMA0GCWCGSAFlAwQCAQUAogMCASAwMjEVMBMGA1UECgwM\nQmlzbXV0aCBUZXN0MRkwFwYDVQQDDBBSU0EgSW50ZXJtZWRpYXRlMB4XDTI2MTEy\nMTE2NDcwNloXDTM2MTExODE2NDcwNlowFjEUMBIGA1UEAwwLcHNzLmV4YW1wbGUw\nWTATBgcqhkjOPQIBBggqhkjOPQMBBwNCAAS8FTltD3qtDMLq4cKa3mCNJZdyGjHS\n8mkKmpMEzWJgrG6Ziz2UOxsy6okbcceqXGUJdHVMqvBaA+21BmD6T2G0o34wfDAl\nBgNVHREEHjAcggtwc3MuZXhhbXBsZYINKi5wc3MuZXhhbXBsZTATBgNVHSUEDDAK\nBggrBgEFBQcDATAdBgNVHQ4EFgQU2wnQ1Voz4V+VUwfoJBVyo6yyQyIwHwYDVR0j\nBBgwFoAU2ggN/jP/4pScjH5RTSI/B4utmQIwQQYJKoZIhvcNAQEKMDSgDzANBglg\nhkgBZQMEAgEFAKEcMBoGCSqGSIb3DQEBCDANBglghkgBZQMEAgEFAKIDAgEgA4IB\nAQAn8h3pFASbmgV1Gfh7ae5OXtnvFrzAhlNBI6QWy+obY9BgibGbCXu6xM8gD9D8\nq+NXoG2iIPwmrJohy9J/TqxWAk2ruUTd32UKjWitIwfOFxlV3lWHgcEo+TOFb+7d\ntQ2nKjnlafB7MBaVJTdqwIVQnyuDu1RNtg0uURP5hco3+VgKC/Iymqm3tEzMX29z\nR/llyB5zZ4jFPtUmS6bHJ/cnsXyoPV00KcCzUQNN28rrI5XTWecIBP9RxVYo8z58\n1LvgsSY5BJb5gbsa2M5QijTiB0GunIYA2RKHmP4plUzXItYUef/W8juOxWgVe557\nzUoS5exd+7EOCCEBuwJRvhUV\n-----END CERTIFICATE-----\n";
const CRIT_LEAF = "-----BEGIN CERTIFICATE-----\nMIICYTCCAUmgAwIBAgIBBDANBgkqhkiG9w0BAQsFADAyMRUwEwYDVQQKDAxCaXNt\ndXRoIFRlc3QxGTAXBgNVBAMMEFJTQSBJbnRlcm1lZGlhdGUwHhcNMjYxMTIxMTY0\nNzA2WhcNMzYxMTE4MTY0NzA2WjAWMRQwEgYDVQQDDAtwc3MuZXhhbXBsZTBZMBMG\nByqGSM49AgEGCCqGSM49AwEHA0IABLwVOW0Peq0MwurhwpreYI0ll3IaMdLyaQqa\nkwTNYmCsbpmLPZQ7GzLqiRtxx6pcZQl0dUyq8FoD7bUGYPpPYbSjaTBnMBcGA1Ud\nEQQQMA6CDGNyaXQuZXhhbXBsZTAMBgMqAwQBAf8EAgUAMB0GA1UdDgQWBBTbCdDV\nWjPhX5VTB+gkFXKjrLJDIjAfBgNVHSMEGDAWgBTaCA3+M//ilJyMflFNIj8Hi62Z\nAjANBgkqhkiG9w0BAQsFAAOCAQEABWdVYudeX9Tdr++0sRdVoLBugsRD0hRAu2vW\nlRA3JpJcHo71Qw1jU5zN46NhX99/yuSq/9hnH2CqQvnPrIDNxOO34Ol22ppAve0X\nxAr8SCWQPb0UfQsR5FRVnEAVQt9YZuo+9AT/dqvvvj85aetZnt0dX11FoNUhWqCL\nsYAkegW0ysxZDl2GbVOLqK7kGH0Xk2YXBC70Z59g65nWjL7XLu3TXmNWmW1nxurv\n+aTecz3U4eJbtfsayNTAkeArcAqEIiFv67hkiz2cWa6YOE6HcJZvvjiBhd+BR9h9\nCAKp1x9m3FALzjaa39D1v72ys4gAC8PjN9Ok2PQKgA3vAPXGaQ==\n-----END CERTIFICATE-----\n";
const SHA1_LEAF = "-----BEGIN CERTIFICATE-----\nMIICUzCCATugAwIBAgIBBTANBgkqhkiG9w0BAQUFADAyMRUwEwYDVQQKDAxCaXNt\ndXRoIFRlc3QxGTAXBgNVBAMMEFJTQSBJbnRlcm1lZGlhdGUwHhcNMjYxMTIxMTY0\nNzA2WhcNMzYxMTE4MTY0NzA2WjAWMRQwEgYDVQQDDAtwc3MuZXhhbXBsZTBZMBMG\nByqGSM49AgEGCCqGSM49AwEHA0IABLwVOW0Peq0MwurhwpreYI0ll3IaMdLyaQqa\nkwTNYmCsbpmLPZQ7GzLqiRtxx6pcZQl0dUyq8FoD7bUGYPpPYbSjWzBZMBcGA1Ud\nEQQQMA6CDHNoYTEuZXhhbXBsZTAdBgNVHQ4EFgQU2wnQ1Voz4V+VUwfoJBVyo6yy\nQyIwHwYDVR0jBBgwFoAU2ggN/jP/4pScjH5RTSI/B4utmQIwDQYJKoZIhvcNAQEF\nBQADggEBABI3+jHZicekvs+Qv4NEml6Ca8ElWYdOuq21Gf111hfu4zQMr9336iGi\nLjw/Yf5sD0+XeBDBaEuwkqzpep9DjnhTU7QohoQIObi/4cgPRt3eacxPzKk1kRSg\nEu3A7/gB7RhVXHBfhA+JFuCSQJC5NSARqx2hwgsjfqhT/nHRiNhDQ8+aHCUCNlkE\nrG8IvrOF1Dtfty2AiO5T/r3KKiNvKa/36C6KJRV1WGkzW1UYNoEEh5qMNd9AeSmh\ngCNC4Xy5nhuBTczMFfDl20JkSwQN4ZTTc6yaQBPau3qknLs8soxHhE5o4FA7UyPQ\nTvz6xYsw9l3jIauPCibPU11kgpv//uw=\n-----END CERTIFICATE-----\n";

const NB = 1790000000;
const NA = 1830000000;
const AT = 1800000000;

fn p256(str seed) : crypto.PrivateKey { crypto.PrivateKey.P256(crypto.P256Key.fromBytes(crypto.sha256(seed.bytes())).expect("p256")) }
fn ed(str seed) : crypto.PrivateKey { crypto.PrivateKey.Ed25519(crypto.Ed25519Key.fromSeed(crypto.sha256(seed.bytes())).expect("ed25519")) }

fn tmpl(str cn, int serial) : x509.Template {
    x509.Template { subject: x509.Name.cn(cn), serial: [u8.wrap(serial)], notBefore: NB, notAfter: NA }
}

fn show(view x509.Certificate leaf, view List<x509.Certificate> inter, view x509.Roots roots, x509.VerifyOptions o) : str {
    var opts = o;
    if opts.time == 0 { opts.time = AT; }
    match x509.verify(leaf, inter, roots, opts) {
        Ok(path) => "ok, path {path.asSlice().map(c => c.subject.commonName()).join(" < ")}",
        Err(e) => e.message(),
    }
}

fn main() : void ! x509.X509Error {
    let caKey = p256("root");
    var caT = tmpl("Test Root", 1);
    caT.isCa = true;
    let ca = x509.selfSigned(caT, caKey)?;
    let interKey = ed("intermediate");
    var interT = tmpl("Ed25519 Intermediate", 2);
    interT.isCa = true;
    interT.pathLen = 0;
    let inter = x509.issue(interT, interKey.publicKey(), ca, caKey)?;
    let leafKey = p256("leaf");
    var leafT = tmpl("leaf", 3);
    leafT.dnsNames = ["leaf.test", "*.wild.test"];
    leafT.ipAddresses = ["10.0.0.1", "2001:db8::1"];
    leafT.extKeyUsage = [x509.EKU_SERVER_AUTH];
    let leaf = x509.issue(leafT, leafKey.publicKey(), inter, interKey)?;
    var roots = x509.Roots.new();
    ref roots.add(ca);

    print("== parsed");
    print("subject {leaf.subject} issuer {leaf.issuer} version {leaf.version} serial {leaf.serial:hex}");
    print("validity {leaf.notBefore} {leaf.notAfter} at {leaf.validAt(AT)}");
    print("dns {leaf.dnsNames} ips {leaf.ipAddresses.len()} eku {leaf.extKeyUsage} ku {leaf.keyUsage}");
    print("ca {ca.isCa} {ca.keyUsage} self-issued {ca.isSelfIssued()} inter pathLen {inter.pathLen} sig {inter.sigAlg}");
    print("key ids agree {x509.bytesEqual(leaf.authorityKeyId, inter.subjectKeyId)}");
    let again = x509.parsePem(leaf.encodePem())?;
    print("pem round trip {x509.bytesEqual(again.raw, leaf.raw)}");

    print("== verify");
    print("dns: {show(leaf, [inter], roots, { name: "leaf.test" })}");
    print("upper case, trailing dot: {show(leaf, [inter], roots, { name: "LEAF.Test." })}");
    print("wildcard: {show(leaf, [inter], roots, { name: "a.wild.test" })}");
    print("wildcard, two labels: {show(leaf, [inter], roots, { name: "a.b.wild.test" })}");
    print("wildcard, bare: {show(leaf, [inter], roots, { name: "wild.test" })}");
    print("ipv4: {show(leaf, [inter], roots, { name: "10.0.0.1" })}");
    print("ipv6: {show(leaf, [inter], roots, { name: "[2001:DB8:0:0::1]" })}");
    print("other ip: {show(leaf, [inter], roots, { name: "10.0.0.2" })}");
    print("wrong name: {show(leaf, [inter], roots, { name: "other.test" })}");
    print("leaf in the pool: {show(leaf, [leaf, inter], roots, {})}");
    print("no intermediate: {show(leaf, [], roots, {})}");
    print("no roots: {show(leaf, [inter], x509.Roots.new(), {})}");
    print("expired: {show(leaf, [inter], roots, { time: NA + 1 })}");
    print("not yet valid: {show(leaf, [inter], roots, { time: NB - 1 })}");
    print("client auth: {show(leaf, [inter], roots, { purpose: .ClientAuth })}");
    print("any purpose: {show(leaf, [inter], roots, { purpose: .Any })}");
    var forged = leaf;
    forged.signature[10] = forged.signature[10] ^ 1;
    print("bad signature: {show(forged, [inter], roots, {})}");
    let otherCaKey = p256("other root");
    var otherT = tmpl("Test Root", 9);
    otherT.isCa = true;
    let otherCa = x509.selfSigned(otherT, otherCaKey)?;
    var otherRoots = x509.Roots.new();
    ref otherRoots.add(otherCa);
    print("same name, other key: {show(leaf, [inter], otherRoots, {})}");
    ref otherRoots.add(ca);
    print("then the right one: {show(leaf, [inter], otherRoots, {})}");

    // an intermediate that is not a CA, and pathlen 0 under pathlen 0
    var notCaT = tmpl("Not A CA", 4);
    let notCa = x509.issue(notCaT, interKey.publicKey(), ca, caKey)?;
    let underNotCa = x509.issue(leafT, leafKey.publicKey(), notCa, interKey)?;
    print("non-CA issuer: {show(underNotCa, [notCa], roots, {})}");
    let subKey = ed("sub");
    var subT = tmpl("Sub CA", 5);
    subT.isCa = true;
    let sub = x509.issue(subT, subKey.publicKey(), inter, interKey)?;
    let underSub = x509.issue(leafT, leafKey.publicKey(), sub, subKey)?;
    print("past pathlen 0: {show(underSub, [inter, sub], roots, {})}");
    var noSignT = tmpl("No keyCertSign", 6);
    noSignT.isCa = true;
    noSignT.keyUsage = x509.KU_DIGITAL_SIGNATURE;
    let noSign = x509.issue(noSignT, subKey.publicKey(), ca, caKey)?;
    let underNoSign = x509.issue(leafT, leafKey.publicKey(), noSign, subKey)?;
    print("CA without keyCertSign: {show(underNoSign, [noSign], roots, {})}");
    var ekuT = tmpl("Client-only CA", 7);
    ekuT.isCa = true;
    ekuT.extKeyUsage = [x509.EKU_CLIENT_AUTH];
    let ekuCa = x509.issue(ekuT, subKey.publicKey(), ca, caKey)?;
    let underEku = x509.issue(leafT, leafKey.publicKey(), ekuCa, subKey)?;
    print("CA limited to client auth: {show(underEku, [ekuCa], roots, {})}");

    // name constraints
    var ncT = tmpl("Constrained CA", 8);
    ncT.isCa = true;
    ncT.permitted = [x509.Subtree { dns: "wild.test" }, x509.Subtree { ip: [10, 0, 0, 0], mask: [255, 0, 0, 0] }];
    ncT.excluded = [x509.Subtree { dns: "bad.wild.test" }];
    let nc = x509.issue(ncT, subKey.publicKey(), ca, caKey)?;
    var inT = tmpl("inside", 10);
    inT.dnsNames = ["a.wild.test"];
    inT.ipAddresses = ["10.1.2.3"];
    print("inside the constraints: {show(x509.issue(inT, leafKey.publicKey(), nc, subKey)?, [nc], roots, {})}");
    var outT = tmpl("outside", 11);
    outT.dnsNames = ["leaf.test"];
    print("outside: {show(x509.issue(outT, leafKey.publicKey(), nc, subKey)?, [nc], roots, {})}");
    var exT = tmpl("excluded", 12);
    exT.dnsNames = ["x.bad.wild.test"];
    print("excluded: {show(x509.issue(exT, leafKey.publicKey(), nc, subKey)?, [nc], roots, {})}");
    var ipT = tmpl("ip outside", 13);
    ipT.ipAddresses = ["192.168.0.1"];
    print("ip outside: {show(x509.issue(ipT, leafKey.publicKey(), nc, subKey)?, [nc], roots, {})}");

    // RSA: a root and a leaf signed with PKCS#1 v1.5
    let rsaKey = crypto.PrivateKey.parsePem(RSA_KEY).expect("rsa key");
    var rsaT = tmpl("RSA Root", 20);
    rsaT.isCa = true;
    let rsaRoot = x509.selfSigned(rsaT, rsaKey)?;
    let rsaLeaf = x509.issue(leafT, leafKey.publicKey(), rsaRoot, rsaKey)?;
    var rsaRoots = x509.Roots.new();
    ref rsaRoots.add(rsaRoot);
    print("rsa: {rsaLeaf.sigAlg} {show(rsaLeaf, [], rsaRoots, { name: "leaf.test" })}");
    // a self-signed leaf trusted directly
    var selfT = tmpl("pinned.test", 21);
    selfT.dnsNames = ["pinned.test"];
    let selfLeaf = x509.selfSigned(selfT, leafKey)?;
    var pinned = x509.Roots.new();
    ref pinned.add(selfLeaf);
    print("self-signed leaf as its own anchor: {show(selfLeaf, [], pinned, { name: "pinned.test" })}");

    print("== openssl");
    var osslRoots = x509.Roots.fromPem(P384_ROOT)?;
    let osslInter = x509.parsePem(RSA_INTER)?;
    let pss = x509.parsePem(PSS_LEAF)?;
    print("root {osslRoots.certs[0].subject} {osslRoots.certs[0].sigAlg}; leaf {pss.sigAlg}");
    print("rsa-pss under p-384: {show(pss, [osslInter], osslRoots, { name: "x.pss.example" })}");
    print("critical extension: {show(x509.parsePem(CRIT_LEAF)?, [osslInter], osslRoots, {})}");
    print("sha-1: {show(x509.parsePem(SHA1_LEAF)?, [osslInter], osslRoots, {})}");

    print("== names");
    for n in ["leaf.test", "LEAF.TEST", "x.wild.test", "wild.test", ".wild.test", "x..wild.test", "*.wild.test", "10.0.0.1", "010.0.0.1", "::ffff:10.0.0.1", "2001:db8:0:0:0:0:0:1", "2001:db8::1:0:0:1", ""] {
        print("{n}: {x509.verifyName(leaf, n).isOk()}");
    }

    print("== csr");
    let req = x509.csr(x509.Name.of([x509.Attribute { oid: "2.5.4.10", value: "Bismuth" }, x509.Attribute { oid: "2.5.4.3", value: "acme.test" }]), ["acme.test", "www.acme.test"], leafKey)?;
    let parsed = x509.parseCsr(req)?;
    print("subject {parsed.subject} names {parsed.dnsNames} key matches {x509.bytesEqual(parsed.spki, leafKey.publicKey().encodeSpki())}");
    var badReq = req;
    badReq[badReq.len() - 3] = badReq[badReq.len() - 3] ^ 1;
    print("tampered request: {x509.parseCsr(badReq).isErr()}");
}
