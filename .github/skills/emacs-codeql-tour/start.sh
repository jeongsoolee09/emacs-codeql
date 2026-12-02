#!/bin/bash
# (Re)start the tour Emacs with the user's config plus the tour overlay, fresh state.
TOUR=${TOUR:-/tmp/tour}
# EMACS_APP: an Emacs.app or an Emacs binary; else the first GUI Emacs found
emacs_bin() {
  if [ -n "$EMACS_APP" ]; then
    case "$EMACS_APP" in *.app|*.app/) echo "${EMACS_APP%/}/Contents/MacOS/Emacs" ;; *) echo "$EMACS_APP" ;; esac; return
  fi
  for a in /usr/local/Cellar/emacs-mac*/*/Emacs.app /opt/homebrew/Cellar/emacs-mac*/*/Emacs.app \
           /usr/local/opt/emacs-plus*/Emacs.app /opt/homebrew/opt/emacs-plus*/Emacs.app /Applications/Emacs.app; do
    [ -x "$a/Contents/MacOS/Emacs" ] && { echo "$a/Contents/MacOS/Emacs"; return; }
  done
  command -v emacs
}
EMACS_BIN=$(emacs_bin)
if emacsclient -s ecql-tour --eval t >/dev/null 2>&1; then
  timeout 10 emacsclient -s ecql-tour --eval '(kill-emacs)' >/dev/null 2>&1; sleep 3
fi
rm -rf "$TOUR/state" && mkdir -p "$TOUR/state"
cp "$TOUR"/pristine/*.ql "$TOUR"/pack/
cd "$TOUR"
"$EMACS_BIN" -l "$TOUR/overlay.el" >"$TOUR/emacs.log" 2>&1 &
echo $! > "$TOUR/emacs.pid"
for i in $(seq 1 90); do
  sleep 1
  if emacsclient -s ecql-tour --eval '(featurep (quote tour))' 2>/dev/null | grep -q t; then
    echo "up after ${i}s, pid $(cat "$TOUR/emacs.pid")"
    # the show types evil (normal state) keys, like j, w and gg
    [ "$(emacsclient -s ecql-tour --eval '(and (bound-and-true-p evil-mode) t)')" = t ] ||
      echo "WARNING: evil-mode is off in the tour Emacs; the acts typing evil keys will go astray"
    exit 0
  fi
done
echo "not up: see $TOUR/emacs.log, or run (with-output-to-string (backtrace)) through emacsclient"; exit 1
