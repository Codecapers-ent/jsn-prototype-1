//
// The Math constants, and the transcendental functions printed with toFixed(10), since their last
// bits may differ between math libraries.
//

console.log(Math.PI, Math.E, Math.LN2, Math.LN10)
console.log(Math.LOG2E, Math.LOG10E, Math.SQRT2, Math.SQRT1_2)

const results = {
  sin: Math.sin(1),
  cos: Math.cos(1),
  tan: Math.tan(1),
  asin: Math.asin(0.5),
  acos: Math.acos(0.5),
  atan: Math.atan(1),
  atan2: Math.atan2(1, 2),
  sinh: Math.sinh(1),
  cosh: Math.cosh(1),
  tanh: Math.tanh(0.5),
  asinh: Math.asinh(1),
  acosh: Math.acosh(2),
  atanh: Math.atanh(0.5),
  exp: Math.exp(2),
  expm1: Math.expm1(1e-5),
  log: Math.log(10),
  log1p: Math.log1p(1e-5),
  log2: Math.log2(3),
  log10: Math.log10(2),
  cbrt: Math.cbrt(2),
  sqrt: Math.sqrt(2),
  pow: Math.pow(2, 0.5),
  hypot: Math.hypot(1, 2, 3),
}
for (const [name, value] of Object.entries(results)) {
  console.log(name.padEnd(6) + value.toFixed(10))
}
console.log(Math.sin(Math.PI).toFixed(10), Math.cos(Math.PI).toFixed(10))
