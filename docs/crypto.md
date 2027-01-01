# Cryptography: node:crypto and the Web Crypto API

`node:crypto`, in `src/runtime/builtins/node-crypto.zig`, is node's cryptography module written in Zig, with the algorithm core in `src/runtime/builtins/node-crypto-core.zig`. A program imports it as `node:crypto` or by the bare name `crypto`. The same file gives the Web Crypto globals `crypto`, `Crypto`, `SubtleCrypto` and `CryptoKey`, so `crypto.webcrypto` is the global `crypto` object and `crypto.subtle` is its `SubtleCrypto` instance, as node's are.

## What it gives

Random values: `randomBytes`, `randomFill` and `randomFillSync`, `randomInt`, `randomUUID` and `randomUUIDv7`, and `getRandomValues` on the module and on the global `crypto` object. Random bytes come from the platform layer, which reads the operating system's random source: `getrandom` on Linux, `arc4random_buf` on macOS and `BCryptGenRandom` on Windows.

Hashes and message codes: `createHash` and the one-shot `hash` for MD5, SHA-1, SHA-224, SHA-256, SHA-384, SHA-512, SHA-512/224, SHA-512/256, SHA3-224, SHA3-256, SHA3-384, SHA3-512, SHAKE128, SHAKE256, BLAKE2b-512, BLAKE2s-256 and RIPEMD-160, with node's aliases and case-insensitive names, `copy`, and digest encodings. `createHmac` gives the same algorithms as a keyed code. `timingSafeEqual` compares two views in time that does not depend on where they differ.

Key derivation: `pbkdf2` and `pbkdf2Sync`, `scrypt` and `scryptSync`, and `hkdf` and `hkdfSync`, with node's defaults, options and error codes.

Ciphers: `createCipheriv` and `createDecipheriv` for AES-128, AES-192 and AES-256 in CBC, CCM, CFB, CFB1, CFB8, CTR, ECB, GCM and OFB modes, the `aes128`, `aes192` and `aes256` names for CBC, and `chacha20` and `chacha20-poly1305`. Padding, `setAutoPadding`, associated data with `setAAD`, and authentication tags with `getAuthTag` and `setAuthTag` work as node's do, including the `authTagLength` option and CCM's `plaintextLength`. `getCipherInfo` gives node's mode, name, NID, key length, block size and initial vector length for these ciphers. `getHashes`, `getCiphers`, `getCurves` and `getMacs` give node's name lists, and `constants` holds node's constants object, with `getFips`, `setFips`, `setEngine` and `secureHeapUsed` giving node's answers for a build with no FIPS provider, no engines and no secure heap.

Secret keys: `createSecretKey`, `generateKey` and `generateKeySync` for HMAC and AES keys, the `KeyObject` class with `type`, `symmetricKeySize`, `export` in buffer and JWK forms, `equals` and `toCryptoKey`. `util.types.isKeyObject` and `util.types.isCryptoKey` recognise the keys this module makes.

The Web Crypto API: `crypto.getRandomValues`, `crypto.randomUUID` and `crypto.subtle` with `digest` for SHA-1, SHA-256, SHA-384 and SHA-512; `generateKey`, `importKey` and `exportKey` for HMAC and AES-GCM, AES-CTR, AES-CBC and AES-KW keys in raw and JWK forms, and for PBKDF2 and HKDF key material; `sign` and `verify` with HMAC; `encrypt` and `decrypt` with AES-GCM, AES-CTR and AES-CBC; `deriveBits` and `deriveKey` with PBKDF2 and HKDF; `wrapKey` and `unwrapKey` with AES-KW and the AES modes; and `SubtleCrypto.supports`.

Diffie-Hellman: `createDiffieHellman`, `createDiffieHellmanGroup` and `getDiffieHellman`, and the `DiffieHellman` and `DiffieHellmanGroup` classes, with node's groups `modp14` to `modp18`, as [Diffie-Hellman](#diffie-hellman) explains.

