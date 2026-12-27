// Behaviour: bun:test's expect, outside a test
//
// Uses matchers as plain assertions and prints which ones throw.
//

import { expect } from "bun:test"

const check = (name, run) => {
  try {
    run()
    console.log(name, "passes")
  } catch {
    console.log(name, "throws")
  }
}
check("toBe", () => expect(1).toBe(1))
check("toBe, different", () => expect(1).toBe(2))
check("toEqual", () => expect({ a: [1, undefined] }).toEqual({ a: [1, undefined] }))
check("toStrictEqual", () => expect({ a: undefined }).toStrictEqual({}))
check("not.toContain", () => expect([1, 2]).not.toContain(3))
check("toThrow", () => expect(() => { throw new TypeError("bad") }).toThrow("bad"))
check("toMatchObject", () => expect({ a: 1, b: 2 }).toMatchObject({ a: expect.any(Number) }))
check("toBeCloseTo", () => expect(0.1 + 0.2).toBeCloseTo(0.3))
check("toHaveLength", () => expect("abc").toHaveLength(2))
check("toSatisfy", () => expect(4).toSatisfy(n => n % 2 === 0))
