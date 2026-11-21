// std.encoding.yaml: a docker compose file and a GitHub Actions workflow
// decoded into structs (with @serde attributes, anchors and merge keys,
// multi-line scalars), encoded back; the Value tree and its emitter;
// errors with their line and column; and the cap on alias expansion.
import std.encoding.yaml;

struct Compose {
    str? version = null;
    Map<str, Service> services;
    @serde(default) Map<str, yaml.Value> volumes;
}

@serde(renameAll: "snake_case")
struct Service {
    str? image = null;
    @serde(default) Build? build = null;
    @serde(default) List<str> ports;
    @serde(default) Map<str, str> environment;
    @serde(default) List<str> dependsOn;
    @serde(skipIfNull) str? restart = null;
    @serde(skipIfNull) yaml.Value? command = null;
    @serde(skipIfNull) Healthcheck? healthcheck = null;
    @serde(flatten) Map<str, yaml.Value> other;
}

struct Build {
    str context;
    @serde(default) str dockerfile;
}

struct Healthcheck {
    List<str> test;
    str interval = "30s";
    int retries = 3;
}

struct Workflow {
    str name;
    @serde(rename: "on") yaml.Value triggers;
    @serde(default) Map<str, str> env;
    Map<str, Job> jobs;
}

@serde(renameAll: "kebab-case")
struct Job {
    @serde(rename: "runs-on") str runsOn;
    @serde(default) Map<str, yaml.Value> strategy;
    List<Step> steps;
    @serde(default) int timeoutMinutes;
}

struct Step {
    @serde(skipIfNull) str? name = null;
    @serde(skipIfNull) str? uses = null;
    @serde(skipIfNull) str? run = null;
    @serde(default, skipIfEmpty) Map<str, yaml.Value> with;
}

enum Level { Low, High }

struct Small {
    int n;
    bool on;
    f64 ratio;
    Level level;
    List<int> xs;
}

fn small(view str text) {
    match yaml.decode<Small>(text) {
        Ok(s) => print("ok {s.n} {s.on} {s.ratio} {s.level} {s.xs}"),
        Err(e) => print("error {e.message()}"),
    }
}