ECDH: `createECDH`, the `ECDH` class and `ECDH.convertKey`, on every curve `getCurves` lists, prime and binary, with keys in node's uncompressed, compressed and hybrid forms, as [ECDH](#ecdh) explains. `ecdh.setPublicKey` is left out, as node deprecates it (DEP0031).

The deprecated `fips`, `prng`, `pseudoRandomBytes` and `rng` properties are left out (DEP0093, DEP0115, DEP0116).

## How it works

The module splits in two. `node-crypto-core.zig` holds the algorithms as pure functions over byte slices: the hash functions, HMAC, PBKDF2, HKDF, scrypt, the AES block cipher, the cipher modes, ChaCha20-Poly1305, a constant-time comparison, an unbiased random integer below a range, and UUID formatting. It imports only the Zig standard library, which gives SHA-1, the SHA-2 and SHA-3 families, BLAKE2, MD5, AES-128 and AES-256, ChaCha20-Poly1305 and HMAC. AES-192, RIPEMD-160 and scrypt's ROMix are written in the core, since the standard library leaves them out. Known-answer tests from the standards documents cover every algorithm.

`node-crypto.zig` holds the JavaScript surface: argument checking with node's error codes and messages, the classes, and the conversion between JavaScript values and byte slices. Instance state lives in holder records in `WeakMap`s the shared state holds, as the other native modules keep theirs; the native hash, HMAC and cipher state sits in a native resource the holder records, which [garbage-collection.md](garbage-collection.md#native-resources) explains, so it is freed when the instance is digested or finished, or collected, or when the runtime ends.

```mermaid
flowchart LR
    program["Program: createHash('sha256')"] --> module["node:crypto<br/>node-crypto.zig"]
    module --> core["Algorithm core<br/>node-crypto-core.zig"]
    module --> platform["Platform layer<br/>random bytes"]
    core --> stdlib["Zig standard library<br/>std.crypto"]
```

The globals and the module share one state. The globals module `node:internal/globals/crypto` creates the state and the Web Crypto classes, and `node:crypto` reads that state and adds the classes that extend stream classes, `Hash`, `Hmac`, `Cipheriv`, `Decipheriv`, `Sign` and `Verify`. The globals module depends only on the error constructors and `DOMException`, because `node:util` holds every global module and `node:buffer` reaches `node:util`: a globals module reading `node:buffer` would read a module still evaluating. `Buffer`, the stream classes and `process` join the state when `node:crypto` evaluates.

Callback forms check their arguments in the turn that asks, as node's do, and queue the work on the immediate queue, so the callback happens after the current turn. The derivation itself runs when the queued work runs, where node runs it on its thread pool.

## Primes and Argon2

`checkPrime`, `checkPrimeSync`, `generatePrime` and `generatePrimeSync` are in `node-crypto-prime.zig`, a translation of node's `lib/internal/crypto/random.js`: its argument checks, in node's order, and what the C++ RandomPrimeJob and CheckPrimeJob check when they are made (an `add` with more bits than the size, a `rem` not below `add`). The numbers come from `node-crypto-bignum.zig`, which does what OpenSSL's BN_check_prime and BN_generate_prime_ex do for node over `std.math.big.int`: trial division by OpenSSL's table of the first 2048 primes, as many of them as OpenSSL tries for the size, then Miller-Rabin rounds, 64, or 128 above 2048 bits, repeated as node's `checks` option asks; a random start with its top two bits and its lowest bit set, stepped past small divisors as OpenSSL's probable_prime does, or stepped by `add` from a start that is `rem` modulo `add`; and for a safe prime, the same tests on (p - 1) / 2. A size OpenSSL refuses throws its ERR_OSSL_BN_BITS_TOO_SMALL error, and an `add` of zero its ERR_OSSL_BN_DIV_BY_ZERO, each with OpenSSL's message and its `library` and `reason` properties. The random bytes come from the platform layer, through `fill_from_runtime`.

`argon2` and `argon2Sync` are in `node-crypto-argon2.zig`, a translation of node's `lib/internal/crypto/argon2.js` with its `check`, which reads `secret` and `associatedData` twice, as node does. The tag comes from `argon2` in `node-crypto-core.zig`, over `std.crypto.pwhash.argon2`, which runs its lanes one after another on the failing Io, since the runtime has one thread. node calls argon2's callback with its job object as `this`; jsn has no job object, so `this` is undefined there.

