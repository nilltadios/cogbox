#!/usr/bin/env bash
# Run a window test without covering what the person is doing: a temporary
# KWin script (loaded only while COMMAND runs, nothing saved to KWin's
# settings) keeps every new Cogbox window on the current desktop
# behind all other windows (KWin "keep below") and gives focus back to the
# person's window. The window keeps drawing there, so `ui capture` renders are
# real (verified 2026-11-17). Windows on a desktop that is not shown stop
# drawing, so tests never use another virtual desktop.
#
# Usage: verification/keep-behind.sh COMMAND [ARGS...]     Exit status: COMMAND's.
# KWin is on the person's session bus; inside verification/private-bus.sh this
# uses the bus private-bus.sh recorded in GEARLEVER_DESKTOP_BUS. COMMAND keeps
# the private bus.
set -euo pipefail
inner_bus=${DBUS_SESSION_BUS_ADDRESS:-}
[[ $# -gt 0 ]] || { echo "usage: $0 COMMAND [ARGS...]" >&2; exit 2; }
prefix=dev.nilltadios.cogbox
export DBUS_SESSION_BUS_ADDRESS=${GEARLEVER_DESKTOP_BUS:-${DBUS_SESSION_BUS_ADDRESS:-}}
qdbus=$(command -v qdbus-qt6 || command -v qdbus || true)
if [[ -z $qdbus ]] || ! "$qdbus" org.kde.KWin /Scripting >/dev/null 2>&1; then
  # On KDE Plasma, never silently bypass KWin keep-behind if scripting is broken.
  if [[ :${XDG_CURRENT_DESKTOP:-}: == *KDE* ]]; then
    echo "keep-behind.sh: KWin scripting is not reachable on this KDE session bus" >&2
    exit 2
  fi
  echo "keep-behind.sh: KWin is not present on ${XDG_CURRENT_DESKTOP:-this desktop}; running window test directly" >&2
  exec env DBUS_SESSION_BUS_ADDRESS="$inner_bus" GEARLEVER_KEPT_BEHIND=1 "$@"
fi

script_name="gearlever-test-behind-$$"
script_file=$(mktemp --suffix=.js)
cat >"$script_file" <<JS
const PREFIX = ${prefix@Q};
const ours = (w) => w && String(w.resourceClass).toLowerCase().startsWith(PREFIX);
let lastOther = ours(workspace.activeWindow) ? null : workspace.activeWindow;
const giveBack = () => {
    if (lastOther && workspace.activeWindow !== lastOther) workspace.activeWindow = lastOther;
};
workspace.windowAdded.connect((w) => {
    if (!ours(w)) return;
    w.keepBelow = true;
    workspace.lowerWindow(w);
    giveBack();
});
workspace.windowActivated.connect((w) => {
    if (!w) return;
    if (!ours(w)) { lastOther = w; return; }
    // A test window asked for focus: keep it behind, focus back to the person's window.
    workspace.lowerWindow(w);
    giveBack();
});
JS
cleanup() {
  "$qdbus" org.kde.KWin /Scripting org.kde.kwin.Scripting.unloadScript "$script_name" >/dev/null 2>&1 || true
  rm -f "$script_file"
}
trap cleanup EXIT
"$qdbus" org.kde.KWin /Scripting org.kde.kwin.Scripting.loadScript "$script_file" "$script_name" >/dev/null
"$qdbus" org.kde.KWin /Scripting org.kde.kwin.Scripting.start >/dev/null
echo "keep-behind.sh: Cogbox test windows stay behind all other windows" >&2
set +e
DBUS_SESSION_BUS_ADDRESS=$inner_bus GEARLEVER_KEPT_BEHIND=1 "$@"
rc=$?
set -e
exit $rc
