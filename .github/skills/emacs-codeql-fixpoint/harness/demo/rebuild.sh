#!/bin/sh
# Rebuild /tmp/live-build from the fork working tree ($FORK) and start a fresh playground Emacs.
# The old Emacs must already be gone (kill-emacs via emacsclient).
set -e
SRC=${FORK:-$(cat /tmp/cfg-pg/fork)}
cd /tmp/live-build
rm -f *.el *.elc
cp $SRC/*.el .
rm -rf queries && cp -r $SRC/queries .
rm -f *.orig
emacs -Q --batch -L . $(cat /tmp/orgql-lp) -f batch-byte-compile emacs-codeql.el ob-codeql.el 2>&1 | grep -c Warning || true
rm -rf /tmp/cfg-pg/state && mkdir -p /tmp/cfg-pg/state
sh /tmp/cfg-pg/start.sh
for i in $(seq 1 60); do
  sleep 1
  if timeout 5 emacsclient -s ecql-cfg --eval 't' >/dev/null 2>&1; then
    echo "up after ${i}s, pid $(cat /tmp/cfg-pg/emacs.pid)"
    # the scripts type evil (normal state) keys, like j, ]h and gd
    [ "$(timeout 5 emacsclient -s ecql-cfg --eval '(and (bound-and-true-p evil-mode) t)')" = t ] ||
      echo "WARNING: evil-mode is off in the playground; the steps typing evil keys will fail"
    exit 0
  fi
done
echo "server did not come up"; exit 1
