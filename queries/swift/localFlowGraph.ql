/**
 * @name Local flow graph
 * @description Produces a representation of the local data flow and taint
 *              steps between the data-flow nodes of the innermost callable at
 *              the selected position of a file.
 * @id swift/local-flow-graph
 * @kind graph
 * @tags ide-contextual-queries/local-flow-graph
 */

import swift
import codeql.swift.dataflow.DataFlow
import codeql.swift.dataflow.TaintTracking
import codeql.IDEContextual
private import codeql.swift.dataflow.internal.DataFlowPrivate as DataFlowPrivate

external string selectedSourceFile();

external int selectedSourceLine();

external int selectedSourceColumn();

/**
 * Holds if `scope` spans column `startColumn` of line `startLine` to column
 * `endColumn` of line `endLine` in `file`.
 */
private predicate scopeSpan(
  Callable scope, File file, int startLine, int startColumn, int endLine, int endColumn
) {
  file = scope.getFile() and
  scope.getLocation().hasLocationInfo(_, startLine, startColumn, endLine, endColumn)
}

/** Holds if `scope`, starting at the given position, spans the selected position. */
private predicate spansSelectedPosition(Callable scope, int startLine, int startColumn) {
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

/** Gets the innermost callable at the selected position. */
private Callable selectedScope() {
  result =
    max(Callable scope, int startLine, int startColumn |
      spansSelectedPosition(scope, startLine, startColumn)
    |
      scope order by startLine, startColumn
    )
}

/** Holds if `node` is in the selected callable. */
private predicate relevant(DataFlow::Node node) { DataFlowPrivate::nodeGetEnclosingCallable(node).asSourceCallable() = selectedScope() }

/** Holds if `node` flows to `succ` in a local step, of `kind` "" for value or "taint". */
private predicate step(DataFlow::Node node, DataFlow::Node succ, string kind) {
  relevant(node) and
  relevant(succ) and
  (
    DataFlow::localFlowStep(node, succ) and kind = ""
    or
    TaintTracking::localTaintStep(node, succ) and not DataFlow::localFlowStep(node, succ) and kind = "taint"
  )
}

query predicate nodes(DataFlow::Node node, string key, string value) {
  (step(node, _, _) or step(_, node, _)) and
  key = "semmle.label" and
  value = node.toString()
}

query predicate edges(DataFlow::Node pred, DataFlow::Node succ, string key, string value) {
  step(pred, succ, value) and
  key = "semmle.label"
}
