// Mapped types with modifiers and key remapping
//
// Mapped Types: `{ [K in keyof T]: ... }`, `-readonly`, `?` and `as` remapping are erased.

type Mutable<Type> = { -readonly [Key in keyof Type]: Type[Key] }
type Getters<Type> = {
  [Key in keyof Type as `get${Capitalize<string & Key>}`]: () => Type[Key]
}
interface Person { readonly name: string; age: number }

const person: Mutable<Person> = { name: "Kim", age: 30 }
person.name = "Kai"
const getters: Getters<Person> = { getName: () => person.name, getAge: () => person.age }
console.log(getters.getName(), getters.getAge())
