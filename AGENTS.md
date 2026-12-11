# AGENTS.md

Instructions for coding agents working in this repository: a Noctalia plugin **source repo**
(`https://github.com/flaveraid/noctalia-plugins`). Each plugin directory has its own
`AGENTS.md`; read it before changing that plugin.

Plugin API reference: https://docs.noctalia.dev/noctalia/plugins/development/ (publishing
rules are under "Workflow & Publishing").

## Layout

| Path | Role |
| --- | --- |
| `<plugin>/` | One plugin. The directory name equals the id after the `/` (`flaveraid/airplane-mode` → `airplane-mode/`). |
| `catalog.toml` | Index Noctalia reads to list and compat-check plugins without a full clone. **Generated.** |
| `scripts/build-catalog.py` | Validates every plugin and regenerates `catalog.toml` and the README plugin table. |
| `.github/workflows/catalog.yml` | Validates on PRs; regenerates and commits the catalog after each push to `main`. |

## Each plugin directory must have

- `plugin.toml` with `id` (`flaveraid/<dir>`), `name`, `version` (`MAJOR.MINOR.PATCH`) and
  `plugin_api`. Keep `description` to 120 characters or fewer.
- `README.md` (shown as the plugin's store page) and `translations/en.json`.
- `AGENTS.md` for plugin-specific invariants.
- Optional: `thumbnail.webp` (960×540, store card image) and screenshots referenced by relative
  path in the README.
- A `LICENSE` file if `license` is anything other than MIT.

Lowercase ids only (`[a-z0-9][a-z0-9._-]*`). No minified or obfuscated code. At most 200 files.

## Adding or releasing a plugin

1. Create or edit the plugin directory. Bump `version` in `plugin.toml` for every change users
   will see.
2. `noctalia plugins lint <plugin-dir>` (manifest and settings check).
3. `scripts/build-catalog.py` (validates, rewrites `catalog.toml` and the README table).
4. Commit and push. CI fills in `updated_at` / `added_at` and the `[[plugin.release]]` rows,
   which need the commit to exist, and pushes a follow-up commit. Pull before the next change.

### Raising `plugin_api`

Raising a plugin's `plugin_api` would strand users on older Noctalia. The catalog keeps them
working: for every older API level the plugin ever shipped, the generator writes a
`[[plugin.release]]` row pointing at the last commit at that level. This works only if history
is kept, so never rewrite or squash published history on `main`.

## Local development

Symlink a plugin into the shell's plugin directory, for example
`ln -s "$PWD/airplane-mode" ~/.local/share/noctalia/plugins/airplane-mode`. Or add the whole repo
as a path source: `noctalia msg plugins source add flaveraid-dev path ~/Projects/noctalia-plugins`.
