// Unpacks objects into variables with renaming, defaults, nesting and rest.
const user = {
  id: 7,
  name: "Grace",
  address: { city: "Arlington", zip: "22201" },
  roles: ["admin", "author"],
  settings: { theme: "dark" },
}

const { id, name } = user
console.log(id, name)

const { name: fullName, missing = "default value", settings: { theme, fontSize = 14 } } = user
console.log(fullName, missing, theme, fontSize)

const { address: { city }, roles: [firstRole] } = user
console.log(city, firstRole)

const { id: ignored, ...withoutId } = user
console.log(Object.keys(withoutId).join(","))

const key = "zip"
const { [key]: zipCode } = user.address
console.log("computed key:", zipCode)

let assignedLater
;({ name: assignedLater } = user)
console.log("assignment pattern:", assignedLater)

const target = {}
;({ id: target.identifier, name: target["label"] } = user)
console.log("into properties:", target.identifier, target.label)

const { length } = "hello"
console.log("from a string:", length)

const { valueNull = "used", valueUndefined = "used" } = { valueNull: null, valueUndefined: undefined }
console.log("defaults apply only to undefined:", valueNull, valueUndefined)

try {
  const { anything } = null
} catch (error) {
  console.log("destructuring null throws", error.name)
}
