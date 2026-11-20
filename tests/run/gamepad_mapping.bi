// std.gamepad: SDL GameControllerDB mapping lines, parsed, written back,
// rejected when malformed, and looked up by GUID.
import std.gamepad;

fn show(str line) {
    match gamepad.parseMapping(line) {
        Ok(m) => {
            print("ok {m.guid} \"{m.name}\" platform={m.platform} binds={m.binds.len()}");
            print("   {m.str()}");
        },
        Err(e) => print("error {e}"),
    }
}

fn main() {
    // a whole database line (PS4 pad, hid-playstation): touchpad-less, so every field is used
    show("030000004c050000cc09000011810000,PS4 Controller,a:b0,b:b1,back:b8,dpdown:h0.4,dpleft:h0.8,dpright:h0.2,dpup:h0.1,guide:b10,leftshoulder:b4,leftstick:b11,lefttrigger:a2,leftx:a0,lefty:a1,rightshoulder:b5,rightstick:b12,righttrigger:a5,rightx:a3,righty:a4,start:b9,x:b3,y:b2,platform:Linux,");
    // every kind of source and target: half axes in and out, inverted axes, hats, buttons as triggers
    show("  030000007E0500000620000001000000 , Joy-Con (L) ,+leftx:h0.2,-leftx:h0.8,lefty:a1~,dpup:-a3,dpdown:+a3,lefttrigger:b6,righttrigger:+a5,rightx:a2~,touchpad:b13,misc1:b4  ");
    // no platform, no trailing comma
    show("ffffffffffffffffffffffffffffffff,Any,a:b0");
    show("");
    show("0300,Short GUID,a:b0");
    show("03000000g0000000000000000000000z,Bad hex,a:b0");
    show("030000004c050000cc09000011810000,PS4,a");
    show("030000004c050000cc09000011810000,PS4,a:q3");
    show("030000004c050000cc09000011810000,PS4,dpup:h0");
    show("030000004c050000cc09000011810000,PS4,dpup:h0.0");
    show("030000004c050000cc09000011810000,PS4,+a:b0");
    show("030000004c050000cc09000011810000,PS4,a:+b0");
    show("030000004c050000cc09000011810000,PS4,leftx:a");

    // lookup: the built-in database, ignoring the name CRC in bytes 2-3
    let none = List<gamepad.Mapping>();
    let ps4 = gamepad.findMapping(none, "0500ab124c050000cc09000000810000");
    print("ps4 bluetooth: {ps4?.name ?? "none"} {ps4?.binds?.len() ?? 0}");
    let pro = gamepad.findMapping(none, "030000007e0500000920000011810000");
    print("switch pro: {pro?.name ?? "none"}");
    print("xbox 360 (needs none): {gamepad.findMapping(none, "030000005e0400008e02000014010000")?.name ?? "none"}");
    // a program's own lines come first, and one with version 0 matches any version
    var List<gamepad.Mapping> mine = [];
    ref mine.push(gamepad.parseMapping("030000005e0400008e02000000000000,My 360,a:b1,b:b0").expect("parses"));
    ref mine.push(gamepad.parseMapping("030000004c050000cc09000011810000,My PS4,a:b1").expect("parses"));
    print("any version: {gamepad.findMapping(mine, "030000005e0400008e02000014010000")?.name ?? "none"}");
    print("mine first: {gamepad.findMapping(mine, "030000004c050000cc09000011810000")?.name ?? "none"}");
    print("exact version: {gamepad.findMapping(mine, "030000004c050000cc09000011010000")?.name ?? "none"}");
    print("unknown: {gamepad.findMapping(mine, "03000000aaaa0000bbbb000001000000")?.name ?? "none"}");
    print("guid {gamepad.guidKey("0500ab124c050000cc09000000810000", false)} {gamepad.guidKey("0500ab124c050000cc09000000810000", true)}");
}
