// Const enums, enum members that refer to other members, and enums as types
//
// Enums: a const enum's members are inlined where they are used.

const enum Flags { None = 0, Read = 1 << 0, Write = 1 << 1, All = Read | Write }
enum FileAccess {
  None,
  Read = 1 << 1,
  Write = 1 << 2,
  ReadWrite = Read | Write,
  Size = "abc".length,
}

function can(access: Flags, flag: Flags): boolean {
  return (access & flag) === flag
}

const access: Flags = Flags.Read | Flags.Write
console.log(can(access, Flags.Write), Flags.All, FileAccess.ReadWrite, FileAccess.Size)
console.log(FileAccess[FileAccess.ReadWrite])
