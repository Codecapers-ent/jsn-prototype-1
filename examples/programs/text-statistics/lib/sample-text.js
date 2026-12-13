//
// Holds the text the report reads: a few paragraphs about compilers, with accented letters, an
// emoji and numbers, so the counts cover more than plain ASCII words.
//

//
// The text, with paragraphs separated by blank lines.
//
export const sampleText = `A compiler reads a program and writes another program. The first program
is the source; the second one is the target. Most compilers read text and write machine code, but a
compiler can write any language at all.

The front end of a compiler reads the source. It splits the text into tokens, and it builds a tree
from the tokens. The tree shows how the parts of the program nest. Did the parser find an error?
Then the compiler stops and points at the line, the column and the token.

The back end writes the target. It walks the tree, it picks instructions, and it lays the code out
in memory. A good back end keeps values in registers; a naïve one keeps every value on the stack.
Both work. One is faster, and the café down the road sells coffee to the people who write both 🙂.

In 1952 the first compiler turned a few lines of code into a program. Seventy years later, a level
racecar of a compiler can turn a million lines into a program in a second. Wow! Was it worth it?
Yes, it was.`
