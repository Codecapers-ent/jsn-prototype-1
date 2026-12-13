//
// Defines the errors the calculator throws, each with the column where the problem is, so the
// report can point at it.
//

//
// The base of every calculator error: a message and the column, counted from 1.
//
export class CalculatorError extends Error {
  //
  // Stores the column beside the message.
  //
  constructor(message, column) {
    super(message)
    this.name = this.constructor.name
    this.column = column
  }
}

//
// A character that starts no token.
//
export class TokenError extends CalculatorError {}

//
// Tokens in an order the grammar does not allow.
//
export class SyntaxError extends CalculatorError {}

//
// A valid expression that cannot be evaluated, such as a division by zero.
//
export class EvaluationError extends CalculatorError {}
