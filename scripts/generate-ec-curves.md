# generate-ec-curves.py

Writes `src/runtime/builtins/node-crypto-ec-curves.zig`, the elliptic curves `node:crypto`'s `getCurves` lists and `ECDH` works on, from OpenSSL's own source. node v26.15.0 links OpenSSL 3.5.10, so the curves, their parameters, their names and the order `getCurves` gives them in come from that release's `crypto/ec/ec_curve.c` and `include/openssl/obj_mac.h`. [crypto.md](../docs/crypto.md#ecdh) explains how ECDH uses the table.

```sh
curl -sSL https://github.com/openssl/openssl/releases/download/openssl-3.5.10/openssl-3.5.10.tar.gz | tar -xz -C /tmp
scripts/generate-ec-curves.py /tmp/openssl-3.5.10 src/runtime/builtins/node-crypto-ec-curves.zig
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<openssl source folder>` | Yes | The folder of an OpenSSL source tree, which holds `crypto/ec/ec_curve.c` and `include/openssl/obj_mac.h`. |
| `<output file>` | Yes | The Zig file to write. |

It reads the curve list OpenSSL builds outside its FIPS module, the second `curve_list` in `ec_curve.c`, taking each curve once where an `#if` gives it two entries, and each curve's data: the field's prime or polynomial, a, b, the base point, the order and the cofactor, after the seed some curves carry. It names each curve by its short name (`SN_` in `obj_mac.h`), gives its OpenSSL number and the DER bytes of its object identifier, worked out from the `OBJ_` macros, empty for the two Oakley curves, which have none, and sorts the curves by name in byte order, as node's `getCurves` sorts them. It also writes the short name of every OpenSSL object, sorted by byte, because node tells a name that names no object (`ERR_CRYPTO_INVALID_CURVE`) from one that names an object that is no curve (`ERR_CRYPTO_OPERATION_FAILED`).

Run it again, rather than editing the output, when node moves to another OpenSSL release. Then check that the curve names match `node -e 'console.log(require("crypto").getCurves().join("\n"))'` and that `node-crypto-ec.test.zig`'s vectors, which node made, still pass. It exits with code 2 and its usage when given other than two arguments.
