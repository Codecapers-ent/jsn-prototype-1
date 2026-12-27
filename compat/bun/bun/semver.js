// Behaviour: Bun.semver, ranges and order
//
// Checks versions against ranges and sorts them.
//

const { satisfies, order } = Bun.semver
for (const [version, range] of [["1.2.3", "^1.0.0"], ["2.0.0", "~1.2"], ["1.0.0-beta.1", "^1.0.0"],
  ["3.1.4", ">=3 <4"], ["1.5.0", "1.x || 2.x"], ["1.0.0", "*"]]) {
  console.log(version, range, satisfies(version, range))
}
console.log(["1.10.0", "1.2.0", "1.0.0", "1.0.0-alpha"].sort(order).join())
