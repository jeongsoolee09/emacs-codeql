/**
 * Table playground: sort (C-c C-s), filter (C-c C-w), columns (C-c C-v), reset (C-c C-k).
 */

import javascript

from Expr e
select e, e.getLocation().getStartLine() as line, e.getAPrimaryQlClass() as kind,
  e.toString().length() as len
