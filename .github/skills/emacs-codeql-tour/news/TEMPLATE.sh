# shellcheck shell=bash
# A news file: what's new in a batch of changes, played by news.sh.  It is sourced, so it
# only defines variables and functions; the helpers of lib.sh are at hand.
#
# Each part answers a question a query writer would otherwise guess at, and shows the
# answer appearing beside the query or the source: say what used to happen, do it, and
# let `echoed` show what the echo area says now.

NEWS_TITLE="TITLE"
# the commits shown, for news.sh -l
NEWS_COVERS="@COVERS@"
NEWS_INTRO=("What this batch of changes is about, in a line or two.")
NEWS_FIN=("The changes, in short." \
          "Keep the guesswork out of CodeQL development.")
NEWS_PARTS=(first)                     # part_NAME functions, in order
NEWS_FRESH=                            # 1: playing from part 1 restarts the tour Emacs

# @COMMITS@

news_setup() { # before the parts, also when replaying one: settings and pristine queries
  pristine Functions.ql
  # unsaved edits stay unsaved (the settings come back at the end, see `restore`)
  mode_off auto-save-visited-mode
}

part_first() {
  part "Title of the part" "What used to happen, and what we'll do."
  ready Functions.ql                   # visited, with a query server and a database
  pause 4
  say "Narration of the next step."
  keys "C-c C-q x" "C-c C-q x  x-ray"
  waitfor '(tour-xray-compiled-p)' 120
  echoed "^A message regexp" "What the echo area says now, and why it helps."
  pause 7
}
