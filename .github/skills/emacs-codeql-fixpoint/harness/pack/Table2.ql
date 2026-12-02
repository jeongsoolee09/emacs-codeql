/**
 * Two result sets: #select and calls (switch with C-c C-r).
 */

import javascript

query predicate calls(CallExpr c, string callee, int args) {
  callee = c.getCalleeName() and args = c.getNumArgument()
}

from Function f
select f, f.getName() as name, f.getNumParameter() as params
