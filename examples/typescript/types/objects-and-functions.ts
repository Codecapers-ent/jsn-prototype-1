//
// Uses object types, function types and type predicates, which jsn erases: properties that are
// optional or `readonly`, method and index signatures, a function as a parameter with its own
// type, a call signature, `keyof` and `typeof` in a type, indexed access types and a function
// that returns `value is string`.
//

function area(shape: { readonly width: number; height?: number }): number {
    if (shape.height === undefined) {
        return shape.width * shape.width;
    }
    return shape.width * shape.height;
}

function apply(values: number[], change: (value: number, index: number) => number): number[] {
    const result: number[] = [];
    for (let index: number = 0; index < values.length; index += 1) {
        result.push(change(values[index], index));
    }
    return result;
}

function is_text(value: unknown): value is string {
    return typeof value === "string";
}

const counter: { count: number; add(amount: number): void } = {
    count: 0,
    add(amount: number): void {
        this.count += amount;
    },
};

const totals: { [name: string]: number } = {};
totals["north"] = 4;
totals["south"] = 6;

const settings = { volume: 3, muted: false };
function read_setting(key: keyof typeof settings): number | boolean {
    return settings[key];
}

const volume: (typeof settings)["volume"] = 7;
const greet: { (name: string): string } = function (name: string): string {
    return "hello " + name;
};

console.log(area({ width: 3 }), area({ width: 2, height: 5 }));
console.log(apply([1, 2, 3], function (value: number, index: number): number {
    return value * 10 + index;
}).join(" "));
console.log(is_text("a"), is_text(1));
counter.add(2);
counter.add(3);
console.log(counter.count, totals["north"] + totals["south"]);
console.log(read_setting("volume"), read_setting("muted"), volume, greet("ada"));
