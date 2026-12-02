/**
 * @name Parameter flows to return value
 * @kind path-problem
 * @id playground/param-to-return
 */

import javascript

module Config implements DataFlow::ConfigSig {
  predicate isSource(DataFlow::Node n) { n instanceof DataFlow::ParameterNode }

  predicate isSink(DataFlow::Node n) { exists(ReturnStmt r | n.asExpr() = r.getExpr()) }
}

module Flow = TaintTracking::Global<Config>;

import Flow::PathGraph

from Flow::PathNode source, Flow::PathNode sink
where Flow::flowPath(source, sink)
select sink.getNode(), source, sink, "Returns $@.", source.getNode(), "a parameter"
