#!/bin/sh
# Start the CFG playground: your full ~/.emacs.d config plus overlay.el.
cd /tmp/cfg-pg
EMACS=$(cat /tmp/cfg-pg/emacs-bin)
nohup "$EMACS" -l /tmp/cfg-pg/overlay.el >/tmp/cfg-pg/emacs.log 2>&1 &
echo $! > /tmp/cfg-pg/emacs.pid
