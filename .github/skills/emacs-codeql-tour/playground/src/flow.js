function greet(name) {
  return "Hello, " + name + "!";
}

function sign(x) {
  if (x > 0) {
    return 1;
  } else if (x < 0) {
    return -1;
  }
  return 0;
}

function sumTo(n) {
  let total = 0;
  for (let i = 1; i <= n; i++) {
    total += i;
  }
  return total;
}

function findIndex(items, target) {
  let i = 0;
  while (i < items.length) {
    if (items[i] === target) {
      return i;
    }
    i++;
  }
  return -1;
}

function parse(text) {
  try {
    return JSON.parse(text);
  } catch (e) {
    return null;
  }
}

module.exports = { greet, sign, sumTo, findIndex, parse };
