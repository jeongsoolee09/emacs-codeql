// Put point inside a function and run M-x codeql-view-cfg.

// Straight-line code: the simplest graph.
function greet(name) {
  const greeting = "Hello, " + name;
  console.log(greeting);
  return greeting;
}

// A diamond: the branches split and join again.
function sign(x) {
  let s;
  if (x < 0) {
    s = -1;
  } else if (x > 0) {
    s = 1;
  } else {
    s = 0;
  }
  return s;
}

// A loop: watch for the back edge noted as "^ label".
function sumTo(n) {
  let total = 0;
  for (let i = 1; i <= n; i++) {
    if (i % 2 === 0) continue;
    total += i;
  }
  return total;
}

// Early exits, a while loop and short-circuiting.
function findIndex(xs, pred) {
  let i = 0;
  while (i < xs.length) {
    if (xs[i] && pred(xs[i])) {
      return i;
    }
    i++;
  }
  return -1;
}

// A switch with fallthrough, and try/catch/finally.
function parse(kind, text) {
  let result = null;
  try {
    switch (kind) {
      case "json":
        result = JSON.parse(text);
        break;
      case "int":
      case "number":
        result = Number(text);
        if (Number.isNaN(result)) throw new Error("not a number");
        break;
      default:
        result = text;
    }
  } catch (e) {
    console.error(e.message);
    result = undefined;
  } finally {
    console.log("parsed", kind);
  }
  return result;
}

module.exports = { greet, sign, sumTo, findIndex, parse };
