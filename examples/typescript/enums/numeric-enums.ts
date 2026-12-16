//
// Uses numeric enums, which jsn builds into an object that maps each name to its number and each
// number back to its name: members numbered from 0, members after one with a value counting on
// from it, members computed from earlier members and from constants, a `const enum`, which the
// TypeScript compiler builds the same way when it reads one file at a time, and an exported enum.
//

enum Direction {
    Up,
    Down,
    Left = 10,
    Right,
}

const enum Flag {
    None = 0,
    Read = 1 << 0,
    Write = 1 << 1,
    ReadWrite = Read | Write,
}

const base = 100;

export enum Status {
    Active = base + 1,
    Inactive = Active * 2,
    Archived = -Inactive,
}

console.log(Direction.Up, Direction.Down, Direction.Left, Direction.Right);
console.log(Direction[0], Direction[11], Direction[5]);
console.log(Object.keys(Direction).join(","));
console.log(Flag.ReadWrite, (Flag.Read & Flag.ReadWrite) !== 0, Flag.None);
console.log(Status.Active, Status.Inactive, Status.Archived, Status[-202]);

function describe(direction: Direction): string {
    switch (direction) {
        case Direction.Up:
        case Direction.Down:
            return "vertical " + Direction[direction];
        default:
            return "horizontal " + Direction[direction];
    }
}

console.log(describe(Direction.Down), describe(Direction.Right));
