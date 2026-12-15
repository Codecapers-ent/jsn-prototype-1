// Template literal types and intrinsic string types
//
// Template Literal Types: `${A}_${B}` types and Uppercase are erased.

type Lang = "en" | "ja"
type Id = "welcome" | "goodbye"
type Key = `${Lang}_${Id}`
type Loud<Text extends string> = Uppercase<Text>

const keys: Key[] = ["en_welcome", "ja_goodbye"]
function shout<Text extends string>(text: Text): Loud<Text> {
  return text.toUpperCase() as Loud<Text>
}
console.log(keys.join(" "), shout("hey"))
