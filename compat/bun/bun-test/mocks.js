// Behaviour: bun:test's mock, spyOn and setSystemTime
//
// Records calls, replaces a method and sets the clock.
//

import { mock, setSystemTime, spyOn } from "bun:test"

const add = mock((a, b) => a + b)
console.log(add(1, 2), JSON.stringify(add.mock.calls), JSON.stringify(add.mock.results))
add.mockReturnValueOnce(9).mockImplementation(() => 0)
console.log(add(), add(), add.mock.calls.length)
add.mockReset()
console.log(add.mock.calls.length)
const object = { greet: name => "hi " + name }
const spy = spyOn(object, "greet")
console.log(object.greet("a"), JSON.stringify(spy.mock.calls))
spy.mockRestore()
console.log(object.greet("b"))
setSystemTime(new Date(1000))
console.log(Date.now(), new Date().toISOString())
setSystemTime()
console.log(Date.now() > 1000)
