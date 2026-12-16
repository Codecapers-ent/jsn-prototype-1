//
// Uses TypeScript's class member modifiers, which jsn erases: `public`, `private`, `protected`,
// `readonly` and `override`, before and after `static`, on fields, methods and accessors. The
// members stay what they are without the modifiers, so a private field is still an own property.
//

class Counter {
    public name: string;
    private count: number = 0;
    protected readonly step: number;
    static readonly made: string[] = [];
    private static secret: number = 7;

    public constructor(name: string, step: number) {
        this.name = name;
        this.step = step;
        Counter.made.push(name);
    }

    public increment(): number {
        this.count += this.step;
        return this.count;
    }

    protected get current(): number {
        return this.count;
    }

    private static reveal(): number {
        return Counter.secret;
    }

    public static check(): number {
        return Counter.reveal();
    }

    public toString(): string {
        return this.name + "=" + this.current;
    }
}

class LoudCounter extends Counter {
    public override increment(): number {
        const value = super.increment();
        console.log("now", value);
        return value;
    }

    override toString(): string {
        return super.toString().toUpperCase();
    }
}

const counter = new LoudCounter("clicks", 2);
counter.increment();
counter.increment();
console.log(String(counter), Counter.check(), Counter.made.join(","));
console.log(Object.keys(counter).join(","));
console.log(Object.getOwnPropertyNames(Counter).sort().join(","));
