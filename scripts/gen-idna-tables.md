# gen-idna-tables.mjs

Writes `src/runtime/builtins/node-idna-tables.zig`, the Unicode tables `node-idna.zig` reads to turn an international domain name into the ASCII one.

```sh
node scripts/gen-idna-tables.mjs node-v26.15.0/deps/ada/ada.cpp
```

The tables are ada's own, the URL library inside node, which packs them compressed in `ada.cpp`. Get that file from the source release of the node version `mise.toml` pins (https://nodejs.org/dist/v26.15.0/node-v26.15.0.tar.xz), and run the script again when that version changes.

To write the file somewhere else, name it after the source.
