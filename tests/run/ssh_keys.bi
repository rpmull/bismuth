// std.net.ssh's keys, signatures and packet protection checked against
// outside answers: keys, fingerprints, a hashed known_hosts and
// signatures from OpenSSH 9.6's ssh-keygen, encrypted keys (ssh-keygen -Y sign signs its
// SSHSIG blob with the ordinary SSH signature formats); key derivation
// (RFC 4253 section 7.2) and packets sealed with every cipher
// (PROTOCOL.chacha20poly1305, RFC 5647 as OpenSSH does it, RFC 4344 with
// RFC 6668's MACs and their encrypt-then-MAC forms) computed by Python's
// hashlib and cryptography (OpenSSL). The SSH RFCs carry no test vectors
// of their own.
import std.crypto;
import std.encoding.hex;
import std.net.ssh;

const ED25519 = "-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW\nQyNTUxOQAAACDjQ8EhwEr7wFZFKqH0t5n4NUf4PAIKIwanR6LPqeR/1gAAAJB/wmVDf8Jl\nQwAAAAtzc2gtZWQyNTUxOQAAACDjQ8EhwEr7wFZFKqH0t5n4NUf4PAIKIwanR6LPqeR/1g\nAAAEA2uGM8VfFifBP+74OAm4dzN286pXdzYOLQi/16wn1XgeNDwSHASvvAVkUqofS3mfg1\nR/g8AgojBqdHos+p5H/WAAAADGVkMjU1MTkgdGVzdAE=\n-----END OPENSSH PRIVATE KEY-----\n";
const ECDSA = "-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAaAAAABNlY2RzYS\n1zaGEyLW5pc3RwMjU2AAAACG5pc3RwMjU2AAAAQQQA7ezAca4OpacCnjtSgdJWlJLl4LsV\nIK8GoaE4kgJx7W8fSCmseBwLNTgCGRdFDLJzO2X//Qv9GHv6RjXYQeIYAAAAqJF1KquRdS\nqrAAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBADt7MBxrg6lpwKe\nO1KB0laUkuXguxUgrwahoTiSAnHtbx9IKax4HAs1OAIZF0UMsnM7Zf/9C/0Ye/pGNdhB4h\ngAAAAgS54NNoiDGHdHJcu4o/wsgk24qdD/+9YZQhfdfe22rlgAAAAKZWNkc2EgdGVzdAEC\nAwQFBg==\n-----END OPENSSH PRIVATE KEY-----\n";
const RSA = "-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAABFwAAAAdzc2gtcn\nNhAAAAAwEAAQAAAQEAmX4emXBhWwNa/+i7mYjj4V8mwnt2kJ/wpwGI6uL/5m501lPonSj+\njRwloUACkqit2cmi855JygXjksF5QFXo45ghcN+weVbCTlPE6MMgFc584UDPKvx2iQVCwK\nNwkW3JrREAftcoAYJ1HiYupRQbBWhlZQGASDeLcBrGV/MdyuLeiZ5HJU7OKwztA8XwnMaw\nvR9nu1518rGefi8TglNpqrAXKUkKSz0mBO3ZTd1sH1Gk8loQWykXM2kKxNwUgEARLBfLA5\nHkI+tiOlRb1cLtVHkLk3mHCAw+ha9y9CVDdE0vF68kpGyqFjO59tMj2xMEXx1kw+jOZH05\nwD1zFrCbDwAAA8Ad7+KqHe/iqgAAAAdzc2gtcnNhAAABAQCZfh6ZcGFbA1r/6LuZiOPhXy\nbCe3aQn/CnAYjq4v/mbnTWU+idKP6NHCWhQAKSqK3ZyaLznknKBeOSwXlAVejjmCFw37B5\nVsJOU8TowyAVznzhQM8q/HaJBULAo3CRbcmtEQB+1ygBgnUeJi6lFBsFaGVlAYBIN4twGs\nZX8x3K4t6JnkclTs4rDO0DxfCcxrC9H2e7XnXysZ5+LxOCU2mqsBcpSQpLPSYE7dlN3Wwf\nUaTyWhBbKRczaQrE3BSAQBEsF8sDkeQj62I6VFvVwu1UeQuTeYcIDD6Fr3L0JUN0TS8Xry\nSkbKoWM7n20yPbEwRfHWTD6M5kfTnAPXMWsJsPAAAAAwEAAQAAAQAy8GGMT3jnwPnSwvR7\nVCw4T6En2txyy7mMWxyKwzHk0dRxiqBAg+nSf7xXQsx3yoYDqICtM+NOKd0oB5BLUxd6bL\nLwaDQDWNEcOH25N4Ru6DuWb7ExFV7rQzUvhC4n/VT4XBObhKDwu1BN5KMHQuBiz44S0sg1\nb0WVuzUG3BaPjW4ntgsASw6y2Y8UzpNEEozOQcztttYdHrZalck8RLe+fNtZt+BlQXZaU7\n1dVUp9nwVG988lmuyLo+41ewTlsT2YipwZ9rAguA3ossehAInBR35Nd5ghVVXQ9EFrAt+B\nCxFhLv1RGoApSTskONf7sXhdJ+TTktLjd2YjdeGYFpW5AAAAgDvbZjA5t5IyCqyiMoTd/p\n6CFArq2HGI2i/9lieN72EAVU3cQJfa3ETLzUTBN95Mo3y87XydCyZBkfv8Ow7ctNuYK5y8\nVh5ehHDLUI4vvyoXdNw7fpUziHTrcCrDeSKlEzeav2dYPbpihBNm0O+a9DE/F/G/jtMbKu\nbNoK+j0VnYAAAAgQDUL8EcV4oFPUHFL7ElrZjuOyp9jmL99innME7ovLsukMrpfHY9qmWW\nr/nrFso6hBbBvL4G+dKGYgAQmudUdmZ2ZNbKH2oS0uG81LvRM+gV2ZxeuLOfLH+jau5c8w\nTrqJ29XE2n3LoDeAf9XHuzz3R3qp2+7uxz1dH64cRKsqVvuQAAAIEAuS/J0fB2Eg2xtXUK\nFjFBBIAmENFVv+RqJ68xCaG2kyQm5PZwSqh7kTGtCQV2Ahumk3QS7Y5Y5nztrCOY7Mf2sp\nYlPEchGf/xhu0eLDl8INdMPWa5YwGRaAwL2lrWOAE73anWreQSkIoD7JvlOip/3pQRdCHE\nohgjRFgLIKhzdQcAAAAIcnNhIHRlc3QBAgM=\n-----END OPENSSH PRIVATE KEY-----\n";
const RSA_PEM = "-----BEGIN RSA PRIVATE KEY-----\nMIIEowIBAAKCAQEAmX4emXBhWwNa/+i7mYjj4V8mwnt2kJ/wpwGI6uL/5m501lPo\nnSj+jRwloUACkqit2cmi855JygXjksF5QFXo45ghcN+weVbCTlPE6MMgFc584UDP\nKvx2iQVCwKNwkW3JrREAftcoAYJ1HiYupRQbBWhlZQGASDeLcBrGV/MdyuLeiZ5H\nJU7OKwztA8XwnMawvR9nu1518rGefi8TglNpqrAXKUkKSz0mBO3ZTd1sH1Gk8loQ\nWykXM2kKxNwUgEARLBfLA5HkI+tiOlRb1cLtVHkLk3mHCAw+ha9y9CVDdE0vF68k\npGyqFjO59tMj2xMEXx1kw+jOZH05wD1zFrCbDwIDAQABAoIBADLwYYxPeOfA+dLC\n9HtULDhPoSfa3HLLuYxbHIrDMeTR1HGKoECD6dJ/vFdCzHfKhgOogK0z404p3SgH\nkEtTF3pssvBoNANY0Rw4fbk3hG7oO5ZvsTEVXutDNS+ELif9VPhcE5uEoPC7UE3k\nowdC4GLPjhLSyDVvRZW7NQbcFo+Nbie2CwBLDrLZjxTOk0QSjM5BzO221h0etlqV\nyTxEt75821m34GVBdlpTvV1VSn2fBUb3zyWa7Iuj7jV7BOWxPZiKnBn2sCC4Deiy\nx6EAicFHfk13mCFVVdD0QWsC34ELEWEu/VEagClJOyQ41/uxeF0n5NOS0uN3ZiN1\n4ZgWlbkCgYEA1C/BHFeKBT1BxS+xJa2Y7jsqfY5i/fYp5zBO6Ly7LpDK6Xx2Papl\nlq/56xbKOoQWwby+BvnShmIAEJrnVHZmdmTWyh9qEtLhvNS70TPoFdmcXriznyx/\no2ruXPME66idvVxNp9y6A3gH/Vx7s890d6qdvu7sc9XR+uHESrKlb7kCgYEAuS/J\n0fB2Eg2xtXUKFjFBBIAmENFVv+RqJ68xCaG2kyQm5PZwSqh7kTGtCQV2Ahumk3QS\n7Y5Y5nztrCOY7Mf2spYlPEchGf/xhu0eLDl8INdMPWa5YwGRaAwL2lrWOAE73anW\nreQSkIoD7JvlOip/3pQRdCHEohgjRFgLIKhzdQcCgYB0HmIm+X0N2vUYTT47qWHs\n1bIuHfLsmn9aBqTYVxh0pkZ1OmiW3J5VtZ4mWkV3envdsEWqGaNtaUoxzCPWpCj0\nl8C3wjNRc9iXdzAFj8tt0bXyXE/oRvje3JDviwrhUFhqnY3d1Dxz04dDzw3fXCOX\nrWZAbA44YgZUrqK2YkeI+QKBgQCO6ht1wn5MRnc705w6Lj7AC2nVFsh3c/6cq65L\ngZqWCZNepfVZGJdsIQsp6CX/UHmIWE73OCDRl94QN9Sf/14aypbn4vjfyM8L0tiz\nRpXN/nme9TTi/GXMB2fqVqn1xLX/xj+gKWBOXcTTiCgqcHwIOPsTRbArbDdjWhMU\nXAvmZwKBgDvbZjA5t5IyCqyiMoTd/p6CFArq2HGI2i/9lieN72EAVU3cQJfa3ETL\nzUTBN95Mo3y87XydCyZBkfv8Ow7ctNuYK5y8Vh5ehHDLUI4vvyoXdNw7fpUziHTr\ncCrDeSKlEzeav2dYPbpihBNm0O+a9DE/F/G/jtMbKubNoK+j0VnY\n-----END RSA PRIVATE KEY-----\n";
const ECDSA_PKCS8 = "-----BEGIN PRIVATE KEY-----\nMIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQgS54NNoiDGHdHJcu4\no/wsgk24qdD/+9YZQhfdfe22rlihRANCAAQA7ezAca4OpacCnjtSgdJWlJLl4LsV\nIK8GoaE4kgJx7W8fSCmseBwLNTgCGRdFDLJzO2X//Qv9GHv6RjXYQeIY\n-----END PRIVATE KEY-----\n";
const LOCKED = "-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXktdjEAAAAACmFlczI1Ni1jdHIAAAAGYmNyeXB0AAAAGAAAABBPmM+WXj\nXmxaekmR/sXeOgAAAAGAAAAAEAAAAzAAAAC3NzaC1lZDI1NTE5AAAAIOCw5zHvNDu9d86v\niJWVEhwJ0S0wuAl0Js2OBajvovdFAAAAkLn1cPO7HFwxEp6AW7uvwg2XiYhitmZk2zZBiM\n6/1J9RSIZ26GXurRrz6bCi5sw0bkDr8JuRaWP4vB1swDJXZtICRh+aoi1TmMs913ExrsQy\nHh4vOOHYyfmk7bs5rMNA9WG+BPPhH9QjrKH46pnJJ+lq3tDDkqRXpEoLV5SBDNLYZqCMxb\nRh7IWDip4m/lCwRA==\n-----END OPENSSH PRIVATE KEY-----\n";
const LOCKED_GCM = "-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXktdjEAAAAAFmFlczI1Ni1nY21Ab3BlbnNzaC5jb20AAAAGYmNyeXB0AA\nAAGAAAABAORqEf2RQa2KcjwW10TiSHAAAABAAAAAEAAABoAAAAE2VjZHNhLXNoYTItbmlz\ndHAyNTYAAAAIbmlzdHAyNTYAAABBBKTWrNOAfJEq0GCLNbcJh1xvojNkUvcYgunaCGMSkM\nVfdlsdHQuJLtrEw/LYr3snUFJ2/gpDRsiw+Kjwe4qyhN8AAACg975Ih7lY/sjOPogPacxz\n0/YymZWym1fnDrJ9srMXbmOJV/X6xClpb79vFXjJYzpzjjxdL8IK7g3wFj9KuKHoaGkbBl\nUMgr8aAzkj2rwrLu0N4RHlSrMpkWOfytCaml8EA93GJarxrlaO704U+BuEg4BKO2YwSnfs\nMXf2XhVMQY6PpSbz3vOhXxMJ8V/JXmwiFNNr6l9Hkgo5yHG7ZQJ6PRCYGiFP28At0IgJPJ\nmmUUg=\n-----END OPENSSH PRIVATE KEY-----\n";
const P384_SPKI = "-----BEGIN PUBLIC KEY-----\nMHYwEAYHKoZIzj0CAQYFK4EEACIDYgAEW7z/SnxGOw5y/AvgkXLzYQASFHn2g2YW\nWCA1kbs65D4HOfG7+Gr2BdfTHC4X0JqZZXmKxuHIyBtOuQhz6aBcd0s8n7EoQM3y\nyMscFC5poU0vDMxCLtQ0EgXNMtjRETZv\n-----END PUBLIC KEY-----\n";
const X25519_SPKI = "-----BEGIN PUBLIC KEY-----\nMCowBQYDK2VuAyEAhSDwCYkwp1R0i33ctD73Wg2/Og0mOBr066SpjqqbTmo=\n-----END PUBLIC KEY-----\n";
const ED25519_PUB = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIONDwSHASvvAVkUqofS3mfg1R/g8AgojBqdHos+p5H/W ed25519 test\n";
const ECDSA_PUB = "ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBADt7MBxrg6lpwKeO1KB0laUkuXguxUgrwahoTiSAnHtbx9IKax4HAs1OAIZF0UMsnM7Zf/9C/0Ye/pGNdhB4hg= ecdsa test\n";
const RSA_PUB = "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQCZfh6ZcGFbA1r/6LuZiOPhXybCe3aQn/CnAYjq4v/mbnTWU+idKP6NHCWhQAKSqK3ZyaLznknKBeOSwXlAVejjmCFw37B5VsJOU8TowyAVznzhQM8q/HaJBULAo3CRbcmtEQB+1ygBgnUeJi6lFBsFaGVlAYBIN4twGsZX8x3K4t6JnkclTs4rDO0DxfCcxrC9H2e7XnXysZ5+LxOCU2mqsBcpSQpLPSYE7dlN3WwfUaTyWhBbKRczaQrE3BSAQBEsF8sDkeQj62I6VFvVwu1UeQuTeYcIDD6Fr3L0JUN0TS8XrySkbKoWM7n20yPbEwRfHWTD6M5kfTnAPXMWsJsP rsa test\n";
const KNOWN_HOSTS = "|1|rv/5VIHZchLSCDxRcvt7oah7gTs=|XyioL2axZuMDJXkVP5BZqNVj9IY= ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIONDwSHASvvAVkUqofS3mfg1R/g8AgojBqdHos+p5H/W ed25519 test\n|1|Gj32LRNYofZ+KShvgQ7j5tHGr1I=|mZ3PsB9HHudPxtCMCYkw2pKaSzk= ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBADt7MBxrg6lpwKeO1KB0laUkuXguxUgrwahoTiSAnHtbx9IKax4HAs1OAIZF0UMsnM7Zf/9C/0Ye/pGNdhB4hg= ecdsa test\n";
const KDF_K = "0102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f20";
const KDF_H = "7bde03b6174b06ac22d902ada587e02f46b15e82e96fcc34d951b86efe0642f8";
const KDF_SID = "1cc1c70c03d3fa98125ac304150c6b2ab44b1a308f55aab9e46e6de9f92ae871";
const KDF_C64 = "5e76015d3b406b87d8edec4154a3f289ae16436c3c77f7cf5a6af842e0de499cc0517d92b55f2717a981737e189538c81a37e3eeaba9e7d47a889b1fae4bce43";
const KDF_A12 = "e057947c8d5d8f85b377a80a";
const KDF_E32 = "cf1d9ebd47825477695fe745eab143702f491e3475400c63037c8b1b6c6b7618";
const CHACHA_PKT = "00000060095e68656c6c6f20737368207061636b65742068656c6c6f20737368207061636b65742068656c6c6f20737368207061636b65742068656c6c6f20737368207061636b65742068656c6c6f20737368207061636b657420aaaaaaaaaaaaaaaaaa";
const CHACHA_OUT = "a39afcca21187d2622ef457e1f1ed3d0a7eeb04751c6105e1b8f51ec601968b7a0236237cf3285857d0798d5c3f2155d7b127b1614c7f5abbf4b2d9f168b06c9a0c6778164a18e5f55623c834884e0c3153695d018ac70d79841d4586c3e9751cc91db9cbe3761ff4e1de5ab4324399bbc89ae43";
const GCM_PKT = "00000060095e68656c6c6f20737368207061636b65742068656c6c6f20737368207061636b65742068656c6c6f20737368207061636b65742068656c6c6f20737368207061636b65742068656c6c6f20737368207061636b657420aaaaaaaaaaaaaaaaaa";
const GCM_OUT = "00000060133c26c0b76ed7dae84d3f30f6ab488755fc5897f7c5b135d41cc2ff9c829690d1992604e37d4bfde5785435e5a23466b8f67807bd6e2444afe1212ebff6451005f97968d897faef4bcb51f241985952a6d34171d191182e90b6ef014ff53cf0535a5a93f910e40cd282e7465994c743";
const GCM_OUT2 = "0000006067261b7eda2d76d50e81d57e489aeedc50932ae0230f774c2afe788c9508d2850f411f01d995d80a1364788773dfda446dac9d55a76463ee598a75ec1fa038b2ba73e6604c50c8922347e4336ea2d8df4fbc1566f0ce99617232dfc1c7b545588f4b7376bd5dd157abaa22943849430f";
const CTR_PKT = "0000005c055e68656c6c6f20737368207061636b65742068656c6c6f20737368207061636b65742068656c6c6f20737368207061636b65742068656c6c6f20737368207061636b65742068656c6c6f20737368207061636b657420aaaaaaaaaa";
const CTR_OUT1 = "0c971d2698f53adef75fb8fc0b8100bf34f7504233cfb138f2a7e4cba3ed53f09a809b55e2d7f5b897fe57566ca7da371cce553a7bbaad33cc9d2cf7452d0d2e3efd458434f2c3478e90d90429fb2acae8d0b1bfc0c760db547c2c66b5227d38112269d7e0374c96adbf7b7057a101c573595158e214c506817c1ab19242361c";
const CTR_OUT2 = "ab3b9e44ef2d58e187bf3c8a3387a5fc6a61900c07a5909f3431fb0a5a210ebf927fc5cef44600d263bf5f6b70453ebf93fb2b205c9af3adfae5fb5f0f25e8437665c5468a29aa5733b34422ba3c186ace02871c1e16be6ada42113c8a7d09c1887c7d2172015420f5d87d3503b2e66e82525ad5a6286fa3f7c914926c67fba8";
const ETM_PKT = "00000060095e68656c6c6f20737368207061636b65742068656c6c6f20737368207061636b65742068656c6c6f20737368207061636b65742068656c6c6f20737368207061636b65742068656c6c6f20737368207061636b657420aaaaaaaaaaaaaaaaaa";
const ETM_OUT = "00000060a02deff8cb51f5502ba567d268f3949595a460b1f92527034bcbbb7dd1c6f2b7bb285a0c20c3eda44f87f7bf974721ec8980072322c4b02a605b1df5871aede9b01bc6f1fdab91d4b78f3541f18b60e437fcc9db5ae20c19d6530a3bafbe7145623fabdb58e27ccba70d8b1325be6a5ce01f46012bc7156c5d7c063f9825b4b565ac28bef3868b31bb492f053e52b837fd62bb09251f5f5c8149737d7d1a563f";
const SIG_ED25519 = "0000000b7373682d65643235353139000000405303be1b48dad4b058ec148009b070927cc909db2cb026cad3485bdb862838e9c42b96f7b4440472dfc84c18e5b1aa474b09bb03e0aa6f1c6c10d3e1ba4e230b";
const SIG_RSA = "0000000c7273612d736861322d353132000001001ac0958a3e2bef50f238474f237503fa72ed8b19d9c00dcd3cecbe823ae2357ad712f4d32e8bfadf2f05d9aff07248a65dc51ae16d6c9e42caf7d76b3b33e907c8c88d28cd1f374f370d940de940ac9f81394d458247f608d7643f490c470507cc139eb8fb7f99f991715735b12a93a67c16491cfba1104fc5eaef26197822982a7cb3993c9c4d9fc5e98e6df729db0752eb4a87e04867a9f304b75d2e6cb4ab92b593c4660432c84bb20c151b60afd383f8f9d1380986f3f5bf14d70816378c0d39d8ef9025845e2b3a4f4df4d1e0b19818caec1955d892c063c5f7879118b63330afd37bea2394f9db1030c0ee208a8bbce035e381c20570d8a73d9aac045d";
const SIG_ECDSA = "0000001365636473612d736861322d6e69737470323536000000490000002100817d05088edc8f53a3c6439b324acb6b468baeefc71a80b72754440f8fc4729500000020097e9f27a9b3df5cc0564610f3aa6282434b30251cd9cf1b51f828885e494573";
const SIGNED = "535348534947000000047465737400000000000000067368613531320000004082004c3c03b2c48095f509ae4521fa5d8dfe14ac4f32f62d34b8c7257792a7dd9bb3ec6ae5dd3906005052636e57cf41407074b20b9529be13c69ef3c2bee93c";

