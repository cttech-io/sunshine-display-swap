# sunshine-display-swap

Swap your monitor layout automatically around a [Sunshine](https://github.com/LizardByte/Sunshine) / Moonlight stream, on **GNOME Wayland**.

- **Streaming:** dummy plug only — the real monitor is disabled
- **At the desk:** real monitor only — the dummy plug is disabled

Exactly one output is ever enabled. Disabling the idle one is the point: an enabled-but-unused output still attracts windows, notifications and new-window placement, which makes a headless dummy plug annoying to live with on a machine you also sit at.

Sunshine does this itself **on Windows**, via its Display Device Configuration API. On Linux there is no equivalent. This is a small stopgap.

## Requirements

- GNOME on **Wayland** — uses mutter's `org.gnome.Mutter.DisplayConfig` D-Bus API
- `python-gobject` (`gi`)
- Sunshine running as a **systemd user service**
- `capture = kms` in `sunshine.conf` — see [Capture backend](#capture-backend)

`xrandr` and `wlr-randr` are dead ends: `xrandr` only sees XWayland, and mutter implements neither the wlroots output-management protocol nor `kscreen-doctor`'s. D-Bus is the only route.

## Install

```bash
git clone https://github.com/cttech-io/sunshine-display-swap
cd sunshine-display-swap
./install.sh
```

**1.** Set your two connectors in `~/.config/sunshine-display/config`. List them with `sunshine-display show`.

> ⚠️ Use mutter's connector names, not the DRM sysfs ones. A dummy plug is `HDMI-A-1` in `/sys/class/drm` but **`HDMI-1`** over D-Bus.

**2.** Add to `~/.config/sunshine/sunshine.conf`:

```
capture = kms
global_prep_cmd = [{"do":"/home/YOU/.local/bin/sunshine-display do","undo":"/home/YOU/.local/bin/sunshine-display undo"}]
```

**3.** Enable the units:

```bash
systemctl --user enable --now sunshine-display-watch.service
systemctl --user enable --now sunshine-display-guard.timer
systemctl --user enable sunshine-display-boot.service
```

## What's installed

| | |
|---|---|
| `sunshine-display` | `do` / `undo` / `show` / `ensure` |
| `sunshine-display-watch.service` | handles Moonlight disconnects |
| `sunshine-display-boot.service` | desk mode at session start (authoritative boot state) |
| `sunshine-display-guard.timer` | every 30 s, enables an output if *none* are enabled |

## Why this isn't just two `global_prep_cmd` lines

That was the first attempt, and it fails in **both** directions, because **a Moonlight *disconnect* is not an app *quit*.** Sunshine keeps the session alive so you can resume:

- **`undo` never runs on disconnect.** It only fires when the app is genuinely terminated — Moonlight's "Quit", the web UI's Stop, or a Sunshine restart. A network drop leaves your monitor off indefinitely. ([LizardByte/Sunshine#3481](https://github.com/LizardByte/Sunshine/issues/3481))
- **`do` never runs on reconnect.** Reconnecting *resumes* the live session rather than relaunching the app, so the stream comes back on the wrong output.

So `sunshine-display-watch` follows Sunshine's journal and restores desk mode on `CLIENT DISCONNECTED`. Reacting to `CLIENT CONNECTED` instead cannot work — Sunshine binds capture to a connector *before* it logs the event, so the right output has to already be enabled.

### When it restarts Sunshine

Restarting clears the stale session, so the next connect is a *fresh* one and `do` runs before capture binds. But it is destructive: Sunshine launches the streamed app as its own child, so Steam and the game live in the **service's cgroup**, and `systemctl restart` tears them down. Restarting on every disconnect kills the running game whenever the network hiccups.

So it restarts only when both hold:

1. **`undo` actually changed the layout.** If the desk monitor is off or unplugged, `undo` is a no-op and there's no swap to re-arm.
2. **Nothing is running under Sunshine.** Anything in the cgroup besides sunshine itself means a live app session — leaving it alone lets a reconnect resume the game.

When it skips, the next connect resumes the old session and stays on whatever output is enabled. That beats killing the game. When it does restart, expect ~10 s of downtime; a reconnect inside that window needs a retry. Pairing survives (it lives in `sunshine_state.json`).

## Matching the client's resolution

Sunshine sets `SUNSHINE_CLIENT_WIDTH`, `SUNSHINE_CLIENT_HEIGHT` and `SUNSHINE_CLIENT_FPS` around `global_prep_cmd` on **every** platform, not just Windows. So `do` looks for a same-resolution mode on `STREAM_CONNECTOR` with the closest refresh rate, and falls back to `STREAM_MODE` otherwise.

This only helps if the dummy plug's EDID gives the kernel more than one mode — check with `sudo modetest -M <driver> -c`, not `edid-decode` (which shows what the EDID *advertises*, not what became a selectable mode). Many cheap dummy plugs do expose several usable CTA/DMT timings.

It falls back to `STREAM_MODE` when the match isn't clean: run by hand with no Sunshine environment, or the client asked for a resolution the connector has no mode for. A refresh-rate mismatch at a resolution that *does* exist never falls back — it picks the closest rate, since a slightly-off refresh beats forcing the wrong resolution.

## Four things that will bite you

Each of these cost real debugging time. They're the reason this repo exists.

### 1. `PERSISTENT` applies raise a dialog that silently reverts them

`ApplyMonitorsConfig` takes a method: `VERIFY=0`, `TEMPORARY=1`, `PERSISTENT=2`. **Use `TEMPORARY`.**

`PERSISTENT` is what GNOME Settings' Apply button uses: it writes `~/.config/monitors.xml` *and* makes gnome-shell put up **"Keep these display settings?"** with a ~20 s revert timer. Nobody is at the keyboard when this runs, so it times out and **undoes your change**. Modern mutter has no `ConfirmConfiguration` method (checked on GNOME 50) — the confirm UI lives in gnome-shell, so nothing can dismiss it programmatically.

### 2. A stale `monitors.xml` silently overrides you at boot

If you ever applied with `PERSISTENT` while testing, mutter will faithfully restore that layout on **every** boot. Dark monitor after a reboot? Check this file first.

Related: mutter matches modes in that file on refresh rate within a **tight tolerance**. A hand-written `<rate>143.998</rate>` against a real `144.0001678466797` makes it discard the whole config and enable everything instead. Hence `sunshine-display-boot.service`, not the XML, as the source of truth.

### 3. Re-enabling a disabled output picks the *preferred* mode

A disabled output reports no `is-current` mode, so on re-enable it falls back to `is-preferred` — and many dummy plugs prefer **1920x1080@60** even when they advertise 120. Set `STREAM_MODE`.

`STREAM_MODE` is matched exactly first, then as a prefix, so `1920x1080@120` is enough to pick `1920x1080@120.000`. Just make it specific enough to be unambiguous: alongside that mode you'll often find `@119.930`, `@119.880` and `@119.877`, and a bare `1920x1080` could land on any of them.

### 4. 🛑 The systemd ordering-cycle trap

**Do not put `After=<sunshine unit>` on a unit that is also `WantedBy=graphical-session.target`.** Sunshine is itself ordered against that target, so it forms a cycle — and systemd resolves it by **silently deleting your unit's start job**:

```
Found ordering cycle: sunshine-display-watch.service/start after
  app-dev.lizardbyte.app.Sunshine.service/start after graphical-session.target/start
  - after sunshine-display-watch.service
Job sunshine-display-watch.service/start deleted to break ordering cycle
```

The watcher then works perfectly by hand and **never runs after a boot** — dead on exactly the unattended path it exists for. The ordering isn't needed anyway: `journalctl -f` follows a *unit*, running or not. Check after any unit change:

```bash
journalctl --user -b | grep -i "ordering cycle"
```

## Capture backend

Set `capture = kms`. The default `automatic` means "first backend that works", and when KMS init fails it **silently falls back to `portalgrab`** — which behaves differently around session locking and is much harder to diagnose. Pinning it makes a capture fault fail loudly.

`output_name` is **not** a pin to a connector: it's an index into the currently *enabled* outputs, re-enumerated per session. Since this tool guarantees exactly one enabled output, `output_name = 0` is correct by construction in both modes.

## Screen locking

Don't. A locked session is fine for an **already-running** Sunshine — KMS capture and uinput input both bypass the lock, so you can stream the lock screen and type your password to unlock. But Sunshine **starting** while locked gets `0x0` from the Wayland output query and fails capture init and *every* encoder, while still listening on all ports — so it looks healthy:

```
Warning: Mismatch on expected Resolution compared to actual resolution: 0x0 vs 2560x1440
Error: Unable to initialize capture method
Info: Encoder [nvenc] failed / [vulkan] failed / [vaapi] failed / [software] failed
Info: Starting main loop
```

`loginctl unlock-session` cannot clear a GNOME lock, so recovering means typing the password at the machine. Note that `sunshine-display-watch` may restart Sunshine on disconnect, which would hit the same failure.

## Scope and testing

Tested on **exactly one machine**: CachyOS (Arch), GNOME Shell 50 on Wayland, AMD RX 9060 XT on `amdgpu`, one DisplayPort monitor plus one HDMI dummy plug, Sunshine 2026.516.143833.

It deliberately handles **two** named outputs, because that's what's been tested — it is not a general N-monitor layout manager. The findings above should generalise; the code makes no promises beyond that setup.

Issues and PRs welcome, especially reports from other GPUs and GNOME versions.

## Licence

MIT — see [LICENSE](LICENSE).
