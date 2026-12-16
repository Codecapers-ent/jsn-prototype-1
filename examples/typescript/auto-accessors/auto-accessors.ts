//
// Uses auto-accessors, class members declared with `accessor`, which jsn turns into a private
// field that holds the value and a getter and a setter that read and write it: with and without
// an initializer, with a private name, a string name, a number name and a computed literal name,
// beside a private field with the name jsn would pick for the storage, erased when `abstract`,
// and inherited by a subclass, which can replace the getter and the setter.
//

abstract class Figure {
    abstract accessor sides: number;
    accessor name = "figure";

    describe(): string {
        return `${this.name} with ${this.sides} sides`;
    }
}

class Square extends Figure {
    accessor sides = 4;
    accessor #side: number;
    accessor "label": string = "square";
    accessor 7 = "seven";
    accessor ["kind"] = "flat";
    #area_accessor_storage = "a private field";
    accessor area!: number;

    constructor(side: number) {
        super();
        this.#side = side;
        this.area = side * side;
    }

    get side(): number {
        return this.#side;
    }

    storage(): string {
        return this.#area_accessor_storage;
    }
}

class Named extends Square {
    get name(): string {
        return "named";
    }

    set name(value: string) {
        console.log("set name to", value);
    }
}

const square = new Square(3);
console.log(square.describe(), square.side, square.area, square.label, square[7], square.kind);
square.name = "box";
square.sides = 5;
console.log(square.describe(), square.storage());
console.log(Object.keys(square).length, Object.getOwnPropertyNames(Square.prototype).join(","));
const descriptor = Object.getOwnPropertyDescriptor(Figure.prototype, "name");
console.log(typeof descriptor?.get, typeof descriptor?.set, descriptor?.enumerable);

const named = new Named(2);
named.name = "ignored";
console.log(named.describe());
