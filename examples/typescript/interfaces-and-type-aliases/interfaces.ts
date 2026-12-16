//
// Uses interfaces, which jsn erases: an interface with optional and `readonly` properties, one
// that extends two others, a generic interface with a default type argument, an exported
// interface and an interface used by name in annotations.
//

interface Point {
    readonly x: number;
    readonly y: number;
}

interface Named {
    name: string;
    label?: string;
}

interface Place extends Point, Named {
    visits: number;
}

interface Box<T = number> {
    value: T;
    describe(prefix: string): string;
}

export interface Range {
    start: number;
    end: number;
}

function distance(from: Point, to: Point): number {
    const dx: number = to.x - from.x;
    const dy: number = to.y - from.y;
    return Math.sqrt(dx * dx + dy * dy);
}

function show(place: Place): string {
    let text: string = place.name + " at " + place.x + "," + place.y;
    if (place.label !== undefined) {
        text += " (" + place.label + ")";
    }
    return text + " visited " + place.visits + " times";
}

function length(range: Range): number {
    return range.end - range.start;
}

const home: Place = { x: 0, y: 0, name: "home", visits: 12 };
const park: Place = { x: 3, y: 4, name: "park", label: "green", visits: 2 };
const box: Box = {
    value: 7,
    describe(prefix: string): string {
        return prefix + this.value;
    },
};
const word: Box<string> = {
    value: "seven",
    describe(prefix: string): string {
        return prefix + this.value.toUpperCase();
    },
};

console.log(show(home));
console.log(show(park));
console.log("distance", distance(home, park));
console.log(box.describe("number: "), word.describe("word: "));
console.log("range", length({ start: 4, end: 10 }));
