// Namespaces, nested namespaces and namespace aliases
//
// Namespaces: a namespace becomes an object filled by a function at run time.

namespace Validation {
  const lettersRegexp = /^[A-Za-z]+$/
  export interface StringValidator { isAcceptable(text: string): boolean }
  export class LettersOnlyValidator implements StringValidator {
    isAcceptable(text: string): boolean {
      return lettersRegexp.test(text)
    }
  }
  export namespace Numbers {
    export const zipCode = /^[0-9]{5}$/
  }
}

namespace Shapes.Polygons {
  export class Square {
    sides = 4
  }
}

import Polygons = Shapes.Polygons
import zip = Validation.Numbers.zipCode

const validator: Validation.StringValidator = new Validation.LettersOnlyValidator()
console.log(validator.isAcceptable("Hello"), validator.isAcceptable("101"), zip.test("98052"))
console.log(new Polygons.Square().sides, Object.keys(Validation).join(","))
