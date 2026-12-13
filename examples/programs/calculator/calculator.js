//
// Runs a calculator session over a fixed list of lines: each line is tokenized, parsed and
// evaluated, and the report prints the grouping the parser chose and the value, or the error with
// a caret under the column where it was found.
//

import { parseLine } from "./lib/parser.js"
import { printTree } from "./lib/printer.js"
import { Evaluator } from "./lib/evaluator.js"
import { CalculatorError } from "./lib/errors.js"
import { tokenize } from "./lib/tokenizer.js"

//
// The lines of the session, in order. Assignments in early lines set variables for later ones.
//
const session = [
  "1 + 2 * 3",
  "(1 + 2) * 3",
  "2 ^ 3 ^ 2",
  "2 ** 10",
  "-2 ^ 2",
  "10 - 4 - 3",
  "7 % 4 + 0.5",
  "radius = 3",
  "area = pi * radius ^ 2",
  "round(area * 100) / 100",
  "max(1, radius, 2) + min(8, 4)",
  "sqrt(abs(-16))",
  "1 / 3",
  "0.1 + 0.2",
  "1 / 0",
  "speed * 2",
  "3 + * 4",
  "(1 + 2",
  "4 $ 4",
  "1.2.3",
  "sqrt(1, 2)",
  "nope(1)",
  "2 3",
]

//
// Prints the tokens of a line, to show the tokenizer on its own.
//
function printTokens(text) {
  const tokens = []
  for (const token of tokenize(text)) {
    tokens.push(`${token.kind}:${token.text}`)
  }
  console.log(`tokens of "${text}": ${tokens.join(" ")}`)
}

//
// Evaluates each line and prints the result or the error.
//
function runSession(lines) {
  const evaluator = new Evaluator()
  let failures = 0
  for (const line of lines) {
    console.log(`> ${line}`)
    try {
      const tree = parseLine(line)
      const value = evaluator.evaluate(tree)
      console.log(`  ${printTree(tree)} = ${value}`)
    } catch (error) {
      if (!(error instanceof CalculatorError)) {
        throw error
      }
      failures += 1
      console.log(`  ${" ".repeat(error.column - 1)}^`)
      console.log(`  ${error.name} at column ${error.column}: ${error.message}`)
    }
  }
  const names = [...evaluator.variables.keys()].sort()
  console.log(`${lines.length} lines, ${failures} errors, variables: ${names.join(", ")}`)
}

printTokens("max(a, 2.5) ** -b")
runSession(session)
