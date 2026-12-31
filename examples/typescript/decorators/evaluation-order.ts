//
// The order in which a decorated class's parts run: the class's decorators are evaluated, then the
// superclass, then the elements' decorators, and then the decorators are applied.
//

function log<T>(text: string, value: T): T {
  console.log(text)
  return value
}

function mark(name: string) {
  console.log("evaluate", name)
  return (_value: unknown, context: DecoratorContext) => console.log("apply", name, context.kind)
}

class Base {
  greeting(): string { return "hello" }
}

@mark("class")
class Both extends log("evaluate extends of Both", Base) {
  @mark("method") greet(): string { return super.greeting() }
  @mark("field") value = 1
  @mark("static") static shared = 2
}
console.log(new Both().greet(), new Both().value, Both.shared, new Both() instanceof Base)

class ElementsOnly extends log("evaluate extends of ElementsOnly", Base) {
  @mark("getter") get size(): number { return 3 }
}
console.log(new ElementsOnly().size, new ElementsOnly().greeting())

@mark("class")
class ClassOnly extends log("evaluate extends of ClassOnly", Base) {}
console.log(new ClassOnly().greeting())

const Named = class extends log("evaluate extends of Named", Base) {
  @mark("method") greet(): string { return "named" }
}
console.log(new Named().greet(), Named.name)

class NoSuper {
  @mark("method") greet(): string { return "alone" }
}
console.log(new NoSuper().greet())

try {
  class Refused extends (log("evaluate extends of Refused", 1) as never) {
    @mark("method") greet(): void {}
  }
  console.log(Refused)
} catch (error) {
  console.log((error as Error).constructor.name)
}
