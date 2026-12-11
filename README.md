# noctalia-plugins

Plugins for the [Noctalia](https://noctalia.dev) shell by flaveraid.

## Install

Add this repository as a plugin source, then enable the plugins you want:

```sh
noctalia msg plugins source add flaveraid git https://github.com/flaveraid/noctalia-plugins
noctalia msg plugins enable flaveraid/airplane-mode
```

You can also add it from **Settings → Plugins → Add source**. To pull new versions, run
`noctalia msg plugins update flaveraid` (or set `plugins.auto_update`).

## Plugins

<!-- plugins:start -->
| Plugin | Version | Description |
| --- | --- | --- |
| [Airplane Mode](airplane-mode/) (`flaveraid/airplane-mode`) | 1.1.0 | One switch to turn off Wi-Fi, mobile broadband and other radios for air travel, and put them back afterwards. |
<!-- plugins:end -->

Each plugin's own README describes its use and requirements.

## Development

See [AGENTS.md](AGENTS.md) for the repository layout and how to add or release a plugin.

## License

MIT, unless a plugin's `plugin.toml` and `LICENSE` file say otherwise. See [LICENSE](LICENSE).
