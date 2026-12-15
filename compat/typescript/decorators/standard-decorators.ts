// Standard (ECMAScript) decorators on classes, methods, fields and accessors
//
// Decorators: without experimentalDecorators, TypeScript emits the TC39 decorators.

const log: string[] = []

function logged<This, Args extends unknown[], Return>(
  method: (this: This, ...args: Args) => Return,
  context: ClassMethodDecoratorContext<This, (this: This, ...args: Args) => Return>,
) {
  return function (this: This, ...args: Args): Return {
    log.push("call " + String(context.name))
    return method.call(this, ...args)
  }
}

function double(_: undefined, context: ClassFieldDecoratorContext) {
  return (value: number) => {
    log.push("init " + String(context.name))
    return value * 2
  }
}

function tripled<This>(
  target: ClassAccessorDecoratorTarget<This, number>,
  context: ClassAccessorDecoratorContext<This, number>,
): ClassAccessorDecoratorResult<This, number> {
  return {
    get(this: This): number {
      log.push("get " + String(context.name))
      return target.get.call(this) * 3
    },
  }
}

function sealed(target: Function, context: ClassDecoratorContext) {
  log.push("class " + String(context.name))
  Object.seal(target)
}

@sealed
class Calculator {
  @tripled accessor size = 4
  @double factor = 3
  @logged add(a: number, b: number): number {
    return (a + b) * this.factor
  }
}

const calculator = new Calculator()
console.log(calculator.add(1, 2), calculator.size, Object.isSealed(Calculator))
console.log(log.join("; "))
