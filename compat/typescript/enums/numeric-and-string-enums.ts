// Numeric, string and heterogeneous enums, with reverse mappings
//
// Enums: an enum becomes an object at run time, with a reverse mapping for numeric members.

enum Direction { Up = 1, Down, Left = Up * 10, Right = "R".length + 30 }
enum Answer { Yes = "YES", No = "NO" }
enum Mixed { None, Label = "label" }

console.log(Direction.Down, Direction[2], Direction.Left, Direction.Right)
console.log(Answer.No, Object.keys(Answer).join(","), Mixed.None, Mixed.Label)
console.log(JSON.stringify(Direction))
