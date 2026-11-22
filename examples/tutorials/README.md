# Tutorial projects

The programs the [wiki's tutorials](../../wiki/Tutorials.md) build, one
folder each. Run each from its own folder: `import name;` reads `name.bi`
beside the main file.

| Folder | Tutorial | Run | Test |
|---|---|---|---|
| `udp-tunnel/` | [A UDP tunnel](../../wiki/Tutorial-UDP-Tunnel.md) | `bic run main.bi demo` | `bic run sessions_test.bi` |
| `http-notes/` | [A little HTTP server](../../wiki/Tutorial-HTTP-Server.md) | `bic run main.bi --demo` | `bic run notes_test.bi` |
| `model-inspector/` | [A model inspector](../../wiki/Tutorial-Model-Inspector.md) | `bic run main.bi crate.obj --tree` | `bic run checks_test.bi` |
| `chat/` | [A chat server and client](../../wiki/Tutorial-Chat.md) | `bic run main.bi demo` | `bic run room_test.bi` |

The wiki pages show these files in full, with their output. When you
change a file here, change its page too.
