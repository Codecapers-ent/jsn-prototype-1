//
// Uses decorators on private and static elements: a private method, getter, setter, field and
// accessor, each reached from outside the class through the `access` its context gives, static
// ones beside instance ones, initializers that context.addInitializer adds, which run when each
// instance is made and once the class is defined, and a decorator that throws when it adds an
// initializer too late. A field decorator's initializers run in the order the decorators were
// applied, last decorator first.
//

const log: string[] = [];
const reach = new Map<string, DecoratorContext>();

function remember(_value: unknown, context: DecoratorContext): void {
    reach.set(String(context.name), context);
    context.addInitializer(function (this: unknown): void {
        log.push(`initializer of ${String(context.name)}`);
    });
}

function plusOne(_value: undefined, context: ClassFieldDecoratorContext) {
    return (value: number): number => {
        log.push(`plusOne ${String(context.name)} ${value}`);
        return value + 1;
    };
}

function timesTen(_value: undefined, context: ClassFieldDecoratorContext) {
    return (value: number): number => {
        log.push(`timesTen ${String(context.name)} ${value}`);
        return value * 10;
    };
}

function shouted<T extends (this: Vault, ...values: string[]) => string>(
    method: T,
    _context: ClassMethodDecoratorContext<Vault, T>,
) {
    return function (this: Vault, ...values: string[]): string {
        return method.apply(this, values).toUpperCase() + "!";
    };
}

function doubledGetter(getter: (this: Vault) => number, _context: ClassGetterDecoratorContext) {
    return function (this: Vault): number {
        return getter.call(this) * 2;
    };
}

function halvedSetter(
    setter: (this: Vault, value: number) => void,
    _context: ClassSetterDecoratorContext,
) {
    return function (this: Vault, value: number): void {
        setter.call(this, value / 2);
    };
}

function late(_value: unknown, context: ClassMethodDecoratorContext): void {
    setTimeout(() => {
        try {
            context.addInitializer(() => {});
        } catch (error) {
            console.log((error as Error).name, (error as Error).message);
        }
    });
}

class Vault {
    @remember
    @plusOne
    @timesTen
    #secret = 4;

    @remember
    @shouted
    #greet(name: string): string {
        return `hello ${name}`;
    }

    #amount = 3;

    @remember
    @doubledGetter
    get #total(): number {
        return this.#amount;
    }

    @remember
    @halvedSetter
    set #total(value: number) {
        this.#amount = value;
    }

    @remember
    accessor #note = "first";

    @remember
    static #count = 7;

    @remember
    static accessor #shared = "static";

    @late
    open(): string {
        return `${this.#secret} ${this.#greet("vault")} ${this.#total} ${this.#note}`;
    }

    static peek(): string {
        return `${Vault.#count} ${Vault.#shared}`;
    }
}

const vault = new Vault();
console.log(vault.open(), Vault.peek());

type Access = {
    has(object: object): boolean;
    get?(object: object): unknown;
    set?(object: object, value: unknown): void;
};

function accessOf(name: string): Access {
    const context = reach.get(name) as { access: Access };
    return context.access;
}

console.log(accessOf("#secret").has(vault), accessOf("#secret").has({}));
console.log(accessOf("#secret").get?.(vault));
accessOf("#secret").set?.(vault, 99);
const greet = accessOf("#greet").get?.(vault) as (this: Vault, name: string) => string;
console.log(greet.call(vault, "reader"), accessOf("#greet").set);
accessOf("#total").set?.(vault, 30);
console.log(accessOf("#total").get?.(vault));
accessOf("#note").set?.(vault, "second");
console.log(accessOf("#note").get?.(vault), accessOf("#count").get?.(Vault));
accessOf("#shared").set?.(Vault, "changed");
console.log(vault.open(), Vault.peek());
for (const line of log) {
    console.log(line);
}
