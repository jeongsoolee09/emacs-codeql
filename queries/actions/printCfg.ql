/**
 * @name Print CFG
 * @description Produces a representation of the control flow graph of the
 *              innermost workflow, job or action at the selected position of a file.
 * @id actions/print-cfg
 * @kind graph
 * @tags ide-contextual-queries/print-cfg
 */

import actions
import codeql.actions.ideContextual.IDEContextual
import codeql.files.FileSystem
private import codeql.actions.Cfg as Cfg

external string selectedSourceFile();

external int selectedSourceLine();

external int selectedSourceColumn();

/**
 * Holds if `scope` spans column `startColumn` of line `startLine` to column
 * `endColumn` of line `endLine` in `file`.
 */
private predicate scopeSpan(
  Cfg::CfgScope scope, File file, int startLine, int startColumn, int endLine, int endColumn
) {
  file = scope.getLocation().getFile() and
  scope.getLocation().hasLocationInfo(_, startLine, startColumn, endLine, endColumn)
}

/** Holds if `scope`, starting at the given position, spans the selected position. */
private predicate spansSelectedPosition(Cfg::CfgScope scope, int startLine, int startColumn) {
  exists(int endLine, int endColumn, int line, int column |
    scopeSpan(scope, getFileBySourceArchiveName(selectedSourceFile()), startLine, startColumn,
      endLine, endColumn) and
    line = selectedSourceLine() and
    column = selectedSourceColumn()
  |
    (startLine < line or startLine = line and startColumn <= column) and
    (line < endLine or line = endLine and column <= endColumn)
  )
}

/** Gets the innermost workflow, job or action at the selected position. */
private Cfg::CfgScope selectedScope() {
  result =
    max(Cfg::CfgScope scope, int startLine, int startColumn |
      spansSelectedPosition(scope, startLine, startColumn)
    |
      scope order by startLine, startColumn
    )
}

query predicate nodes(Cfg::Node node, string key, string value) {
  node.getEnclosingCallable() = selectedScope() and
  key = "semmle.label" and
  value = node.toString()
}

/** Holds if `pred` flows to `succ`, on the branch `kind`, or "" unconditionally. */
private predicate step(Cfg::Node pred, Cfg::Node succ, string kind) {
  exists(Cfg::SuccessorType t | succ = pred.getASuccessor(t) |
    if t instanceof Cfg::DirectSuccessor then kind = "" else kind = t.toString()
  )
}

query predicate edges(Cfg::Node pred, Cfg::Node succ, string key, string value) {
  nodes(pred, _, _) and
  step(pred, succ, value) and
  key = "semmle.label"
}
