#!/bin/sh
# save.sh: copy harness changes made in /tmp/cfg-pg back into this skill.
set -e
H=$(cd "$(dirname "$0")" && pwd)/harness
P=/tmp/cfg-pg
cp $P/demo/*.sh $P/demo/*.el $H/demo/
cp $P/pack/*.ql $P/pack/XRay.ql.orig $P/pack/qlpack.yml $H/pack/
cp $P/pack/XRay.ql.orig $H/pack/XRay.ql
cp $P/src/*.js $H/src/
cp $P/overlay.el $P/start.sh $P/README.org $H/
echo "saved into $H"
