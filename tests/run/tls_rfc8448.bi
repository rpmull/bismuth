// RFC 8448's TLS 1.3 traces, byte for byte where this implementation's
// choices allow: the key schedule (early, handshake and master secrets,
// traffic secrets, keys and IVs), record protection (the server's
// encrypted flight, application data and alerts sealed and opened), the
// CertificateVerify and Finished checks, and this client run from the
// ServerHello on against the servers' records, whose Finished,
// application data and close_notify records must equal the trace's:
// section 3 (1-RTT), 5 (HelloRetryRequest to P-256), 6 (client
// authentication) and 7 (middlebox compatibility mode).
import std.net;
import std.net.tls;
import std.crypto;
import std.crypto.x509;
import std.encoding.hex;

const RSA_N = "b4bb498f8279303d980836399b36c6988c0c68de55e1bdb826d3901a2461eafd2de49a91d015abbc9a95137ace6c1af19eaa6af98c7ced43120998e187a80ee0ccb0524b1b018c3e0b63264d449a6d38e22a5fda430846748030530ef0461c8ca9d9efbfae8ea6d1d03e2bd193eff0ab9a8002c47428a6d35a8d88d79f7f1e3f";
const RSA_E = "010001";
const RSA_D = "04dea705d43a6ea7209dd8072111a83c81e322a59278b33480641eaf7c0a6985b8e31c44f6de62e1b4c2309f6126e77b7c41e923314bbfa3881305dc1217f16c819ce538e922f369828d0e57195d8c8488460207b2faa726bcf708bbd7db7f679f893492fc2a622e08970aac441ce4e0c3088df25ae679233df8a3bda2ff9941";
const RSA_P = "e435fb7cc83737756dacea96ab7f59a2cc1069db7deb190e17e33a532b273f30a327aa0aaabc58cd67466af9845fadc675fe094af92c4bd1f2c1bc33dd2e0515";
const RSA_Q = "cabd3bc0e0438664c8d4cc9f99977a94d9bbfead8e43870abae3f7eb8b4e0eee8af1d9b4719ba6196cf2cbbaeeebf8b3490afe9e9ffa74a88aa51fc645629303";
const RSA_DP = "3f57345c27fe1b687e6e761627b78b1b826433dd760fa0bea6a6acf39490aa1b47cda4869d68f584dd5b5029bd32093b8258661fe715025e5d70a45a08d3d319";
const RSA_DQ = "183da01363bd2f2885cacbdc9964bf4764f1517636f86401286f71893c52ccfe40a6c23d0d086b47c6fb10d8fd1041e04def7e9a40ce957c417794e10412d139";
const RSA_QINV = "839ca9a085e4286b2c90e466997a2c681f21339aa3477814e4dec11833050ed50dd13cc038048a43c59b2acc416889c037665fe5afa605969f8c01dfa5ca969d";
const S3_CLIENT_PRIV = "49af42ba7f7994852d713ef2784bcbcaa7911de26adc5642cb634540e7ea5005";
const S3_CLIENT_PUB = "99381de560e4bd43d23d8e435a7dbafeb3c06e51c13cae4d5413691e529aaf2c";
const S3_SERVER_PRIV = "b1580eeadf6dd589b8ef4f2d5652578cc810e9980191ec8d058308cea216a21e";
const S3_SERVER_PUB = "c9828876112095fe66762bdbf7c672e156d6cc253b833df1dd69b1b04e751f0f";
const S3_CH = "010000c00303cb34ecb1e78163ba1c38c6dacb196a6dffa21a8d9912ec18a2ef6283024dece7000006130113031302010000910000000b0009000006736572766572ff01000100000a00140012001d0017001800190100010101020103010400230000003300260024001d002099381de560e4bd43d23d8e435a7dbafeb3c06e51c13cae4d5413691e529aaf2c002b0003020304000d0020001e040305030603020308040805080604010501060102010402050206020202002d00020101001c00024001";
const S3_CH_RECORD = "16030100c4010000c00303cb34ecb1e78163ba1c38c6dacb196a6dffa21a8d9912ec18a2ef6283024dece7000006130113031302010000910000000b0009000006736572766572ff01000100000a00140012001d0017001800190100010101020103010400230000003300260024001d002099381de560e4bd43d23d8e435a7dbafeb3c06e51c13cae4d5413691e529aaf2c002b0003020304000d0020001e040305030603020308040805080604010501060102010402050206020202002d00020101001c00024001";
const S3_SH = "020000560303a6af06a4121860dc5e6e60249cd34c95930c8ac5cb1434dac155772ed3e2692800130100002e00330024001d0020c9828876112095fe66762bdbf7c672e156d6cc253b833df1dd69b1b04e751f0f002b00020304";
const S3_EARLY = "33ad0a1c607ec03b09e6cd9893680ce210adf300aa1f2660e1b22e10f170f92a";
const S3_ECDHE = "8bd4054fb55b9d63fdfbacf9f04b9f0d35e6d63f537563efd46272900f89492d";
const S3_HS_SECRET = "1dc826e93606aa6fdc0aadc12f741b01046aa6b99f691ed221a9f0ca043fbeac";
const S3_C_HS = "b3eddb126e067f35a780b3abf45e2d8f3b1a950738f52e9600746a0e27a55a21";
const S3_S_HS = "b67b7d690cc16c4e75e54213cb2d37b4e9c912bcded9105d42befd59d391ad38";
const S3_MASTER = "18df06843d13a08bf2a449844c5f8a478001bc4d4c627984d5a41da8d0402919";
const S3_S_HS_KEY = "3fce516009c21727d0f2e4e86ee403bc";
const S3_S_HS_IV = "5d313eb2671276ee13000b30";
const S3_CERT_MSG = "0b0001b9000001b50001b0308201ac30820115a003020102020102300d06092a864886f70d01010b0500300e310c300a06035504031303727361301e170d3136303733303031323335395a170d3236303733303031323335395a300e310c300a0603550403130372736130819f300d06092a864886f70d010101050003818d0030818902818100b4bb498f8279303d980836399b36c6988c0c68de55e1bdb826d3901a2461eafd2de49a91d015abbc9a95137ace6c1af19eaa6af98c7ced43120998e187a80ee0ccb0524b1b018c3e0b63264d449a6d38e22a5fda430846748030530ef0461c8ca9d9efbfae8ea6d1d03e2bd193eff0ab9a8002c47428a6d35a8d88d79f7f1e3f0203010001a31a301830090603551d1304023000300b0603551d0f0404030205a0300d06092a864886f70d01010b05000381810085aad2a0e5b9276b908c65f73a7267170618a54c5f8a7b337d2df7a594365417f2eae8f8a58c8f8172f9319cf36b7fd6c55b80f21a03015156726096fd335e5e67f2dbf102702e608ccae6bec1fc63a42a99be5c3eb7107c3c54e9b9eb2bd5203b1c3b84e0a8b2f759409ba3eac9d91d402dcc0cc8f8961229ac9187b42b4de10000";
const S3_CV_MSG = "0f000084080400805a747c5d88fa9bd2e55ab085a61015b7211f824cd484145ab3ff52f1fda8477b0b7abc90db78e2d33a5c141a078653fa6bef780c5ea248eeaaa785c4f394cab6d30bbe8d4859ee511f602957b15411ac027671459e46445c9ea58c181e818e95b8c3fb0bf3278409d3be152a3da5043e063dda65cdf5aea20d53dfacd42f74f3";
const S3_S_FINISHED = "9b9b141d906337fbd2cbdce71df4deda4ab42c309572cb7fffee5454b78f0718";
const S3_S_HS_PAYLOAD = "080000240022000a00140012001d00170018001901000101010201030104001c00024001000000000b0001b9000001b50001b0308201ac30820115a003020102020102300d06092a864886f70d01010b0500300e310c300a06035504031303727361301e170d3136303733303031323335395a170d3236303733303031323335395a300e310c300a0603550403130372736130819f300d06092a864886f70d010101050003818d0030818902818100b4bb498f8279303d980836399b36c6988c0c68de55e1bdb826d3901a2461eafd2de49a91d015abbc9a95137ace6c1af19eaa6af98c7ced43120998e187a80ee0ccb0524b1b018c3e0b63264d449a6d38e22a5fda430846748030530ef0461c8ca9d9efbfae8ea6d1d03e2bd193eff0ab9a8002c47428a6d35a8d88d79f7f1e3f0203010001a31a301830090603551d1304023000300b0603551d0f0404030205a0300d06092a864886f70d01010b05000381810085aad2a0e5b9276b908c65f73a7267170618a54c5f8a7b337d2df7a594365417f2eae8f8a58c8f8172f9319cf36b7fd6c55b80f21a03015156726096fd335e5e67f2dbf102702e608ccae6bec1fc63a42a99be5c3eb7107c3c54e9b9eb2bd5203b1c3b84e0a8b2f759409ba3eac9d91d402dcc0cc8f8961229ac9187b42b4de100000f000084080400805a747c5d88fa9bd2e55ab085a61015b7211f824cd484145ab3ff52f1fda8477b0b7abc90db78e2d33a5c141a078653fa6bef780c5ea248eeaaa785c4f394cab6d30bbe8d4859ee511f602957b15411ac027671459e46445c9ea58c181e818e95b8c3fb0bf3278409d3be152a3da5043e063dda65cdf5aea20d53dfacd42f74f3140000209b9b141d906337fbd2cbdce71df4deda4ab42c309572cb7fffee5454b78f0718";
const S3_S_HS_RECORD = "17030302a2d1ff334a56f5bff6594a07cc87b580233f500f45e489e7f33af35edf7869fcf40aa40aa2b8ea73f848a7ca07612ef9f945cb960b4068905123ea78b111b429ba9191cd05d2a389280f526134aadc7fc78c4b729df828b5ecf7b13bd9aefb0e57f271585b8ea9bb355c7c79020716cfb9b1183ef3ab20e37d57a6b9d7477609aee6e122a4cf51427325250c7d0e509289444c9b3a648f1d71035d2ed65b0e3cdd0cbae8bf2d0b227812cbb360987255cc744110c453baa4fcd610928d809810e4b7ed1a8fd991f06aa6248204797e36a6a73b70a2559c09ead686945ba246ab66e5edd8044b4c6de3fcf2a89441ac66272fd8fb330ef8190579b3684596c960bd596eea520a56a8d650f563aad27409960dca63d3e688611ea5e22f4415cf9538d51a200c27034272968a264ed6540c84838d89f72c24461aad6d26f59ecaba9acbbb317b66d902f4f292a36ac1b639c637ce343117b659622245317b49eeda0c6258f100d7d961ffb138647e92ea330faeea6dfa31c7a84dc3bd7e1b7a6c7178af36879018e3f252107f243d243dc7339d5684c8b0378bf30244da8c87c843f5e56eb4c5e8280a2b48052cf93b16499a66db7cca71e4599426f7d461e66f99882bd89fc50800becca62d6c74116dbd2972fda1fa80f85df881edbe5a37668936b335583b599186dc5c6918a396fa48a181d6b6fa4f9d62d513afbb992f2b992f67f8afe67f76913fa388cb5630c8ca01e0c65d11c66a1e2ac4c85977b7c7a6999bbf10dc35ae69f5515614636c0b9b68c19ed2e31c0b3b66763038ebba42f3b38edc0399f3a9f23faa63978c317fc9fa66a73f60f0504de93b5b845e275592c12335ee340bbc4fddd502784016e4b3be7ef04dda49f4b440a30cb5d2af939828fd4ae3794e44f94df5a631ede42c1719bfdabf0253fe5175be898e750edc53370d2b";
const S3_C_AP = "9e40646ce79a7f9dc05af8889bce6552875afa0b06df0087f792ebb7c17504a5";
const S3_S_AP = "a11af9f05531f856ad47116b45a950328204b4f44bfb6b3a4b4f1f3fcb631643";
const S3_S_AP_KEY = "9f02283b6c9c07efc26bb9f2ac92e356";
const S3_S_AP_IV = "cf782b88dd83549aadf1e984";
const S3_C_FINISHED = "a8ec436d677634ae525ac1fcebe11a039ec17694fac6e98527b642f2edd5ce61";
const S3_C_FIN_RECORD = "170303003575ec4dc238cce60b298044a71e219c56cc77b0517fe9b93c7a4bfc44d87f38f80338ac98fc46deb384bd1caeacab6867d726c40546";
const S3_TICKET_RECORD = "17030300de3a6b8f90414a97d6959c3487680de5134a2b240e6cffac116e95d41d6af8f6b580dcf3d11d63c758db289a015940252f55713e061dc13e078891a38efbcf5753ad8ef170ad3c7353d16d9da773b9ca7f2b9fa1b6c0d4a3d03f75e09c30ba1e62972ac46f75f7b981be63439b2999ce13064615139891d5e4c5b406f16e3fc181a77ca475840025db2f0a77f81b5ab05b94c01346755f69232c86519d86cbeeac87aac347d143f9605d64f650db4d023e70e952ca49fe5137121c74bc2697687e248746d6df353005f3bce18696129c8153556b3b6c6779b37bf15985684f";
const S3_C_APP_RECORD = "1703030043a23f7054b62c94d0affafe8228ba55cbefacea42f914aa66bcab3f2b9819a8a5b46b395bd54a9a20441e2b62974e1f5a6292a2977014bd1e3deae63aeebb21694915e4";
const S3_S_APP_RECORD = "17030300432e937e11ef4ac740e538ad36005fc4a46932fc3225d05f82aa1b36e30efaf97d90e6dffc602dcb501a59a8fcc49c4bf2e5f0a21c0047c2abf332540dd032e167c2955d";
const S3_C_ALERT_RECORD = "1703030013c9872760655666b74d7ff1153efd6db6d0b0e3";
const S3_S_ALERT_RECORD = "1703030013b58fd67166ebf599d24720cfbe7efa7a8864a9";
const S5_CH1 = "010000b00303b0b1c5a5aa37c5919f2ed1d5c6fff7fcb7849716945a2b8cee9258a346677b6f000006130113031302010000810000000b0009000006736572766572ff01000100000a00080006001d00170018003300260024001d0020e8e8e3f3b93a25ed97a14a7dcacb8a272c6288e585c6484d05262fcad062ad1f002b0003020304000d0020001e040305030603020308040805080604010501060102010402050206020202002d00020101001c00024001";
const S5_HRR = "020000ac0303cf21ad74e59a6111be1d8c021e65b891c2a211167abb8c5e079e09e2c8a8339c001301000084003300020017002c0074007271dcd04bb88bc3189119398a00000000eefafc76c146b823b096f8aacad365dd0030953f4edf625636e5f21bb2e23fcc654b1b5b40318d10d137abcbb87574e36e8a1f025f7dfa5d6e50781b5eda4aa15b0c8be778257d16aa3030e9e7841dd9e4c0342267e8ca0caf571fb2b7cff0f934b0002b00020304";
const S5_CLIENT_P256_PRIV = "ab5473467e19346ceb0a0414e41da21d4d2445bc3025afe97c4e8dc8d513da39";
const S5_CH2 = "010001fc0303b0b1c5a5aa37c5919f2ed1d5c6fff7fcb7849716945a2b8cee9258a346677b6f000006130113031302010001cd0000000b0009000006736572766572ff01000100000a00080006001d001700180033004700450017004104a6da7392ec591e17abfd535964b99894d13befb221b3def2ebe3830eac8f0151812677c4d6d2237e85cf01d6910cfb83954e76ba7352830534159897e8065780002b0003020304000d0020001e040305030603020308040805080604010501060102010402050206020202002c0074007271dcd04bb88bc3189119398a00000000eefafc76c146b823b096f8aacad365dd0030953f4edf625636e5f21bb2e23fcc654b1b5b40318d10d137abcbb87574e36e8a1f025f7dfa5d6e50781b5eda4aa15b0c8be778257d16aa3030e9e7841dd9e4c0342267e8ca0caf571fb2b7cff0f934b0002d00020101001c00024001001500af00000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000";
const S5_SH = "020000770303bb341d847fd789c47c387172dc0c9bf147fccacb5043d86ca4c598d3ff571b9800130100004f003300450017004104583e054b7a66672ae020ad9d2686fcc85b5ad41a134a0f03ee72b893052bd85b4c8de6776f5b04ac07d83540eab3e3d9c547bc6528c4317d294686093a6cad7d002b00020304";
const S5_ECDHE = "c142ce13ca11b5c2233652e63ad3d97844f1621fbfb9de69d547dc8fedeabeb4";
const S5_C_HS = "158aa7ab8855073582b41d674b4055cabcc534728f659314861b4e08e2011566";
const S5_S_HS_RECORD = "170303029699bee20baf5b7fc727bfab6223928a381e6d0cf9c4da653f9d2a7b23f7de11cce842d5cf75631763450ffb8b0cc1d238e658af7a12adc86243114ab14a1da2fae42621ce483fb6242eabfaad52566b02b31d2eddedefeb80e66a9900d5f973b40c4fdf74719ecf1b68d7f9c3b6ceb903ca13dd1bb8f8187ae33417e1d152522c5822a1a03ad52c838c55953d610222874cce8e1790b229a2aa0b53c8d377ee720182951dc6181dc5d90bd1f0105ed1e84aa5f75957c6661897079e5ea5007449e3197bdc7c9beeedddeafdd844afa5c315ecfe65e576afe909812880620ec7048b42d7f5c78d76f299d6d82534bdd8f512febc0ed3814aca470cd8000d3e1cb9962b052fbb950df683a52c2ba77ed3713b122937a6e5170964e2ab7969dcd980b3db9b458da7603124d6dc005e4d6e04b4d0c4baf3275db827dbba0a6db09672171fc057b3851d7e026841e2978fbd2346bbefdd0376bb1108fe9acc92189f5650aa5e85d8e8c7b67ac510dba003d3d7e16350bb66d45013efd44c9b607c0d318c4c7d1a1f5cbc57e20611804e3787d7b4a4b5f08ed8fd70bdaeade02260b12ab842ef690b4a3ee7911e841b374ecd5ebbbc2a54d047b600336dd7d0c88b4bc10e58ee6cb656de7247fa20d8e91deb84628608cf80615b62e96c1491c7ac3755eb6901405d3474fe1ac79d106a0cee56c2577fc88480f96cb6b8c681b7b68b53c146093908f350888175bdfb0b1e31ad61e30ba0adfe6d223aa03c0783b5001a57587c328a9afcfcfb978d1cd4328f7d9d60530e630befd96c0c816ee20b0100768ae2a6df51fc68f172740a79af11398ee3be1252491fa9c693479e877f94ab7c5f8cad480203e6ab7b87dd71e8a0729113df17f5eee86ce108d1d72007ec1cd13c85a6c149621e77b7d78d805a30f0be030c315e54";
const S5_C_FIN_RECORD = "1703030035d74f1923c662fd34137c6f502f3dd2b93d951d1b3bc97e42afe23c31abea92fe91b474999e85e3b791ce252fe8c3e9f939a4120cb2";
const S5_C_ALERT_RECORD = "17030300132ea6cdf749196023e2b3a49491695536426047";
const S6_CLIENT_PRIV = "c040b2bb8f3addd20fd4058c547003a3c6f9c1cd915d5e535c87d8d191aaf071";
const S6_CH = "010000bc03036a472236328b83af40386d3a3e1f1ce624fa4ed89ab865a4ff0f4144ce3ae2330000061301130313020100008d0000000b0009000006736572766572ff01000100000a00140012001d00170018001901000101010201030104003300260024001d0020089cc2671f738d9a671e5b2e464981d05b76e361aa22aea91f1d49ca10a7a362002b0003020304000d0020001e040305030603020308040805080604010501060102010402050206020202002d00020101001c00024001";
const S6_SH = "0200005603033b50fdf1c3d572e40e68953e7fff4e2758459c59afa0582c0ea032874255fe6e00130100002e00330024001d00206c2e50e865919a6b5a12dfaf918f92b442567b0f89bc54478c6921366658f062002b00020304";
const S6_S_HS_RECORD = "17030302166d0a7ac079b32a94aa68c4e2893e8bd0d3c185f549c236fbbce3d647f08f3c94a2bf424d8708883605ad8955f97718b0213dead13dfb23ebb8381da582756612bcb5a5d40847719fbe9f179bfae656f3ecfd59a4c0d35132ce418a7e46f6b6a60622f8a6c06b28d83360163563be9c37f97eb902326924a72b3ed8c8381277d1581cab9c3715ac2401398467ad7ebfab3d0c3419e750104f7d62c5027901f2e4cd4ca5b8071eb03d3c732d83215066dfc4d291d4c1ff3b8d7e4298f677d4d51dea1168d8f16cb27ba40266313a1fedf9e23cc77f765450f9e96f05d08f3da245b14d4946f07ec81eed6d56f26bd574f0b7f7c7047037c16fce3b23754e662fad73e2b7213f6af296769c99a1d38e6232e0ec8dc4f84d6aa6f7de3887be0057862f9018e0ab396705aa4090ab5f2dff6325a557e7320d4effd46bb4f997d163207cce6665294aa4465541e3fe37ee7350659ea550d6dcb6af3c518852c7a14c3cc15bc32b3273bdf1751da184203135b117d300204fb12d58ca9ac34b68eca27030832f7a4b46d2a55757f63fe8f6e85ac47469e6198da88a64586bf23c69590de822263be75fd836847240c48f8c145cd6bd698962e7edc234ebe59231351eef8d7652cf3b08ab3af6e5ec74c58a8da34b39f9b0d6c4279a9a1f82071729e7059dd7f7b95b9433c4684ce1891a6d33432d52eddb0b8cee9181d403eccc12991f1ad4aa62c36049713a7bb135fdda6661a05a93f8c16f";
const S6_C_HS_RECORD = "1703030280b46a63934e673841abaf267403bc677f6b6d2a1e2f12bb5f62683bfe36a82673f06d6287ddd609bcf2f5fd3225923d24af3c76682c180ee571a17ca4bfbe2f510dc9a0e1fca5cff2cee87d11cb531a6ef90bf5309a6b63bbbc0b88ea45103a4304091543859fa11ec032ed873444cd5185ead5f6a76420f0f0286acef802c8e4788c23275f1b06da600f4a7decd0bc59d7bef10e649ae32690397fc3d4ed6f30f801d8cd569b71ad4fa05ea7cf2ac2dfa150d220505d4011b34d09d53853eba61a101e4f8dca47d8171a884b19259a3dd48c5ac141983edc77814d25e7f66bbbdb9096839266e06561828ecfb27eafd4e9e81a0b96e3bfa42dae5ad80359b9a6661402c3a2104177030106dbd8f65bb6a0159d512eb13af22a259f313bd58c2e21fe053d57f2a962b0a4ea682c96f70b79b560136192823b27be6a2fb7b1c751ccc0e3303615541485b7b307b423332c11efa80b72f9b80a53e53f7bb38a3af4c59f8008bad0544e5614e688ff57bccd6935f81f447f420c1c1bf4058818e90bf5dc716ccae42524856df8250bcdbd7af65f82dd53061d024f6d2ff5c11e3792a9a70e0ee2a3c20a1b968ac391f8f92831135d25242ada2fe241c2653ec996339dfa12dfae7a3373df88b07ca27aef6dc266a25f13f75c76039c1f46fd7a53ae6399c999f4b2aee18e480d6d12bfae226bbdc92a6ad50b4d3bac7abc3b3651eb5be56f33bf41127b3ca886dc714a50d1490357bd40d9fd6be42209a4ddb9ebb2987e29f120f05814614d2c79320015b461fe7324447670a1af5f65caed15b474ab7faa495016adf808e53b94ef54afbb0e0a3a2732ab597f7d5923c77386aa5124731f8cc73e703b341c175a454939a77ab64313c15cf3fe03c4f33842564976";
const S6_C_HS_PAYLOAD = "0b0001bf000001bb0001b6308201b23082011ba003020102020101300d06092a864886f70d01010b05003011310f300d06035504031306636c69656e74301e170d3136303733303031323335395a170d3236303733303031323335395a3011310f300d06035504031306636c69656e7430819f300d06092a864886f70d010101050003818d0030818902818100c38175e004a68d093f823b9c379d201fbc0bb7a1c791905e3fbf76847e44e751ebbcd360bd945c81e5222bcc8846d3a8a0f93e9bf5bebabd92edf1de1ff19021703e7ab6c0901513f97e39b111f09c9348971c7b211984a754cd45fe095af0ea4236829bccf7a7fe9b2888e78ab477690a5b9e1ccbe91c6a4a0f97a7e02842010203010001a31a301830090603551d1304023000300b0603551d0f040403020780300d06092a864886f70d01010b0500038181001a7a5a018532b022af0767d486160cff2d167a1915d23835b54594916dc680be5d2e626076c5d52722ebcc775d7d99f980be2fc94d34acf6cc00ba90cbcfb0608aa1e7e3971ef0c07a41d47ad8345d1f81fe418a1cf41054429fd217bd777dc1cf08f05df90799c659361e0f1a8ee4ac0f7897420bdbc823da80a2f2ba23081c00000f00008408040080186b2223b503a759c35dba0e9721b4b579138d5f0f5e6ec7feaaf27f3ad7f386c2c7bd7cb2be52fbf5ed8393f406ee79369692ec7ac695651d858219e672a8eb7b2a677b640b46ab630edc5f3f2f8272b9c0d906f81f84ddc5b8c7bcf955c78a3cf99e5016f73e04eb7dfcb28833f13e8f75ec2ff3581e2f098ad4157fd6d6ad140000209afe2ba2f63a09d229d8a429e5b37ffd9fcc73bdb5911b82425972aa2892440f";
const S6_S_HS_PAYLOAD = "080000240022000a00140012001d00170018001901000101010201030104001c00024001000000000d000027000024000d0020001e0403050306030203080408050806040105010601020104020502060202020b00013b000001370001323082012e3081d5a003020102020107300a06082a8648ce3d04030230133111300f060355040313086563647361323536301e170d3136303733303031323430305a170d3236303733303031323430305a30133111300f0603550403130865636473613235363059301306072a8648ce3d020106082a8648ce3d0301070342000408d530161575f4cfe7f154ee3448180086001e88431a79ee62ee6e2f83ef38ba61e9fb37f34e007a7df4d2f5b56d1f04ece45d621f468406f5c3a15158948dd0a31a301830090603551d1304023000300b0603551d0f040403020780300a06082a8648ce3d0403020348003045022100df30fd4507f5edd22c1a6ff86db479ca693feeca3b71b3f9ef556b2937c0594d022062e2a47250d320fea83c7e2dcb5b76a50e0200c09adbd13fee946e513e011d1100000f00004b040300473045022100d7a4d34bd54f55fee1a89625678c3dd5e5f60dac73ec940c5c7b9304a02084a90220289f595ed488b9ac689a3d192b1a8bb38f34af7874c059c9806a1f38269353e81400002093b70cdf4781985b96345caac701b4e750d3042df1a689d8faca812251113c11";
const S6_C_HS = "cec7a30c6872070f22a7eeb065768db67c45e29533db879908ce6dc66f5911de";
const S6_C_CERT_MSG = "0b0001bf000001bb0001b6308201b23082011ba003020102020101300d06092a864886f70d01010b05003011310f300d06035504031306636c69656e74301e170d3136303733303031323335395a170d3236303733303031323335395a3011310f300d06035504031306636c69656e7430819f300d06092a864886f70d010101050003818d0030818902818100c38175e004a68d093f823b9c379d201fbc0bb7a1c791905e3fbf76847e44e751ebbcd360bd945c81e5222bcc8846d3a8a0f93e9bf5bebabd92edf1de1ff19021703e7ab6c0901513f97e39b111f09c9348971c7b211984a754cd45fe095af0ea4236829bccf7a7fe9b2888e78ab477690a5b9e1ccbe91c6a4a0f97a7e02842010203010001a31a301830090603551d1304023000300b0603551d0f040403020780300d06092a864886f70d01010b0500038181001a7a5a018532b022af0767d486160cff2d167a1915d23835b54594916dc680be5d2e626076c5d52722ebcc775d7d99f980be2fc94d34acf6cc00ba90cbcfb0608aa1e7e3971ef0c07a41d47ad8345d1f81fe418a1cf41054429fd217bd777dc1cf08f05df90799c659361e0f1a8ee4ac0f7897420bdbc823da80a2f2ba23081c0000";
const S6_C_HS_KEY = "916948f728d9823fa41a004d083f217f";
const S6_C_HS_IV = "64153d79bac9ea10ca5a0a88";
const S7_CLIENT_PRIV = "dea00b45695dc781f19d34a62c1afd31ab4369af1e855a3bbb258d8442cde6d7";
const S7_CH = "010000dc03034e640a3f2c2738f09c9418bd78edccd7559d0531199276d4d92a0e9ee9d77d0920a80c165581a8e0d06c0018d54d3a06dd32cfd4051eb026fad3fd0ba99269e6ef00061301130313020100008d0000000b0009000006736572766572ff01000100000a00140012001d00170018001901000101010201030104003300260024001d00208e7292cf3056dbb0d25fcbe55c107dc9bbf83dd9708f39203ba341249a7d9b63002b0003020304000d0020001e040305030603020308040805080604010501060102010402050206020202002d00020101001c00024001";
const S7_SH = "020000760303e5dd5948c435f7a38f0f0130708dc322d9df09abd4838117c183a7bb6d994f2c20a80c165581a8e0d06c0018d54d3a06dd32cfd4051eb026fad3fd0ba99269e6ef130100002e00330024001d00203e30f0f4ba551afd62768341175f5265e4daf0c8841617aa4fafdd2142320c22002b00020304";
const S7_S_CCS_RECORD = "140303000101";
const S7_S_HS_RECORD = "17030302a248de891d9c3624a67a6c6f0601ab7ac20c1f6a9e14d2e6007e999e130367a8af1bcfea9498fbce19df4505eece3a25da523cbe55ea1b3bda4e91995e455d500a4faa6227b7111e1c8547e2d7c179db215303d25827f3cd18f48f6491328cf5c0f814d388150bd9e9264aae491db6995069bea17665d5e0c817284d4ac21880054c3657331e23a9304dc88a15c04ec80bd3852bf7f9d3c6615b15fac83bbca031c6d2310d9f5d7a4b020a4f7c19062b65c05a1d3264b557ec9d8e0f7cee27e36f793039de8dd96edfca9009e0651034bff31d7f349eece01d99fcb5fcab840d7707c72299c3b5d04564e880a33c5e846c762e3d922bb55303d1d87cc0f06573f17dcb9b8ffd35bbd883c1cb3aa24fcc325005f768ce2fb624ca97b6c4d98e17f35bc2c7940a06100c2d448db7180b2d862164435c9c210e9860394e05aab23ff1b0203f662c588da5bc4411477a30b41136c488a0a63fcab5c15ac613226dae827a1d1fe95ece6b30bcee1560a8d408d264555e760f9bfc624c2c87fd0456c9bfb41bcd1a7b212786d2b67fd57804facfa1eef7cf2919d8b998c9789f763b4d9caa093a9ded43175d46a76b4d54f0ce0c5d2259b607e30a9d241263874fa59d6f570dc40d83a2d83bf9e9850d454c57806535a8998ae0357df92f00b9667344c24114ccc9ef539124b204e7e6e748c30a28a3d1d183997243eaccbbd33b0c1115a0327106a1e6a75271d4983086f632ff0eb8b4c63102cbcef5bb72dae1279d5de8eb19096d8cdb07fa8ea989788fac23e66e0488c193f3f3fea8c8838896bf3ae4b6848d42ced4bdf41abe6fc331b44225e7a1f7d3564147d5458e71aa909cb02be958bbc42e3aa5a27cc6eaf4b6fe51ae4495694d8ab6320aab920183fd5b31a359042fbd67391ec5e4d1892a2e5210141a494e9301b24a113c474c7f2a73457847";
const S7_C_CCS_RECORD = "140303000101";
const S7_C_FIN_RECORD = "170303003532d030e273773a8696c799981af6ced07f87482e81565e394e87c867f33df3d65b7506f1a626af91d4821d5f7a1f210ef8dd3c6d16";
const S7_C_ALERT_RECORD = "17030300130f629155382dba23c4e2c5f7f84e6f2ed3083d";

