# sunshine-display-swap

Swap your monitor layout automatically around a [Sunshine](https://github.com/LizardByte/Sunshine) / Moonlight stream, on **GNOME Wayland**.

- **Streaming:** dummy plug only — the real monitor is disabled
- **At the desk:** real monitor only — the dummy plug is disabled

Exactly one output is ever enabled. Disabling the idle one is the point: an enabled-but-unused output still attracts windows, notifications and new-window placement, which makes a headless dummy plug annoying to live with on a machine you also sit at.

Sunshine has display-device management built in **on Windows** (`dd_config_revert_on_disconnect` and friends). On Linux there is no equivalent. This is a small stopgap.

## Why this isn't just two `global_prep_cmd` lines

That was the first attempt, and it fails in **both** directions, because **a Moonlight *disconnect* is not an app *quit*.** Sunshine keeps the app session alive so you can resume:

- **`undo` never runs on disconnect.** Prep-cmd `undo` only fires when the app is genuinely terminated — Moonlight's "Quit", the web UI's Stop, or a Sunshine restart. A network drop or closing the client leaves your monitor off indefinitely. (Known upstream: [LizardByte/Sunshine#3481](https://github.com/LizardByte/Sunshine/issues/3481).)
- **`do` never runs on reconnect.** Reconnecting *resumes* that still-live session instead of relaunching the app, so the prep command is skipped entirely and the stream comes back up on the wrong output. This half doesn't appear to be documented anywhere.

So `sunshine-display-watch` follows Sunshine's journal, and on `CLIENT DISCONNECTED` restores desk mode **and restarts Sunshine**.

**The restart is load-bearing, not belt-and-braces.** It clears the stale session so every connect is a *fresh* one, which is the only way `global_prep_cmd do` runs **before** capture binds. Reacting to `CLIENT CONNECTED` instead does not work — Sunshine logs `Found connector ID [...]` *before* it logs `CLIENT CONNECTED`, so by the time you see the event the output needed to already be enabled.

Cost: ~7 s of Sunshine downtime after each disconnect. Reconnecting inside that window fails and needs a retry. Pairing survives (it lives in `sunshine_state.json`).

## Requirements

- GNOME on **Wayland** (uses mutter's `org.gnome.Mutter.DisplayConfig` D-Bus API)
- `python-gobject` (`gi`)
- Sunshine running as a **systemd user service**
- A capture backend that is **not** the XDG portal — see [Capture backend](#capture-backend)

`xrandr` and `wlr-randr` are dead ends here: `xrandr` only sees XWayland, and mutter implements neither the wlroots output-management protocol nor `kscreen-doctor`'s. The D-Bus API is the only supported route.

## Install

```bash
git clone https://github.com/cttech-io/sunshine-display-swap
cd sunshine-display-swap
./install.sh
```

Then edit `~/.config/sunshine-display/config` — at minimum set your two connectors. Get their names with:

```bash
sunshine-display show
```

⚠️ **Use mutter's connector names, not the DRM sysfs ones.** A dummy plug is `HDMI-A-1` in `/sys/class/drm` but **`HDMI-1`** over D-Bus.

Finally, add to `~/.config/sunshine/sunshine.conf`:

```
global_prep_cmd = [{"do":"/home/YOU/.local/bin/sunshine-display do","undo":"/home/YOU/.local/bin/sunshine-display undo"}]
```

## What gets installed

| | |
|---|---|
| `sunshine-display` | `do` / `undo` / `show` / `ensure` |
| `sunshine-display-watch.service` | restores desk mode + restarts Sunshine on disconnect |
| `sunshine-display-boot.service` | desk mode at session start (authoritative boot state) |
| `sunshine-display-guard.timer` | every 30 s, enables an output if *none* are enabled |

## Matching the client's resolution and refresh rate

Sunshine has this **built in on Windows** via the Display Device Configuration
API. There's no Linux equivalent, but Sunshine still sets
`SUNSHINE_CLIENT_WIDTH`, `SUNSHINE_CLIENT_HEIGHT` and `SUNSHINE_CLIENT_FPS` as
real environment variables around `global_prep_cmd` on every platform — so
`do` reads them and looks for a same-resolution mode on `STREAM_CONNECTOR`
with the closest refresh rate, before falling back to `STREAM_MODE`.

This only helps if the dummy plug's EDID actually advertises more than one
mode — check with `sudo modetest -M <driver> -c` (not `edid-decode`, which
shows what the EDID *advertises*, not what the kernel actually turned into a
selectable mode). Many dummy plugs are cheap enough to expose a decent EDID
with several CTA/DMT timings baked in, which the kernel then exposes as real
modes with no dummy-plug-specific config needed.

Fallback to `STREAM_MODE` happens whenever the match isn't clean: the script
is run by hand (no Sunshine environment), or the client asked for a
resolution the connector has no mode for at all. A refresh-rate mismatch at a
resolution that *does* exist never falls back — it just picks the closest
available rate, since a slightly-off refresh rate beats forcing a different
resolution the client didn't ask for.

## Four things that will bite you

Each of these cost real debugging time. They're the reason this repo exists.

### 1. `PERSISTENT` display applies raise a dialog that silently reverts them

`ApplyMonitorsConfig` takes a method: `VERIFY=0`, `TEMPORARY=1`, `PERSISTENT=2`.

**Use `TEMPORARY`.** `PERSISTENT` is what GNOME Settings' Apply button uses — it writes `~/.config/monitors.xml` *and* makes gnome-shell put up **"Keep these display settings?"** with a ~20 s revert timer. Nobody is at the keyboard when this runs, so the dialog times out and **undoes your change**.

There is no `ConfirmConfiguration` method on modern mutter (checked on GNOME 50) — the confirm UI lives inside gnome-shell, so nothing can dismiss it programmatically. Avoiding `PERSISTENT` is the only fix.

### 2. A stale `monitors.xml` silently overrides you at boot

If you ever applied with `PERSISTENT` while testing, mutter wrote `~/.config/monitors.xml` — and will faithfully restore that layout on **every** boot. If your monitor is dark after a reboot, check this file first.

Related: mutter matches modes in that file on refresh rate within a **tight tolerance**. A hand-written `<rate>143.998</rate>` against a real `144.0001678466797` makes it discard the entire config and enable everything instead. This is why `sunshine-display-boot.service`, not the XML, is the source of truth here.

### 3. Re-enabling a disabled output picks the *preferred* mode, not the good one

A disabled output reports no `is-current` mode, so on re-enable you fall back to `is-preferred` — and many dummy plugs prefer **1920x1080@60** even when they advertise 120. Set `STREAM_MODE` explicitly.

Match the exact mode id: alongside `1920x1080@120.000` you'll often find `@119.930`, `@119.880` and `@119.877`.

### 4. 🛑 The systemd ordering-cycle trap

**Do not put `After=<sunshine unit>` on a unit that is also `WantedBy=graphical-session.target`.** Sunshine is itself ordered against that target, so it forms a cycle — and systemd resolves it by **silently deleting your unit's start job**:

```
Found ordering cycle: sunshine-display-watch.service/start after
  app-dev.lizardbyte.app.Sunshine.service/start after graphical-session.target/start
  - after sunshine-display-watch.service
Job sunshine-display-watch.service/start deleted to break ordering cycle
```

The watcher then works perfectly when you start it by hand and **never runs after a boot** — i.e. it's dead on exactly the unattended path it exists for. The ordering isn't needed anyway: `journalctl -f` follows a *unit*, running or not.

Check for it after any unit change:

```bash
journalctl --user -b | grep -i "ordering cycle"
```

## Capture backend

Set `capture = kms` in `sunshine.conf`. The default `automatic` means "first backend that works", and when KMS init fails it **silently falls back to `portalgrab`** — which behaves differently around session locking and makes failures much harder to diagnose. Pinning it makes a capture fault fail loudly.

`output_name` is worth understanding: it is **not** a pin to a connector, it's an index into the currently *enabled* outputs, re-enumerated per session. Because this tool guarantees exactly one enabled output, `output_name = 0` is correct by construction in both modes.

## Screen locking

Don't. A locked GNOME session is fine for an **already-running** Sunshine — capture (KMS) and input (uinput) both bypass the lock, and you can genuinely stream the lock screen and type your password to unlock. But Sunshine **starting** while locked gets `0x0` from the Wayland output query, fails capture init, and fails *every* encoder — while still listening on all ports, so it looks healthy:

```
Warning: Mismatch on expected Resolution compared to actual resolution: 0x0 vs 2560x1440
Error: Unable to initialize capture method
Info: Encoder [nvenc] failed / [vulkan] failed / [vaapi] failed / [software] failed
Info: Starting main loop
```

Since `loginctl unlock-session` cannot clear a GNOME lock, recovering means typing the password at the machine. If you want to try anyway, Sunshine must start and finish probing *before* anything locks — and note `sunshine-display-watch` restarts Sunshine on every disconnect, which would hit the same failure.

## Scope and testing

Honest about what's been verified: this has been tested on **exactly one machine** — CachyOS (Arch), GNOME Shell 50 on Wayland, AMD RX 9060 XT on `amdgpu`, one DisplayPort monitor plus one HDMI dummy plug, Sunshine 2026.516.143833.

It deliberately handles **two** named outputs, because that's what's been tested. It is not a general N-monitor layout manager. The findings above should generalise; the code makes no promises beyond the setup above.

Issues and PRs welcome, especially reports from other GPUs and GNOME versions.

## Licence

MIT — see [LICENSE](LICENSE).
