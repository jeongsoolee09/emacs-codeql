/**
 * X-ray playground: a few predicates, a class and a select.
 */

import javascript

class FlowFunction extends Function {
  FlowFunction() { this.getFile().getBaseName() = "flow.js" }

  int arity() { result = this.getNumParameter() }
}

predicate wide(FlowFunction f) { f.arity() > 1 }

string label(FlowFunction f) {
  if wide(f) then result = "wide " + f.getName() else result = "narrow " + f.getName()
}

predicate unused(int i) { i = 1 }

from FlowFunction f
select f, label(f), f.arity()
