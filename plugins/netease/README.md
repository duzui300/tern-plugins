# NetEase for Tern

Control the [NetEase Cloud Music](https://music.163.com/) desktop app from
[Tern](https://stencil.so/tern): cover art, lyrics drawer, widget bar meter with hover
controls, Carly integration, transport controls, and per-app volume. No account, no login,
and no API token required.

<p align="center">
  <img src="docs/OnPanel.png" alt="The docked player" height="300" />
  &nbsp;&nbsp;
  <img src="docs/Floating.png" alt="The picture in picture player" height="300" />
</p>

## Install

```sh
tern plugin install github.com/duzui300/tern-plugins/plugins/netease
tern plugin link ~/src/tern-plugins/plugins/netease   # when developing
tern plugin reload
```

Run **NetEase: Open player** from the command palette. By default, the player opens as a
picture-in-picture overlay in the bottom-right corner and remembers your chosen corner or
docked preference when moved.

At rest, the picture-in-picture view displays the cover art cleanly. Hovering reveals the
centered track title, artist, and transport controls (previous, play/pause, and next), plus a
corner mute button.

Windows only for now: the native helper interacts with `cloudmusic.exe` via global hotkeys
and the Windows CoreAudio mixer.

## Controls

With the player pane focused:

| Key | Action |
| --- | --- |
| `space`, `k` | Play / pause |
| `n`, `.` | Next track |
| `p`, `,` | Previous track |
| `+`, `-`, `up`, `down` | Volume ±5% |
| `m` | Mute / unmute |
| `l` | Toggle lyrics drawer |
| `o` | Open or focus the NetEase desktop app |
| `esc` | Close the lyrics drawer |

### Palette commands

All commands live under the **NetEase** group and work even when no player pane is open:

- `NetEase: Open player` (`plugin.netease.open`)
- `NetEase: Play/Pause` (`plugin.netease.play-pause`)
- `NetEase: Next track` (`plugin.netease.next`)
- `NetEase: Previous track` (`plugin.netease.previous`)
- `NetEase: Mute/Unmute` (`plugin.netease.mute`)
- `NetEase: Volume up (+5%)` (`plugin.netease.volume-up`)
- `NetEase: Volume down (-5%)` (`plugin.netease.volume-down`)
- `NetEase: Open desktop app` (`plugin.netease.open-app`)

### Widget bar

Add **NetEase Now Playing** (`netease/now-playing`) via **Edit widgets…** in the palette.
Supported widget styles:

- `text`: current track and artist with play/pause icon
- `bar` / `ring`: current NetEase app volume level
- `graph`: live audio output peak sparkline

Hovering the widget opens an interactive card displaying track (with a link to
`music.163.com`), artist, album, playback status, volume, and clickable buttons for
**Prev**, **Play/Pause**, **Next**, **Vol -**, **Mute**, **Vol +**, and **Open**.

### Carly integration

When NetEase Cloud Music is running with an active track, the plugin contributes a compact
`Now playing: ...` line to Carly's request context and exports three Lua functions under
`plugins.netease`:

- `now_playing()` returns current playback state, track metadata, and volume.
- `control(action)` runs `"play_pause"`, `"next"`, `"previous"`, `"mute"`, or `"open_app"`.
- `set_volume(percent)` sets NetEase's app mixer volume (`0` to `100`).

## How it works

The NetEase desktop client exposes no local control API and does not publish a Windows
media session, so the plugin uses a small compiled C# helper (`helpers/windows/netease.cs`):

- **Compiled winexe over stdio NDJSON.** On first run, the plugin compiles `netease.cs`
  with Windows' built-in `.NET Framework 4.x` `csc.exe` (`/target:winexe`) into
  `tern.plugin.data/bin/tern-netease-<hash>.exe`. No console window flashes, no PowerShell
  runtime stays resident, and closing stdin or unloading the plugin terminates the helper
  immediately.
- **Now playing.** Reads the title of the visible `OrpheusBrowserHost` window and splits
  `<title> - <artist>` on the last ` - ` separator.
- **Playing or paused.** Combines WASAPI `IAudioSessionControl2::GetState()` with the app
  stream's `IAudioMeterInformation` peak level (with an ~800 ms silence hold). CoreAudio is
  only polled while `cloudmusic.exe` is running.
- **Transport.** Sends clean `SendInput` chords for NetEase's global hotkeys
  (`Ctrl+Alt+P`, `Ctrl+Alt+Right`, `Ctrl+Alt+Left`). Global shortcuts must remain enabled
  in NetEase's settings (enabled by default).
- **Volume and mute.** Reads and writes `cloudmusic.exe`'s own `ISimpleAudioVolume` mixer
  session without changing system volume.
- **Cover art, album, and lyrics.** Queries the public `music.163.com` search, song detail,
  and lyric endpoints, scoring candidates by both title and artist, validating image bytes,
  and caching lightweight metadata in `tern.kv`.

## Limitations

- **No seek bar or playback position.** NetEase exposes neither, so the player shows track
  duration rather than simulated progress.
- **Volume requires an active audio session.** Windows creates the app's mixer session only
  after NetEase plays audio for the first time.
- **Brief silent passages may read as paused.** Silence longer than ~0.8 seconds registers
  as paused until audio resumes.
- **Metadata matching is textual.** Unofficial remixes, covers, or local files may not
  match an album cover or lyrics; the displayed title and artist always come directly from
  the desktop client.
- **Windows only.** Non-Windows hosts display an informational status card instead of
  spawning a helper.

## Development

```sh
tern plugin link plugins/netease
tern plugin reload
tern plugin list      # shows "netease … ready"
```

Compiled helper binaries and persisted preferences live under the plugin's data directory
(`%LOCALAPPDATA%\Tern\plugin-data\netease` on Windows). Delete that folder to reset cached
binaries and metadata.
