import zlib from "node:zlib";

const text = "options and dictionaries ".repeat(10);
for (const level of [0, 1, 6, 9]) {
  const packed = zlib.deflateSync(text, { level });
  console.log(level, zlib.inflateSync(packed).toString() === text);
}
const dictionary = Buffer.from("options and dictionaries ");
const withDictionary = zlib.deflateSync(text, { dictionary });
console.log(zlib.inflateSync(withDictionary, { dictionary }).toString() === text);
try {
  zlib.inflateSync(withDictionary);
} catch (error) {
  console.log(error.code);
}
try {
  zlib.gzipSync(text, { level: 10 });
} catch (error) {
  console.log(error.code, error.message);
}
try {
  zlib.gunzipSync(Buffer.from("not gzip data"));
} catch (error) {
  console.log(error.code);
}
try {
  zlib.inflateSync(zlib.deflateSync(text), { maxOutputLength: 4 });
} catch (error) {
  console.log(error.code);
}
console.log(Object.keys(zlib).length, typeof zlib.createZipArchive);
