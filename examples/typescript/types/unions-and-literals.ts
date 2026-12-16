//
// Uses union, intersection and literal types, which jsn erases: a parameter that takes one of
// several types, string and number literals as types, `null` and `undefined` in a union, and
// `typeof` to tell the members apart at run time.
//

function describe(value: string | number | boolean | null): string {
    if (value === null) {
        return "nothing";
    }
    if (typeof value === "string") {
        return "the text " + value;
    }
    if (typeof value === "number") {
        return "the number " + value.toFixed(1);
    }
    return value ? "yes" : "no";
}

function move(direction: "left" | "right", steps: 1 | 2 | 3): number {
    if (direction === "left") {
        return -steps;
    }
    return steps;
}

function first(items: string[], fallback: string | undefined): string | undefined {
    if (items.length > 0) {
        return items[0];
    }
    return fallback;
}

function merge(a: { x: number }, b: { y: number }): { x: number } & { y: number } {
    return { x: a.x, y: b.y };
}

console.log(describe("hi"), describe(2), describe(true), describe(null));
console.log(move("left", 2), move("right", 3));
console.log(first([], "none"), first(["a", "b"], undefined), first([], undefined));
const point: { x: number } & { y: number } = merge({ x: 1 }, { y: 2 });
console.log(point.x + point.y);

let state: | "idle" | "busy" = "idle";
state = "busy";
console.log(state);
