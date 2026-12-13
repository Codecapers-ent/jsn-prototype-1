//
// Evaluates parsed trees against a scope of variables that assignments change, with a table of
// built-in functions.
//

import { EvaluationError } from "./errors.js"

//
// The built-in functions, each with the number of arguments it takes, or undefined for any number
// of at least one.
//
const builtins = new Map([
  [
    "abs",
    {
      arity: 1,
      apply: (value) => Math.abs(value),
    },
  ],
  [
    "sqrt",
    {
      arity: 1,
      apply: (value) => Math.sqrt(value),
    },
  ],
  [
    "min",
    {
      arity: undefined,
      apply: (...values) => Math.min(...values),
    },
  ],
  [
    "max",
    {
      arity: undefined,
      apply: (...values) => Math.max(...values),
    },
  ],
  [
    "round",
    {
      arity: 1,
      apply: (value) => Math.round(value),
    },
  ],
])

//
// Applies the binary operator to the two values. Throws an EvaluationError for a division or a
// remainder by zero.
//
function applyBinary(node, left, right) {
  switch (node.operator) {
    case "+":
      return left + right
    case "-":
      return left - right
    case "*":
      return left * right
    case "/":
      if (right === 0) {
        throw new EvaluationError("division by zero", node.column)
      }
      return left / right
    case "%":
      if (right === 0) {
        throw new EvaluationError("remainder by zero", node.column)
      }
      return left % right
    case "^":
      return left ** right
    default:
      throw new TypeError(`unknown operator ${node.operator}`)
  }
}

//
// Holds the variables of a session and evaluates trees against them.
//
export class Evaluator {
  //
  // The variables assigned so far, by name.
  //
  variables = new Map([["pi", 3.141592653589793]])

  //
  // Returns the value of the tree. An assignment stores its value and returns it.
  //
  evaluate(node) {
    switch (node.type) {
      case "number":
        return node.value
      case "variable":
        if (!this.variables.has(node.name)) {
          throw new EvaluationError(`unknown variable ${node.name}`, node.column)
        }
        return this.variables.get(node.name)
      case "unary":
        return -this.evaluate(node.operand)
      case "binary":
        return applyBinary(node, this.evaluate(node.left), this.evaluate(node.right))
      case "assign": {
        const value = this.evaluate(node.value)
        this.variables.set(node.name, value)
        return value
      }
      case "call":
        return this.#call(node)
      default:
        throw new TypeError(`unknown node type ${node.type}`)
    }
  }

  //
  // Calls the built-in function the node names with its evaluated arguments.
  //
  #call(node) {
    const builtin = builtins.get(node.name)
    if (builtin === undefined) {
      throw new EvaluationError(`unknown function ${node.name}`, node.column)
    }
    if (builtin.arity !== undefined && node.args.length !== builtin.arity) {
      throw new EvaluationError(
        `${node.name} takes ${builtin.arity} argument, not ${node.args.length}`,
        node.column,
      )
    }
    if (node.args.length === 0) {
      throw new EvaluationError(`${node.name} needs at least one argument`, node.column)
    }
    return builtin.apply(...node.args.map((argument) => this.evaluate(argument)))
  }
}