fn h(str s) : List<u8> { hex.decode(s).expect("hex") }

fn key(str text) : ssh.PrivateKey { ssh.PrivateKey.parse(text).expect("key") }

fn eq(view List<u8> a, view List<u8> b) : bool {
    if a.len() != b.len() { return false; }
    for i in 0..a.len() { if a[i] != b[i] { return false; } }
    true
}

// seal runs a cipher over the packet in hex at sequence number seq and
// compares with the expected hex; then opens it again.
fn checkCipher(str name, view ssh.PacketCipher enc, view ssh.PacketCipher dec, int seq, str packet, str want) unsafe {
    var e = enc;
    var d = dec;
    let pkt = h(packet);
    let n = pkt.len();
    let buf = mem.alloc<u8>(n + e.tagLen);
    core.memcpy(buf, pkt.asSlice().data(), n);
    ref e.seal(seq, buf, n);
    let got = List<u8>.fromRaw(buf, n + e.tagLen, n + e.tagLen);
    let first = d.firstLen();
    let back = got.clone();
    let bp = back.asSlice().data();
    let len = ref d.packetLength(seq, bp);
    let opened = ref d.open(seq, bp, back.len());
    var tampered = got.clone();
    tampered[10] = tampered[10] ^ 1;
    var d2 = dec;
    let tp = tampered.asSlice().data();
    let ignored = ref d2.packetLength(seq, tp);
    let rejected = !ref d2.open(seq, tp, tampered.len());
    print("{name}: sealed as expected {eq(got, h(want))}, length {len + 4 == n} (first {first}), opened {opened && eq(back.asSlice().sub(4, n).toList(), pkt.asSlice().sub(4, n).toList())}, tampered refused {rejected}");
}

