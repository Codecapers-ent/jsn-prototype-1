// Merging namespaces with classes, functions and enums
//
// Declaration Merging: a namespace adds properties to the class, function or enum it merges with.

class Album {
  label = Album.defaultLabel()
}
namespace Album {
  export function defaultLabel(): string {
    return "independent"
  }
}

function buildLabel(name: string): string {
  return buildLabel.prefix + name
}
namespace buildLabel {
  export let prefix = "Hello, "
}

enum Color { Red = 1, Blue = 4 }
namespace Color {
  export function mix(): number {
    return Color.Red + Color.Blue
  }
}

interface Box { height: number }
interface Box { width: number }
const box: Box = { height: 2, width: 3 }

console.log(new Album().label, buildLabel("Sam"), Color.mix(), box.height * box.width)