fn main() {
    let compose = "# a compose file
version: '3.8'
x-defaults: &defaults
  restart: unless-stopped
  environment:
    TZ: UTC
    LEVEL: info
services:
  web:
    <<: *defaults
    image: nginx:1.25
    ports: [\"80:80\", \"443:443\"]
    depends_on:
      - api
    labels:
      traefik.enable: \"true\"
  api:
    <<: *defaults
    build:
      context: ./api
    environment:
      TZ: Europe/Paris
    command: >
      gunicorn app:app
      --workers 4
    healthcheck:
      test: [CMD, curl, -f, http://localhost/health]
      retries: 5
  db:
    image: postgres:16
    command: [postgres, -c, max_connections=200]
volumes:
  data:
";
    let c = yaml.decode<Compose>(compose).expect("compose");
    print("version {c.version ?? "-"} services {c.services.len()} volumes {c.volumes.len()}");
    for name in ["web", "api", "db"] {
        let s = c.services.get(name)!;
        var env = StrBuf.new();
        for k, v in s.environment { ref env.write("{k}={v} "); }
        print("{name}: image {s.image ?? "-"} build {s.build?.context ?? "-"} ports {s.ports} env {env.str().trim()} depends {s.dependsOn} restart {s.restart ?? "-"} other {s.other.len()}");
        if s.command != null { print("  command {yaml.stringifyFlow(s.command)}"); }
        if s.healthcheck != null { print("  healthcheck {s.healthcheck.test} every {s.healthcheck.interval} retries {s.healthcheck.retries}"); }
    }
    print(yaml.encode(c.services.get("api")!));

    let workflow = "name: CI
on:
  push:
    branches: [main]
  pull_request:
env:
  GO: '1.22'
jobs:
  test:
    runs-on: $\{\{ matrix.os \}\}
    timeout-minutes: 30
    strategy:
      matrix:
        os: [ubuntu-latest, windows-latest]
    steps:
      - uses: actions/checkout@v4
      - name: Build
        run: |
          make build
          make test
      - uses: actions/setup-go@v5
        with:
          go-version: $\{\{ env.GO \}\}
";
    let w = yaml.decode<Workflow>(workflow).expect("workflow");
    print("{w.name}: on {yaml.stringifyFlow(w.triggers)} env {w.env.get("GO") ?? "-"}");
    let job = w.jobs.get("test")!;
    print("runs-on {job.runsOn} timeout {job.timeoutMinutes} matrix {yaml.stringifyFlow(job.strategy.get("matrix") ?? yaml.Value.Null)}");
    for st in job.steps { print("  step name {st.name ?? "-"} uses {st.uses ?? "-"} run {yaml.stringifyFlow(yaml.Value.Str(st.run ?? ""))} with {st.with.len()}"); }
    let again = yaml.encode(w);
    print(again);
    let w2 = yaml.decode<Workflow>(again).expect("again");
    print("same after a round trip: {yaml.encode(w2) == again}");

    // values
    let v = yaml.parse("a: [1, 2.5, -.inf, 0x1F, 0o17, ~, true, 'true', \"x\\ty\"]\nb: \{c: d\}\n? [complex, key]\n: value\nt: !custom \{k: v\}\n").expect("v");
    print(yaml.stringify(v));
    print("a.3 {v["a"][3].int() ?? 0} a.4 {v["a"][4].int() ?? 0} a.7 {v["a"][7].kind()} b.c {v["b"]["c"].str() ?? "-"} tag {v["t"].tag()} {v["t"]["k"].str() ?? "-"}");
    var m = yaml.mapping();
    ref m.set("name", yaml.Value.Str("multi\nline\ntext\n"));
    ref m.set("yes", yaml.Value.Str("yes"));
    ref m.set("num", yaml.Value.Str("12"));
    ref m.set("empty", yaml.sequence());
    ref m.set("quote", yaml.Value.Str("it's: here"));
    print(yaml.stringify(m));
    let back = yaml.parse(yaml.stringify(m)).expect("back");
    print("round trip equal: {back.equals(m)}");
    let docs = yaml.parseAll("--- 1\n--- [2]\n...\n--- \{a: 3\}\n").expect("docs");
    print("{docs.len} documents: {yaml.stringifyAll(docs).replace("\n", " | ")}");

    // typed errors and leniency
    small("n: 3\non: yes\nratio: 1\nlevel: High\nxs: [1, 2]\n");
    small("n: 3\non: true\nratio: .5\nlevel: Low\nxs:\n");
    small("n: three\non: true\nratio: 1\nlevel: Low\nxs: []\n");
    small("n: 3\non: true\nratio: 1\nlevel: Medium\nxs: []\n");
    small("n: 3\non: true\nratio: 1\nlevel: Low\nxs: [1, x]\n");
    small("n: 3\non: true\nlevel: Low\nxs: []\n");
    small("n: 3\n  on: true\n");
    small("n: [1\n");

    // aliases are shared while parsing, and their expansion is capped
    var laughs = StrBuf.new();
    ref laughs.write("a: &a [x, x, x, x, x, x, x, x, x, x]\n");
    var i = 0;
    while i < 8 {
        let p = char(u32(97 + i));
        let q = char(u32(98 + i));
        ref laughs.write("{q}: &{q} [*{p}, *{p}, *{p}, *{p}, *{p}, *{p}, *{p}, *{p}, *{p}, *{p}]\n");
        i += 1;
    }
    match yaml.parse(laughs.str()) {
        Ok(x) => print("billion laughs: parsed?"),
        Err(e) => print("billion laughs: {e.message()}"),
    }
    let few = yaml.parse("a: &a [1, 2]\nb: [*a, *a, *a]\n", yaml.Options { maxAliasNodes: 5 });
    match few {
        Ok(x) => print("a small cap: parsed?"),
        Err(e) => print("a small cap: {e.message()}"),
    }
    print("within the cap: {yaml.stringifyFlow(yaml.parse("a: &a [1, 2]\nb: [*a, *a]\n").expect("few"))}");
    match yaml.parse("x: *nope\n") {
        Ok(x) => print("undefined alias parsed?"),
        Err(e) => print("undefined alias: {e.message()}"),
    }
}
