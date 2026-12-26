# Flow Board

A responsive board view for Markdown task boards (`TODO.md`, `TASKS.md`, `BOARD.md`, `KANBAN.md`). Flow Board binds to a single user-specified TODO file so the status bar widget, floating task popup, and palette commands stay pinned across workspaces.

The plugin edits Markdown in place with lossless round-tripping: indented subtasks, card notes, fenced code blocks, comments, blank lines, bullet styles (`-`, `*`, `+`), and newline endings survive every edit. External edits on disk (for example from an AI agent) sync automatically while the board is clean, and genuine write conflicts open an inline diff overlay.

## Features

- **Single bound TODO board.** Bind Flow Board to one Markdown TODO file (`Flow Board: Bind TODO file...`), stored in plugin KV. Opening another board via **Open with → Flow Board** never hijacks the widget or popup summary.
- **Interactive status bar popup.** Clicking the `flowboard/progress` widget opens a floating popover (`statusbar.popover`) with board stats, an inline quick-add bar with lane cycling, lane filter chips, a **Hide done** toggle, interactive task checkboxes, due badges, tag chips, and one-click jump to the full board.
- **Compact non-wrapping hover card.** Hovering the widget shows a progress meter, CJK-aware clamped single-line rows for up to five prioritized open tasks, inline **Done** buttons, and a lane summary footer with **View**, **Add**, **Bind**, and **Full** actions.
- **Packed responsive board layout.** Lanes stay in file order, pack into balanced scrolling columns across the available pane width, and smoothly glide with layout animations (`transition = "layout"`) when moved, checked, or repacked. Active filters pack only visible lanes.
- **Native drag-and-drop.** Drag cards to reorder within a lane or drop cards onto another lane or card to move them across lanes.
- **Rich card metadata & inline formatting.** Renders inline `` `code` ``, `**bold**`, and `[links](url)` natively inside card titles, displays human-readable relative due dates (`Today`, `Tomorrow`, `Overdue · Apr 10`) with full ISO tooltips, supports exact `#tag` filtering (click any tag pill), subtask progress counters (`2/4`), and note indicators.
- **Docked Card Inspector.** Press `i` or `Shift+Enter`, click the hover-revealed inspect icon on a card, or click metadata pills to open a right-side sheet showing status, lane move buttons, subtask progress bar, interactive subtask checkboxes, an inline **Add subtask** input that writes straight to disk, rendered Markdown notes (`run = false`), and a **Send to Agent** button (`tern-flowboard://agent?...`).
- **Live external sync & conflict diff.** A lightweight host timer detects external file changes via SHA-256 and reloads in place while preserving card/lane IDs, selection, inspector state, and folded lanes. On write conflicts, the board reports a blocked status and offers **View diff**, **Reload from disk**, and **Overwrite**.
- **Empty-board starter.** Opening an empty Markdown file offers a one-click **Create Todo / Doing / Done** setup.
- **Carly integration.** Contributes concise board counts and top open tasks to Carly's request context (`<= 400` chars) and exports `summary`, `list_boards`, and `quick_add`.

## Install

From GitHub:

```sh
tern plugin install github.com/duzui300/tern-plugins/plugins/flowboard
tern plugin reload
```

From a local checkout:

```sh
tern plugin link plugins/flowboard
tern plugin reload
tern plugin list
```

The manifest matches `TODO.md`, `TASKS.md`, `BOARD.md`, and `KANBAN.md`, so **Open with → Flow Board** appears for those files.

## Commands & Chrome

- **Flow Board: Bind TODO file...** (`plugin.flowboard.bind-board`): pick from discovered workspace boards, enter any custom path (supports `~/...`), or unbind the current board.
- **Flow Board: Toggle popup** (`plugin.flowboard.toggle-popup`): open or close the floating task popup anchored above the widget bar.
- **Flow Board: Open board** (`plugin.flowboard.open`): focus the open Flow Board pane for the bound TODO file or open it beside the focused pane (prompts to bind first when unbound).
- **Flow Board: Open board in a tab** (`plugin.flowboard.open-tab`): open the bound TODO file in a new tab.
- **Flow Board: Quick add card** (`plugin.flowboard.quick-add`): pick a lane on the bound board and add a card from anywhere in Tern.
- **Widget (`flowboard/progress`)**: add via **Edit widgets…** (`text`, `ring`, `bar`). Shows `Bind TODO` when unbound or `open/total` when bound; click to toggle the interactive popup, or hover for the compact single-line card.

## Keyboard

| Key | Action |
| --- | --- |
| Arrows | Move card selection across packed visual columns (filter- and hide-done-aware) |
| `Space` | Toggle selected card completion (moves to/from Done lane) |
| `Enter` | Edit selected card inline |
| `i` / `Shift+Enter` | Open or close the docked Card Inspector |
| `o` | New card below selected card |
| `n` | New card at bottom of current lane |
| `[` / `]` | Reorder selected card up / down within its lane |
| `Shift+Left` / `Shift+Right` | Move selected card to adjacent lane |
| `/` | Focus the filter input |
| `v` | Switch between Board and List view |
| `Shift+X` | Toggle hiding done cards |
| `Ctrl+Z` / `Cmd+Z` | Undo board changes (editor-local undo while editing) |
| `Ctrl+Y` / `Cmd+Shift+Z` | Redo board changes |
| `Delete` | Delete selected card (keeps adjacent selection, with undo toast) |
| `?` | Show keyboard shortcuts overlay |
| `Escape` | Close overlay, clear filter, cancel edit, or clear selection |

## File format

Lanes are `## Title` headings and cards are `- [ ]`, `* [ ]`, or `+ [ ]` task items (`[x]` / `[X]` when done). A lane titled **Done** is treated as the done lane; any other lane marked as done stores a `<!-- flowboard:done -->` marker under its heading.

Indented lines directly under a card (subtasks `  - [ ] ...` and indented notes or fenced blocks) belong to that card and move or delete with it. Blank lines and non-indented comments between cards or lanes remain in the lane's gaps and are preserved verbatim.

Tags (`#bug`, `#p1`) and due dates (`due:2026-05-01` or `@due(2026-05-01)`) use standard Markdown text with no proprietary comment syntax.

## Carly exports

Carly can inspect and update boards through `plugins.flowboard`:

- `plugins.flowboard.summary()`: latest bound board counts and top open cards from plugin KV.
- `plugins.flowboard.list_boards()`: open boards and Markdown board files in local workspace folders.
- `plugins.flowboard.quick_add(text, lane?, path?)`: add a card to the bound board (or an explicit path) and refresh open Flow Board views.

## Limitations

- Flow Board is a plugin block alongside Tern's native board; open any file via **Open with → Flow Board** or open your bound board via the widget popup and palette commands.
- Inline card editing edits the card's first line; subtasks can be checked or added in the Card Inspector, while multi-line notes are edited via **Open as Markdown**.
- Deleting a lane opens a confirmation modal naming the lane and card count; non-card lines in the deleted lane are preserved in the preceding lane or preamble.

## Development

```sh
tern plugin link plugins/flowboard
tern plugin reload
tern plugin list
```

No build step or external dependencies are required.

## License

MIT. See the repository [LICENSE](../../LICENSE).
