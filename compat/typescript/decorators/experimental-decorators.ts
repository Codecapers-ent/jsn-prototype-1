// Experimental (legacy) decorators with metadata
//
// Decorators: with experimentalDecorators, decorators get the target, key and descriptor.
// @experimentalDecorators: true

const calls: string[] = []

function enumerable(value: boolean) {
  return function (target: object, key: string, descriptor: PropertyDescriptor) {
    calls.push("method " + key)
    descriptor.enumerable = value
  }
}

function label(text: string) {
  return function <Type extends new (...args: any[]) => object>(constructor: Type) {
    calls.push("class " + constructor.name)
    return class extends constructor {
      label = text
    }
  }
}

function parameter(target: object, key: string | undefined, index: number) {
  calls.push("parameter " + index)
}

@label("greeter")
class Greeter {
  constructor(@parameter public greeting: string) {}
  @enumerable(true)
  greet(): string {
    return "Hello, " + this.greeting
  }
}

const greeter = new Greeter("world") as Greeter & { label: string }
console.log(greeter.greet(), greeter.label, Object.keys(Greeter.prototype).join(","))
console.log(calls.join("; "))
