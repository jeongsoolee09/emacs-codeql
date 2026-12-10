/**
 * @name Print CFG
 * @description Produces a representation of the control flow graph of the
 *              innermost function at the selected position of a file.
 * @id cpp/print-cfg
 * @kind graph
 * @tags ide-contextual-queries/print-cfg
 */

import cpp
import IDEContextual

external string selectedSourceFile();

external int selectedSourceLine();

external int selectedSourceColumn();

/**
 * Holds if `scope` spans column `startColumn` of line `startLine` to column
 * `endColumn` of line `endLine` in `file`.
 */
private predicate scopeSpan(
  Function scope, File file, int startLine, int startColumn, int endLine, int endColumn
) {
  file = scope.getFile() and
  scope.getLocation().getStartLine() = startLine and
  scope.getLocation().getStartColumn() = startColumn and
  scope.getBlock().getLocation().getEndLine() = endLine and
  scope.getBlock().getLocation().getEndColumn() = endColumn
}

/** Holds if `scope`, starting at the given position, spans the selected position. */
private predicate spansSelectedPosition(Function scope, int startLine, int startColumn) {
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

/** Gets the innermost function at the selected position. */
private Function selectedScope() {
  result =
    max(Function scope, int startLine, int startColumn |
      spansSelectedPosition(scope, startLine, startColumn)
    |
      scope order by startLine, startColumn
    )
}

query predicate nodes(ControlFlowNode node, string key, string value) {
  node.getControlFlowScope() = selectedScope() and
  key = "semmle.label" and
  value = node.toString()
}

/** Holds if `pred` flows to `succ`, on the branch `kind`, or "" unconditionally. */
private predicate step(ControlFlowNode pred, ControlFlowNode succ, string kind) {
  succ = pred.getATrueSuccessor() and kind = "true"
  or
  succ = pred.getAFalseSuccessor() and kind = "false"
  or
  succ = pred.getASuccessor() and
  not succ = pred.getATrueSuccessor() and
  not succ = pred.getAFalseSuccessor() and
  kind = ""
}

query predicate edges(ControlFlowNode pred, ControlFlowNode succ, string key, string value) {
  nodes(pred, _, _) and
  step(pred, succ, value) and
  key = "semmle.label"
}