fn h(str s) : List<u8> { hex.decode(s).expect("hex") }

fn same(view List<u8> got, str want) : str { hex.encode(got) == want ? "ok" : "MISMATCH\n  got  {got:hex}\n  want {want}" }

fn sha(view List<u8> b) : List<u8> { crypto.sha256(b) }

fn cat(view List<str> parts) : List<u8> {
    var out = List<u8>();
    for p in parts { ref out.append(h(p)); }
    out
}

fn x25519(str priv) : tls.KxKey { tls.KxKey.X25519(crypto.X25519Key.fromBytes(h(priv)).expect("x25519")) }

// replay runs this implementation's client from just after the
// ServerHello: transcript is the trace's messages so far, share the
// client's ephemeral key from the trace, serverRecords what the server
// sent next. The client's output is in memOut.
fn replay(view List<u8> transcript, view List<u8> sh, view tls.KxKey share, view List<u8> serverRecords, bool sendCcs, view tls.CertifiedKey? clientCert) : tls.Conn ! net.NetError unsafe {
    var c = tls.connNew(-1, false);
    ref c.memIn.bytes(serverRecords);
    let p = tls.ClientParams {
        name: "", sni: false, minVersion: tls.VERSION_12, maxVersion: tls.VERSION_13, alpn: List<str>(),
        mode: tls.VerifyMode.None, check: tls.acceptAll, pins: List<List<u8>>(), system: mem.null<x509.Roots>(), custom: x509.Roots.new(),
        useCustom: false, clientCert: clientCert, suites: tls.allSuites(), groups: tls.groups(),
    };
    var tr = tls.Buf.new();
    ref tr.bytes(transcript);
    let parsed = tls.parseServerHello(ref c, sh)?;
    tls.client13(ref c, p, parsed, share, tr, sendCcs)?;
    c.done = true;
    c
}

