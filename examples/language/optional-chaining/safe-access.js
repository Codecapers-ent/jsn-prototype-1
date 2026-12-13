// Reads deeply nested data that may be missing with optional chaining.
const company = {
  name: "Acme",
  ceo: { name: "Mia", contact: { email: "mia@example.com" } },
  departments: [{ name: "Sales", head: { name: "Joe" } }, { name: "Labs" }],
  describe() {
    return `${this.name} company`
  },
}

console.log(company.ceo?.contact?.email)
console.log(company.cfo?.contact?.email)
console.log(company.departments?.[0]?.head?.name)
console.log(company.departments?.[1]?.head?.name)
console.log(company.departments?.[5]?.name)
console.log(company.describe?.())
console.log(company.restructure?.())
console.log("this is kept:", company?.describe())

const noData = null
console.log(noData?.anything, noData?.[0], noData?.())
console.log("short circuit skips the whole chain:", noData?.deep.deeper.deepest)

let calls = 0
const count = () => ++calls
undefined?.[count()]
console.log("argument not evaluated:", calls)

const functions = { run: null }
console.log(functions.run?.("never runs"))

try {
  company.cfo.contact
} catch (error) {
  console.log("without optional chaining:", error.name)
}

function getCity(person) {
  return person?.address?.city ?? "unknown city"
}
console.log(getCity({ address: { city: "Oslo" } }), getCity({}), getCity(undefined))

const deleted = { inner: { value: 1 } }
delete deleted?.inner?.value
console.log("optional delete:", deleted.inner)
console.log("delete on a missing path returns", delete deleted?.nothing?.value)
