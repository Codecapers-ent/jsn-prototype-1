// Behaviour: test mock
//
// Mock functions, methods and properties record calls and restore.

import { mock } from "node:test"

const add = mock.fn((a, b) => a + b)
console.log(add(1, 2), add.mock.callCount(), add.mock.calls[0].arguments)
const service = { greet() { return "hello" }, label: "original" }
mock.method(service, "greet", () => "mocked")
mock.property(service, "label", "mocked label")
console.log(service.greet(), service.label)
mock.restoreAll()
console.log(service.greet(), service.label)
