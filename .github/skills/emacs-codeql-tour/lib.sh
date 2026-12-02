# helpers for the tour scripts; source it from $TOUR
TOUR=${TOUR:-/tmp/tour}
E() { timeout ${2:-30} emacsclient -s ecql-tour --eval "$1"; }
q() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'; }
cap() { # act title lines...
  local act="$1" title="$2"; shift 2; local args=""
  for l in "$@"; do args="$args \"$(q "$l")\""; done
  E "(tour-caption \"$(q "$act")\" \"$(q "$title")\"$args)" >/dev/null; }
say() { local args=""; for l in "$@"; do args="$args \"$(q "$l")\""; done; E "(tour-say$args)" >/dev/null; }
waitkeys() { for i in $(seq 1 ${1:-120}); do [ "$(E '(if (tour-busy-p) 1 0)' 5)" = "0" ] && return 0; sleep 0.5; done; echo "keys stuck"; }
keys() { # keys label [gap]
  E "(tour-keys \"$(q "$1")\" ${2:+\"$(q "$2")\"} ${3:-})" >/dev/null; waitkeys; }
typ() { E "(tour-type \"$(q "$1")\" ${2:+\"$(q "$2")\"})" >/dev/null; waitkeys; }
waitfor() { # form [secs]
  for i in $(seq 1 $(( ${2:-60} * 2 ))); do r=$(E "(if (ignore-errors $1) 1 0)" 5); [ "$r" = "1" ] && return 0; sleep 0.5; done; echo "timeout: $1"; return 1; }
shot() { screencapture -x $TOUR/${1:-shot}.png && sips -Z 1400 $TOUR/${1:-shot}.png >/dev/null; }
front() { osascript -e 'tell application "System Events" to set frontmost of (first process whose unix id is '$(cat $TOUR/emacs.pid)') to true'; }
