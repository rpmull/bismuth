// bundle: macOS .app bundles (a port of compiler/macho/bundle.go). A
// bundle is a directory:
//
//	Name.app/Contents/Info.plist                  bundle id, version, icon...
//	Name.app/Contents/MacOS/Name                  the executable
//	Name.app/Contents/Resources/AppIcon.icns      the icon, if any
//	Name.app/Contents/_CodeSignature/CodeResources  hashes of the resources
//
// and its signature is the main executable's: an ad-hoc signature binding
// the bundle in through the CodeDirectory's special slots (Info.plist,
// the requirements blob, CodeResources).

import util;
import std.crypto;
import std.encoding.base64;
import mmacho.codesign;
import mmacho.macho;

const CS_MAGIC_REQUIREMENTS = 4208856065;
const CS_MAGIC_BLOB_WRAPPER = 4208855809;
const CS_SLOT_REQUIREMENTS = 2;
const CS_SLOT_SIGNATURE = 65536;

// Bundle describes an .app bundle; hasIcon says whether icon (the .icns
// file, Resources/AppIcon.icns) is set (Go's nil Icon).
struct Bundle {
    str name;
    str executable;
    str id;
    str version;
    str copyright;
    bool hasIcon;
    List<u8> icon;
}

fn newBundle(str name, str executable, str id, str version, str copyright) : Bundle {
    Bundle { name: name, executable: executable, id: id, version: version, copyright: copyright, hasIcon: false, icon: List<u8>() }
}

fn plistHeader() : str {
    "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n<plist version=\"1.0\">\n"
}

// escape is html.EscapeString.
fn escape(view str s) : str {
    var sb = StrBuf.new();
    var i = 0;
    while i < s.len() {
        let c = int(s.byteAt(i));
        if c == 60 { ref sb.write("&lt;"); }
        else if c == 62 { ref sb.write("&gt;"); }
        else if c == 38 { ref sb.write("&amp;"); }
        else if c == 39 { ref sb.write("&#39;"); }
        else if c == 34 { ref sb.write("&#34;"); }
        else { ref sb.writeByte(u8(c)); }
        i += 1;
    }
    sb.str()
}

fn plistStr(ref StrBuf s, view str k, view str v) {
    ref s.write("\t<key>{k}</key>\n\t<string>{escape(v)}</string>\n");
}

fn bytesOf(view str s) : List<u8> {
    var b = List<u8>.withCapacity(s.len());
    var i = 0;
    while i < s.len() {
        ref b.push(s.byteAt(i));
        i += 1;
    }
    b
}

// infoPlist returns Contents/Info.plist.
fn infoPlist(view Bundle b) : List<u8> {
    var s = StrBuf.new();
    ref s.write(plistHeader());
    ref s.write("<dict>\n");
    plistStr(ref s, "CFBundleDevelopmentRegion", "en");
    plistStr(ref s, "CFBundleDisplayName", b.name);
    plistStr(ref s, "CFBundleExecutable", b.executable);
    if b.hasIcon { plistStr(ref s, "CFBundleIconFile", "AppIcon"); }
    plistStr(ref s, "CFBundleIdentifier", b.id);
    plistStr(ref s, "CFBundleInfoDictionaryVersion", "6.0");
    plistStr(ref s, "CFBundleName", b.name);
    plistStr(ref s, "CFBundlePackageType", "APPL");
    plistStr(ref s, "CFBundleShortVersionString", b.version);
    ref s.write("\t<key>CFBundleSupportedPlatforms</key>\n\t<array>\n\t\t<string>MacOSX</string>\n\t</array>\n");
    plistStr(ref s, "CFBundleVersion", b.version);
    plistStr(ref s, "LSMinimumSystemVersion", "10.15");
    ref s.write("\t<key>NSHighResolutionCapable</key>\n\t<true/>\n");
    if b.copyright != "" { plistStr(ref s, "NSHumanReadableCopyright", b.copyright); }
    plistStr(ref s, "NSPrincipalClass", "NSApplication");
    ref s.write("\t<key>NSSupportsAutomaticGraphicsSwitching</key>\n\t<true/>\n");
    ref s.write("</dict>\n</plist>\n");
    bytesOf(s.str())
}

// Files are a bundle's files, by path below Name.app.
struct Files {
    List<str> paths;
    List<List<u8>> data;
}