The callback forms run their job on the immediate queue, as the other derivations do, and call back as node's jobs do: `generatePrime` and `checkPrime` with undefined and the result, `argon2` with null and the tag, or the error alone. `node-crypto-bignum.test.zig`, `node-crypto-prime.test.zig` and `node-crypto-argon2.test.zig` test them, with Argon2 tags node v26 gives.

## Diffie-Hellman

`node-crypto-dh.zig` translates node's `lib/internal/crypto/diffiehellman.js` (`DiffieHellman`, `DiffieHellmanGroup` and their prototype methods, under node's own function names such as `dhGenerateKeys`) and, natively, what its `internalBinding('crypto')` handles do: `src/crypto/crypto_dh.cc`, node's `DHPointer` in `deps/ncrypto`, and the OpenSSL 3.5 code those reach. A `DiffieHellman` object holds its handle under the module's `kHandle` symbol, as node's does, so `util.inspect` shows the same `Symbol(kHandle): DiffieHellman { verifyError: [Getter] }`; the handle is an instance of the binding's own `DiffieHellman` or `DiffieHellmanGroup` class, with the eight handle methods on its prototype and `verifyError` as its own accessor. The prime, generator and keys are kept as Buffers in a record the `dhHandles` WeakMap holds for the handle, so they are freed with it.

```mermaid
flowchart LR
    js["DiffieHellman.prototype.computeSecret<br/>(dhComputeSecret)"] -->|"this[kHandle].computeSecret(key)"| handle["binding handle<br/>handle_compute_secret_body"]
    handle --> record["dhHandles record:<br/>prime, generator, keys"]
    handle --> math["check_public_key, compute_secret<br/>over node-crypto-bignum.zig"]
```

What a person changing it must know:

