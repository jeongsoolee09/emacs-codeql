/**
 * @name Expressions of the playground
 * @kind table
 * @id tour/expressions
 */

import javascript

from Expr e
where exists(e.getFile().getRelativePath())
select e.getFile().getBaseName() as file, e.getLocation().getStartLine() as line,
  e.getAPrimaryQlClass() as kind, e.toString() as text
