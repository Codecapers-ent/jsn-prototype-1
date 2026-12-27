// Behaviour: bun:bundle's feature, for a flag that is off
//
// A feature flag that no build turned on is false.
//

import { feature } from "bun:bundle"

if (feature("SOMETHING")) {
  console.log("on")
} else {
  console.log("off")
}
