#!/bin/sh
# Install sunshine-display-swap into the current user's ~/.local and systemd user units.
set -eu

BIN="$HOME/.local/bin"
UNITS="$HOME/.config/systemd/user"
CONF="$HOME/.config/sunshine-display"
SRC="$(cd "$(dirname "$0")" && pwd)"

mkdir -p "$BIN" "$UNITS" "$CONF"

install -m 755 "$SRC/sunshine-display"       "$BIN/sunshine-display"
install -m 755 "$SRC/sunshine-display-watch" "$BIN/sunshine-display-watch"
install -m 644 "$SRC"/systemd/*.service "$SRC"/systemd/*.timer "$UNITS/"

SUNSHINE_DROPIN="$UNITS/app-dev.lizardbyte.app.Sunshine.service.d"
mkdir -p "$SUNSHINE_DROPIN"
install -m 644 "$SRC/systemd/app-dev.lizardbyte.app.Sunshine.service.d/port-wait.conf" "$SUNSHINE_DROPIN/"

if [ -f "$CONF/config" ]; then
    echo "keeping existing $CONF/config"
else
    install -m 644 "$SRC/config.example" "$CONF/config"
    echo "wrote $CONF/config -- EDIT IT before enabling the units"
fi

systemctl --user daemon-reload

cat <<'MSG'

Installed. Next:

  1. Edit ~/.config/sunshine-display/config  (list connectors with: sunshine-display show)
  2. Add to ~/.config/sunshine/sunshine.conf:
       capture = kms
       global_prep_cmd = [{"do":"<HOME>/.local/bin/sunshine-display do","undo":"<HOME>/.local/bin/sunshine-display undo"}]
  3. Enable:
       systemctl --user enable --now sunshine-display-watch.service
       systemctl --user enable --now sunshine-display-guard.timer
       systemctl --user enable sunshine-display-boot.service
  4. Sanity check after your next reboot:
       journalctl --user -b | grep -i "ordering cycle"

MSG