// takeOut returns and clears what the client wrote.
fn takeOut(ref tls.Conn c) : List<u8> {
    let out = c.memOut.toList();
    ref c.memOut.clear();
    out
}

fn main() : void ! net.NetError unsafe {
    let hs = crypto.Hash.Sha256;
    print("== section 3: simple 1-RTT handshake");
    let cpub = crypto.X25519Key.fromBytes(h(S3_CLIENT_PRIV)).expect("k").publicKey();
    print("client key share: {same(cpub, S3_CLIENT_PUB)}");
    let shared = tls.kxShared(x25519(S3_SERVER_PRIV), h(S3_CLIENT_PUB)) ?? List<u8>();
    print("server ecdhe: {same(shared, S3_ECDHE)}");
    let ecdheClient = tls.kxShared(x25519(S3_CLIENT_PRIV), h(S3_SERVER_PUB)) ?? List<u8>();
    print("client ecdhe: {same(ecdheClient, S3_ECDHE)}");
    print("early secret: {same(crypto.hkdfExtract(hs, tls.zeros(32), tls.zeros(32)), S3_EARLY)}");
    let sched = tls.Schedule13.withShared(hs, shared);
    print("handshake secret: {same(sched.handshakeSecret, S3_HS_SECRET)}");
    print("master secret: {same(sched.masterSecret, S3_MASTER)}");
    let th1 = sha(cat([S3_CH, S3_SH]));
    let cHs = tls.deriveSecret(hs, sched.handshakeSecret, "c hs traffic", th1);
    let sHs = tls.deriveSecret(hs, sched.handshakeSecret, "s hs traffic", th1);
    print("c hs traffic: {same(cHs, S3_C_HS)}");
    print("s hs traffic: {same(sHs, S3_S_HS)}");
    let suite = tls.suiteOf(tls.TLS_AES_128_GCM_SHA256) ?? panic("suite");
    print("server handshake key: {same(tls.hkdfExpandLabel(hs, sHs, "key", List<u8>(), 16), S3_S_HS_KEY)}");
    print("server handshake iv: {same(tls.hkdfExpandLabel(hs, sHs, "iv", List<u8>(), 12), S3_S_HS_IV)}");

    // the server's encrypted flight, sealed by this record layer
    var sw = tls.cipher13(suite, sHs);
    var out = tls.Buf.new();
    let payload = h(S3_S_HS_PAYLOAD);
    ref sw.seal(tls.CT_HANDSHAKE, payload.asSlice().data(), payload.len(), ref out);
    print("server handshake record: {same(out.toList(), S3_S_HS_RECORD)}");
    var sr = tls.cipher13(suite, sHs);
    var rec = h(S3_S_HS_RECORD);
    let p = rec.asSlice().data();
    let (off, n, ct) = ref sr.open(p, mem.offset(p, 5), rec.len() - 5);
    print("opened: type {ct}, {n} bytes, {same(rec.asSlice().sub(5 + off, 5 + off + n).toList(), S3_S_HS_PAYLOAD)}");
    rec[30] = rec[30] ^ 1;
    var sr2 = tls.cipher13(suite, sHs);
    let p2 = rec.asSlice().data();
    let (off2, n2, ct2) = ref sr2.open(p2, mem.offset(p2, 5), rec.len() - 5);
    print("a flipped bit: offset {off2}");

    // CertificateVerify and Finished as the client checks them
    let certs = cat([S3_CH, S3_SH, "080000240022000a00140012001d00170018001901000101010201030104001c0002400100000000", S3_CERT_MSG]);
    let certMsg = h(S3_CERT_MSG);
    var cr = tls.connNew(-1, false);
    let chain = tls.readCertificates(ref cr, certMsg, true)?;
    print("server certificate: {chain[0].subject} {chain[0].sigAlg}, RSA {match chain[0].publicKey() { Ok(k) => match k { Rsa(r) => r.bits(), _ => 0 }, Err(e) => -1 }} bits");
    let cvMsg = h(S3_CV_MSG);
    print("CertificateVerify (rsa_pss_rsae_sha256): {tls.checkCertificateVerify(ref cr, cvMsg, chain[0], sha(certs), true).isOk()}");
    print("  against another transcript: {tls.checkCertificateVerify(ref cr, cvMsg, chain[0], sha(cat([S3_CH])), true).isOk()}");
    let thCv = sha(cat([S3_CH, S3_SH, "080000240022000a00140012001d00170018001901000101010201030104001c0002400100000000", S3_CERT_MSG, S3_CV_MSG]));
    print("server finished: {same(tls.finishedData(hs, sHs, thCv), S3_S_FINISHED)}");
    let thFin = sha(cat([S3_CH, S3_SH, S3_S_HS_PAYLOAD]));
    print("c ap traffic: {same(tls.deriveSecret(hs, sched.masterSecret, "c ap traffic", thFin), S3_C_AP)}");
    print("s ap traffic: {same(tls.deriveSecret(hs, sched.masterSecret, "s ap traffic", thFin), S3_S_AP)}");
    print("client finished: {same(tls.finishedData(hs, cHs, thFin), S3_C_FINISHED)}");

    // the whole client from the ServerHello on, against the server's records
    var c = replay(cat([S3_CH, S3_SH]), h(S3_SH), x25519(S3_CLIENT_PRIV), cat([S3_S_HS_RECORD, S3_TICKET_RECORD, S3_S_APP_RECORD, S3_S_ALERT_RECORD]), false, null)?;
    print("client Finished record: {same(takeOut(ref c), S3_C_FIN_RECORD)}");
    var data = List<u8>();
    for i in 0..50 { ref data.push(u8.wrap(i)); }
    ref c.appWrite(data.asSlice().data(), 50)?;
    print("client application data record: {same(takeOut(ref c), S3_C_APP_RECORD)}");
    var buf = tls.zeros(100);
    let got = ref c.appRead(buf.asSlice().data(), 100)?;
    print("server application data (after the ticket): {got} bytes, {same(buf.asSlice().sub(0, got).toList(), hex.encode(data))}");
    let end = ref c.appRead(buf.asSlice().data(), 100)?;
    print("then close_notify: {end} {c.peerClosed}");
    ref c.closeNotify();
    print("client close_notify record: {same(takeOut(ref c), S3_C_ALERT_RECORD)}");
    // the server's records, sealed by this record layer
    var sa = tls.cipher13(suite, h(S3_S_AP));
    sa.seq = 1;
    var o2 = tls.Buf.new();
    ref sa.seal(tls.CT_APPLICATION_DATA, data.asSlice().data(), 50, ref o2);
    print("server application data record: {same(o2.toList(), S3_S_APP_RECORD)}");
    print("server key: {same(tls.hkdfExpandLabel(hs, h(S3_S_AP), "key", List<u8>(), 16), S3_S_AP_KEY)} iv: {same(tls.hkdfExpandLabel(hs, h(S3_S_AP), "iv", List<u8>(), 12), S3_S_AP_IV)}");

    print("== section 5: HelloRetryRequest");
    var tr5 = tls.Buf.new();
    ref tr5.put8(tls.HS_MESSAGE_HASH);
    ref tr5.put24(32);
    ref tr5.bytes(sha(h(S5_CH1)));
    ref tr5.bytes(cat([S5_HRR, S5_CH2, S5_SH]));
    let hrr = tls.parseServerHello(ref cr, h(S5_HRR))?;
    print("HelloRetryRequest: hrr {hrr.hrr}, group 0x{hrr.shareGroup:x}, cookie {hrr.cookie.len()} bytes");
    let p256 = tls.KxKey.P256(crypto.P256Key.fromBytes(h(S5_CLIENT_P256_PRIV)).expect("p256"));
    let sh5 = tls.parseServerHello(ref cr, h(S5_SH))?;
    print("P-256 ecdhe: {same(tls.kxShared(p256, sh5.share) ?? List<u8>(), S5_ECDHE)}");
    let s5 = tls.Schedule13.withShared(hs, tls.kxShared(p256, sh5.share) ?? List<u8>());
    print("c hs traffic over message_hash: {same(tls.deriveSecret(hs, s5.handshakeSecret, "c hs traffic", tls.hashBuf(hs, tr5)), S5_C_HS)}");
    var c5 = replay(tr5.toList(), h(S5_SH), p256, h(S5_S_HS_RECORD), false, null)?;
    print("client Finished record: {same(takeOut(ref c5), S5_C_FIN_RECORD)}");
    ref c5.closeNotify();
    print("client close_notify record: {same(takeOut(ref c5), S5_C_ALERT_RECORD)}");

    print("== section 6: client authentication");
    // the trace's client key is not published: this client answers the
    // CertificateRequest without a certificate, and the trace's own
    // client flight is checked as a server checks it
    let clientChain = tls.readCertificates(ref cr, h(S6_C_CERT_MSG), true)?;
    var c6 = replay(cat([S6_CH, S6_SH]), h(S6_SH), x25519(S6_CLIENT_PRIV), h(S6_S_HS_RECORD), false, null)?;
    print("server: {c6.peerCerts[0].subject}, {c6.peerCerts[0].sigAlg} (its ecdsa_secp256r1_sha256 CertificateVerify checked)");
    var flight = takeOut(ref c6);
    var rd = tls.Cipher.make(tls.AEAD_AES_128_GCM, h(S6_C_HS_KEY), h(S6_C_HS_IV), tls.MODE_TLS13);
    let fp = flight.asSlice().data();
    let (o6, n6, t6) = ref rd.open(fp, mem.offset(fp, 5), flight.len() - 5);
    let plain = flight.asSlice().sub(5 + o6, 5 + o6 + n6).toList();
    print("this client's empty Certificate: {same(plain.asSlice().sub(0, 8).toList(), "0b00000400000000")}");
    let mine = cat([S6_CH, S6_SH, S6_S_HS_PAYLOAD, "0b00000400000000"]);
    print("this client's Finished: {same(plain.asSlice().sub(12, plain.len()).toList(), hex.encode(tls.finishedData(hs, h(S6_C_HS), sha(mine))))}");
    let certLen = h(S6_C_CERT_MSG).len();
    let prefix = cat([S6_CH, S6_SH, S6_S_HS_PAYLOAD, S6_C_CERT_MSG]);
    var s6c = tls.connNew(-1, true);
    // and the trace's own flight
    let trace = h(S6_C_HS_PAYLOAD);
    let tcvLen = 4 + ((int(trace[certLen + 2]) << 8) | int(trace[certLen + 3]));
    let traceCv = trace.asSlice().sub(certLen, certLen + tcvLen).toList();
    print("the trace's CertificateVerify: {tls.checkCertificateVerify(ref s6c, traceCv, clientChain[0], sha(prefix), false).isOk()}");
    var traceTr = prefix;
    ref traceTr.append(traceCv);
    print("the trace's Finished: {same(trace.asSlice().sub(certLen + tcvLen + 4, trace.len()).toList(), hex.encode(tls.finishedData(hs, h(S6_C_HS), sha(traceTr))))}");
    var hsw = tls.Cipher.make(tls.AEAD_AES_128_GCM, h(S6_C_HS_KEY), h(S6_C_HS_IV), tls.MODE_TLS13);
    var sealed = tls.Buf.new();
    ref hsw.seal(tls.CT_HANDSHAKE, trace.asSlice().data(), trace.len(), ref sealed);
    print("the trace's flight sealed: {same(sealed.toList(), S6_C_HS_RECORD)}");

    print("== section 7: middlebox compatibility mode");
    var c7 = replay(cat([S7_CH, S7_SH]), h(S7_SH), x25519(S7_CLIENT_PRIV), cat([S7_S_CCS_RECORD, S7_S_HS_RECORD]), true, null)?;
    print("client change_cipher_spec and Finished records: {same(takeOut(ref c7), S7_C_CCS_RECORD.concat(S7_C_FIN_RECORD))}");
    ref c7.closeNotify();
    print("client close_notify record: {same(takeOut(ref c7), S7_C_ALERT_RECORD)}");
}
