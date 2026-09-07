# Five things that will bite you

Implementation notes for anyone hacking on this, porting it to another
compositor, or debugging a layout that won't stick. Each of these cost real
debugging time, and they're the reason this repo exists.

## 1. `PERSISTENT` applies raise a dialog that silently reverts them

`ApplyMonitorsConfig` takes a method: `VERIFY=0`, `TEMPORARY=1`, `PERSISTENT=2`. **Use `TEMPORARY`.**

`PERSISTENT` is what GNOME Settings' Apply button uses: it writes `~/.config/monitors.xml` *and* makes gnome-shell put up **"Keep these display settings?"** with a ~20 s revert timer. Nobody is at the keyboard when this runs, so it times out and **undoes your change**. Modern mutter has no `ConfirmConfiguration` method (checked on GNOME 50) — the confirm UI lives in gnome-shell, so nothing can dismiss it programmatically.

## 2. A stale `monitors.xml` silently overrides you at boot

If you ever applied with `PERSISTENT` while testing, mutter will faithfully restore that layout on **every** boot. Dark monitor after a reboot? Check this file first.

Related: mutter matches modes in that file on refresh rate within a **tight tolerance**. A hand-written `<rate>143.998</rate>` against a real `144.0001678466797` makes it discard the whole config and enable everything instead. Hence `sunshine-display-boot.service`, not the XML, as the source of truth.

## 3. Re-enabling a disabled output picks the *preferred* mode

A disabled output reports no `is-current` mode, so on re-enable it falls back to `is-preferred` — and many dummy plugs prefer **1920x1080@60** even when they advertise 120. Set `STREAM_MODE`.

`STREAM_MODE` is matched exactly first, then as a prefix, so `1920x1080@120` is enough to pick `1920x1080@120.000`. Just make it specific enough to be unambiguous: alongside that mode you'll often find `@119.930`, `@119.880` and `@119.877`, and a bare `1920x1080` could land on any of them.

## 4. 🛑 The systemd ordering-cycle trap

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

## 5. `do`/`undo` can skip re-matching the mode on an already-enabled connector

The no-op check in `switch()` used to be just "is the target connector already the only one enabled" — right when nothing has changed, but wrong if that connector got left on a *stale mode* from a previous client. If `undo` couldn't reach the desktop connector (its link was down, say) it falls back to keeping the streaming connector enabled rather than blanking the session — correctly. But the next `do` for a *different* client then saw that connector already enabled and returned early, before ever reaching the resolution/refresh match against `SUNSHINE_CLIENT_WIDTH`/`HEIGHT`/`FPS` — so the new client inherited whatever mode the previous one left behind instead of its own.

Fixed by having `get_state()` also return each connector's actually-active mode, so the no-op check compares mode as well as which connector is enabled — a mismatch there now re-applies even when the connector itself didn't need to change.
