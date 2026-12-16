//
// Uses overload signatures on functions, which jsn erases: a function declared with several
// signatures and one implementation, an exported overloaded function, and an overloaded async
// function and generator. Only the implementation runs.
//

function describe(value: string): string;
function describe(value: number): string;
function describe(value: boolean, loud: boolean): string;
function describe(value: string | number | boolean, loud?: boolean): string {
    if (typeof value === "boolean") {
        if (loud) {
            return "BOOLEAN " + value;
        }
        return "boolean " + value;
    }
    return typeof value + " " + value;
}

export function pair(a: number): [number, number];
export function pair(a: string): [string, string];
export function pair(a: number | string): [number | string, number | string] {
    return [a, a];
}

async function later(value: number): Promise<number>;
async function later(value: string): Promise<string>;
async function later(value: number | string): Promise<number | string> {
    return value;
}

function repeat(value: string, times: number): Generator<string>;
function* repeat(value: string, times: number) {
    for (let i = 0; i < times; i += 1) {
        yield value;
    }
}

console.log(describe("hi"));
console.log(describe(3));
console.log(describe(true, true), describe(false, false));
console.log(pair(1).join(","), pair("x").join(","));
console.log([...repeat("ab", 3)].join(""));
console.log(typeof describe, describe.length, pair.length);
later(5).then(function (value: number) {
    console.log("later", value);
});
later("five").then(function (value: string) {
    console.log("later", value);
});
