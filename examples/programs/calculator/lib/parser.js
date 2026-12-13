//
// Parses the tokens of one expression into a tree by precedence climbing. Each node is an object
// with a type: number, variable, unary, binary, call or assign.
//

import { tokenize } from "./tokenizer.js"
import { SyntaxError } from "./errors.js"

//
// The binding power of each binary operator and whether it groups to the right. A higher power
// binds tighter, so 1 + 2 * 3 groups the product first.
//
const binaryOperators = new Map([
  [
    "+",
    {
      power: 10,
      rightAssociative: false,
    },
  ],
  [
    "-",
    {
      power: 10,
      rightAssociative: false,
    },
  ],
  [
    "*",
    {
      power: 20,
      rightAssociative: false,
    },
  ],
  [
    "/",
    {
      power: 20,
      rightAssociative: false,
    },
  ],
  [
    "%",
    {
      power: 20,
      rightAssociative: false,
    },
  ],
  [
    "^",
    {
      power: 30,
      rightAssociative: true,
    },
  ],
])

//
// The power of unary minus: above the products, below the power operator, so -2 ^ 2 is -(2 ^ 2).
//
const unaryPower = 25

//
// Reads tokens one at a time from the tokenizer, keeping the current one.
//
class TokenReader {
  //
  // The generator of tokens.
  //
  #tokens

  //
  // The token the parser looks at now.
  //
  current

  //
  // Starts reading the tokens of the text.
  //
  constructor(text) {
    this.#tokens = tokenize(text)
    this.advance()
  }

  //
  // Moves to the next token and returns the one that was current.
  //
  advance() {
    const previous = this.current
    this.current = this.#tokens.next().value
    return previous
  }

  //
  // Moves past the current token when it is the operator of the text, and throws a SyntaxError
  // otherwise.
  //
  expect(text) {
    if (this.current.kind !== "operator" || this.current.text !== text) {
      const message = `expected "${text}" but found "${this.current.text}"`
      throw new SyntaxError(message, this.current.column)
    }
    return this.advance()
  }
}

//
// Parses an operand: a number, a variable, a call, a parenthesized expression or a unary minus.
//
function parseOperand(reader) {
  const token = reader.advance()
  if (token.kind === "number") {
    return {
      type: "number",
      value: Number(token.text),
    }
  }
  if (token.kind === "name") {
    if (reader.current.text === "(") {
      reader.advance()
      const args = []
      if (reader.current.text !== ")") {
        args.push(parseExpression(reader, 0))
        while (reader.current.text === ",") {
          reader.advance()
          args.push(parseExpression(reader, 0))
        }
      }
      reader.expect(")")
      return {
        type: "call",
        name: token.text,
        args,
        column: token.column,
      }
    }
    return {
      type: "variable",
      name: token.text,
      column: token.column,
    }
  }
  if (token.text === "(") {
    const inner = parseExpression(reader, 0)
    reader.expect(")")
    return inner
  }
  if (token.text === "-") {
    return {
      type: "unary",
      operator: "-",
      operand: parseExpression(reader, unaryPower),
    }
  }
  throw new SyntaxError(`unexpected "${token.text}"`, token.column)
}

//
// Parses an expression whose operators all bind tighter than minimumPower.
//
function parseExpression(reader, minimumPower) {
  let left = parseOperand(reader)
  while (reader.current.kind === "operator" && binaryOperators.has(reader.current.text)) {
    const { power, rightAssociative } = binaryOperators.get(reader.current.text)
    if (power <= minimumPower) {
      break
    }
    const operatorToken = reader.advance()
    let nextPower = power
    if (rightAssociative) {
      nextPower = power - 1
    }
    const right = parseExpression(reader, nextPower)
    left = {
      type: "binary",
      operator: operatorToken.text,
      left,
      right,
      column: operatorToken.column,
    }
  }
  return left
}

//
// Parses one line: an assignment `name = expression` or an expression on its own. Throws a
// SyntaxError when tokens are left over.
//
export function parseLine(text) {
  const reader = new TokenReader(text)
  let tree
  if (reader.current.kind === "name" && /^\s*[A-Za-z_]\w*\s*=/.test(text)) {
    const name = reader.advance().text
    reader.expect("=")
    tree = {
      type: "assign",
      name,
      value: parseExpression(reader, 0),
    }
  } else {
    tree = parseExpression(reader, 0)
  }
  if (reader.current.kind !== "end") {
    const message = `unexpected "${reader.current.text}" after the expression`
    throw new SyntaxError(message, reader.current.column)
  }
  return tree
}
