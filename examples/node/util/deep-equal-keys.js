//
// Deep equality of KeyObjects and CryptoKeys: the key material and everything else a key holds
// count, though no property shows them.
//
import assert from "node:assert";
import { createSecretKey } from "node:crypto";
import { isDeepStrictEqual } from "node:util";

const first = createSecretKey(Buffer.from("first key"));
console.log(isDeepStrictEqual(first, createSecretKey(Buffer.from("first key"))));
console.log(isDeepStrictEqual(first, createSecretKey(Buffer.from("other key"))));
console.log(isDeepStrictEqual(first, {}), isDeepStrictEqual({ key: first }, { key: first }));
assert.notDeepEqual(first, createSecretKey(Buffer.from("other key")));

const { subtle } = globalThis.crypto;
const make = (byte, name, extractable, usages) =>
    subtle.importKey("raw", new Uint8Array(16).fill(byte), name, extractable, usages);
const key = await make(1, "AES-CTR", true, ["encrypt", "decrypt"]);
const others = {
    same: await make(1, "AES-CTR", true, ["decrypt", "encrypt"]),
    bytes: await make(2, "AES-CTR", true, ["encrypt", "decrypt"]),
    algorithm: await make(1, "AES-CBC", true, ["encrypt", "decrypt"]),
    extractable: await make(1, "AES-CTR", false, ["encrypt", "decrypt"]),
    usages: await make(1, "AES-CTR", true, ["encrypt"]),
    "secret key": first,
};
for (const [name, other] of Object.entries(others)) {
    console.log(name, isDeepStrictEqual(key, other), isDeepStrictEqual(other, key));
}
