// claudeskill: the Claude Code skill for Bismuth that install puts in the
// user's skills folder, so Claude Code knows the language by default.
//
// A release package holds it in skills/bismuth beside bic: SKILL.md (from
// tools/claude-skill/bismuth/SKILL.md in the repository) and the docs it
// points to. install copies that folder to ~/.claude/skills/bismuth
// (%USERPROFILE%\.claude\skills\bismuth on Windows, $CLAUDE_CONFIG_DIR/
// skills/bismuth when that is set), dropping files a newer package no
// longer has, and records the folder in install.json; uninstall removes
// what was recorded. A bic with no skill beside it (one built from source)
// leaves an installed skill as it is. BISMUTH_NO_CLAUDE_SKILL=1 or
// --no-claude-skill skips it and takes off one installed before;
// machine-wide installs (--system) skip it, as skills are per user.

import minstall.layout;
import minstall.files;
import minstall.osys;
import minstall.fpath;

// source is the skill folder in the package bic is installed from:
// skills/bismuth beside it, when it has a SKILL.md; "" when there is none.
fn source(view str bic) : str {
    let d = fpath.join3(fpath.dir(bic), "skills", "bismuth");
    if osys.exists(fpath.join(d, "SKILL.md")) { return d; }
    ""
}

// target is where the skill folder goes for the user o installs for.
fn target(view layout.Options o, view layout.Layout l) : str {
    var claude = layout.getenv(o, "CLAUDE_CONFIG_DIR");
    if !fpath.isAbs(claude) { claude = fpath.join(l.home, ".claude"); }
    fpath.join3(claude, "skills", "bismuth")
}

// skipped reports whether the user asked for no skill.
fn skipped(view layout.Options o) : bool {
    let v = layout.getenv(o, "BISMUTH_NO_CLAUDE_SKILL");
    o.noClaudeSkill || (v != "" && v != "0" && v != "false")
}

// listFiles appends the files under dir/rel, as paths relative to dir
// with / between their parts.
fn listFiles(view str dir, view str rel, ref List<str> out) {
    var names = List<str>();
    let here = if rel == "" { "{dir}" } else { fpath.join(dir, rel) };
    if osys.readDir(here, ref names) != "" { return; }
    ref names.sort();
    for n in names {
        let r = if rel == "" { "{n}" } else { "{rel}/{n}" };
        var fi = osys.newInfo();
        if osys.stat(fpath.join(dir, r), ref fi) != "" { continue; }
        if osys.isDir(fi) {
            listFiles(dir, r, ref out);
        } else {
            ref out.push(r);
        }
    }
}

// install puts the skill from the package bic comes from in place and
// returns the folder to record in install.json: the new one, the one
// recorded before when this bic has none beside it, or "" for none.
fn install(ref layout.Options o, view layout.Layout l, view str bic, view str recorded, ref str err) : str {
    err = "";
    if o.system || l.home == "" { return "{recorded}"; }
    if skipped(o) {
        if recorded != "" {
            remove(ref o, l, recorded, ref err);
            if err != "" { return "{recorded}"; }
        }
        return "";
    }
    let src = source(bic);
    if src == "" { return "{recorded}"; }
    let to = target(o, l);
    let existed = osys.exists(fpath.join(to, "SKILL.md"));
    var want = List<str>();
    listFiles(src, "", ref want);
    var changed = false;
    for f in want {
        let text = osys.readFile(fpath.join(src, f), ref err);
        if err != "" { return "{recorded}"; }
        if files.writeFileAtomic(fpath.join(to, f), text, 420, ref err) { changed = true; }
        if err != "" { return "{recorded}"; }
    }
    // files an older package had and this one doesn't
    var have = List<str>();
    listFiles(to, "", ref have);
    for f in have {
        if !want.contains(f) {
            var re = "";
            files.removeFile(fpath.join(to, f), ref re);
            files.removeEmptyDir(fpath.dir(fpath.join(to, f)));
            changed = true;
        }
    }
    if recorded != "" && recorded != to {
        var re = "";
        remove(ref o, l, recorded, ref re);
    }
    let shown = layout.tilde(l, to);
    if !existed {
        layout.say(ref o, "installed the Claude Code skill for Bismuth in {shown} (BISMUTH_NO_CLAUDE_SKILL=1 leaves it out)\n");
    } else if changed {
        layout.say(ref o, "updated the Claude Code skill for Bismuth in {shown}\n");
    } else {
        layout.say(ref o, "the Claude Code skill for Bismuth is up to date in {shown}\n");
    }
    to
}

// remove takes off the skill folder dir, and the skills folder above it
// when that is left empty.
fn remove(ref layout.Options o, view layout.Layout l, view str dir, ref str err) {
    err = "";
    // only ever a skills/bismuth folder, whatever install.json says
    if fpath.base(dir) != "bismuth" || fpath.base(fpath.dir(dir)) != "skills" || !osys.exists(dir) { return; }
    err = osys.removeAll(dir);
    if err != "" { return; }
    files.removeEmptyDir(fpath.dir(dir));
    layout.say(ref o, "removed the Claude Code skill {layout.tilde(l, dir)}\n");
}
