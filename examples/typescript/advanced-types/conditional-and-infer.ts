//
// Uses conditional types and `infer`, which jsn erases: `T extends U ? X : Y`, conditional types
// nested in the false branch, a conditional type in brackets after `extends`, and `infer` with
// and without a constraint to pull a type out of an array, a promise or a function.
//

type Kind<T> = T extends string ? "text" : T extends number ? "number" : "other";
type Element<T> = T extends (infer E)[] ? E : never;
type Awaited2<T> = T extends Promise<infer V> ? V : T;
type Returned<F> = F extends (...args: never[]) => infer R ? R : undefined;
type FirstText<T> = T extends [infer H extends string, ...unknown[]] ? H : "none";
type Nested<T> = T extends (T extends string ? string : number) ? true : false;

function kind_of<T>(value: T): Kind<T> {
    if (typeof value === "string") {
        return "text" as Kind<T>;
    }
    if (typeof value === "number") {
        return "number" as Kind<T>;
    }
    return "other" as Kind<T>;
}

function first<T extends unknown[]>(values: T): Element<T> {
    return values[0] as Element<T>;
}

async function settle<T>(value: T): Promise<Awaited2<T>> {
    return (await value) as Awaited2<T>;
}

function call<F extends () => unknown>(run: F): Returned<F> {
    return run() as Returned<F>;
}

const head: FirstText<["ok", 1]> = "ok";
const same: Nested<string> = true;

console.log(kind_of("a"), kind_of(1), kind_of(true));
console.log(first([7, 8, 9]), first(["x", "y"]), call(() => 42), head, same);
settle(Promise.resolve("later")).then((value: string) => {
    console.log(value);
});
