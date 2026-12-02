#!/bin/sh
# e.sh FORM [timeout]: evaluate FORM in the playground, print the result
PATH=/tmp/cfg-pg/bin:$PATH
timeout ${2:-60} emacsclient -s ecql-cfg --eval "$1" 2>&1
