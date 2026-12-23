![Postboy for Tern](docs/banner.webp)

Send an HTTP request from a Tern pane and read the response beside your terminal. Postboy uses curl, colors the status, and formats the body. Nothing to configure and no request history kept.

![A GitHub API request and its JSON response in Postboy](docs/postboy.png)

## Install

Run this in a terminal with Git installed:

```sh
tern plugin install github.com/duzui300/tern-plugins/plugins/tern-postboy
```

If you use a remote Tern session, run the command on both your computer and the remote host. Postboy looks for `curl` on the daemon's `PATH`, then in `/usr/bin`, `/opt/homebrew/opt/curl/bin`, `/opt/homebrew/bin` and `/usr/local/bin`.

Open Tern's command palette with `Cmd+K` on macOS or `Ctrl+Shift+P` on Windows and Linux. Choose **New Postboy request**. A block opens beside the focused pane and keeps its own draft and response.

## Send a request

Type a URL and press `Enter`. Use the method menu for anything besides GET. Enter one `Name: value` pair per line in **Headers**, and type your JSON, form text or GraphQL in **Body**.

Press `Cmd+Enter` or `Ctrl+Enter` to send from any field. Postboy disables **Send** while the request runs and shows a spinner with the URL.

The response shows a colored status badge, the response headers, and a formatted body. JSON, HTML, XML, JavaScript, CSS and YAML get syntax highlighting from the `Content-Type` header. A body that starts with `{` or `[` shows as JSON when the header names nothing. Postboy shows the first 256 KB of a long response and the size of a binary one.

A failed connection shows the error with a **Retry** button. Redirects show as-is, without following them. Requests time out after 30 seconds, and the response body limit is 8 MiB.

## Paste a curl command

Copy a curl command and paste it into any field. Postboy fills in the method, URL, headers and body and never runs the command. A `$` prompt in front of `curl` is fine.

Postboy reads `-X`, `-H`, `-d` and the other `--data` flags, `--json`, `-G`, `-I`, `-b`, `-A`, `-e`, `-u` and `--oauth2-bearer`. A shell variable, a file read, or an unknown flag lands in the field as plain text.

## Keyboard shortcuts

| Key | Action |
| --- | --- |
| `Enter` in the URL | Send the request. |
| `Cmd+Enter` or `Ctrl+Enter` | Send from any field. |
| `Tab`, `Shift+Tab` | Move forward or back through the fields. |
| `Option+Up`, `Option+Down` | Change the HTTP method. |
| `Up`, `Down` | Move a line. At the first or last line, move to the adjacent field. |
| `Escape` | Close the method menu. |

To replace selected text, turn on **Native composer editing** under **Settings > Terminal**. Select text with the mouse or hold Shift and use the arrow keys, then paste.

## Privacy

Postboy keeps drafts and responses in memory only. Reloading the plugin or restarting the Tern daemon clears each block, and no request history is stored anywhere.

## Open a request from another plugin

Postboy exposes its block to other plugins:

```luau
cx:new_block("tern-postboy.request", { "https://example.com/api", "POST" })
```

Both the URL and the method are optional, and an unrecognized method falls back to GET.

## Files

| File | What it does |
| --- | --- |
| `plugin.toml` | Plugin manifest. Declares the `request` block. |
| `window.luau` | Adds **New Postboy request** to the command palette. |
| `host.luau` | Holds each block's draft and response, and handles keys and edits. |
| `view.luau` | Draws the request form and the response. |
| `transport.luau` | Checks the request and runs curl without a shell. |
| `curl.luau` | Turns a pasted curl command into a draft. |
| `postboy.css` | Sets field widths, fonts and scrolling. |
