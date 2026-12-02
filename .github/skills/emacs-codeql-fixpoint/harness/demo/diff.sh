#!/bin/sh
# diff.sh A B [script]: what changed between the logs of rounds A and B, without volatile noise
# (timestamps, pids, temp names, timings, hashes).
norm() {
  LC_ALL=C sed -E -e 's/<?[0-9]+(\.[0-9]+)?[kM]? ?(ms|s)([^A-Za-z0-9]|$)/<T>\3/g' -e 's/pid [0-9]+/pid <P>/g' \
         -e 's/[0-9]{1,2}:[0-9]{2}:[0-9]{2}/<CLOCK>/g' -e 's/(Mon|Tue|Wed|Thu|Fri|Sat|Sun) [A-Z][a-z]{2} +[0-9]+/<DAY>/g' \
         -e 's/bqrs[A-Za-z0-9]+/bqrs<X>/g' -e 's/#[0-9a-f]{8}/#<H>/g' \
         -e 's/[0-9]{4}-[0-9]{2}-[0-9]{2}[T ][0-9:.]+Z?/<DATE>/g' \
         -e 's/up after [0-9]+s/up after <N>s/' -e '/Unknown message/d' \
         -e 's/^--- errors: \("\[ql\/progressUpdated\][^)]*\)$/--- errors: nil/' "$1"
}
for f in /tmp/fp/$2/${3:-*}.log; do
  s=$(basename $f); [ -f /tmp/fp/$1/$s ] || continue
  norm /tmp/fp/$1/$s > /tmp/fp/.a; norm $f > /tmp/fp/.b
  if ! cmp -s /tmp/fp/.a /tmp/fp/.b; then echo "## $s"; diff /tmp/fp/.a /tmp/fp/.b | head -${LINES_MAX:-40}; fi
done
