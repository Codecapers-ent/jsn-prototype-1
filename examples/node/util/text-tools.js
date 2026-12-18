// util.MIMEType, util.parseArgs and util.diff: parsing MIME types and command-line arguments,
// and the differences between two strings or arrays.
import util from "node:util";

const mime = new util.MIMEType("Text/HTML; charset=utf-8; q=1");
console.log(String(mime), mime.type, mime.subtype, mime.essence, JSON.stringify(mime));
console.log(mime.params.get("charset"), mime.params.has("q"), [...mime.params.keys()], [...mime.params]);
mime.subtype = "plain";
mime.params.set("charset", "latin1");
mime.params.delete("q");
console.log(String(mime));
try {
  new util.MIMEType("not a mime type");
} catch (error) {
  console.log(error.code, error.message);
}

const options = { verbose: { type: "boolean", short: "v" }, name: { type: "string", default: "none" }, tag: { type: "string", multiple: true } };
const parsed = util.parseArgs({ args: ["-v", "--tag", "a", "--tag=b", "file"], options, allowPositionals: true });
console.log(JSON.stringify(parsed));
console.log(JSON.stringify(util.parseArgs({ args: ["-v", "--", "--name"], options, allowPositionals: true, tokens: true })));
for (const args of [["--nope"], ["file"], ["--name"]]) {
  try {
    util.parseArgs({ args, options });
  } catch (error) {
    console.log(error.code, error.message);
  }
}

console.log(JSON.stringify(util.diff("abc", "abd")));
console.log(JSON.stringify(util.diff(["a", "b", "c"], ["a", "c", "d"])));

// Without args, parseArgs parses the program's own arguments, which the smoke test gives none of.
console.log(JSON.stringify(util.parseArgs({ strict: false, tokens: true })));
