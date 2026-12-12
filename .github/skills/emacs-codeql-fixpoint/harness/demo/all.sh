#!/bin/sh
# all.sh N: every demo script, each in a fresh playground Emacs; logs in /tmp/fp/N/, then the scan.
cd /tmp/cfg-pg/demo || exit 1
PATH=/tmp/cfg-pg/bin:$PATH
D=/tmp/fp/$1; mkdir -p $D
for s in ${SCRIPTS:-round xray xcost xprof tsort explore feats}; do
  cp /tmp/cfg-pg/pack/XRay.ql.orig /tmp/cfg-pg/pack/XRay.ql
  ./$s.sh > $D/$s.log 2>&1; echo "$s done: $?"
done
timeout 20 emacsclient -s ecql-cfg --eval '(kill-emacs)' >/dev/null 2>&1
cp /tmp/cfg-pg/pack/XRay.ql.orig /tmp/cfg-pg/pack/XRay.ql
echo "== scan"; ./scan.sh $1
