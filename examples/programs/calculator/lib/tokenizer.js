//
// Splits the text of an expression into tokens: numbers, names, operators and parentheses. A
// generator yields them one at a time, so the parser reads only as far as it needs.
//

import { TokenError } from "./errors.js"

//
// The characters that are tokens on their own.
//
const singleCharacterTokens = new Set(["+", "-", "*", "/", "%", "^", "(", ")", ",", "="])

//
// Returns whether the character is an ASCII digit.
//
function isDigit(character) {
  return character >= "0" && character <= "9"
}

//
// Returns whether the character can start a name.
//
function isNameStart(character) {
  return /[A-Za-z_]/.test(character)
}

//
// Yields the tokens of the text, each an object of kind, text and column, and an end token last.
// Throws a TokenError at a character that starts no token.
//
export function* tokenize(text) {
  let index = 0
  while (index < text.length) {
    const character = text[index]
    const column = index + 1
    if (character === " " || character === "\t") {
      index += 1
      continue
    }
    if (isDigit(character) || character === ".") {
      let end = index
      while (end < text.length && (isDigit(text[end]) || text[end] === ".")) {
        end += 1
      }
      const numberText = text.slice(index, end)
      if (numberText.split(".").length > 2 || numberText === ".") {
        throw new TokenError(`malformed number "${numberText}"`, column)
      }
      yield {
        kind: "number",
        text: numberText,
        column,
      }
      index = end
      continue
    }
    if (isNameStart(character)) {
      const match = /^[A-Za-z_][A-Za-z_0-9]*/.exec(text.slice(index))
      yield {
        kind: "name",
        text: match[0],
        column,
      }
      index += match[0].length
      continue
    }
    if (character === "*" && text[index + 1] === "*") {
      yield {
        kind: "operator",
        text: "^",
        column,
      }
      index += 2
      continue
    }
    if (singleCharacterTokens.has(character)) {
      yield {
        kind: "operator",
        text: character,
        column,
      }
      index += 1
      continue
    }
    throw new TokenError(`unexpected character "${character}"`, column)
  }
  yield {
    kind: "end",
    text: "end of input",
    column: text.length + 1,
  }
}