- **Two kinds of handle.** A handle `getDiffieHellman` makes keeps its own numbers, as `DHPointer`'s `p_` and `g_` do with OpenSSL 3: its private key has exactly the group's bits (225 to 400, `GetDhGroupPrivateBits`), and it computes a secret with no checks beyond the public key's range. Any other handle works as an OpenSSL key: key generation and the secret fail for a prime outside 512 to 10000 bits, a secret of 1 or p - 1 fails, and the private key is what OpenSSL's `generate_key` makes: exactly bits(p) - 2 bits, or, for a prime and generator OpenSSL recognizes as one of its named groups (the MODP and FFDHE groups and the three RFC 5114 groups, `named_groups`), a key from 1 to below 2^N, N being the group's key length or twice the prime's security strength (`security_bits`, OpenSSL's `ossl_ifc_ffc_compute_security_bits`).
- **verifyError** is node's `CheckDhParams`: an even prime or one that is not prime, a generator outside 2 to p - 2, a prime below 512 bits and a prime whose (p - 1) / 2 is not prime each set node's bit, and a group or a recognized named group gives 0, as OpenSSL skips the checks for those. A prime above 32768 bits makes the check fail.
- **A size makes a safe prime** with the generator's remainder that OpenSSL's `dh_builtin_genparams` asks for (23 modulo 24 for 2, 59 modulo 60 for 5, 11 modulo 12 otherwise), through `generate_prime` in `node-crypto-bignum.zig`.
- **OpenSSL's error queue.** node throws an OpenSSL error from the oldest entry on OpenSSL's queue, and a failed parameter generation leaves its error there, so the next `createDiffieHellman` that throws an OpenSSL error reports that stale one, with its own error in `opensslErrorStack`. The module keeps a copy of the queue (`opensslErrors`) for its Diffie-Hellman errors: `push_dh_error` adds one, `throw_crypto_error` throws as `ThrowCryptoError` does, and the `ClearErrorOnReturn` of node's check, key generation and secret empties it. Only the Diffie-Hellman code uses this copy so far.
- **Messages from source text.** Where node's JavaScript would throw V8's TypeError for `this[kHandle].generateKeys` not being a function, the module writes V8's message from that same source text.
- **Left out:** the groups `modp1`, `modp2` and `modp5`, which node's documentation calls deprecated, give the unknown-group error, as [scope.md](scope.md) lists. A prime equal to the 1536-bit MODP prime is still recognized as OpenSSL's group, as OpenSSL does.

`node-crypto-dh.test.zig` tests the numbers and the classes, and `examples/node/crypto/diffie-hellman.js` checks them against node.

## ECDH

`createECDH`, the `ECDH` class and `ECDH.convertKey` are in `node-crypto-ecdh.zig`, a translation of the ECDH part of node's `lib/internal/crypto/diffiehellman.js` with what its binding does written natively from node's `src/crypto/crypto_ec.cc` and the `ECKeyPointer` code in `deps/ncrypto`. The curve arithmetic under it, which OpenSSL 3.5's `crypto/ec` does for node, is in `node-crypto-ec.zig`, and the curves are in `node-crypto-ec-curves.zig`, which `scripts/generate-ec-curves.py` writes from OpenSSL 3.5.10's `crypto/ec/ec_curve.c` and `include/openssl/obj_mac.h`: the 82 curves `getCurves` lists, with their parameters, and the short name of every OpenSSL object.

```mermaid
flowchart LR
    js["ECDH.prototype.computeSecret<br/>(dhComputeSecret)"] -->|"this[kHandle].computeSecret(key)"| handle["ECDH handle<br/>handle_compute_secret_body"]
    handle --> record["ecdhHandles record:<br/>curve, keys, validPair"]
    handle --> ec["node-crypto-ec.zig:<br/>decode, check_public,<br/>multiply_secret"]
    ec --> table["node-crypto-ec-curves.zig<br/>(generated from OpenSSL)"]
```

What a person changing it must know:

- **The JavaScript is node's.** `ECDH` makes a new object unless `this` is an `ECDH`, as node's `instanceof` check does, so `ECDH.call(anEcdh, curve)` sets that object's handle; `DiffieHellman` and `DiffieHellmanGroup` now check `this` the same way. `ECDH.prototype.computeSecret`, `setPrivateKey` and `getPrivateKey` are `DiffieHellman.prototype`'s own function objects, as node assigns them, so `dhComputeSecret` turns the string an ECDH handle returns for a key that is no point into `ERR_CRYPTO_ECDH_INVALID_PUBLIC_KEY`. `getFormat` gives OpenSSL's point conversion numbers, 2, 4 and 6.
- **Curve names are OpenSSL's short names.** A name is read as the C string `OBJ_sn2nid` reads, up to any NUL. A name no OpenSSL object has throws `ERR_CRYPTO_INVALID_CURVE`; the name of an object that is no curve, such as `SHA256` or `X25519`, throws `ERR_CRYPTO_OPERATION_FAILED` ("Failed to create key using named curve", or "Failed to get EC_GROUP" from `convertKey`). That is why the generated file holds every object's short name.
- **The handle's state** is a record in the `ecdhHandles` WeakMap: the curve's index, the private key as a Buffer of its minimal bytes (`getPrivateKey` is not padded, as node's is not), the public point uncompressed, and `validPair`, node's `has_valid_key_pair_`. `generateKeys` sets it, `setPrivateKey` clears it, and `computeSecret` runs ncrypto's `checkKey` when it is clear: the private key in [1, n - 1], the public point on the curve and equal to the private key times the base point, and `EVP_PKEY_public_check`, which for a curve whose cofactor is not 1 checks the point's order. OpenSSL takes no SM2 key into an EC key for ECDH, so an SM2 key fails that check with `ERR_CRYPTO_INVALID_KEYPAIR`, and a generated SM2 pair, which skips it, fails to compute a secret.
- **Encodings are OpenSSL's** (`EC_POINT_oct2point` and `point2oct`): a single 0 is the point at infinity; the compressed form's y comes from a square root (by Tonelli and Shanks when p is 1 modulo 4) over a prime field and from solving z^2 + z = b / x^2 + a + x over a binary one, where x = 0 gives y = sqrt(b) whatever the y bit; the hybrid form's y bit must match; every decoded point must be on the curve. A secret is the shared point's x, as many bytes as the field's degree takes.
- **The arithmetic** uses fixed arrays of 64-bit limbs, so nothing allocates. A prime field multiplies in Montgomery form; a binary field multiplies bit by bit and reduces a word at a time by the polynomial's three or five terms, as `BN_GF2m_mod_arr` does, which needs each polynomial's second term at least 64 below its degree, as every curve's is and `init` checks. Scalar multiplication is a Montgomery ladder (Jacobian coordinates over a prime field, López and Dahab's x-only ladder over a binary one) whose steps and swaps do not depend on the scalar's bits, with a secret scalar padded with n to one bit more than n, as `ec_scalar_mul_ladder` pads it. [security.md](security.md#ecdhs-curve-arithmetic-is-not-hardened-like-openssls) says where it falls short of OpenSSL.
- **Left out:** `ECDH.prototype.setPublicKey` and the handle's `setPublicKey`, which node deprecates (DEP0031), as [scope.md](scope.md) lists. So a handle's public key always comes from its private key.

`node-crypto-ec.test.zig` tests the arithmetic and checks keys, every encoding and a secret on all 82 curves against values node gave; `node-crypto-ecdh.test.zig` tests the classes; and `examples/node/crypto/ecdh.js` checks them against node.

AES-CTR in the Web Crypto API (`run_aes_ctr`) is node's `AES_CTR_Cipher`: the last `length` bits of the counter block count, and when they run out the rest of the data is a second part whose counter starts from zero. `createHash` and `crypto.hash` check the cSHAKE options `functionName` and `customization` and then refuse them, as node does, whose OpenSSL has no cSHAKE.

Deep equality (`node-comparisons.zig`) compares the parts of a `KeyObject` or a `CryptoKey` that no property shows. It gets them from `key_parts_body` through `rt.key_parts_hook`, which is set when the crypto classes are made, so a program without them doesn't hold them.

## What is not implemented yet

Asymmetric cryptography is not here yet. `generateKeyPair` and `generateKeyPairSync`, `createPrivateKey` and `createPublicKey`, `sign` and `verify`, `createSign` and `createVerify`, `privateEncrypt`, `privateDecrypt`, `publicEncrypt` and `publicDecrypt`, `diffieHellman`, `encapsulate` and `decapsulate`, and the `Sign`, `Verify` and `X509Certificate` classes hold node's names, lengths and prototype methods, and throw an error with code `ERR_NOT_IMPLEMENTED` when called. `Certificate` constructs as node's does; its methods throw the same error. `createMac` and `parsePKCS12` throw it too. The Web Crypto operations for asymmetric keys, `getPublicKey`, `encapsulateBits`, `encapsulateKey`, `decapsulateBits` and `decapsulateKey`, reject with a `NotSupportedError`, and `importKey` and `exportKey` in `pkcs8` and `spki` forms reject the same way.

The ciphers node lists beyond the implemented set, ARIA, Camellia, DES, SM4, the AES wrap, SIV, OCB, XTS and CTS forms, throw `ERR_NOT_IMPLEMENTED` from `createCipheriv` and `createDecipheriv`, and `getCipherInfo` gives `undefined` for them. The hashes SM3, the Keccak forms, `md5-sha1` and the truncated SHA-256 and SHA-512 forms node lists throw node's unsupported-digest errors.

## What differs from node

- Callback work runs on the immediate queue and does its work there, where node uses its thread pool. A large derivation holds the event loop while it runs, and its order against timers and immediates is the immediate queue's order.
- Node's deprecation warnings for constructing `Hash` and `Hmac` directly (DEP0179, DEP0181) and for SHAKE without `outputLength` (DEP0198) are not written.
- The global `crypto` is a value property, where node's is a getter. The module's `webcrypto`, `subtle` and `getRandomValues` properties are getters, as node's are.
- `util.types.isKeyObject` and `isCryptoKey` read brand symbols this module defines on the keys it makes, so `Object.getOwnPropertySymbols` on a key gives that symbol, where node's keys give none.
