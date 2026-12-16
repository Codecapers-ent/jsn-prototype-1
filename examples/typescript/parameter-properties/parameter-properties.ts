//
// Uses parameter properties, constructor parameters with `public`, `private`, `protected`,
// `readonly` or `override` before them, which jsn turns into fields set from the parameters at
// the start of the constructor: with defaults, in a derived class, where they are set after the
// call to `super`, after a directive prologue, and a parameter that is named `readonly`.
//

class Point {
    constructor(public x: number, private readonly y: number = 0) {
        "a directive";
        console.log("Point", this.x, this.y);
    }

    sum(): number {
        return this.x + this.y;
    }
}

class Point3 extends Point {
    constructor(x: number, protected z: number) {
        console.log("before super");
        super(x, 1);
        console.log("Point3", this.z);
    }

    total(): number {
        return this.sum() + this.z;
    }
}

class Labelled extends Point3 {
    constructor(override z: number, public label = "none") {
        "a directive";
        super(2, z);
    }
}

class Flags {
    constructor(readonly: boolean) {
        console.log("readonly is", readonly);
    }
}

const point = new Point(3);
const point3 = new Point3(4, 5);
const labelled = new Labelled(6);
new Flags(true);
console.log(point.sum(), point3.total(), labelled.label, labelled.total());
console.log(Object.keys(point).join(","), Object.keys(labelled).join(","));
