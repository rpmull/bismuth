// std.crypto's limb arithmetic: GF(2^255 - 19) (five 51-bit limbs) and
// the 256-bit Montgomery arithmetic for P-256 and its order (five 52-bit
// limbs) at limb edges, as digests of all pairs of edge values; then
// X25519 (non-canonical u included), Ed25519, P-256 (ECDH, RFC 6979
// signatures, other signatures) and P-384 against OpenSSL.
import std.crypto;
import std.encoding.hex;

fn h(str s) : List<u8> { hex.decode(s).expect("hex") }

fn fe(str s) : crypto.Fe unsafe { crypto.feFromBytes(h(s).asSlice().data()) }

fn feOut(ref List<u8> acc, view crypto.Fe f) unsafe {
    var [32]u8 b;
    crypto.feToBytes(f, mem.cast<u8>(mem.addr(b)));
    for i in 0..32 { ref acc.push(b[i]); }
}

fn u(str s) : crypto.U256 unsafe { crypto.u256FromBe(h(s).asSlice().data()) }

fn uOut(ref List<u8> acc, view crypto.U256 a) unsafe {
    var [32]u8 b;
    crypto.u256ToBe(a, mem.cast<u8>(mem.addr(b)));
    for i in 0..32 { ref acc.push(b[i]); }
}

fn show(str name, view List<u8> acc) { print("{name} {crypto.sha256(acc):hex}"); }

