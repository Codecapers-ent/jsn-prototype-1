//
// Uses decorators on a class and on its public elements, as TC39's decorators proposal and
// TypeScript have them: a class decorator that replaces the class and one that adds an
// initializer, method decorators that wrap the method, a decorator factory, a decorator reached
// through a member, `@name.member(...)`, and one in parentheses, `@(expression)`, getter and
// setter decorators, a field decorator whose initializer changes the value, accessor decorators,
// static elements, the order decorators are evaluated and applied in, and what each decorator's
// context says.
//

type Method = (this: unknown, ...values: number[]) => unknown;

const log: string[] = [];

function note(text: string): string {
    log.push(`evaluate ${text}`);
    return text;
}

function traced(label: string) {
    note(label);
    return function <T extends Method>(method: T, context: ClassMethodDecoratorContext): T {
        log.push(`apply ${label} to ${String(context.name)}`);
        return function (this: unknown, ...values: number[]): unknown {
            log.push(`call ${String(context.name)} ${values.join(",")}`);
            return method.apply(this, values);
        } as T;
    };
}

function describe(value: unknown, context: DecoratorContext): void {
    const isStatic = "static" in context ? context.static : false;
    const isPrivate = "private" in context ? context.private : false;
    log.push(`${context.kind} ${String(context.name)} static=${isStatic} private=${isPrivate}`);
    log.push(`  decorates a ${typeof value}`);
}

function doubled(_value: undefined, context: ClassFieldDecoratorContext) {
    return function (initial: number): number {
        log.push(`initialize ${String(context.name)} from ${initial}`);
        return initial * 2;
    };
}

function bound(method: Method, context: ClassMethodDecoratorContext): void {
    context.addInitializer(function (this: any): void {
        this[context.name] = method.bind(this);
    });
}

function clamped(
    target: ClassAccessorDecoratorTarget<Counter, number>,
    context: ClassAccessorDecoratorContext<Counter, number>,
): ClassAccessorDecoratorResult<Counter, number> {
    return {
        get(this: Counter): number {
            return target.get.call(this);
        },
        set(this: Counter, value: number): void {
            log.push(`set ${String(context.name)} to ${value}`);
            target.set.call(this, Math.min(value, 10));
        },
        init(value: number): number {
            return Math.min(value, 10);
        },
    };
}

function uppercase(getter: () => string, _context: ClassGetterDecoratorContext) {
    return function (this: unknown): string {
        return getter.call(this).toUpperCase();
    };
}

function rounded(setter: (value: number) => void, _context: ClassSetterDecoratorContext) {
    return function (this: unknown, value: number): void {
        setter.call(this, Math.round(value));
    };
}

function registered<T extends new (...values: any[]) => object>(
    target: T,
    context: ClassDecoratorContext<T>,
): void {
    context.addInitializer(function (this: T): void {
        log.push(`registered ${this.name}`);
    });
}

function versioned<T extends new (...values: any[]) => object>(
    target: T,
    _context: ClassDecoratorContext<T>,
) {
    return class extends target {
        version = 2;
    };
}

const decorators = {
    describe,
    factory: {
        traced,
    },
};

@registered
@versioned
class Counter {
    @describe
    @clamped
    accessor count = 25;

    @doubled
    step = 3;

    @(decorators.describe)
    static instances = 0;

    #label = "counter";

    @decorators.factory.traced(note("add"))
    add(amount: number): number {
        this.count = this.count + amount * this.step;
        return this.count;
    }

    @bound
    @describe
    reset(): void {
        this.count = 0;
    }

    @uppercase
    get label(): string {
        return this.#label;
    }

    @rounded
    set scale(value: number) {
        this.count = value;
    }

    @traced("create")
    static create(): Counter {
        Counter.instances += 1;
        return new Counter();
    }
}

const counter = Counter.create();
console.log(counter.count, counter.step, Counter.instances);
console.log(counter.add(1), counter.label);
const reset = counter.reset;
reset();
console.log(counter.count);
counter.scale = 4.6;
console.log(counter.count, (counter as Counter & { version: number }).version);
for (const line of log) {
    console.log(line);
}
