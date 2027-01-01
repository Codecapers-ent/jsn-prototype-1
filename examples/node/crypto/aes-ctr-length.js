//
// The `length` of AES-CTR's parameters: that many of the counter's last bits count, and go round
// to zero while the bits before them stay.
//
const { subtle } = globalThis.crypto;
const key = await subtle.importKey("raw", new Uint8Array(16).fill(7), "AES-CTR", true, ["encrypt", "decrypt"]);
const full = new Uint8Array(16).fill(255);
const lines = [];

for (const length of [1, 2, 7, 8, 9, 64, 127, 128]) {
    const algorithm = { name: "AES-CTR", counter: full, length };
    const encrypted = await subtle.encrypt(algorithm, key, new Uint8Array(32));
    const decrypted = new Uint8Array(await subtle.decrypt(algorithm, key, encrypted));
    lines.push(`${length} ${Buffer.from(encrypted).toString("hex")} ${decrypted.every((byte) => byte === 0)}`);
}

async function show(parameters, size) {
    try {
        const made = await subtle.encrypt({ name: "AES-CTR", ...parameters }, key, new Uint8Array(size));
        lines.push(`made ${made.byteLength}`);
    } catch (error) {
        lines.push(`${error.name} ${error.message}`);
    }
}

// As many blocks as the counter has values, and one more.
await show({ counter: full, length: 2 }, 64);
await show({ counter: full, length: 2 }, 65);
for (const length of [0, 129, 256, "8", "x", undefined]) {
    await show({ counter: full, length }, 16);
}
await show({ counter: new Uint8Array(15), length: 8 }, 16);
console.log(lines.join("\n"));
