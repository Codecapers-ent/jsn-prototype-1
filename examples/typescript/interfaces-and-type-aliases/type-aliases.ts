//
// Uses type aliases, which jsn erases: aliases of unions, literals, tuples, object and function
// types, a generic alias with a constrained type parameter, an exported alias and a variable
// named `type`, which stays a variable.
//

type Id = number | string;
type Direction = "up" | "down";
type Pair<T> = [T, T];
type Mapper<T extends number | string> = (value: T) => T;
type Score = {
    readonly player: string;
    points: number;
};
export type Board = Score[];

function format(id: Id): string {
    if (typeof id === "number") {
        return "#" + id;
    }
    return id;
}

function move(position: number, direction: Direction): number {
    if (direction === "up") {
        return position + 1;
    }
    return position - 1;
}

function swap(pair: Pair<string>): Pair<string> {
    return [pair[1], pair[0]];
}

function total(board: Board): number {
    let sum: number = 0;
    for (const score of board) {
        sum += score.points;
    }
    return sum;
}

const double: Mapper<number> = function (value: number): number {
    return value * 2;
};
const board: Board = [
    { player: "ann", points: 3 },
    { player: "bo", points: 5 },
];
let type: string = "kept";
type = type + " as a variable";

console.log(format(42), format("abc"));
console.log(move(move(0, "up"), "up"), move(0, "down"));
console.log(swap(["left", "right"]).join(" "));
console.log("total", total(board), "double", double(21));
console.log(type);
