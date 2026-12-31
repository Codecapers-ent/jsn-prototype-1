//
// The runtime's code for the text of URLs, for the compiler: the WHATWG URL parser and the reading of
// data: URLs. build.zig gives it to the compiler as the module `url_syntax`, so a specifier that is a
// URL means the same as the program compiles and as it runs. Neither has any runtime state.
//

pub const parser = @import("builtins/node-url-parser.zig");
pub const data_url = @import("data-url.zig");
