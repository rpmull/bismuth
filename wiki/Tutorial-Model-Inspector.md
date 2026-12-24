# Tutorial: a model inspector

A command-line tool that opens 3D model files (FBX, OBJ, STL), prints what
is in them, and points out what an engine would trip over: meshes without
normals, faces that aren't triangles, textures that aren't where the
material says, materials nobody uses, a model a thousand times too big.
Run it on a folder of assets before a build, or in CI with `--strict`.

It needs no network and no concurrency, so it is a simple example of a
program built from functions that **take data and return data**. The scene
loads into a struct, a summary is a struct, the findings are a list of enum
values, and the reports are strings. Only `main.bi` touches files and the
process.

It's part of the [tutorials](Tutorials.md); the code is in
[`examples/tutorials/model-inspector/`](../examples/tutorials/model-inspector).
The loader is `std.gfx.model`; see [3D models](3D-Models.md).

```bash
cd examples/tutorials/model-inspector
bic run main.bi crate.obj --tree          # the sample model in this folder
bic run main.bi crate.obj --process       # as an engine would load it
bic run main.bi crate.obj --json          # for other programs
bic run checks_test.bi
bic build main.bi -o inspect && ./inspect --strict assets/*.fbx
```

The folder has a small sample, `crate.obj`, made to have something to
find: a box of triangles with normals, a lid that is one quad without
normals, a material whose texture is missing, and one that's never used.

```
crate.obj (Wavefront OBJ)
  3 nodes, 2 meshes, 3 materials, 0 embedded textures, 0 animations
  40 vertices, 13 faces, 14 triangles
  bounds (0.00, 0.00, 0.00) to (1.00, 1.10, 1.00)

  mesh         material    verts  faces   tris  normals  uvs
  Box          wood           36     12     12  yes      0
  Lid          metal           4      1      2  no       0

  tree
  RootNode
    Box  [mesh Box]
    Lid  [mesh Lid]

  findings
  warning  mesh Lid has no normals (--process makes smooth ones)
  note     mesh Lid is not all triangles (1 faces; --process triangulates)
  problem  material wood uses textures/crate_diffuse.png, which isn't there
  note     material paint is never used
```

With `--process`, the file is loaded the way an engine would load it
(triangulated, normals generated, unused materials dropped), and only the
missing texture is left:

```
crate.obj (Wavefront OBJ)
  3 nodes, 2 meshes, 2 materials, 0 embedded textures, 0 animations
  28 vertices, 14 faces, 14 triangles
  bounds (0.00, 0.00, 0.00) to (1.00, 1.10, 1.00)

  mesh         material    verts  faces   tris  normals  uvs
  Box          wood           24     12     12  yes      0
  Lid          metal           4      2      2  yes      0

  findings
  problem  material wood uses textures/crate_diffuse.png, which isn't there
```

