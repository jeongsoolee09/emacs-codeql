/**
 * A small raw result set: one page, one result set.
 */

import javascript

from Function f
where f.getFile().getBaseName() = "flow.js"
select f, f.getName() as name, f.getNumParameter() as params
