//
// A drive's own current directory: path.resolve("C:file") starts from it, and process.chdir moves
// it. Only Windows has them.
//
import path from "node:path";

if (process.platform === "win32") {
    const start = process.cwd();
    const drive = start.slice(0, 2);
    console.log(path.resolve(`${drive}file`) === path.join(start, "file"));
    process.chdir("..");
    console.log(path.resolve(`${drive}file`) === path.join(process.cwd(), "file"));
    console.log(process.env[`=${drive}`] === process.cwd());
}
console.log(path.win32.resolve("C:\\folder", "C:file"), path.win32.resolve("Q:file"));
