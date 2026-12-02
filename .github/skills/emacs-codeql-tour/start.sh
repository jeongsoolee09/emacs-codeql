#!/bin/bash
# (Re)start the tour Emacs with the user's config plus the tour overlay, fresh state.
TOUR=${TOUR:-/tmp/tour}
. "$TOUR/lib.sh" || exit 1
EMACS_BIN=$(cat "$TOUR/emacs-bin")   # recorded by setup.sh (EMACS_APP)
if emacsclient -s ecql-tour --eval t >/dev/null 2>&1; then
  timeout 10 emacsclient -s ecql-tour --eval '(kill-emacs)' >/dev/null 2>&1; sleep 3
fi
rm -rf "$TOUR/state" && mkdir -p "$TOUR/state"
cp "$TOUR"/pristine/*.ql "$TOUR"/pack/
cd "$TOUR" || exit 1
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