fn fields() unsafe {
    let fs = ["0000000000000000000000000000000000000000000000000000000000000000", "0100000000000000000000000000000000000000000000000000000000000000", "0200000000000000000000000000000000000000000000000000000000000000", "1300000000000000000000000000000000000000000000000000000000000000", "41db010000000000000000000000000000000000000000000000000000000000", "ecffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f", "edffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f", "eeffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f", "ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f", "ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f", "ffffffffffff0700000000000000000000000000000000000000000000000000", "0000000000000800000000000000000000000000000000000000000000000000", "ffffffffffffffffffffffff3f00000000000000000000000000000000000000", "0000000000000000000000000000000000000000000000000010000000000000", "000000000000f8ffffffffffffffffffffffffffffffffffffffffffffffff7f", "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa2a", "cf2ffb8b9312bc2e8641c61ff970e2d20d37b4471548704d0f80426ee1b6a36c", "7d3753044c5ef1afc2b8897f379bf35e293bb8f3d52f2b4e7910b66dc5bb2c4c", "59b582d5271d27467c49c4f5ec9d968940223905aea7746f8da0560356513f5f", "74289e6f80a5625b5b6dbdf58991c4eb38a9597422cfb759c0fb34cc816f5c1b", "e4cdeaab282218b9894f8c0bc89f5d6973b94377736fa8d752e2cda469d86d6a", "9e54e328769c0543c9cad821aa879d17c6a2ddaad9a761f66c44e24c3523b53c"];
    var vs = List<crypto.Fe>();
    for s in fs { ref vs.push(fe(s)); }
    let n = vs.len();
    var feMul = List<u8>();
    for i in 0..n { for j in 0..n { feOut(ref feMul, crypto.feMul(vs[i], vs[j])); } }
    show("feMul", feMul);
    var feAdd = List<u8>();
    for i in 0..n { for j in 0..n { feOut(ref feAdd, crypto.feAdd(vs[i], vs[j])); } }
    show("feAdd", feAdd);
    var feSub = List<u8>();
    for i in 0..n { for j in 0..n { feOut(ref feSub, crypto.feSub(vs[i], vs[j])); } }
    show("feSub", feSub);
    var chain = List<u8>();
    for i in 0..n { for j in 0..n { feOut(ref chain, crypto.feMul(crypto.feMul(crypto.feAdd(vs[i], vs[j]), crypto.feSub(vs[i], vs[j])), crypto.feSub(vs[i], vs[j]))); } }
    show("chain", chain);
    var feSq = List<u8>();
    for i in 0..n { feOut(ref feSq, crypto.feSq(vs[i])); }
    show("feSq", feSq);
    var feSq2 = List<u8>();
    for i in 0..n { feOut(ref feSq2, crypto.feSq2(vs[i])); }
    show("feSq2", feSq2);
    var feNeg = List<u8>();
    for i in 0..n { feOut(ref feNeg, crypto.feNeg(vs[i])); }
    show("feNeg", feNeg);
    var feMulSmall = List<u8>();
    for i in 0..n { feOut(ref feMulSmall, crypto.feMulSmall(vs[i], 121666)); }
    show("feMulSmall", feMulSmall);

    let us = ["0000000000000000000000000000000000000000000000000000000000000000", "0000000000000000000000000000000000000000000000000000000000000001", "0000000000000000000000000000000000000000000000000000000000000002", "0000000000000000000000000000000000000000000000000000000000000003", "ffffffff00000001000000000000000000000000fffffffffffffffffffffffe", "ffffffff00000001000000000000000000000000fffffffffffffffffffffffd", "ffffffff00000001000000000000000000000000ffffffffffefffffffffffff", "8000000000000000000000000000000000000000000000000000000000000000", "0000000100000000000000000000000000000000000000000000000000000000", "0000000000000000000000000000000000000000ffffffffffffffffffffffff", "0000000000000001000000000000000000000000000000000000000000000000", "000000000000ffffffffffffffffffffffffffffffffffffffffffffffffffff", "000000000000000000000000000000000000000000000000000fffffffffffff", "7fffffff800000008000000000000000000000007fffffffffffffffffffffff", "ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632550", "6e465ac15fe469fdcfc147751376a042dd6cf94646f77426ffdb58a3b0d0a659", "04c8b9d6c6209aa5f643bafc8bc35b750a4095aa5951bd13a18172e5c98bcc2a", "560a8c54733c8199de5f50f90a7fe23939cbbab7ddebc93eaae2bbe446ec4fb9", "af7597882a82d663d065cff5e65b15360cd30b6f2bba4c5c43e65a013ddc169d", "7905ebfde2bd81bc3494a278f1fc7b639263d25f7899b684bebad17ec7b66f89"];
    let fp = crypto.fpModulus();
    let fnm = crypto.fnModulus();
    var ps = List<crypto.U256>();
    var ns = List<crypto.U256>();
    for s in us {
        ref ps.push(u(s));
        ref ns.push(crypto.modReduceOnce(u(s), fnm.m));
    }
    let m = ps.len();
    var fpMul = List<u8>();
    for i in 0..m { for j in 0..m { uOut(ref fpMul, crypto.fpMul(ps[i], ps[j])); } }
    show("fpMul", fpMul);
    var fpAdd = List<u8>();
    for i in 0..m { for j in 0..m { uOut(ref fpAdd, crypto.fpAdd(ps[i], ps[j])); } }
    show("fpAdd", fpAdd);
    var fpSub = List<u8>();
    for i in 0..m { for j in 0..m { uOut(ref fpSub, crypto.fpSub(ps[i], ps[j])); } }
    show("fpSub", fpSub);
    var nMul = List<u8>();
    for i in 0..m { for j in 0..m { uOut(ref nMul, crypto.montMul(ns[i], ns[j], fnm)); } }
    show("montMul n", nMul);
    var nAdd = List<u8>();
    for i in 0..m { for j in 0..m { uOut(ref nAdd, crypto.modAdd(ns[i], ns[j], fnm)); } }
    show("modAdd n", nAdd);
    var nSub = List<u8>();
    for i in 0..m { for j in 0..m { uOut(ref nSub, crypto.modSub(ns[i], ns[j], fnm)); } }
    show("modSub n", nSub);
    var fpSq = List<u8>();
    for i in 0..m { uOut(ref fpSq, crypto.fpSq(ps[i])); }
    show("fpSq", fpSq);
    var nSq = List<u8>();
    for i in 0..m { uOut(ref nSq, crypto.montSq(ns[i], fnm)); }
    show("montSq n", nSq);
    var fpInv = List<u8>();
    for i in 0..m { uOut(ref fpInv, crypto.fpInv(ps[i])); }
    show("fpInv", fpInv);
}

