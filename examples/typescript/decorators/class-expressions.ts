//
// Decorates class expressions: one with a name of its own, one that a declaration names, one
// that `using` names, and one whose method is decorated, with the order the decorators run in,
// the name each context gives and the class each body's references to the name read.
//

const log: string[] = [];

function tagged(label: string) {
    log.push(`evaluate ${label}`);
    return function <T extends new (...args: any[]) => object>(value: T, context: ClassDecoratorContext): T {
        log.push(`apply ${label} to ${String(context.name)}`);
        return class extends value {
            tag = label;
        };
    };
}

function shout(method: (this: unknown) => string, context: ClassMethodDecoratorContext) {
    log.push(`apply shout to ${String(context.name)}`);
    return function (this: unknown): string {
        return method.call(this).toUpperCase();
    };
}

const Named = @tagged("named") class Inner {
    static self(): unknown {
        return Inner;
    }
};

const Declared = @tagged("declared") class {
    greet(): string {
        return "hello";
    }
};

const Methods = class Methods {
    @shout greet(): string {
        return "quiet";
    }
};

{
    using Disposed = @tagged("disposed") class {
        static [Symbol.dispose](): void {
            log.push("disposed");
        }
    };
    log.push(`using ${Disposed.name}`);
}

console.log(Named.name, Declared.name, Methods.name);
console.log((new Named() as { tag?: string }).tag, (new Declared() as { tag?: string }).tag);
console.log(Named.self() === Named, new Declared().greet(), new Methods().greet());
console.log(log.join("\n"));
