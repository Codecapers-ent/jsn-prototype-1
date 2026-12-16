//
// Uses string enums, whose members map names to strings with no reverse mapping, an enum that
// mixes strings and numbers, members whose names are strings, an enum declared again to add
// members, and an enum declared inside a function, which is a `let` there.
//

enum Color {
    Red = "RED",
    Green = "GREEN",
    "Light Blue" = "LIGHT_BLUE",
}

enum Mixed {
    No = 0,
    Yes = "YES",
}

enum Color {
    Black = "BLACK",
}

function sizes(): string {
    enum Size {
        Small = 1,
        Large = Small * 10,
    }
    return Size[1] + " " + Size.Large + " " + Object.keys(Size).length;
}

console.log(Color.Red, Color.Green, Color["Light Blue"], Color.Black);
console.log(Object.entries(Color).map(([name, value]) => name + "=" + value).join(","));
console.log(Mixed.No, Mixed.Yes, Mixed[0], JSON.stringify(Mixed));
console.log(sizes());
