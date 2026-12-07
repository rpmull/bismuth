# Bismuth

The language is defined in `docs/` (`spec.md`, `stdlib.md`, `tooling.md`, `compiler.md`); `README.md` has the layout and `docs/tooling.md` (Building from source, Tests) the build and test commands.

## Keep the Claude skill current

`tools/claude-skill/bismuth/SKILL.md` is how Claude knows Bismuth. Every release package carries it (`bic install` puts it in `~/.claude/skills/bismuth`) and every release publishes it, with `docs/*.md` beside it, as the `bismuth` plugin of the Claude plugin marketplace at github.com/pmghartman/phosphorus-marketplace (`tools/ci/publish-plugin.sh`), so Claude Code, claude.ai and Cowork pick it up. A skill that lags the compiler makes every agent write the same wrong Bismuth, so update it as you work, in the pull request you are working on:

- A change to what Bismuth code may say or what it means (syntax, types, semantics, a std module's API, bic's, bils's or bimake's commands and flags, an error message the skill quotes) updates `SKILL.md` in the same pull request. A feature removed or renamed comes out of it there too.
- A mistake made writing Bismuth from the skill (code that looked right from it, or from Rust, C#, Go or Swift habits, that bic rejected or that ran wrong) goes into "The rules that trip people up" or the "Pitfalls checklist" as the rule and the right way, even when the pull request is about something else.
- A new std module or language feature gets a few lines and one example in its section; the full reference stays in `docs/`, which ships beside the skill and which `SKILL.md` points to.
- Every code example in `SKILL.md` compiles: put each one you add or change in a scratch file and run `bic check` on it with the bic you built.
- The frontmatter `description` decides when the skill loads: keep its file types, bic's subcommands and the differences that break code written from memory current.
- It loads into every Bismuth session: keep it dense, and move detail into `docs/`.

Nothing else publishes the skill: the next release ships what `main` holds. The plugin step needs the `PLUGIN_GITHUB_TOKEN` actions secret (a GitHub token that may push to pmghartman/phosphorus-marketplace); without it the release warns and leaves the plugin as it was. pmh/phosphorus's release owns that repository's README and `marketplace.json`; this one replaces only `plugins/bismuth` and its marketplace entry.

Release train: yes
