//
// Uses static auto-accessors, which read and write their field through the class's name, so a
// subclass reaches the class's own field through them, in a class declaration and in a named
// class expression.
//

class Counter {
    static accessor count = 0;
    static accessor #step = 1;

    static increment(): number {
        Counter.count += Counter.#step;
        return Counter.count;
    }

    static set step(value: number) {
        Counter.#step = value;
    }
}

class SubCounter extends Counter {}

console.log(Counter.increment(), Counter.increment());
Counter.step = 10;
console.log(SubCounter.increment(), SubCounter.count, Counter.count);
SubCounter.count = 100;
console.log(Counter.count, Object.hasOwn(SubCounter, "count"));

const Registry = class Registry {
    static accessor names: string[] = [];

    static add(name: string): void {
        Registry.names = [...Registry.names, name];
    }
};

Registry.add("first");
Registry.add("second");
console.log(Registry.names.join(" and "));
