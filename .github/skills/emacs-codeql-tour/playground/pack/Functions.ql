/**
 * @name Functions and what they call
 * @kind table
 * @id tour/functions
 */

import javascript

predicate isAppFile(File f) { exists(f.getRelativePath()) and f.getExtension() = "js" }

class AppFunction extends Function {
  AppFunction() { isAppFile(this.getFile()) }

  int calls() { result = count(CallExpr c | c.getEnclosingFunction() = this) }

  int statements() { result = count(Stmt s | s.getContainer() = this) }
}

string describe(AppFunction f) {
  if f.calls() > 0 then result = "busy" else result = "quiet"
}

from AppFunction f
select f.getName() as name, f.calls() as calls, f.statements() as statements, describe(f) as mood
