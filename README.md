# mcp-computer-use

A macOS computer-use MCP server written in Zig on [otpz](https://github.com/EdmondFrank/otpz).
It exposes native macOS apps to AI agents over the Model Context Protocol (MCP):
accessibility trees with stable element refs, occlusion-proof window screenshots
with a pixel-to-point mapping, and background input behind explicit policy
switches.

## Requirements

- macOS (Apple Silicon or Intel)
- [Zig 0.17](https://ziglang.org/download/)

`zig build` fetches the [otpz](https://github.com/EdmondFrank/otpz) dependency
automatically (declared by URL + hash in `build.zig.zon`).

## Build

```sh
zig build -Doptimize=ReleaseFast
# binary: zig-out/bin/mcp-computer-use
```

Run the unit tests with `zig build test`.

## Permissions

macOS TCC grants belong to the binary itself, not to the process that spawns it.

```sh
mcp-computer-use permissions   # trigger the prompts and print grant state
```

On startup the binary re-execs itself once with
`responsibility_spawnattrs_setdisclaim` so TCC evaluates the check against
`mcp-computer-use` instead of the spawning daemon. Grants are tied to the
ad-hoc signature's cdhash: after rebuilding, remove and re-add the binary in
System Settings > Privacy & Security > Accessibility and Screen & System Audio
Recording.

## Policy

The server starts with input and whole-screen control off unless launched with
`--allow-input` / `--allow-whole-screen` (the ExHub registration passes both).
Tool calls never turn policy on. Control it from the CLI:

```sh
mcp-computer-use ctl status
mcp-computer-use ctl allow input
mcp-computer-use ctl allow screen
mcp-computer-use ctl stop
mcp-computer-use ctl resume
```

## Tools

Defaults aimed at fewer tokens per step: `get_ui_tree` is compact (no
indentation; pass `compact=false` for the older indented form) and caps at 200
nodes unless `max_nodes` is raised; unlabeled elements fall back to their
AXHelp / AXIdentifier text. `screenshot` returns the JPEG as inline image
content plus `saved_to` and a pixel→point mapping (`auto_ocr=true` appends
Vision OCR text while keeping the image). `scroll_to` scrolls an off-screen
selector into view (`check_only=true` just checks); `focus` is an alias for
`click` with a selector.

15 tools:

- **Discovery**: `list_apps`
- **Inspection**: `get_ui_tree`, `screenshot`, `scroll_to`, `get_attribute`, `wait`
- **Interaction**: `click`, `type_text`, `press_key`, `scroll`, `move_mouse`, `focus`, `activate`
- **Fields / apps**: `set_value`, `open_app`

## Transports

- `stdio` — default; used by MCP clients and ExHub's hub upstreams.
- `--transport http` is not implemented yet (exits with code 2).

## Register with ExHub

Add a stdio upstream to `~/.config/exhub/mcp_servers.json`:

```json
{
  "name": "computer-use",
  "transport": "stdio",
  "command": "${HOME}/code/mcp-computer-use-zig/zig-out/bin/mcp-computer-use",
  "args": [],
  "enabled": true,
  "expose_route": "computer-use"
}
```

## License

MIT — see [LICENSE](LICENSE).