fn main() : void ! ssh.SshError {
    // keys and fingerprints, as ssh-keygen -l prints them
    let ed = key(ED25519);
    let ec = key(ECDSA);
    let rsa = key(RSA);
    for k in [ed, ec, rsa] {
        print("{k.publicKey().algorithm()} {k.publicKey().bits()} {k.publicKey().fingerprint()}");
    }
    print("public keys as the .pub files: {ed.publicKey().text("ed25519 test") == ED25519_PUB.trim()} {ec.publicKey().text("ecdsa test") == ECDSA_PUB.trim()} {rsa.publicKey().text("rsa test") == RSA_PUB.trim()}");
    let pub = ssh.PublicKey.parse(RSA_PUB)?;
    let decoded = ssh.PublicKey.decode(pub.encode())?;
    print("parsed .pub equals the key {pub.equals(rsa.publicKey())} decode(encode) {decoded.equals(pub)}");
    print("rsa PEM (PKCS#1) is the same key {key(RSA_PEM).publicKey().equals(rsa.publicKey())}");
    print("ecdsa PKCS#8 is the same key {key(ECDSA_PKCS8).publicKey().equals(ec.publicKey())}");
    // std.crypto's public keys as SSH keys: P-384 and X25519 have none
    let cec = crypto.PrivateKey.parsePem(ECDSA_PKCS8).expect("PKCS#8").publicKey();
    let fromEc = ssh.PublicKey.fromCrypto(cec)?;
    print("fromCrypto P-256 is the same key {fromEc.equals(ec.publicKey())}");
    for pem in [P384_SPKI, X25519_SPKI] {
        match ssh.PublicKey.fromCrypto(crypto.PublicKey.parsePem(pem).expect("SPKI")) {
            Ok(k) => print("fromCrypto took a {k.algorithm()} key"),
            Err(e) => print("fromCrypto: {e.message()}"),
        }
    }
    match ssh.PrivateKey.parse(LOCKED) {
        Ok(k) => print("an encrypted key parsed"),
        Err(e) => print("encrypted: {e.message()}"),
    }
    // ssh-keygen -N secret (bcrypt_pbkdf, 16 rounds, aes256-ctr) and -N
    // "pass phrase" -a 4 -Z aes256-gcm@openssh.com
    let ctrKey = ssh.PrivateKey.parse(LOCKED, "secret")?;
    print("decrypted aes256-ctr: {ctrKey.publicKey().algorithm()} {ctrKey.publicKey().fingerprint()}");
    let gcmKey = ssh.PrivateKey.parse(LOCKED_GCM, "pass phrase")?;
    print("decrypted aes256-gcm: {gcmKey.publicKey().algorithm()} {gcmKey.publicKey().fingerprint()}");
    match ssh.PrivateKey.parse(LOCKED, "wrong") {
        Ok(k) => print("a wrong passphrase was taken"),
        Err(e) => print("wrong passphrase: {e.message()}"),
    }
    match ssh.PrivateKey.parse(LOCKED_GCM, "wrong") {
        Ok(k) => print("a wrong passphrase was taken"),
        Err(e) => print("wrong passphrase (gcm): {e.message()}"),
    }
    match ssh.PublicKey.parse("ssh-ed25519 {ssh.splitFields(RSA_PUB)[1]} x") {
        Ok(k) => print("a mismatched key type parsed"),
        Err(e) => print("mismatch: {e.message()}"),
    }
    let other = ssh.PublicKey.parse("ssh-dss AAAAB3NzaC1kc3MAAAA= old")?;
    print("unknown kinds are kept: {other.algorithm()}");

    // OpenSSH's own format, written back
    for k in [ed, ec, rsa] {
        let again = ssh.PrivateKey.parse(k.encodeOpenssh("again"))?;
        print("{k.publicKey().algorithm()} written and read back {again.publicKey().equals(k.publicKey())}");
    }
    let fresh = ssh.PrivateKey.generateP256()?;
    let freshBack = ssh.PrivateKey.parse(fresh.encodeOpenssh())?;
    print("generated P-256 round trip {freshBack.publicKey().equals(fresh.publicKey())}");

    // signatures: Ed25519 and RSA are deterministic, so ours must be
    // ssh-keygen's byte for byte; its ECDSA signature must verify
    let signed = h(SIGNED);
    print("ed25519 signature as ssh-keygen's {eq(ed.sign("ssh-ed25519", signed)?, h(SIG_ED25519))}");
    print("rsa-sha2-512 signature as ssh-keygen's {eq(rsa.sign("rsa-sha2-512", signed)?, h(SIG_RSA))}");
    print("ssh-keygen's signatures verify: {ed.publicKey().verify(signed, h(SIG_ED25519))} {rsa.publicKey().verify(signed, h(SIG_RSA))} {ec.publicKey().verify(signed, h(SIG_ECDSA))}");
    var bent = signed.clone();
    bent[0] = bent[0] ^ 1;
    print("on other data: {ed.publicKey().verify(bent, h(SIG_ED25519))} {rsa.publicKey().verify(bent, h(SIG_RSA))} {ec.publicKey().verify(bent, h(SIG_ECDSA))}");
    for alg in rsa.algorithms() {
        let s = rsa.sign(alg, signed)?;
        print("{alg}: verifies {rsa.publicKey().verify(signed, s)}, not with another key {ed.publicKey().verify(signed, s)}");
    }
    let es = ec.sign("ecdsa-sha2-nistp256", signed)?;
    print("ecdsa-sha2-nistp256: verifies {ec.publicKey().verify(signed, es)}");
    match ed.sign("rsa-sha2-256", signed) {
        Ok(s) => print("ed25519 signed as RSA"),
        Err(e) => print("wrong algorithm: {e.message()}"),
    }

    // known_hosts, hashed by ssh-keygen -H
    let kh = ssh.parseKnownHosts(KNOWN_HOSTS);
    print("known_hosts entries {kh.entries.len()}");
    print("example.com:22 ed25519 {kh.check("example.com", 22, ed.publicKey())}");
    print("Example.COM:22 ed25519 {kh.check("Example.COM", 22, ed.publicKey())}");
    print("example.com:2222 ecdsa {kh.check("example.com", 2222, ec.publicKey())}");
    print("example.com:22 ecdsa {kh.check("example.com", 22, ec.publicKey())}");
    print("example.org:22 ed25519 {kh.check("example.org", 22, ed.publicKey())}");
    let newer = ssh.PrivateKey.generateEd25519()?;
    print("example.com:22 another ed25519 {kh.check("example.com", 22, newer.publicKey())}");
    let plain = ssh.parseKnownHosts("# comment\n*.lan,!bad.lan {ED25519_PUB.trim()}\n[10.0.0.?]:2200 {RSA_PUB.trim()}\n@revoked * {ECDSA_PUB.trim()}\nbroken line\n");
    print("patterns: {plain.check("box.lan", 22, ed.publicKey())} {plain.check("bad.lan", 22, ed.publicKey())} {plain.check("10.0.0.7", 2200, rsa.publicKey())} {plain.check("10.0.0.17", 2200, rsa.publicKey())} {plain.check("x", 22, ec.publicKey())}");
    let line = ssh.knownHostsLine("host.example", 2022, ed.publicKey(), true);
    print("a hashed line we write matches {ssh.parseKnownHosts(line).check("host.example", 2022, ed.publicKey())} {ssh.parseKnownHosts(line).check("host.example", 22, ed.publicKey())}");
    print("plain line {ssh.knownHostsLine("Host.Example", 2022, ed.publicKey()).sub(0, 33)}");

    // authorized_keys, options included
    let ak = ssh.parseAuthorizedKeys("no-pty,command=\"echo a b\" {ED25519_PUB.trim()}\n{RSA_PUB.trim()}\nssh-ed25519 notbase64!\n");
    print("authorized_keys: {ak.len()} keys, options [{ak[0].options}] comment [{ak[1].comment}], ed25519 {ssh.isAuthorized(ak, ed.publicKey())} ecdsa {ssh.isAuthorized(ak, ec.publicKey())}");

    // key derivation
    let k = h(KDF_K);
    let hh = h(KDF_H);
    let sid = h(KDF_SID);
    print("kdf C 64 bytes {eq(ssh.deriveKey(k, hh, 67, sid, 64).asSlice().sub(0, 64).toList(), h(KDF_C64))}, A {eq(ssh.deriveKey(k, hh, 65, sid, 12).asSlice().sub(0, 12).toList(), h(KDF_A12))}, E {eq(ssh.deriveKey(k, hh, 69, sid, 32).asSlice().sub(0, 32).toList(), h(KDF_E32))}");

    // sealed packets
    var key64 = List<u8>();
    for i in 0..64 { ref key64.push(u8.wrap(i)); }
    var key16 = List<u8>();
    for i in 0..16 { ref key16.push(u8.wrap(i)); }
    var key32 = List<u8>();
    for i in 0..32 { ref key32.push(u8.wrap(i)); }
    var gcmIv = List<u8>();
    for i in 100..112 { ref gcmIv.push(u8.wrap(i)); }
    var ctrIv = List<u8>();
    for i in 200..216 { ref ctrIv.push(u8.wrap(i)); }
    let none = List<u8>();
    unsafe {
        let ch = ssh.newCipher("chacha20-poly1305@openssh.com", "", key64, none, none)?;
        checkCipher("chacha20-poly1305@openssh.com", ch, ch, 7, CHACHA_PKT, CHACHA_OUT);
        var g = ssh.newCipher("aes128-gcm@openssh.com", "", key16, gcmIv, none)?;
        var gd = g;
        checkCipher("aes128-gcm@openssh.com", g, gd, 0, GCM_PKT, GCM_OUT);
        // the invocation counter moves on per packet
        let pkt = h(GCM_PKT);
        let buf = mem.alloc<u8>(pkt.len() + 16);
        core.memcpy(buf, pkt.asSlice().data(), pkt.len());
        ref g.seal(0, buf, pkt.len());
        core.memcpy(buf, pkt.asSlice().data(), pkt.len());
        ref g.seal(1, buf, pkt.len());
        let second = List<u8>.fromRaw(buf, pkt.len() + 16, pkt.len() + 16);
        print("aes128-gcm@openssh.com: second packet as expected {eq(second, h(GCM_OUT2))}");
        var c = ssh.newCipher("aes128-ctr", "hmac-sha2-256", key16, ctrIv, key32)?;
        checkCipher("aes128-ctr hmac-sha2-256", c, c, 3, CTR_PKT, CTR_OUT1);
        // the counter runs on across packets
        let p2 = h(CTR_PKT);
        let b2 = mem.alloc<u8>(p2.len() * 2 + 64);
        core.memcpy(b2, p2.asSlice().data(), p2.len());
        ref c.seal(3, b2, p2.len());
        core.memcpy(b2, p2.asSlice().data(), p2.len());
        ref c.seal(4, b2, p2.len());
        let two = List<u8>.fromRaw(b2, p2.len() + 32, p2.len() * 2 + 64);
        print("aes128-ctr: second packet as expected {eq(two, h(CTR_OUT2))}");
        let etm = ssh.newCipher("aes256-ctr", "hmac-sha2-512-etm@openssh.com", key32, ctrIv, key64)?;
        checkCipher("aes256-ctr hmac-sha2-512-etm@openssh.com", etm, etm, 9, ETM_PKT, ETM_OUT);
    }
}
