//
// Uses abstract classes, which jsn erases to ordinary classes: an abstract class with abstract
// methods, an abstract property and an abstract accessor, which leave nothing behind, and a
// `declare` field, which declares a type and adds no field. An exported abstract class and
// subclasses that give the abstract members their bodies.
//

abstract class Figure {
    abstract readonly kind: string;
    declare label: string;

    abstract area(): number;
    protected abstract get sides(): number;

    describe(): string {
        return this.kind + " with " + this.sides + " sides and area " + this.area();
    }
}

export abstract class Polygon extends Figure {
    get sides(): number {
        return this.lengths.length;
    }

    constructor(lengths: number[]) {
        super();
        this.lengths = lengths;
    }

    lengths: number[];
}

class Square extends Polygon {
    kind = "square";

    constructor(side: number) {
        super([side, side, side, side]);
    }

    area(): number {
        return this.lengths[0] * this.lengths[0];
    }
}

class Triangle extends Polygon {
    readonly kind: string = "triangle";

    area(): number {
        const [a, b, c] = this.lengths;
        const s = (a + b + c) / 2;
        return Math.sqrt(s * (s - a) * (s - b) * (s - c));
    }
}

const figures: Figure[] = [new Square(3), new Triangle([3, 4, 5])];
for (const figure of figures) {
    console.log(figure.describe());
}
console.log("label" in figures[0], Object.keys(figures[0]).join(","));
console.log(typeof Figure, Object.getOwnPropertyNames(Figure.prototype).join(","));
