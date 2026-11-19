// The spec's "full example", runnable: C interop, packed network structs,
// ranged types, ref passing, results, nullables, an arena, nested
// parallel-for, async networking.
//
// gfx.bi holds the C library's declarations, generated from gfx.h with
// `bic bindgen gfx.h -o gfx.bi` and checked in, so building needs no C
// compiler; running needs the library itself, beside main.bi:
//
//   cc -shared -fPIC -o libgfx.so gfx.c     # Linux
//   cc -shared -o gfx.dll gfx.c             # Windows (MinGW or clang)
//   cl /LD gfx.c                            # Windows (Visual Studio's prompt)
//   cc -shared -o libgfx.dylib gfx.c        # macOS
//   bic run main.bi

import gfx as rl;
import std.net;
import std.io.fs;
import std.gfx.image;

const MAX_PARTICLES = 4096;
const TICK_RATE     = 60;

type Hp = int in 0..=100;
distinct type EntityId = u16;

enum Team { Red, Blue, Spectator }

enum LoadError { from fs.IoError, Empty, BadFormat }
enum GameError { from LoadError, from net.NetError, Quit }

// Exact bytes on the wire: no padding, big-endian
struct PlayerState packed(be) {
    EntityId id;
    vec3     pos;
}
comptime assert sizeof(PlayerState) == 14;

struct Particle packed {
    vec3 pos;
    vec3 vel;
    f32  life;
}

struct Player {
    EntityId  id;
    str       name;
    vec3      pos;
    Team      team;
    Hp        hp     = 100;
    EntityId? target = null;
}

impl Player {
    fn takeHit(ref self, int dmg) {
        self.hp = Hp.clamp(self.hp - dmg);
    }
}

fn lerp(f32 a, f32 b, f32 t) : f32 { a + (b - a) * t }

fn teamColor(Team t) : rl.Color {
    match t {
        Red       => rl.RED,
        Blue      => rl.BLUE,
        Spectator => rl.GRAY,
    }
}

fn loadSprite(str path) : rl.Texture ! LoadError {
    let bytes = fs.read(path)?;
    if bytes.len == 0 { return LoadError.Empty; }
    rl.LoadDefaultTexture()
}

fn updateParticles(ref ArenaSlice<Particle> ps, f32 dt) {
    parallel for p in ref ps {
        p.vel.y -= 9.8 * dt;
        p.pos   += p.vel * dt;
        p.life  -= dt;
    }
}

fn bakeLightmap(ref image.Image img, vec3 sun) {
    let s = sun.normalized;
    parallel for x in 0..img.w, y in 0..img.h {
        img[x, y] = image.Color.gray(max(dot(img.normalAt(x, y), s), 0.0));
    }
}

async fn runServer() : void ! net.NetError {
    var server = net.listen("127.0.0.1:7777", { proto: .udp, tickRate: TICK_RATE })?;
    for await msg in server.messages<PlayerState>() {
        print("player {msg.id} at {msg.pos.xz}");
        server.broadcast(msg)?;
    }
}

fn main() : void ! GameError {
    rl.InitWindow(1280, 720, "bismuth");
    defer rl.CloseWindow();

    let arena = Arena(MAX_PARTICLES * sizeof(Particle));
    defer arena.free();
    var particles = arena.alloc<Particle>(MAX_PARTICLES);
    for i, p in ref particles {
        p.vel = vec3(f32(i % 7) - 3.0, 4.0, 0.0);
        p.life = f32(i % 100) / 100.0;
    }

    spawn runServer();

    let flame = loadSprite("assets/flame.png").or(rl.LoadDefaultTexture());
    print("texture {flame.width}x{flame.height}, red = {teamColor(Team.Red).r}");

    var players = List<Player>();
    ref players.push(Player { id: 1, name: "ryan", pos: vec3(0), team: Team.Red });
    ref players.push(Player { id: 2, name: "alex", pos: vec3(5, 0, 2), team: Team.Blue, target: 1 });
    ref players[0].takeHit(25);
    let me = players.find(p => p.name == "ryan");

    var img = image.Image.new(64, 32);
    bakeLightmap(ref img, vec3(1, 1, 2));
    print("lightmap {img.w}x{img.h} center {img[32, 16].r}");

    while !rl.WindowShouldClose() {
        let dt = rl.GetFrameTime();
        updateParticles(ref particles, dt);

        let alive = particles.filter(p => p.life > 0.0).count();
        let target = me?.target?.str() ?? "none";
        print("target: {target}  particles: {alive}  hp: {me?.hp ?? 0}");
    }
}
