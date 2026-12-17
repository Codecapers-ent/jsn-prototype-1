//
// The ZIP archive classes: entries are created, written into an archive
// and read back, with a directory, a symlink and an archive comment.
// node's own warning listener is taken off first, since the warning it
// writes holds the process's id, which differs from run to run; the
// warning is heard and printed instead.
//

import zlib from "node:zlib";

process.removeAllListeners("warning");
process.on("warning", warning => console.log("warning", warning.name));

const entry = zlib.ZipEntry.createSync(
  "hello.txt",
  Buffer.from("hello hello hello"),
  { comment: "a greeting", mode: 0o644 },
);
console.log(entry.name, entry.size, entry.method, entry.mode, entry.comment);
console.log(entry.contentSync().toString());
console.log(entry.isFile, entry.isDirectory, entry.isSymlink, entry.compressed);

const directory = zlib.ZipEntry.createSync("folder/", Buffer.alloc(0));
const link = zlib.ZipEntry.createSymlink("link.txt", "hello.txt");
console.log(directory.isDirectory, directory.mode, link.isSymlink, link.mode);
console.log(link.contentSync().toString());

const chunks = [...zlib.createZipArchiveSync(
  [directory, entry, link],
  { comment: "archive comment" },
)];
const archive = Buffer.concat(chunks);
const buffer = new zlib.ZipBuffer(archive);
console.log(buffer.size, buffer.comment, buffer.writable);
console.log([...buffer.keys()].join(","));
console.log(buffer.get("hello.txt").contentSync().toString());
console.log(buffer.has("missing.txt"));
try {
  buffer.get("missing.txt");
} catch (error) {
  console.log(error.code);
}
buffer.addSync("added.txt", Buffer.from("added later"));
console.log(buffer.size, [...buffer.keys()].join(","));
console.log(buffer.delete("added.txt"), buffer.size);
const rewritten = new zlib.ZipBuffer(buffer.toBufferSync());
console.log(rewritten.size, rewritten.comment);
console.log([...zlib.ZipEntry.read(archive)].map(item => item.name).join(","));
console.log(zlib.getMaxZipContentSize());
zlib.setMaxZipContentSize(5);
try {
  entry.contentSync();
} catch (error) {
  console.log(error.code);
}
zlib.setMaxZipContentSize(268435456);
console.log(entry.contentSync().length);
