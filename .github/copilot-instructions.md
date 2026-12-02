# emacs-codeql

> Keep the guesswork out of CodeQL development. See how your query works right in front of you.

This motto is the direction of the package (see "Direction" in `README.md`). Weigh every feature, port, fix and review against it:

- **It removes a guess.** It answers a question the user would otherwise guess at, such as what the query compiles to, where the time goes, why something is a result, what CodeQL sees in the code, what an edit changed, or why a command did nothing.
- **It answers where the user already is:** in Emacs, next to the query or the source, in step with point. Avoid sending the user to a log file, a terminal or another tool.
- **Silence is a bug.** A command that can't act says why and what to do, such as which of the query server or the database is missing. Show state instead of hiding it, and compare it with what came before (the "was" of a run, the changed blocks of a compile).
- **Prefer making existing information visible over adding new modes.**

Workflow:

- Put each feature on its own branch.
- Add ERT tests in `test/` that fail without the change.
- Update `README.md` when behavior changes.
- `.github/skills/emacs-codeql-fixpoint/check.sh` byte-compiles the package and runs every test file. Byte-compile warnings must stay at the baseline.
