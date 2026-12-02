import javascript

predicate isRoute(File f) { f.getBaseName() = "flow.js" }

class Input extends DataFlow::Node {
  Input() { isRoute(this.getFile()) }

  string kind() { result = this.toString() }
}

from Input i
select i, i.kind()
