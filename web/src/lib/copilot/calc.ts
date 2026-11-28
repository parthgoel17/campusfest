/** Exact-enough arithmetic for the copilot: + - * / ^ ( ), unary minus, decimals, commas in numbers. No eval. */
export function evaluate(expr: string): number {
  const s = expr.replace(/,(?=\d{2,3}\b)/g, "").replace(/\s+/g, "");
  let i = 0;
  const peek = () => s[i];
  const eat = (c: string) => { if (s[i] === c) { i++; return true; } return false; };

  function number(): number {
    const m = /^\d*\.?\d+(e[+-]?\d+)?/i.exec(s.slice(i));
    if (!m) throw new Error(`Expected a number at position ${i} in "${expr}"`);
    i += m[0].length;
    let v = parseFloat(m[0]);
    if (eat("%")) v /= 100;
    return v;
  }
  function factor(): number {
    if (eat("-")) return -factor();
    if (eat("+")) return factor();
    if (eat("(")) { const v = add(); if (!eat(")")) throw new Error("Missing closing parenthesis"); return v; }
    return number();
  }
  function power(): number {
    const b = factor();
    if (eat("^")) return Math.pow(b, power());
    return b;
  }
  function mul(): number {
    let v = power();
    for (;;) {
      if (eat("*")) v *= power();
      else if (eat("/")) { const d = power(); if (d === 0) throw new Error("Division by zero"); v /= d; }
      else return v;
    }
  }
  function add(): number {
    let v = mul();
    for (;;) {
      if (eat("+")) v += mul();
      else if (eat("-")) v -= mul();
      else return v;
    }
  }
  const v = add();
  if (i < s.length) throw new Error(`Unexpected "${peek()}" at position ${i}`);
  return Math.round(v * 1e10) / 1e10;
}
