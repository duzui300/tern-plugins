# Todo Canvas

An interactive **19th-century uranographic constellation atlas** for Markdown TODO files (`TODO.md`, `TASKS.md`, `BOARD.md`, `KANBAN.md`), rendered directly inside [Tern](https://stencil.so/tern)'s built-in browser pane with lossless, live two-way disk sync.

<p align="center">
  <img src="docs/atlas-overview.png" alt="Todo Canvas uranographic atlas overview" width="820" />
</p>

## Features

- **Engraved Uranographic Atlas Aesthetic**: Styled after 19th-century French copperplate celestial charts on warm archival parchment, with bespoke engraved brass compass rings, gilded sun focus seals, planetary domain orbs, 8-point compass rose starlets, and mineral watercolor sector washes.
- **Three Interactive Views (`1` / `2` / `3`)**:
  - **Atlas (`1`)**: Places `Now` focus tasks inside the central brass compass core (with live WIP limit indicator), active domains in radial watercolor sectors, `Icebox / Ideas` on the outer orbital ring, and `Done` on a toggleable outer ring (`D`).
  - **Semantic (`2`)**: Clusters tasks by bilingual (English + CJK) lexical and conceptual overlap across all Markdown headings.
  - **Focus (`3`)**: Highlights `Now` tasks and their 1-hop semantic neighbors across the graph.
- **Direct Spatial Manipulation & Group Management**:
  - Drag any star across sectors, into the central `Now` core, or onto the `Icebox` / `Done` rings to move it between Markdown sections (or click any sector pill in the right-edge Star Inspector).
  - Create new Markdown `##` groups directly from the topbar (`+ Group` or `G`), Quick-Capture bar, or Inspector (`+ New Group` creates a group and moves the selected star into it immediately).
  - Every mutation (add, edit, toggle, move, delete, create group) supports instant **Undo** (`Ctrl+Z` or the toast Undo button).
- **Quick-Capture Composer (`N`)**: Floating bottom composer with horizontal lane pills, `Tab` / `Shift+Tab` lane cycling, real-time bilingual keyword auto-routing, `Enter` to save, `Shift+Enter` for rapid batch entry, and double-click anywhere on the canvas for pinned placement.
- **Source Connector (`O`)**: Auto-discovers workspace `TODO.md` boards, remembers recent files, and lets you switch to any local `.md` path without leaving the pane.
- **Lossless Two-Way Sync**: Runs a zero-dependency local `127.0.0.1` Node.js server authenticated with a per-session random token, atomic file writes (preserving comments, blank lines, and line endings), and live `fs.watch` + SSE updates.

## Install

From GitHub:

```sh
tern plugin install github.com/duzui300/tern-plugins/plugins/TodoCanvas
```

Or from a local checkout:

```sh
tern plugin link plugins/TodoCanvas
tern plugin reload
tern plugin list
```

Requires Tern 0.9+ and Node.js 18+.

## Usage

### Palette Commands

Open the Tern command palette and run:

- **Todo Canvas: Open Constellation** (`plugin.todo-canvas.open`): opens or focuses the atlas beside the active pane.
- **Todo Canvas: Open Constellation (Full Pane)** (`plugin.todo-canvas.open-over`): opens the atlas covering the current pane.
- **Todo Canvas: Set TODO File** (`plugin.todo-canvas.set-file`): connects a specific local Markdown file.
- **Todo Canvas: Quick add star** (`plugin.todo-canvas.quick-add`): adds a task to any lane via native Tern pickers.

### Keyboard Shortcuts

| Key | Action |
| --- | --- |
| `1`, `2`, `3` | Switch view (`Atlas`, `Semantic`, `Focus`) |
| `N` | Open Quick-Capture Composer |
| `G` | Create a new group (`##` section) |
| `O` | Open Source File Connector |
| `/` | Focus search bar |
| `D` | Toggle outer `Done` ring |
| `F` or `0` | Fit entire atlas in view |
| `C` | Center on `Now` core |
| `Ctrl+Z` / `Cmd+Z` | Undo last change |
| `Esc` | Close Inspector or active popover |

### Carly Exports

Carly can open any Markdown TODO board directly via `plugins["todo-canvas"].open(path?, how?)`, where `how` is `"beside"`, `"over"`, or `"below"`.

## Architecture

- `plugin.toml`: plugin manifest (`todo-canvas`).
- `src/window.luau`: spawns and supervises the local Node server, manages palette commands and Carly exports, and opens/releases the Tern browser pane.
- `server/server.mjs`: zero-dependency loopback HTTP + SSE server with session token auth, file discovery, undo stack, and atomic Markdown writes.
- `server/markdown.mjs`: lossless Markdown parser/serializer, lane/card mutations, and bilingual semantic edge extractor.
- `server/app.html`: self-contained 60fps HTML5 Canvas uranographic atlas, Inspector, Quick-Capture Composer, and Source/Group popovers.
- `server/assets/`: copperplate parchment background and transparent sprite assets (`bg-astrolabe.jpg`, `compass-ring.png`, `star-focus.png`, `star-active.png`, `star-icebox.png`, `emblem-logo.png`).
- `docs/`: screenshots for documentation.

## License

MIT. See the repository [LICENSE](../../LICENSE).
