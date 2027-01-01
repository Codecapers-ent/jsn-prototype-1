//
// The options of createHash and crypto.hash: an output length for a shake algorithm, and the
// cSHAKE options functionName and customization, which node's OpenSSL refuses.
//
import { createHash, hash } from "node:crypto";

function show(make) {
    try {
        console.log(make());
    } catch (error) {
        console.log(error.name, error.code, error.message);
    }
}

const bytes = Buffer.from("name");
const shake = { outputLength: 8 };

for (const options of [shake, { ...shake, functionName: bytes }, { ...shake, customization: bytes }]) {
    show(() => createHash("shake128", options).update("x").digest("hex"));
    show(() => hash("shake256", "x", options));
}
show(() => createHash("sha256", { outputLength: 32, customization: bytes }));
show(() => createHash("shake128", { ...shake, customization: 5 }));
show(() => createHash("shake128", { ...shake, functionName: Buffer.from([65, 0]) }));

// A length of its own is fine for any algorithm, and another only for shake.
show(() => createHash("sha256", { outputLength: 32 }).update("x").digest("hex"));
show(() => createHash("sha256", { outputLength: 31 }));
show(() => createHash("shake128", { outputLength: 1.5 }));
show(() => hash("sha256", "x", { outputLength: 31 }));
show(() => hash("sha256", "x", { outputEncoding: "base64", outputLength: 32 }));
show(() => hash("sha256", "x", null));

// A copy has the algorithm's own length unless it is given one.
show(() => createHash("shake256", shake).update("x").copy({ outputLength: 4 }).digest("hex"));
