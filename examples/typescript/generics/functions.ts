//
// Uses type parameters on functions, which jsn erases: a generic function, constraints with
// `extends`, defaults, a `const` type parameter, a generic function expression and generator,
// generic methods of an object literal, and generic function, call and constructor types.
//

function first<T>(values: T[]): T | undefined {
    return values[0];
}

function pick<T extends object, K extends keyof T>(value: T, key: K): T[K] {
    return value[key];
}

function wrap<T = string>(value: T): { value: T } {
    return { value: value };
}

function tags<const T extends readonly string[]>(values: T): string {
    return values.join(",");
}

const twice = function <T>(value: T): [T, T] {
    return [value, value];
};

function* repeat<T>(value: T, count: number): Generator<T> {
    for (let index: number = 0; index < count; index += 1) {
        yield value;
    }
}

const store = {
    count<T>(values: T[]): number {
        return values.length;
    },
    get<T>(values: T[], index: number): T {
        return values[index];
    },
};

function apply<T, R>(value: T, change: <U extends T>(input: U) => R): R {
    return change(value);
}

function make<T>(maker: new () => T): T {
    return new maker();
}

function call<T>(callable: { <U>(input: U): U; label: string }, value: T): T {
    return callable(value);
}

const identity = Object.assign(function <U>(input: U): U {
    return input;
}, { label: "identity" });

console.log(first([3, 4, 5]), first([]));
console.log(pick({ name: "box", size: 2 }, "name"));
console.log(wrap(7).value, wrap("text").value);
console.log(tags(["a", "b", "c"]));
console.log(twice("go").join(" "));
console.log([...repeat("x", 3)].join(""));
console.log(store.count([1, 2, 3]), store.get(["p", "q"], 1));
console.log(apply(20, function <U extends number>(input: U): string {
    return "got " + input;
}));
console.log(make(Date) instanceof Date, call(identity, 42));
