// Tokenizes, parses and evaluates arithmetic expressions with variables, then prints the trees.
class Token {
  constructor(kind, text) {
    this.kind = kind
    this.text = text
  }
}

function tokenize(source) {
  const tokens = []
  let position = 0
  while (position < source.length) {
    const character = source[position]
    if (character === " ") {
      position++
    } else if (/[0-9.]/.test(character)) {
      let end = position
      while (end < source.length && /[0-9.]/.test(source[end])) {
        end++
      }
      tokens.push(new Token("number", source.slice(position, end)))
      position = end
    } else if (/[a-z]/i.test(character)) {
      let end = position
      while (end < source.length && /[a-z0-9]/i.test(source[end])) {
        end++
      }
      tokens.push(new Token("name", source.slice(position, end)))
      position = end
    } else if ("+-*/^()=,".includes(character)) {
      tokens.push(new Token("operator", character))
      position++
    } else {
      throw new SyntaxError(`unexpected character "${character}" at ${position}`)
    }
  }
  tokens.push(new Token("end", ""))
  return tokens
}

class Parser {
  #tokens
  #position = 0

  constructor(tokens) {
    this.#tokens = tokens
  }

  get #current() {
    return this.#tokens[this.#position]
  }

  #accept(text) {
    if (this.#current.kind === "operator" && this.#current.text === text) {
      this.#position++
      return true
    }
    return false
  }

  #expect(text) {
    if (!this.#accept(text)) {
      throw new SyntaxError(`expected "${text}" but found "${this.#current.text || "end"}"`)
    }
  }

  parseStatement() {
    const next = this.#tokens[this.#position + 1]
    if (this.#current.kind === "name" && next.text === "=") {
      const name = this.#current.text
      this.#position += 2
      return { type: "assign", name, value: this.parseExpression() }
    }
    const expression = this.parseExpression()
    if (this.#current.kind !== "end") {
      throw new SyntaxError(`unexpected "${this.#current.text}"`)
    }
    return expression
  }

  parseExpression() {
    let left = this.#parseTerm()
    while (true) {
      if (this.#accept("+")) {
        left = { type: "binary", operator: "+", left, right: this.#parseTerm() }
      } else if (this.#accept("-")) {
        left = { type: "binary", operator: "-", left, right: this.#parseTerm() }
      } else {
        return left
      }
    }
  }

  #parseTerm() {
    let left = this.#parseUnary()
    for (;;) {
      const operator = this.#current.text
      if (operator === "*" || operator === "/") {
        this.#position++
        left = { type: "binary", operator, left, right: this.#parseUnary() }
        continue
      }
      return left
    }
  }

  #parseUnary() {
    if (this.#accept("-")) {
      return { type: "negate", operand: this.#parseUnary() }
    }
    return this.#parsePower()
  }

  #parsePower() {
    const base = this.#parsePrimary()
    if (this.#accept("^")) {
      return { type: "binary", operator: "^", left: base, right: this.#parseUnary() }
    }
    return base
  }

  #parsePrimary() {
    const token = this.#current
    if (token.kind === "number") {
      this.#position++
      return { type: "number", value: Number(token.text) }
    }
    if (token.kind === "name") {
      this.#position++
      if (this.#accept("(")) {
        const args = []
        if (!this.#accept(")")) {
          do {
            args.push(this.parseExpression())
          } while (this.#accept(","))
          this.#expect(")")
        }
        return { type: "call", name: token.text, args }
      }
      return { type: "variable", name: token.text }
    }
    if (this.#accept("(")) {
      const inner = this.parseExpression()
      this.#expect(")")
      return inner
    }
    throw new SyntaxError(`unexpected "${token.text || "end"}"`)
  }
}

const functions = {
  max: (...values) => Math.max(...values),
  min: (...values) => Math.min(...values),
  sqrt: value => Math.sqrt(value),
}

function evaluate(node, variables) {
  switch (node.type) {
    case "number":
      return node.value
    case "variable":
      if (!(node.name in variables)) {
        throw new ReferenceError(`unknown variable ${node.name}`)
      }
      return variables[node.name]
    case "negate":
      return -evaluate(node.operand, variables)
    case "assign":
      return (variables[node.name] = evaluate(node.value, variables))
    case "call": {
      const apply = functions[node.name]
      if (!apply) {
        throw new ReferenceError(`unknown function ${node.name}`)
      }
      return apply(...node.args.map(argument => evaluate(argument, variables)))
    }
    case "binary": {
      const left = evaluate(node.left, variables)
      const right = evaluate(node.right, variables)
      switch (node.operator) {
        case "+": return left + right
        case "-": return left - right
        case "*": return left * right
        case "/":
          if (right === 0) {
            throw new RangeError("division by zero")
          }
          return left / right
        case "^": return left ** right
      }
    }
  }
  throw new TypeError(`unknown node ${node.type}`)
}

function show(node) {
  switch (node.type) {
    case "number": return String(node.value)
    case "variable": return node.name
    case "negate": return `(-${show(node.operand)})`
    case "assign": return `${node.name} := ${show(node.value)}`
    case "call": return `${node.name}(${node.args.map(show).join(", ")})`
    case "binary": return `(${show(node.left)} ${node.operator} ${show(node.right)})`
  }
}

const variables = { pi: 3.14159 }
const program = [
  "1 + 2 * 3",
  "(1 + 2) * 3",
  "2 ^ 3 ^ 2",
  "-2 ^ 2",
  "radius = 10",
  "area = pi * radius ^ 2",
  "max(1, area / 100, 7) - min(4, 2)",
  "sqrt(16) + -(-3)",
  "10 / (5 - 5)",
  "unknown + 1",
  "3 + * 4",
  "2 $ 3",
  "(1 + 2",
]
for (const line of program) {
  try {
    const tree = new Parser(tokenize(line)).parseStatement()
    console.log(`${line.padEnd(36)} ${show(tree).padEnd(40)} = ${evaluate(tree, variables)}`)
  } catch (error) {
    console.log(`${line.padEnd(36)} ${error.name}: ${error.message}`)
  }
}
console.log("variables:", Object.keys(variables).join(", "))
