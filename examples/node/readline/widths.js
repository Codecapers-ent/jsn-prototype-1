//
// How many columns characters take when readline places the cursor.
//
import readline from "node:readline";
import { PassThrough } from "node:stream";

const rl = readline.createInterface({ input: new PassThrough(), output: new PassThrough(), terminal: true });
rl.output.columns = 20;
const texts = ["abc", "日本語", "ｆｕｌｌ", "ﾊﾝｶｸ", "e\u0301", "ก็", "ကို", "नि", "\u{1f600}", "\u{1f44d}\u{1f3fd}", "👨‍👩‍👧", "❤️", "★", "©", "½", "\u00ad", "\u200b\u2060", "\u{1f004}",
    "⌚", "☕", "\u{20000}", "한국", "ᄀ", "ᅡ", "\u{e0001}", "\u{1f1e6}", "ｱﾞ", "a\tb", "日".repeat(11), "a" + "日".repeat(10)];
for (const text of texts) {
    rl.setPrompt(text);
    rl.line = "";
    rl.cursor = 0;
    const { cols, rows } = rl.getCursorPos();
    console.log(JSON.stringify(text), cols, rows);
}
rl.close();
