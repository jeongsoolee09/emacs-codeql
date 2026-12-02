/**
 * Scratch query for the CFG playground.  Any query buffer of this pack
 * works as the "query buffer" codeql-view-cfg needs.
 */

import javascript

from Function f
select f, f.getName()
