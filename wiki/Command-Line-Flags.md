# Command-line flags

`std.cli` reads a program's arguments: flags of five kinds, positional
arguments and subcommands, with generated `--help` and errors that suggest
the flag you probably meant. You declare a `cli.Command`, then `parse` a
list of arguments. Taking the list explicitly keeps tests independent of
the real command line; `parseOs()` is the convenience for `main`, which
reads `os.args()` and exits on `--help` (status 0) or an error (status 2,
with the message and usage on stderr).

```bismuth
import std.cli;

fn app() : cli.Command {
    var c = cli.Command.new("resize", "Resizes images.");
    ref c.intFlag("width", short: 'w', help: "new width in pixels", required: true, valueName: "PX");
    ref c.floatFlag("quality", short: 'q', help: "JPEG quality, 0 to 1", def: 0.9);
    ref c.boolFlag("keep", short: 'k', help: "keep the originals");
    ref c.listFlag("tag", short: 't', help: "add a tag", valueName: "TAG");
    ref c.restArgs("images", help: "files to resize", required: true);
    c
}

fn main() {
    let c = app();
    // in a program: let m = c.parseOs();
    let m = c.parse(["-kw", "640", "--tag=holiday", "-t", "beach", "a.jpg", "b.jpg"]).expect("parse");
    print("width {m.int("width")}, quality {int(m.float("quality") * 100.0)}%, keep {m.bool("keep")}");
    print("tags {m.list("tag")}, images {m.list("images")}");

    match c.parse(["--widht", "640", "a.jpg"]) {
        Ok(_) => print("parsed?"),
        Err(e) => print("error: {e}\n{e.usage}"),
    }
    match c.parse(["--help"]) {
        Ok(_) => print("parsed?"),
        Err(e) => printRaw(e.message),
    }
}
```

```
width 640, quality 90%, keep true
tags ["holiday", "beach"], images ["a.jpg", "b.jpg"]
error: unknown flag --widht (did you mean --width?)
Usage: resize [options] --width <PX> <images>...
Resizes images.

Usage: resize [options] --width <PX> <images>...

Arguments:
  <images>...        files to resize

Options:
  -w, --width <PX>   new width in pixels (required)
  -q, --quality <X>  JPEG quality, 0 to 1 [default: 0.9]
  -k, --keep         keep the originals
  -t, --tag <TAG>    add a tag (repeatable)
  -h, --help         print this help
```

## Declaring

| Call | Read with | Notes |
|---|---|---|
| `boolFlag(name, short, help)` | `m.bool(name)` | false unless given; `--name=false` (or `no`, `off`, `0`) sets it explicitly |
| `intFlag(name, short, help, def, required, valueName)` | `m.int(name)` | `parseInt` rules: `-5`, `0x1f`, `1_000` |
| `floatFlag(...)` | `m.float(name)` | |
| `strFlag(...)` | `m.str(name)` | |
| `listFlag(name, short, help, required, valueName)` | `m.list(name)` | given any number of times, values in order |
| `arg(name, help, required = true)` | `m.str(name)` | the next positional argument; `""` when an optional one is absent |
| `restArgs(name, help, required = false)` | `m.list(name)` | every remaining positional argument |
| `command(sub)` | `m.command`, `m.sub()` | a subcommand: another `Command` |

Every parameter after the name is optional and usually passed by name:
`short: 'v'`, `def: 4`, `required: true`. `m.isSet(name)` says whether the
user gave a flag, for telling a default apart from the same value typed
out. Reading a name that was never declared, or as the wrong kind, panics:
that is a bug in the program, not something its user did.

## What parses

- `--name value` and `--name=value`; `-n value`, `-nvalue` and `-n=value`.
- Short bools bundle: `-vk` is `-v -k`, and `-kw 640` ends in a value flag.
- `--` ends the flags: everything after it is positional, even `-v`.
- `-` alone is positional (the usual "standard input"), and so is a
  negative number such as `-3` unless some short flag is a digit. A value
  flag always takes the next word, so `--offset -5` works.
- `--help` and `-h` give a `CliError` whose kind is `Help` and whose
  message is the help text, unless the program declared `help` or `-h`
  itself.

## Subcommands

```bismuth
var git = cli.Command.new("git", "A version control system.");
ref git.boolFlag("quiet", short: 'q');
var commit = cli.Command.new("commit", "Record changes.");
ref commit.strFlag("message", short: 'm', required: true);
ref git.command(commit);

let m = git.parseOs();             // git -q commit -m "fix"
let sub = m.sub();
if sub != null && m.command == "commit" {
    print("{sub.str("message")}, quiet: {m.bool("quiet")}");
}
```

A command with subcommands takes its first positional argument as the
subcommand's name; flags before the name belong to the parent and flags
after it to the subcommand. Subcommands nest, and help and errors name the
whole path (`Usage: git remote add ...`).

## Errors

`parse` returns `Matches ! cli.CliError`. A `CliError` has a `kind`
(`Help`, `UnknownFlag`, `MissingValue`, `BadValue`, `MissingFlag`,
`MissingArg`, `UnexpectedArg`, `UnknownCommand`, `MissingCommand`), a
one-line `message` (also what `print("{e}")` shows), the `suggestion` for a
misspelled flag or command (`--verbose` for `--verbos`, typos within about
one edit in three letters, swapped neighbours counting as one), the
`usage` line of the command it happened in, and that `command`'s full
name. `e.isHelp()` tells `--help` from a real error.

`c.parseOrExit(args)` is what `parseOs()` does with a list you give it:
on `--help` it prints the help and exits with 0, and on an error it prints
the error, the usage and a `--help` hint to stderr and exits with 2.
`c.help()` and `c.usage()` return the help text and the usage line, for
printing them yourself.

See also [Dates and times](Dates-and-Times.md) for parsing dates given as
flag values, and `samples/calendar.bi`, a small `cal` that uses both.
