//
// Uses TypeScript's kinds of parameters, which jsn erases to JavaScript's: optional parameters
// with `?`, an optional parameter with a type annotation and a default, a rest parameter with
// a type annotation, and the `this` parameter, which says what `this` is and is no parameter.
//

function greet(name: string, greeting?: string): string {
    if (greeting === undefined) {
        return "Hello, " + name;
    }
    return greeting + ", " + name;
}

function total(start: number, ...amounts: number[]): number {
    let sum = start;
    for (const amount of amounts) {
        sum += amount;
    }
    return sum;
}

function scaled(value: number, factor?: number, offset: number = 0): number {
    return value * (factor ?? 1) + offset;
}

interface Box {
    width: number;
    height: number;
}

function area(this: Box): number {
    return this.width * this.height;
}

function resize(this: Box, by: number, ...extra: number[]): Box {
    return { width: this.width * by, height: this.height * by + extra.length };
}

function only(this: void) {
    return typeof this;
}

const box: Box = { width: 2, height: 5 };
console.log(greet("Sam"), greet("Kim", "Hi"));
console.log(total(1), total(1, 2, 3), scaled(4), scaled(4, 2, 1));
console.log(area.call(box), area.length, resize.length, greet.length, scaled.length);
console.log(JSON.stringify(resize.call(box, 3, 9, 9)), only());
console.log([1, 2, 3].map(function (this: number, item: number) {
    return item * this;
}, 10).join(","));