- [Thinking about it](#thinking-about-it)
- [The files](#the-files)
- [summary.bi: the numbers](#summarybi-the-numbers)
- [checks.bi: findings as an enum](#checksbi-findings-as-an-enum)
- [report.bi: text and JSON](#reportbi-text-and-json)
- [main.bi: the only file with side effects](#mainbi-the-only-file-with-side-effects)
- [Testing it](#testing-it)
- [Expanding it](#expanding-it)
- [Changes from the OOP version](#changes-from-the-oop-version)

## Thinking about it

The OOP version of a linter usually reaches for the Visitor and Strategy
patterns:

```
interface Check { List<Issue> run(Scene s); }
class NormalsCheck implements Check { ... }
class TextureCheck implements Check { IFileSystem fs; ... }
abstract class Issue { abstract Severity severity(); abstract String message(); }
class MissingTextureIssue extends Issue { ... }
interface Reporter { void report(Summary s, List<Issue> issues); }
class TextReporter implements Reporter { PrintStream out; ... }
class JsonReporter implements Reporter { ... }
```

That's three hierarchies. In practice you know every check, issue and
report format, but the type system treats each set as open, so nothing
tells you when a new issue type isn't handled by a reporter.

In Bismuth:

- **The issues are one enum.** `Finding` has a variant per kind, each
  carrying its details. `severity` and `describe` are one `match` each;
  add a variant and they stop compiling until it has a severity and a
  sentence.
- **The checks are one function** that walks the scene once and pushes
  findings. If it grows long, it splits into helper functions; there's no
  need for a `Check` interface until checks come from plugins.
- **The file system is a function value.** `check` takes `fn(str) :
  bool` to ask whether a texture exists. `main` passes a lambda around
  `fs.exists`, and the test passes `p => false`. This parameter replaces
  the `IFileSystem` interface.
- **The reports return strings.** `text`, `tree`, `findings` and
  `jsonText` take data and return `str`. `main` prints them. A GUI could
  show the same strings, and a test could compare them.

## The files

```
model-inspector/
├── main.bi          flags, loading, choosing reports, exit status
├── summary.bi       Summary and MeshInfo from a Scene                 (no I/O)
├── checks.bi        Finding, Severity, check, describe                (no I/O)
├── report.bi        text, tree and JSON from data                     (no I/O)
├── checks_test.bi   a scene built in code, checked with a fake file system
├── crate.obj        the sample model
└── crate.mtl        its materials
```

```
main ──▶ summary
  ├────▶ checks
  └────▶ report ──▶ summary, checks
```

## summary.bi: the numbers

```bismuth
// summary.bi: the numbers worth knowing about a scene, gathered into one
// plain struct. Reading a Scene in, a Summary out: no printing, no files.

import std.gfx.model;

struct MeshInfo {
    str name;
    str material;
    int vertices;
    int faces;
    int triangles;
    bool triangulated;
    bool normals;
    int uvSets;
    int bones;
}

struct Summary {
    str file;
    str format;
    int nodes;
    int materials;
    int textures;
    int animations;
    int vertices;
    int faces;
    int triangles;
    vec3 min;
    vec3 max;
    List<MeshInfo> meshes;
}

fn summarize(str file, view model.Scene s) : Summary {
    var List<MeshInfo> meshes = [];
    var triangles = 0;
    for m in s.meshes {
        let material = m.material < s.materials.len ? s.materials[m.material].name : "?";
        ref meshes.push(MeshInfo {
            name: m.name,
            material: material,
            vertices: m.vertexCount(),
            faces: m.faceCount(),
            triangles: m.triangleCount(),
            triangulated: m.isTriangles(),
            normals: m.hasNormals(),
            uvSets: m.uvSetCount(),
            bones: m.bones.len,
        });
        triangles += m.triangleCount();
    }
    let box = s.bounds();
    Summary {
        file: file,
        format: s.meta.getStr("SourceAsset_Format") ?? "unknown",
        nodes: s.nodes.len,
        materials: s.materials.len,
        textures: s.textures.len,
        animations: s.animations.len,
        vertices: s.vertexCount(),
        faces: s.faceCount(),
        triangles: triangles,
        min: box.min,
        max: box.max,
        meshes: meshes,
    }
}
```

- **A summary is a struct.** The text report, the JSON report and any
  future GUI read the same `Summary`. Printing, `==` and JSON encoding of
  it are generated.
- **`summarize` reads a `view model.Scene`**: no copy of a scene that
  may hold millions of vertices, and no way to change it by accident.
- **Struct literals name every field**, so a reader sees which number is
  which, and adding a field to `Summary` makes every literal that misses
  it an error (fields with defaults excepted).

## checks.bi: findings as an enum

```bismuth
// checks.bi: things an engine would trip over, found before it does.
// Each kind of finding is an enum variant carrying its details; adding a
// variant makes severity and describe stop compiling until they say what
// it means.

import std.gfx.model;

enum Severity { Note, Warning, Problem }

enum Finding {
    NoMeshes,
    EmptyMesh(str mesh),
    NoNormals(str mesh),
    NotTriangles(str mesh, int faces),
    MissingTexture(str material, str path),
    UnusedMaterial(str material),
    OddSize(f32 extent),
}

fn severity(Finding f) : Severity {
    match f {
        NoMeshes => .Problem,
        EmptyMesh(_) => .Warning,
        NoNormals(_) => .Warning,
        NotTriangles(_, _) => .Note,
        MissingTexture(_, _) => .Problem,
        UnusedMaterial(_) => .Note,
        OddSize(_) => .Warning,
    }
}

fn describe(Finding f) : str {
    match f {
        NoMeshes => "the file has no meshes",
        EmptyMesh(m) => "mesh {m} has no faces",
        NoNormals(m) => "mesh {m} has no normals (--process makes smooth ones)",
        NotTriangles(m, n) => "mesh {m} is not all triangles ({n} faces; --process triangulates)",
        MissingTexture(mat, p) => "material {mat} uses {p}, which isn't there",
        UnusedMaterial(mat) => "material {mat} is never used",
        OddSize(e) => "the model is {e:.3} units across: check its units",
    }
}

// check looks at a scene. Whether a texture file exists is asked through
// fileExists, so the caller decides what "exists" means (relative to the
// model's folder here, a fake in a test).
fn check(view model.Scene s, fn(str) : bool fileExists) : List<Finding> {
    var List<Finding> out = [];
    if !s.hasMeshes() { ref out.push(Finding.NoMeshes); }

    var used = List<bool>();
    for i in 0..s.materials.len { ref used.push(false); }
    for m in s.meshes {
        if m.material < used.len { used[m.material] = true; }
        if m.faceCount() == 0 {
            ref out.push(Finding.EmptyMesh(m.name));
            continue;
        }
        if !m.hasNormals() { ref out.push(Finding.NoNormals(m.name)); }
        if !m.isTriangles() { ref out.push(Finding.NotTriangles(m.name, m.faceCount())); }
    }

    for i, mat in s.materials {
        if !used[i] { ref out.push(Finding.UnusedMaterial(mat.name)); }
        for t in mat.textures {
            let embedded = t.path.startsWith("*");
            if !embedded && !fileExists(t.path) {
                ref out.push(Finding.MissingTexture(mat.name, t.path));
            }
        }
    }

    if s.hasMeshes() {
        let box = s.bounds();
        let size = box.max - box.min;
        let extent = max(size.x, max(size.y, size.z));
        if extent > 1000.0 || extent < 0.01 { ref out.push(Finding.OddSize(extent)); }
    }
    out
}
```

- **`Finding` is a closed set.** Each variant carries exactly what its
  message needs: `MissingTexture(str material, str path)`. Compare a base
  class `Issue` with a subclass per kind, each with fields, a constructor,
  and overrides of `severity()` and `message()`.
- **`severity` and `describe` are exhaustive.** `match` without `_` must
  list every variant, so the compiler enforces that each finding has a
  severity and a message.
- **`fn(str) : bool fileExists`** is a parameter of function type. Any
  function or lambda with that shape can be passed. Because lambdas
  capture by reference, the one `main` passes can use `main`'s `dir`
  local; it's only called during `check`, so that's allowed.
- **`continue` skips the rest of the checks for an empty mesh**, so they
  don't have to be nested in an `else`.
- `max(size.x, max(size.y, size.z))` uses the prelude's generic `max`;
  vector maths (`box.max - box.min`) is built in.

## report.bi: text and JSON

```bismuth
// report.bi: text for people and JSON for programs. Every function takes
// data and returns a str; main decides where it goes.

import std.gfx.model;
import std.encoding.json;
import summary;
import checks;

fn text(view summary.Summary s) : str {
    var b = StrBuf.new();
    ref b.write("{s.file} ({s.format})\n");
    ref b.write("  {s.nodes} nodes, {s.meshes.len()} meshes, {s.materials} materials, {s.textures} embedded textures, {s.animations} animations\n");
    ref b.write("  {s.vertices} vertices, {s.faces} faces, {s.triangles} triangles\n");
    ref b.write("  bounds {s.min:.2} to {s.max:.2}\n");
    ref b.write("\n  {"mesh":<12} {"material":<10} {"verts":>6} {"faces":>6} {"tris":>6}  normals  uvs\n");
    for m in s.meshes {
        let normals = m.normals ? "yes" : "no";
        ref b.write("  {m.name:<12} {m.material:<10} {m.vertices:>6} {m.faces:>6} {m.triangles:>6}  {normals:<7}  {m.uvSets}\n");
    }
    b.str()
}

// tree draws the node hierarchy, children indented under their parent.
fn tree(view model.Scene s) : str {
    var b = StrBuf.new();
    if s.nodes.len > 0 { node(s, 0, 1, ref b); }
    b.str()
}

fn node(view model.Scene s, int i, int depth, ref StrBuf b) {
    let n = s.nodes[i];
    ref b.write("  ".repeat(depth));
    ref b.write(n.name.isEmpty() ? "(unnamed)" : n.name);
    for mi in n.meshes { ref b.write("  [mesh {s.meshes[mi].name}]"); }
    ref b.write("\n");
    for c in n.children { node(s, c, depth + 1, ref b); }
}

fn findings(view List<checks.Finding> found) : str {
    if found.isEmpty() { return "  no findings\n"; }
    var b = StrBuf.new();
    for f in found {
        let level = match checks.severity(f) {
            Note => "note",
            Warning => "warning",
            Problem => "problem",
        };
        ref b.write("  {level:<8} {checks.describe(f)}\n");
    }
    b.str()
}

// JsonReport is the shape of --json output: a struct, so json.encode
// writes it with no code of ours.
struct JsonReport {
    summary.Summary summary;
    List<str> findings;
}

fn jsonText(view summary.Summary s, view List<checks.Finding> found) : str {
    json.encodePretty(JsonReport { summary: s, findings: found.map(f => checks.describe(f)) })
}
```

- **Formatting is in the string.** `{m.name:<12}` pads left-aligned to
  12, `{m.vertices:>6}` right-aligns, `{s.min:.2}` prints a `vec3` with
  two decimals. Headers line up with columns because they use the same
  widths.
- **The tree is a recursive function** writing into one `StrBuf` passed
  `ref`, so the whole tree builds into one buffer.
- **JSON is generated from a struct.** `JsonReport` is the output's shape,
  and `json.encodePretty` writes it. A `vec3` becomes `[x, y, z]`, a `List`
  an array, a `bool` `true`/`false`.
- **Words for severities** live here because what to call a severity is
  presentation. `checks.bi` doesn't contain them.

## main.bi: the only file with side effects

```bismuth
// main.bi: read the flags, load the file, pick the reports, set the exit
// status. The only file here that touches the file system or the process.
//
//   bic run main.bi crate.obj
//   bic run main.bi crate.obj --tree
//   bic run main.bi crate.obj --process --json
//   bic build main.bi -o inspect && ./inspect --strict assets/*.fbx

import std.cli;
import std.os;
import std.io.fs;
import std.gfx.model;
import summary;
import checks;
import report;

fn app() : cli.Command {
    var c = cli.Command.new("inspect", "Summarizes and checks 3D model files (FBX, OBJ, STL).");
    ref c.restArgs("files", help: "models to inspect", required: true);
    ref c.boolFlag("tree", short: 't', help: "also print the node hierarchy");
    ref c.boolFlag("process", short: 'p', help: "triangulate and make normals first, as an engine would");
    ref c.boolFlag("json", help: "print JSON instead of text");
    ref c.boolFlag("strict", help: "exit with 1 when a check finds a problem");
    c
}

fn main() {
    let m = app().parseOs();
    var problems = 0;
    for file in m.list("files") {
        var opts = model.Options {};
        if m.bool("process") { opts.steps = model.Steps.realtimeQuality(); }
        let scene = match model.load(file, opts) {
            Ok(s) => s,
            Err(e) => {
                eprint("{file}: {e.message()}");
                problems += 1;
                continue;
            },
        };

        // textures are named relative to the model's folder
        let dir = fs.parentOf(file);
        let found = checks.check(scene, p => fs.exists(dir.isEmpty() ? p : fs.joinPath(dir, p)));
        problems += found.countWhere(f => checks.severity(f) == checks.Severity.Problem);

        let s = summary.summarize(file, scene);
        if m.bool("json") {
            print(report.jsonText(s, found));
            continue;
        }
        printRaw(report.text(s));
        if m.bool("tree") {
            print("\n  tree");
            printRaw(report.tree(scene));
        }
        print("\n  findings");
        printRaw(report.findings(found));
    }
    if m.bool("strict") && problems > 0 { os.exit(1); }
}
```

- **One bad file doesn't stop the run.** A load error is printed with
  `e.message()` (each `ModelError` has a one-line message), counted, and
  the loop moves on. The exit status reflects it at the end.
- **`var opts = model.Options {};`** then setting `opts.steps` only with
  `--process`: options are plain structs with defaults, so "the default,
  plus one change" is two lines.
- **The texture lambda** resolves paths relative to the model's folder.
  `fs.parentOf` and `fs.joinPath` handle `/` and, on Windows, `\`.
- **`os.exit(1)` only with `--strict`**, after every file has been
  reported, so CI logs show all the findings.

The JSON for the sample starts like this:

```
{
  "summary": {
    "file": "crate.obj",
    "format": "Wavefront OBJ",
    "nodes": 3,
    "materials": 3,
    "textures": 0,
    "animations": 0,
    "vertices": 40,
    "faces": 13,
    "triangles": 14,
    "min": [
      0.0,
      0.0,
...
```

## Testing it

```bismuth
// checks_test.bi: a scene built in code, checked with a fake file system.
// Run it with `bic run checks_test.bi`.

import std.gfx.model;
import checks;

fn main() {
    var s = model.Scene.new();
    var m = model.Mesh { name: "tri" };
    ref m.positions.push(vec3(0, 0, 0));
    ref m.positions.push(vec3(1, 0, 0));
    ref m.positions.push(vec3(0, 1, 0));
    ref m.addTriangle(0, 1, 2);
    ref s.meshes.push(m);
    let List<model.TextureRef> skin = [model.TextureRef { kind: .Diffuse, path: "skin.png" }];
    ref s.materials.push(model.Material { name: "skin", textures: skin });
    let n = ref s.addNode("tri", 0);
    ref s.nodes[n].meshes.push(0);

    // every file exists: only the missing normals are left
    let found = checks.check(s, p => true);
    assert(found.len() == 1, "one finding, not {found.len()}");
    assert(checks.describe(found[0]) == "mesh tri has no normals (--process makes smooth ones)", "no normals");

    // no file exists: the texture is a problem too
    let missing = checks.check(s, p => false);
    assert(missing.countWhere(f => checks.severity(f) == checks.Severity.Problem) == 1, "a missing texture is a problem");

    print("checks: ok");
}
```

```
checks: ok
```

The test builds a one-triangle scene in code (`Scene.new`, `addNode`,
`Mesh.addTriangle`) instead of reading a file, and decides whether files
exist with a lambda. It needs no test assets, temporary folders or mocks.

## Expanding it

- **More checks.** A new variant in `Finding`, a case in `severity` and
  `describe` (the compiler will insist), and a few lines in `check`.
  Ideas: `TooManyBones(str mesh, int bones)` for a GPU skinning limit,
  `DegenerateTriangles(str mesh, int count)` (zero-area faces),
  `NoUvs(str mesh)` for meshes whose material has a texture, `NotZUp` /
  `NotYUp` from `scene.meta.getStr("UpAxis")` for FBX files.
- **Checks you can turn off.** `--allow no-normals,unused-material`: give
  each variant a short name in a `fn code(Finding f) : str` beside
  `describe`, and filter the list in `main.bi`. `std.cli`'s `listFlag`
  collects repeated flags.
- **A folder at a time.** Walk a directory with `fs.listDir`, keep the
  files for which `model.canLoad(path)` is true, and feed them to the
  same loop. Run them in parallel with `parallel for` and a `reduce` for
  the problem count, since each file's work is independent
  ([Concurrency](Concurrency.md)).
- **Convert while you're there.** `--write out.obj` after `--process`:
  `model.save(scene, path)`. That's one more flag and three lines in
  `main.bi`.
- **A budget file.** Read `budget.toml` (`std.encoding.toml`, see
  [Data formats](Data-Formats.md)) with limits per folder (`characters/`
  under 20 000 triangles, `props/` under 2 000) and add an
  `OverBudget(int triangles, int limit)` finding. `check` takes the
  budget as another parameter, so it still does no I/O.
- **A viewer.** Draw the scene with `std.gfx` in a window
  ([Graphics](Graphics-and-Windows.md)), with the findings in an `std.ui`
  panel. `summary.bi`, `checks.bi` and `report.bi` don't change, because
  the viewer is another edge.

## Changes from the OOP version

| OOP | Here |
|---|---|
| `abstract class Issue` + a subclass per kind | `enum Finding`, a variant per kind |
| virtual `severity()` / `message()` on each subclass | one exhaustive `match` each, side by side |
| `interface Check` + a class per check | one `check` function (helpers when it grows) |
| `IFileSystem` and a fake | a `fn(str) : bool` parameter |
| `interface Reporter` + `TextReporter`, `JsonReporter` | functions returning `str`; JSON generated from a struct |
| `Summary` with getters | a struct with public fields |
| exceptions while loading | `ModelError` values, reported per file |

Next: [a chat server and client](Tutorial-Chat.md), or back to the
[tutorials](Tutorials.md).
