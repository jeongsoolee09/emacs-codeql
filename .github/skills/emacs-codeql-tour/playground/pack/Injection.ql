/**
 * @name Request data reaches a shell command
 * @kind path-problem
 * @problem.severity error
 * @id tour/injection
 */

import javascript

module Config implements DataFlow::ConfigSig {
  predicate isSource(DataFlow::Node source) { source instanceof RemoteFlowSource }

  predicate isSink(DataFlow::Node sink) {
    sink = DataFlow::moduleMember("child_process", "exec").getACall().getArgument(0)
    or
    sink = DataFlow::moduleMember("fs", "readFileSync").getACall().getArgument(0)
  }
}

module Flow = TaintTracking::Global<Config>;

import Flow::PathGraph

from Flow::PathNode source, Flow::PathNode sink
where Flow::flowPath(source, sink)
select sink.getNode(), source, sink, "Request data from $@ reaches this call.", source.getNode(),
  "here"