fn main() : void ! crypto.CryptoError {
    fields();

    print("x25519 {crypto.constantTimeEqual(crypto.x25519(h("860d2f04860ce8b6527997f38e876e3457ae198f701d7ae45adc0cba39bc1380"), h("ac4efe1a49cc22a40e3f02b802cfbdacaff9aeb8bb9a309bfe6f09f707dca6e3"))?, h("e75ca1b7cfc4ba584c4c4bfa5e96df2de09740ab6f6fc0090ab2df794b92d51b"))}");
    print("x25519 {crypto.constantTimeEqual(crypto.x25519(h("981c78980e81384869a42e0a1d6d8a205b0789a75846858db1c26eaa2bb99ca2"), h("f12c2d21c50790347d630bcf5a6af2304d6a4e094e79f469f9ee4796f11aa59c"))?, h("d8264f106ed49693b6f503f9a9caf6e755597a6da8fe1e85314670614875a43b"))}");
    print("x25519 {crypto.constantTimeEqual(crypto.x25519(h("1d0f5b9f1b6d92fd27ac35f25c7633b375c0ff2aeac623b0e7820d38ee7d352b"), h("fea52dad82c0f03a0986ae7b1c2af0c4cdd019eba59880ac5d4fe0280480c581"))?, h("8512af6887ff1c01f2c5e38c86d3cbb5d41af2de91e9baebb58714b12c807d26"))}");
    print("x25519 {crypto.constantTimeEqual(crypto.x25519(h("4f90eda8c8c33d6c50a8a23624eb8fff892286eeaf2d5d557211f95d04795fa7"), h("ba1e706a153c88257c3cb782a61c19aced7c0feee5da2a98a7e514d710f86620"))?, h("e81c0e35b9930272e720137487280122f4b0b4974a57c1d2fdad2eefd6087d18"))}");
    print("x25519 {crypto.constantTimeEqual(crypto.x25519(h("1957ee9f10b4c9b99aaba15113e070f12753a9a0c258316d91a581e1a09ba323"), h("f2ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f"))?, h("27535decefbc389dd354441af51017ca7566eaeb833f66c0f7d0fab0ff0ca351"))}");
    print("x25519 {crypto.constantTimeEqual(crypto.x25519(h("f6ca114c375c6d81187e820d8b0172a1c496e152e25fc556a39c3731d09ac89d"), h("4806a3a5c2e1a003aa5ddb808d0a6e34c0c994d8e1c7aa277e534732246501f6"))?, h("06d4ddaf52166884b787158f20e32eb6005ffdbe11257faf96fca6ab14d07428"))}");

    var m0 = List<u8>();
    for j in 0..0 { ref m0.push(u8.wrap(j * 7 + 0)); }
    let e0 = crypto.Ed25519Key.fromSeed(h("288da4a323578db327e1a695e1c28325128cfd205f0f4e4fba46e17eba29d273"))?;
    print("ed25519 0 bytes: public {crypto.constantTimeEqual(e0.publicKey(), h("ed25a3a22ce914c0ab095b84ae8b69b4d9eddc5a58874a55a4154ffe933e99d8"))} signature {crypto.constantTimeEqual(e0.sign(m0), h("07e9e03c7c978066045f4d4c901d7fa167a3269e88dcfecfbac7ed4ac984a3f20e75f0139b6f820851c590a4b4c7378b7cc4fdbacaa28ac37e8f461bf3b6180c"))} verifies {crypto.ed25519Verify(h("ed25a3a22ce914c0ab095b84ae8b69b4d9eddc5a58874a55a4154ffe933e99d8"), m0, h("07e9e03c7c978066045f4d4c901d7fa167a3269e88dcfecfbac7ed4ac984a3f20e75f0139b6f820851c590a4b4c7378b7cc4fdbacaa28ac37e8f461bf3b6180c"))}");
    var m1 = List<u8>();
    for j in 0..1 { ref m1.push(u8.wrap(j * 7 + 1)); }
    let e1 = crypto.Ed25519Key.fromSeed(h("04b13136f26fa4af85efb105126a297063f64b641691bcb901d87e604d2ac518"))?;
    print("ed25519 1 bytes: public {crypto.constantTimeEqual(e1.publicKey(), h("ee62f0050cee18bb484d8b175d5c036648eda2a74d12be7ccda1a9d05e42da98"))} signature {crypto.constantTimeEqual(e1.sign(m1), h("1468840cb26112dc136d2a38892515b19055ec5e06afdd6d5d5481803da62e6e3570748b571c9d4aed7e1ff8074d723b2a82c8233b9ff3e1beb8ae782f20af06"))} verifies {crypto.ed25519Verify(h("ee62f0050cee18bb484d8b175d5c036648eda2a74d12be7ccda1a9d05e42da98"), m1, h("1468840cb26112dc136d2a38892515b19055ec5e06afdd6d5d5481803da62e6e3570748b571c9d4aed7e1ff8074d723b2a82c8233b9ff3e1beb8ae782f20af06"))}");
    var m2 = List<u8>();
    for j in 0..64 { ref m2.push(u8.wrap(j * 7 + 2)); }
    let e2 = crypto.Ed25519Key.fromSeed(h("c28356000c62862259e0f1d037d320f01c2500d8e541df9e243b5726a06a8a59"))?;
    print("ed25519 64 bytes: public {crypto.constantTimeEqual(e2.publicKey(), h("1ca687e066a51d214ecbd8a3654c9a2b405dc336d3acf0fb1a6746fc9ebe0484"))} signature {crypto.constantTimeEqual(e2.sign(m2), h("db5c71a96182e217627fb907436d90775efb1f69c3b99d0524095716550a3c8b2c2ad8f46b41b991eeb87a82454172a8f520f2d2f0761928029cc216b2be9e0b"))} verifies {crypto.ed25519Verify(h("1ca687e066a51d214ecbd8a3654c9a2b405dc336d3acf0fb1a6746fc9ebe0484"), m2, h("db5c71a96182e217627fb907436d90775efb1f69c3b99d0524095716550a3c8b2c2ad8f46b41b991eeb87a82454172a8f520f2d2f0761928029cc216b2be9e0b"))}");
    var m3 = List<u8>();
    for j in 0..1000 { ref m3.push(u8.wrap(j * 7 + 3)); }
    let e3 = crypto.Ed25519Key.fromSeed(h("c827cd3e5ff71f678cd74f1559da100db72f66e0f02c401a7f352bbd3a96aa18"))?;
    print("ed25519 1000 bytes: public {crypto.constantTimeEqual(e3.publicKey(), h("080149464e783a179521b8d13de2848a37723d0945ecf560e37cca45c7e46376"))} signature {crypto.constantTimeEqual(e3.sign(m3), h("f3ed1e56ed4971740a339ff00e9b1f4a58b7ef7680d3ee0d8bdb5fa532bcc2c9b7f26164d69854073d68ae96e91b6419f4898f911342d2b78df4aed8018f510c"))} verifies {crypto.ed25519Verify(h("080149464e783a179521b8d13de2848a37723d0945ecf560e37cca45c7e46376"), m3, h("f3ed1e56ed4971740a339ff00e9b1f4a58b7ef7680d3ee0d8bdb5fa532bcc2c9b7f26164d69854073d68ae96e91b6419f4898f911342d2b78df4aed8018f510c"))}");

    let k0 = crypto.P256Key.fromBytes(h("0000000000000000000000000000000000000000000000000000000000000001"))?;
    let peer0 = crypto.P256PublicKey.decode(h("047af2a40f4b513bd6d8f9812f23ed8b85fef711d39415735f8a3a5da4d09f61a76dfa95d693e53553c0c1e97b54e1012601cae1cac9b9f17dddd16898e3314aab"))?;
    print("p256 0: public {crypto.constantTimeEqual(k0.publicKey().encode(), h("046b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c2964fe342e2fe1a7f9b8ee7eb4a7c0f9e162bce33576b315ececbb6406837bf51f5"))} shared {crypto.constantTimeEqual(k0.sharedSecret(peer0)?, h("7af2a40f4b513bd6d8f9812f23ed8b85fef711d39415735f8a3a5da4d09f61a7"))} rfc6979 {crypto.constantTimeEqual(k0.sign(h("042f12a435c12b5fe8603c719b83e0c9272f6a04d799e32d5a3874a7f4c5d998e2ab349de77bd0e1")), h("3b1d902a2af2d81e2870f27897512609ad34bf63932bb1eaa99137666d2ff65222039c393e4e941d5a8807829e245a1d0b521a518dc42d721245951944e4df83"))} verifies {k0.publicKey().verify(h("042f12a435c12b5fe8603c719b83e0c9272f6a04d799e32d5a3874a7f4c5d998e2ab349de77bd0e1"), h("be84c6061de75dca5e6f70d5522532c4b5561a9e3e01c7f2634a21f67566056e891761fa6694bf5661659992b62e4843fa828110b26a653ab06ec03c0dfae630"))} {k0.publicKey().verify(h("042f12a435c12b5fe8603c719b83e0c9272f6a04d799e32d5a3874a7f4c5d998e2ab349de77bd0e1"), h("3b1d902a2af2d81e2870f27897512609ad34bf63932bb1eaa99137666d2ff65222039c393e4e941d5a8807829e245a1d0b521a518dc42d721245951944e4df83"))}");
    let k1 = crypto.P256Key.fromBytes(h("0000000000000000000000000000000000000000000000000000000000000002"))?;
    let peer1 = crypto.P256PublicKey.decode(h("049d425b257fe2bb5cb762736431fbf564155c10fccfd2c234ecff96f56965d5253a60305a34598cb3b120ec3622292eefde7bf32b67947d575a5e92a7801f19d4"))?;
    print("p256 1: public {crypto.constantTimeEqual(k1.publicKey().encode(), h("047cf27b188d034f7e8a52380304b51ac3c08969e277f21b35a60b48fc4766997807775510db8ed040293d9ac69f7430dbba7dade63ce982299e04b79d227873d1"))} shared {crypto.constantTimeEqual(k1.sharedSecret(peer1)?, h("f7262a9a0067c8788d3ad4c5504034af238187b4cc42f6503431a7725e3f9202"))} rfc6979 {crypto.constantTimeEqual(k1.sign(h("be0852cabbc82fbfce2377c6ac880b7b3331f9c52b2e4648743c306bab78ae5481ee4f076e698790")), h("61cc53a6ce503d018b0682edbef75dadce865d9908b979e2c347a6ddd66905210abc5302ff8adbcd9a2be07a36fcbd7de46d48b37c74321cc0451991a9a40600"))} verifies {k1.publicKey().verify(h("be0852cabbc82fbfce2377c6ac880b7b3331f9c52b2e4648743c306bab78ae5481ee4f076e698790"), h("2eac93124f4f70de9e39c35a6f0aa5b894d6db75840545d019c9b74aaa46f416d38f484cc53400fd8f1f60911046abbfdc8f453e1fb2954bb8a0745be3bc97f5"))} {k1.publicKey().verify(h("be0852cabbc82fbfce2377c6ac880b7b3331f9c52b2e4648743c306bab78ae5481ee4f076e698790"), h("61cc53a6ce503d018b0682edbef75dadce865d9908b979e2c347a6ddd66905210abc5302ff8adbcd9a2be07a36fcbd7de46d48b37c74321cc0451991a9a40600"))}");
    let k2 = crypto.P256Key.fromBytes(h("0000000000000000000000000000000000000000000000000000000000000003"))?;
    let peer2 = crypto.P256PublicKey.decode(h("04140da15d82f5c65677e4cdbee89a26362fb76c30c34c5ef7eb347e8fb262608749a7a3ded2b0762688b8bddb57bbbfe402eb38cf8970c78a770405118271dc19"))?;
    print("p256 2: public {crypto.constantTimeEqual(k2.publicKey().encode(), h("045ecbe4d1a6330a44c8f7ef951d4bf165e6c6b721efada985fb41661bc6e7fd6c8734640c4998ff7e374b06ce1a64a2ecd82ab036384fb83d9a79b127a27d5032"))} shared {crypto.constantTimeEqual(k2.sharedSecret(peer2)?, h("4d038a74f6d5852a16004fd440721848a5f523a6e0b6dc7d723c5db35ca65a4e"))} rfc6979 {crypto.constantTimeEqual(k2.sign(h("7cf9948f17383f15195030f2c0c8f1bd944a90c9cb484d17ca14c1efec8b99f4d8f2988b118f853f")), h("1e1571cee58a745abe1d151c686c2a9d9c7d457fe99447f40255d00551421e4cac2e3f0ceb921ea2e061aa74bbadbc511925b2004b2aaf1192a2ee5db8ca1da6"))} verifies {k2.publicKey().verify(h("7cf9948f17383f15195030f2c0c8f1bd944a90c9cb484d17ca14c1efec8b99f4d8f2988b118f853f"), h("3735a89ff8e9140d9846017e8aa5afd9c17ea71151828f225c6e9117f9e5bf55e8d6e76435337967d67eaa5e83477040515314b4935d69643d64fc66be98518d"))} {k2.publicKey().verify(h("7cf9948f17383f15195030f2c0c8f1bd944a90c9cb484d17ca14c1efec8b99f4d8f2988b118f853f"), h("1e1571cee58a745abe1d151c686c2a9d9c7d457fe99447f40255d00551421e4cac2e3f0ceb921ea2e061aa74bbadbc511925b2004b2aaf1192a2ee5db8ca1da6"))}");
    let k3 = crypto.P256Key.fromBytes(h("ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632550"))?;
    let peer3 = crypto.P256PublicKey.decode(h("04cfb1661d3723ccd93060ab1d7ae429f80be9289fe635afc4bf12b3a5c160ad07fb394d492746e554cf4af060bce6885707792ca7d2ea5f5eff0bca50c83137f3"))?;
    print("p256 3: public {crypto.constantTimeEqual(k3.publicKey().encode(), h("046b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c296b01cbd1c01e58065711814b583f061e9d431cca994cea1313449bf97c840ae0a"))} shared {crypto.constantTimeEqual(k3.sharedSecret(peer3)?, h("cfb1661d3723ccd93060ab1d7ae429f80be9289fe635afc4bf12b3a5c160ad07"))} rfc6979 {crypto.constantTimeEqual(k3.sign(h("39be7884f8d5ac3d548c534bb9cb0683354c38d8d02e997b8808e27d1f0607c2138e31f4330e9b54")), h("630115e6f9e455e6cba5ce4421e46a6cf6b7aef0a5bada77bf089fba063fe14e3ccf51fe7963a1307a746d9db8f0ac27f2ffd9cfdfc17d0dfe24866e90682ce4"))} verifies {k3.publicKey().verify(h("39be7884f8d5ac3d548c534bb9cb0683354c38d8d02e997b8808e27d1f0607c2138e31f4330e9b54"), h("5f99456df1ff42111700f36e993706cb3ce0edecfefe82d29e90592e8b4f362ff0b18f5d03d319e647bee37cc5d2750a32916531deddd10285f6d838dd362ae9"))} {k3.publicKey().verify(h("39be7884f8d5ac3d548c534bb9cb0683354c38d8d02e997b8808e27d1f0607c2138e31f4330e9b54"), h("630115e6f9e455e6cba5ce4421e46a6cf6b7aef0a5bada77bf089fba063fe14e3ccf51fe7963a1307a746d9db8f0ac27f2ffd9cfdfc17d0dfe24866e90682ce4"))}");
    let k4 = crypto.P256Key.fromBytes(h("ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc63254f"))?;
    let peer4 = crypto.P256PublicKey.decode(h("048bd6cdf3106df955875b13d62f97602697d7a72748c49eb404f7376986edd0cbbd9a1472ec5e0d10b41e8ecf7eaf3266bd6c0b98de6e6acc4bbbbdccc327b56b"))?;
    print("p256 4: public {crypto.constantTimeEqual(k4.publicKey().encode(), h("047cf27b188d034f7e8a52380304b51ac3c08969e277f21b35a60b48fc47669978f888aaee24712fc0d6c26539608bcf244582521ac3167dd661fb4862dd878c2e"))} shared {crypto.constantTimeEqual(k4.sharedSecret(peer4)?, h("57d81535aa6178740867fe7277accbeb8b4d29e25e97852f5771e3ff8999e64a"))} rfc6979 {crypto.constantTimeEqual(k4.sign(h("e2301ac8e8caf878c81f25c018386615863464751b02c31fa298634a4ffa753fe8835b0436ab230f")), h("a3fce7d62ae0da5e611a8404e72457f59a722d8204111ca266f56cc82a179ed72157b217a15478b4ed3267ce7fddcf9b7694f4132c11e7e80b1fd27521bcdd27"))} verifies {k4.publicKey().verify(h("e2301ac8e8caf878c81f25c018386615863464751b02c31fa298634a4ffa753fe8835b0436ab230f"), h("948239d0d285390bf755f66756147d3167a0e191f60b0312243eab53f4b97269c4d13e4a71514e40e3522b8a93359c9bb2adfcfb268865bdd4b87acb049b6c41"))} {k4.publicKey().verify(h("e2301ac8e8caf878c81f25c018386615863464751b02c31fa298634a4ffa753fe8835b0436ab230f"), h("a3fce7d62ae0da5e611a8404e72457f59a722d8204111ca266f56cc82a179ed72157b217a15478b4ed3267ce7fddcf9b7694f4132c11e7e80b1fd27521bcdd27"))}");
    let k5 = crypto.P256Key.fromBytes(h("8000000000000000000000000000000000000000000000000000000000000000"))?;
    let peer5 = crypto.P256PublicKey.decode(h("04b49ce6b6cc4c20b603c78ae2f4a6084fc48e2878df133fd522a14c5a9d4abd5566694dcbf7a4278ef1c241966eedafb0285a871aed3bfb6b81b9f9544e93c358"))?;
    print("p256 5: public {crypto.constantTimeEqual(k5.publicKey().encode(), h("0477b20a912e6b23135066e911891524bc4efe3560e3e92350b52dec8f375f2b54a3dc291825cea3f7f7b10bfcdd038a72df623da1e850e0f1caa801fcd6cc67ff"))} shared {crypto.constantTimeEqual(k5.sharedSecret(peer5)?, h("c91a3303b7638447f91e384c14f2b5c011a7a541d553be0909a5af6499c158a3"))} rfc6979 {crypto.constantTimeEqual(k5.sign(h("93606ebe167492d1cffe05bef6df46b027f2af40b956478f3cfd51e3814e8616ec76c2379103e7b4")), h("afad4fbb2e8428fc64b950f1ba4c6cda492ef6bfad1fe7f571f740cd6ad477ec10e2190e6e726463a6ab3734bc848f4b45a28149d0dfbbe689484834d4ec567d"))} verifies {k5.publicKey().verify(h("93606ebe167492d1cffe05bef6df46b027f2af40b956478f3cfd51e3814e8616ec76c2379103e7b4"), h("2a2ff70eeaa538a2043fb9a746f07e1ec9ad3fbabf84f793824949134d15b4ceafc469cd55feaed2bfae25ab3d12da1ac62b67ee4d5e8097b04ac8c3b9dbec85"))} {k5.publicKey().verify(h("93606ebe167492d1cffe05bef6df46b027f2af40b956478f3cfd51e3814e8616ec76c2379103e7b4"), h("afad4fbb2e8428fc64b950f1ba4c6cda492ef6bfad1fe7f571f740cd6ad477ec10e2190e6e726463a6ab3734bc848f4b45a28149d0dfbbe689484834d4ec567d"))}");
    let k6 = crypto.P256Key.fromBytes(h("73c4f6329cb612211422ac23cc4f84cfb2b5b5197225a1f20e9a77cac978660e"))?;
    let peer6 = crypto.P256PublicKey.decode(h("044c2183b3aa3f43695b96f06faca733a59a0e77341f331da77a1ff97d0bcff5b225c02a0a1e0a2a7c193f68ec50b423216b83bd246a11c60d4706cfffe824692e"))?;
    print("p256 6: public {crypto.constantTimeEqual(k6.publicKey().encode(), h("04a39cc4aa4bf03ac81f369ace2eda0ec87418bda8c9dd381d479c212cd206a871a17826374ed6518e067dc3b2779e1da088d0c6ce0090cafa70951ea9dfc64e91"))} shared {crypto.constantTimeEqual(k6.sharedSecret(peer6)?, h("cbd21b65ebbd559877f04dc76eac2e20a95229ef513090fd7ff1c0cf845daaf7"))} rfc6979 {crypto.constantTimeEqual(k6.sign(h("b73791fb1a1aa02b61cc478f06e347cc93f61062d96a1a40df7c9733bcdadabdf69819ee20add660")), h("136f3a9284fcca16cdf2e063d82c8ad3dbaf8b0119b513522b06d349fa9c48262649e67bd4659dcc1bc73e4b537332c24a4ae7e5e6327a6e76e92d9263748887"))} verifies {k6.publicKey().verify(h("b73791fb1a1aa02b61cc478f06e347cc93f61062d96a1a40df7c9733bcdadabdf69819ee20add660"), h("be939c875c5a07f12946cc0a713a09b6af4a6d1b4bfbfe9807b85b74bf3510220d90ee4e292f2076a7dc547c5105f396e3a1b01bc0a289fea3ba73e4f7881299"))} {k6.publicKey().verify(h("b73791fb1a1aa02b61cc478f06e347cc93f61062d96a1a40df7c9733bcdadabdf69819ee20add660"), h("136f3a9284fcca16cdf2e063d82c8ad3dbaf8b0119b513522b06d349fa9c48262649e67bd4659dcc1bc73e4b537332c24a4ae7e5e6327a6e76e92d9263748887"))}");
    let k7 = crypto.P256Key.fromBytes(h("e5a8b4b36fd747a1c94b7efa8ca09c82e869050e4c8042d41b4c4bda44e2af0d"))?;
    let peer7 = crypto.P256PublicKey.decode(h("0477c8550eaa3648b6cf29fa5c9687061dd437aaa1cfedd21d4b07d3762b1168c7ce610c56d938426d11e0e64ccb38d7b5ef7a181339c14c99c9c4a5f89a944936"))?;
    print("p256 7: public {crypto.constantTimeEqual(k7.publicKey().encode(), h("040f2a008bfda639f8e9cc31c5ea6a8069ddf590409b1493a331675e9a1a1db428baf4c6f4d3978ad02130ce1973c7420a48fc0c81180228a98b6de9323678fa3e"))} shared {crypto.constantTimeEqual(k7.sharedSecret(peer7)?, h("b49f8440d8db7e9e61e234f765098d05a0167a585d3cc1093b30175a1444a3da"))} rfc6979 {crypto.constantTimeEqual(k7.sign(h("a751179581c9939b68f861e8b9252a555e232622548fea48b70aa0e47c6e2ef7397e0a5e4504d887")), h("87e74f55be5dc16b43fe9bfcb07383270d4d7015c2cbe0ecea931f6972cff06eaf943e4a275d846586bad4e43d2407f4824734a725129b4c79429ac76250cc67"))} verifies {k7.publicKey().verify(h("a751179581c9939b68f861e8b9252a555e232622548fea48b70aa0e47c6e2ef7397e0a5e4504d887"), h("ef899e3c7b53423a108147393035db0f9b69e7513d2e50e26ce8f5d815ec867b24832177b78b3198eec012a9fcc60284f3d1ce5bf2b673436ae7f01a967a15a8"))} {k7.publicKey().verify(h("a751179581c9939b68f861e8b9252a555e232622548fea48b70aa0e47c6e2ef7397e0a5e4504d887"), h("87e74f55be5dc16b43fe9bfcb07383270d4d7015c2cbe0ecea931f6972cff06eaf943e4a275d846586bad4e43d2407f4824734a725129b4c79429ac76250cc67"))}");

    let q0 = crypto.P384PublicKey.decode(h("043511870afc357eec8e511a25c2c8d14e9c5f05d7833adb3365ac12c17154fab4d96cb834a0fd2aa1319d15b7be6df5a07999aec9b52b8e03d36f37470e1274f431dc997f1db158318991edca7b953da733d99b2ea77548ec8ad7f3549948f0c8"))?;
    print("p384 0: verifies {q0.verify(crypto.Hash.Sha384, h("ebeb2a3b6a09b6207dd46df9db78c0a5f367394be3210eb3c142c0aa3d1f5c78e56a169513a9733605428f63dacff2c2fe8f"), h("c2de497ddacd40349113e90633dcbf1ef89203b51dfb3665d5d71a8f8659202350485ef22a880516dbbe82ab86d13d0890258073bab6e5ddc5827a01d3f5069ef1c740d01f2262a8c1063a745cafa2d0663a3ffdce914b3005171bd68e2b02ea"))} other message {q0.verify(crypto.Hash.Sha384, h("00ebeb2a3b6a09b6207dd46df9db78c0a5f367394be3210eb3c142c0aa3d1f5c78e56a169513a9733605428f63dacff2c2fe8f"), h("c2de497ddacd40349113e90633dcbf1ef89203b51dfb3665d5d71a8f8659202350485ef22a880516dbbe82ab86d13d0890258073bab6e5ddc5827a01d3f5069ef1c740d01f2262a8c1063a745cafa2d0663a3ffdce914b3005171bd68e2b02ea"))}");
    let q1 = crypto.P384PublicKey.decode(h("04ec7704d06e1802ad0d22b26bb1bfbf18c1dfa4583d6391eec8bfef0dbb6bbe10f42c5f4604e5f241996aeb0d81d964b8d37f7444e28bd4de3b574cb4eae1bf8f455d0601b5d0635990247ae3878ca5dddd58157720408a3c49b54dd2350cba11"))?;
    print("p384 1: verifies {q1.verify(crypto.Hash.Sha384, h("b382497f653ad25bd650a5a6c281bd829fd228e6543c3cefa4ddb03ac58a25a81894bf0d8d2a709a2ef1c93821823e24056d"), h("7aa02650812f1aee064a4b6ca1ff4992f6d47188225ac0193d6e1cc8aa7320dc5f1d88c25e7b0dcfa16b8c343b0adf678c01b312a72287501c2cdaeac1f9fddc84f036b8237d92ed9129cad49920611353750a0fa76a28be036bf3220a0de562"))} other message {q1.verify(crypto.Hash.Sha384, h("00b382497f653ad25bd650a5a6c281bd829fd228e6543c3cefa4ddb03ac58a25a81894bf0d8d2a709a2ef1c93821823e24056d"), h("7aa02650812f1aee064a4b6ca1ff4992f6d47188225ac0193d6e1cc8aa7320dc5f1d88c25e7b0dcfa16b8c343b0adf678c01b312a72287501c2cdaeac1f9fddc84f036b8237d92ed9129cad49920611353750a0fa76a28be036bf3220a0de562"))}");
    let q2 = crypto.P384PublicKey.decode(h("04331c60dc07a8b32855ecef0ed66a0fc685485aaf80a233a1559bad6a25c1f30e7bfc19fb60f81f280a4a9318ba83f792936cc5bfc49e64fed1868464f99f2a8e2104de51b58d80a3beb118bfe2f38eca666b2ae6db42f8284ab3f143bedc6928"))?;
    print("p384 2: verifies {q2.verify(crypto.Hash.Sha384, h("c8462cd68c8be7f38800ed49f321d1a932a0f6eb0345692a4dd2c926fa6f2050f49654e4d31fa4df93b995f25fe5a41cb6c4"), h("e532be31243014a5f216be9604b3f93d4df30d58dbb3c5a97735cb2fd5ad7da84ed8bf1cc2b4c6a4ccec43bec41723a574a872d6d5ea87508add4fb7efbd746c1f0e635b07f1c36cc3c387c70fa9ea29f47327bedc1ff76f6c3b30103bc026af"))} other message {q2.verify(crypto.Hash.Sha384, h("00c8462cd68c8be7f38800ed49f321d1a932a0f6eb0345692a4dd2c926fa6f2050f49654e4d31fa4df93b995f25fe5a41cb6c4"), h("e532be31243014a5f216be9604b3f93d4df30d58dbb3c5a97735cb2fd5ad7da84ed8bf1cc2b4c6a4ccec43bec41723a574a872d6d5ea87508add4fb7efbd746c1f0e635b07f1c36cc3c387c70fa9ea29f47327bedc1ff76f6c3b30103bc026af"))}");
}
