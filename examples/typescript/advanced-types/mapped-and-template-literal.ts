//
// Uses mapped types, template literal types, `unique symbol` and computed names in object types,
// which jsn erases: `[K in keyof T]` with `readonly`, `?` and their `+` and `-` forms, a key
// renamed with `as`, template literal types with substitutions, and `[Symbol.iterator]` as the
// name of a method in an object type.
//

type Point = { x: number; y: number };
type Frozen<T> = { readonly [K in keyof T]: T[K] };
type Loose<T> = { [K in keyof T]?: T[K] };
type Writable<T> = { -readonly [K in keyof T]-?: T[K] };
type Getters<T> = { [K in keyof T as `get_${string & K}`]: () => T[K] };
type Axis = "x" | "y";
type Label = `${Axis}-axis`;
type Range = `${number}..${number}`;

declare const marker: unique symbol;

type Countdown = { [Symbol.iterator](): Iterator<number> };

function getters(point: Point): Getters<Point> {
    return {
        get_x: () => point.x,
        get_y: () => point.y,
    };
}

function countdown(from: number): Countdown {
    return {
        [Symbol.iterator]() {
            let current: number = from;
            return {
                next(): IteratorResult<number> {
                    current -= 1;
                    if (current < 0) {
                        return { done: true, value: undefined };
                    }
                    return { done: false, value: current };
                },
            };
        },
    };
}

const frozen: Frozen<Point> = { x: 1, y: 2 };
const loose: Loose<Point> = { x: 3 };
const writable: Writable<Partial<Point>> = { x: 4, y: 5 };
const label: Label = "x-axis";
const range: Range = "1..10";
const accessors: Getters<Point> = getters({ x: 6, y: 7 });

console.log(frozen.x + frozen.y, loose.x, loose.y, writable.x * writable.y);
console.log(label, range, accessors.get_x(), accessors.get_y(), typeof marker);
console.log([...countdown(3)].join(","));