// files returns the bundle's files for an executable as macho.link wrote
// it: Info.plist, the resources, CodeResources and the executable signed
// for the bundle.
fn files(view Bundle b, view List<u8> exe) : Files {
    var resN = List<str>();
    var resD = List<List<u8>>();
    if b.hasIcon {
        ref resN.push("Resources/AppIcon.icns");
        ref resD.push(b.icon);
    }
    let info = infoPlist(b);
    let cr = codeResources(resN, resD);
    let signed = signBundle(exe, b.id, info, cr);
    var out = Files { paths: List<str>(), data: List<List<u8>>() };
    ref out.paths.push("Contents/Info.plist");
    ref out.data.push(info);
    ref out.paths.push("Contents/MacOS/{b.executable}");
    ref out.data.push(signed);
    ref out.paths.push("Contents/_CodeSignature/CodeResources");
    ref out.data.push(cr);
    var i = 0;
    while i < resN.len() {
        ref out.paths.push("Contents/{resN[i]}");
        ref out.data.push(resD[i]);
        i += 1;
    }
    out
}

// codeResources returns _CodeSignature/CodeResources sealing the files
// (paths relative to Contents/), with codesign's default rules.
fn codeResources(view List<str> names0, view List<List<u8>> datas) : List<u8> {
    // names sorted
    var order = List<int>();
    var i = 0;
    while i < names0.len() {
        var j = order.len();
        ref order.push(i);
        while j > 0 && macho.strLess(names0[i], names0[order[j - 1]]) {
            order[j] = order[j - 1];
            j -= 1;
        }
        order[j] = i;
        i += 1;
    }
    var s = StrBuf.new();
    ref s.write(plistHeader());
    ref s.write("<dict>\n\t<key>files</key>\n\t<dict>\n");
    for k in order {
        let n = names0[k];
        if !(n.len() >= 10 && n.sub(0, 10) == "Resources/") { continue; }
        let h = crypto.sha1(datas[k]);
        ref s.write("\t\t<key>{escape(n)}</key>\n\t\t<data>\n\t\t{base64.encode(h)}\n\t\t</data>\n");
    }
    ref s.write("\t</dict>\n\t<key>files2</key>\n\t<dict>\n");
    for k in order {
        let n = names0[k];
        let h1 = crypto.sha1(datas[k]);
        let h2 = crypto.sha256(datas[k]);
        ref s.write("\t\t<key>{escape(n)}</key>\n\t\t<dict>\n\t\t\t<key>hash</key>\n\t\t\t<data>\n\t\t\t{base64.encode(h1)}\n\t\t\t</data>\n\t\t\t<key>hash2</key>\n\t\t\t<data>\n\t\t\t{base64.encode(h2)}\n\t\t\t</data>\n\t\t</dict>\n");
    }
    ref s.write("\t</dict>\n");
    ref s.write(codeResourceRules());
    ref s.write("</dict>\n</plist>\n");
    bytesOf(s.str())
}

fn rule(ref StrBuf s, view str key, view str body) {
    ref s.write("\t\t<key>{key}</key>\n{body}");
}

fn weighted(view str extra, int weight) : str {
    "\t\t<dict>\n{extra}\t\t\t<key>weight</key>\n\t\t\t<real>{weight}</real>\n\t\t</dict>\n"
}

fn flag(view str name) : str { "\t\t\t<key>{name}</key>\n\t\t\t<true/>\n" }

