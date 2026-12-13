//
// Formats numbers for the matrix and vector printouts: a fixed number of decimals, with -0 shown
// as 0 so rounding never prints a minus sign on zero.
//

//
// Returns the number with the decimals, and trailing zeros and a trailing point removed.
//
export function formatNumber(value, decimals = 3) {
  const text = value.toFixed(decimals)
  const trimmed = text.replace(/\.?0+$/, "")
  if (trimmed === "-0" || trimmed === "") {
    return "0"
  }
  return trimmed
}