// codeResourceRules are codesign's defaults for an application bundle.
fn codeResourceRules() : str {
    let yes = "\t\t<true/>\n";
    var s = StrBuf.new();
    ref s.write("\t<key>rules</key>\n\t<dict>\n");
    rule(ref s, "^Resources/", yes);
    rule(ref s, "^Resources/.*\\.lproj/", weighted(flag("optional"), 1000));
    rule(ref s, "^Resources/.*\\.lproj/locversion.plist$", weighted(flag("omit"), 1100));
    rule(ref s, "^Resources/Base\\.lproj/", weighted("", 1010));
    rule(ref s, "^version.plist$", yes);
    ref s.write("\t</dict>\n\t<key>rules2</key>\n\t<dict>\n");
    rule(ref s, ".*\\.dSYM($|/)", weighted("", 11));
    rule(ref s, "^(.*/)?\\.DS_Store$", weighted(flag("omit"), 2000));
    rule(ref s, "^(Frameworks|SharedFrameworks|PlugIns|Plug-ins|XPCServices|Helpers|MacOS|Library/(Automator|Spotlight|LoginItems))/", weighted(flag("nested"), 10));
    rule(ref s, "^.*", yes);
    rule(ref s, "^Info\\.plist$", weighted(flag("omit"), 20));
    rule(ref s, "^PkgInfo$", weighted(flag("omit"), 20));
    rule(ref s, "^Resources/", weighted("", 20));
    rule(ref s, "^Resources/.*\\.lproj/", weighted(flag("optional"), 1000));
    rule(ref s, "^Resources/.*\\.lproj/locversion.plist$", weighted(flag("omit"), 1100));
    rule(ref s, "^Resources/Base\\.lproj/", weighted("", 1010));
    rule(ref s, "^[^/]+$", weighted(flag("nested"), 10));
    rule(ref s, "^embedded\\.provisionprofile$", weighted("", 20));
    rule(ref s, "^version\\.plist$", weighted("", 20));
    ref s.write("\t</dict>\n");
    s.str()
}

fn emptyRequirements() : List<u8> {
    var b = List<u8>();
    for x in [250, 222, 12, 1, 0, 0, 0, 12, 0, 0, 0, 0] { ref b.push(u8(x)); }
    b
}

fn rd32(view List<u8> b, int o) : int { int(b[o]) | (int(b[o + 1]) << 8) | (int(b[o + 2]) << 16) | (int(b[o + 3]) << 24) }
fn rd64(view List<u8> b, int o) : int { rd32(b, o) | (rd32(b, o + 4) << 32) }

// signBundle replaces the code signature of img, an executable as
// macho.link wrote it, with an ad-hoc bundle signature. Errors panic.
fn signBundle(view List<u8> img, view str id, view List<u8> info, view List<u8> cr) : List<u8> {
    var err = "";
    let out = signBundleErr(img, id, info, cr, ref err);
    if err != "" { panic(err); }
    out
}

// signBundleErr is signBundle returning Go's error in err (with an empty
// image) instead of panicking.
fn signBundleErr(view List<u8> img, view str id, view List<u8> info, view List<u8> cr, ref str err) : List<u8> {
    err = "";
    if img.len() < 32 || rd32(img, 0) != macho.MH_MAGIC64 {
        err = "macho: not a 64-bit Mach-O image";
        return List<u8>();
    }
    let ncmds = rd32(img, 16);
    var off = 32;
    var sigCmd = -1;
    var linkCmd = -1;
    var textSize = 0;
    var i = 0;
    while i < ncmds {
        if off + 8 > img.len() {
            err = "macho: truncated load commands";
            return List<u8>();
        }
        let cmd = rd32(img, off);
        let size = rd32(img, off + 4);
        if cmd == macho.LC_CODE_SIG {
            sigCmd = off;
        } else if cmd == macho.LC_SEGMENT64 {
            var sb = StrBuf.new();
            var k = off + 8;
            while k < off + 24 && img[k] != u8(0) {
                ref sb.writeByte(img[k]);
                k += 1;
            }
            let name = sb.str();
            if name == "__LINKEDIT" { linkCmd = off; } else if name == "__TEXT" { textSize = rd64(img, off + 48); }
        }
        off += size;
        i += 1;
    }
    if sigCmd < 0 || linkCmd < 0 {
        err = "macho: no code signature or __LINKEDIT to replace";
        return List<u8>();
    }
    let codeLimit = rd32(img, sigCmd + 8);
    if codeLimit + rd32(img, sigCmd + 12) != img.len() {
        err = "macho: the code signature is not at the end of the file";
        return List<u8>();
    }
    let req = emptyRequirements();
    var special = List<List<u8>>();
    ref special.push(info);
    ref special.push(req);
    ref special.push(cr);
    let size = bundleSignatureSize(codeLimit, id, special.len());

    var out = List<u8>.withCapacity(codeLimit + size);
    i = 0;
    while i < codeLimit {
        ref out.push(img[i]);
        i += 1;
    }
    let linkOff = rd64(out, linkCmd + 40);
    let linkSize = codeLimit + size - linkOff;
    macho.put32(ref out, sigCmd + 12, size);
    macho.put64(ref out, linkCmd + 32, macho.alignUp(linkSize, macho.PAGE_SIZE));
    macho.put64(ref out, linkCmd + 48, linkSize);

    var sig = codesign.zeros(size);
    let nblobs = 3;
    let cdOff = codesign.SUPER_BLOB_SIZE + codesign.BLOB_INDEX_SIZE * nblobs;
    let nhash = (codeLimit + codesign.CS_PAGE_SIZE - 1) / codesign.CS_PAGE_SIZE;
    let cdSize = codesign.CODE_DIRECTORY_SIZE + id.len() + 1 + (special.len() + nhash) * codesign.SHA256_SIZE;
    let reqOff = cdOff + cdSize;
    let cmsOff = reqOff + req.len();
    codesign.be32(ref sig, 0, codesign.CS_MAGIC_EMBEDDED);
    codesign.be32(ref sig, 4, size);
    codesign.be32(ref sig, 8, nblobs);
    let slots = [codesign.CS_SLOT_CODEDIR, cdOff, CS_SLOT_REQUIREMENTS, reqOff, CS_SLOT_SIGNATURE, cmsOff];
    i = 0;
    while i < 3 {
        codesign.be32(ref sig, codesign.SUPER_BLOB_SIZE + codesign.BLOB_INDEX_SIZE * i, slots[2 * i]);
        codesign.be32(ref sig, codesign.SUPER_BLOB_SIZE + codesign.BLOB_INDEX_SIZE * i + 4, slots[2 * i + 1]);
        i += 1;
    }
    codesign.copyIn(ref sig, reqOff, req);
    codesign.be32(ref sig, cmsOff, CS_MAGIC_BLOB_WRAPPER);
    codesign.be32(ref sig, cmsOff + 4, 8);

    let cd = cdOff;
    let identOff = codesign.CODE_DIRECTORY_SIZE;
    let hashOff = identOff + id.len() + 1 + special.len() * codesign.SHA256_SIZE;
    codesign.be32(ref sig, cd, codesign.CS_MAGIC_CODEDIR);
    codesign.be32(ref sig, cd + 4, cdSize);
    codesign.be32(ref sig, cd + 8, codesign.CS_VERSION);
    codesign.be32(ref sig, cd + 12, codesign.CS_ADHOC);
    codesign.be32(ref sig, cd + 16, hashOff);
    codesign.be32(ref sig, cd + 20, identOff);
    codesign.be32(ref sig, cd + 24, special.len());
    codesign.be32(ref sig, cd + 28, nhash);
    codesign.be32(ref sig, cd + 32, codeLimit);
    sig[cd + 36] = u8(codesign.SHA256_SIZE);
    sig[cd + 37] = u8(codesign.CS_HASH_SHA256);
    sig[cd + 39] = u8(codesign.CS_PAGE_BITS);
    codesign.be64(ref sig, cd + 72, textSize);
    codesign.be64(ref sig, cd + 80, codesign.CS_EXECSEG_MAIN_BIN);
    codesign.copyStr(ref sig, cd + identOff, id);
    i = 0;
    while i < special.len() {
        // slot n's hash sits n hashes before the code hashes
        codesign.copyIn(ref sig, cd + hashOff - (i + 1) * codesign.SHA256_SIZE, crypto.sha256(special[i]));
        i += 1;
    }
    i = 0;
    while i < nhash {
        var end = (i + 1) * codesign.CS_PAGE_SIZE;
        if end > codeLimit { end = codeLimit; }
        codesign.copyIn(ref sig, cd + hashOff + i * codesign.SHA256_SIZE, codesign.sha256Range(out, i * codesign.CS_PAGE_SIZE, end));
        i += 1;
    }
    for x in sig { ref out.push(x); }
    out
}

fn bundleSignatureSize(int codeLimit, view str id, int nspecial) : int {
    let nhash = (codeLimit + codesign.CS_PAGE_SIZE - 1) / codesign.CS_PAGE_SIZE;
    codesign.SUPER_BLOB_SIZE + 3 * codesign.BLOB_INDEX_SIZE + codesign.CODE_DIRECTORY_SIZE + id.len() + 1 + (nspecial + nhash) * codesign.SHA256_SIZE + 12 + 8
}
