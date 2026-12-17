//
// Tests node-brotli-core.zig against streams Node.js v26.15.0 produced with
// zlib.brotliCompressSync at qualities 0, 1, 5 and 11, over empty, short,
// repeated, dictionary-heavy, random-looking, binary, UTF-8, mixed and
// 100-kilobyte inputs, plus window-size variants, a dictionary-word stream,
// metadata meta-blocks, stored streams the encoder writes, invalid streams,
// output limits and allocation failures. The compressed bytes are embedded
// as hexadecimal text and the expected outputs are rebuilt by the helpers
// here, so each vector checks the decoder against Node.js byte for byte.
//
const std = @import("std");
const core = @import("node-brotli-core.zig");

const testing = std.testing;
const assert = std.debug.assert;

//
// Names the expected input a vector decompresses to, so the vector table
// stays a list of compressed bytes and the helpers rebuild each output.
//
const InputKind = enum {
    empty,
    letter_a,
    hello,
    dictionary_phrase,
    dictionary_small,
    random_looking,
    text_100k,
    zeros_100k,
    utf8_text,
    binary_pattern,
    mixed_segments,
};

//
// Copies text repeat_count times into a newly allocated slice the caller
// frees, for the expected inputs that are one phrase repeated.
//
fn repeated_text(gpa: std.mem.Allocator, text: []const u8, repeat_count: usize) ![]u8 {
    assert(text.len >= 1);
    assert(repeat_count >= 1);

    const result = try gpa.alloc(u8, text.len * repeat_count);
    var repeat_index: usize = 0;
    while (repeat_index < repeat_count) {
        const start = repeat_index * text.len;
        @memcpy(result[start .. start + text.len], text);
        repeat_index += 1;
    }
    assert(result.len == text.len * repeat_count);
    return result;
}

//
// Rebuilds the expected output for one input kind exactly as the Node.js
// script that produced the vectors built it, in a slice the caller frees.
// The random-looking input uses a linear congruential generator with the
// same constants in both places, and the 100-kilobyte text is numbered
// lines cut at exactly 100000 bytes.
//
fn build_expected_input(gpa: std.mem.Allocator, kind: InputKind) ![]u8 {
    assert(@intFromEnum(kind) <= @intFromEnum(InputKind.mixed_segments));
    if (kind == .empty) {
        return gpa.alloc(u8, 0);
    }
    if (kind == .letter_a) {
        return repeated_text(gpa, "a", 1);
    }
    if (kind == .hello) {
        const phrase = "hello hello hello, brotli brotli brotli! " ++
            "The quick brown fox jumps over the lazy dog. ";
        return repeated_text(gpa, phrase, 4);
    }
    if (kind == .dictionary_phrase) {
        const phrase = " the of and to in is you that it he was for on are as " ++
            "with his they I ";
        return repeated_text(gpa, phrase, 3);
    }
    if (kind == .dictionary_small) {
        return repeated_text(gpa, " the of and to in is ", 1);
    }
    if (kind == .random_looking) {
        const result = try gpa.alloc(u8, 1024);
        var state: u64 = 123456789;
        for (result) |*byte| {
            state = (state * 1103515245 + 12345) & 0x7fffffff;
            byte.* = @intCast(32 + ((state >> 8) & 63));
        }
        assert(result.len == 1024);
        return result;
    }
    if (kind == .text_100k) {
        const result = try gpa.alloc(u8, 100000);
        var written: usize = 0;
        var line_index: usize = 0;
        while (written < result.len) {
            var line_buffer: [160]u8 = undefined;
            const line = try std.fmt.bufPrint(
                &line_buffer,
                "Line {d}: the quick brown fox jumps over the lazy dog {d} " ++
                    "times, and then runs through the forest to the river.\n",
                .{ line_index, line_index % 97 },
            );
            const copy_length = @min(line.len, result.len - written);
            @memcpy(result[written .. written + copy_length], line[0..copy_length]);
            written += copy_length;
            line_index += 1;
        }
        assert(written == 100000);
        return result;
    }
    if (kind == .zeros_100k) {
        const result = try gpa.alloc(u8, 100000);
        @memset(result, 0);
        assert(result[0] == 0);
        assert(result[result.len - 1] == 0);
        return result;
    }
    if (kind == .utf8_text) {
        const phrase = "héllo wörld — ünïcode ☃ snowman, " ++
            "日本語テキスト、emoji 😀 test. ";
        return repeated_text(gpa, phrase, 50);
    }
    if (kind == .binary_pattern) {
        const result = try gpa.alloc(u8, 8192);
        for (result, 0..) |*byte, index| {
            const value = index * index + index / 7;
            byte.* = @intCast(value % 256);
        }
        assert(result.len == 8192);
        return result;
    }
    assert(kind == .mixed_segments);
    const result = try gpa.alloc(u8, 240000);
    const phrase = "the quick brown fox jumps over the lazy dog and runs " ++
        "to the river. ";
    const snow_phrase = "snowman ☃ and emoji 😀 and café — ";
    var index: usize = 0;
    while (index < 60000) {
        result[index] = phrase[index % phrase.len];
        result[60000 + index] = @intCast('0' + (index % 10));
        result[120000 + index] = @intCast('A' + (index % 26));
        result[180000 + index] = snow_phrase[index % snow_phrase.len];
        index += 1;
    }
    assert(result.len == 240000);
    return result;
}

//
// Decodes a hexadecimal string into a newly allocated slice the caller
// frees, the form the compressed vectors are embedded in.
//
fn bytes_from_hex(gpa: std.mem.Allocator, hex: []const u8) ![]u8 {
    assert(hex.len % 2 == 0);
    assert(hex.len >= 2);

    const result = try gpa.alloc(u8, hex.len / 2);
    errdefer gpa.free(result);
    const decoded = try std.fmt.hexToBytes(result, hex);
    assert(decoded.len == result.len);
    return result;
}

//
// Holds one compressed vector: the expected input it decompresses to, the
// Node.js quality that produced it, and the compressed bytes as hexadecimal
// text. A quality of 5 with a window note in the table comment marks the
// window-size variants.
//
const Vector = struct {
    //
    // The expected output kind for this vector.
    //
    kind: InputKind,

    //
    // The Brotli quality Node.js compressed with, from 0 to 11.
    //
    quality: u8,

    //
    // The compressed stream bytes as hexadecimal text.
    //
    compressed_hex: []const u8,
};

//
// Lists the compressed vectors Node.js v26.15.0 produced. Every input kind
// appears at qualities 0, 1, 5 and 11, the mixed segments at qualities 5
// and 11, and the hello input again at quality 5 with window bit counts
// 10, 16 and 24 after its quality entries, which the quality field alone
// does not distinguish. Identical streams at several qualities are listed
// at each quality Node.js produced them.
//
const vectors = [_]Vector{
    .{
        .kind = .empty,
        .quality = 0,
        .compressed_hex = "3b",
    },
    .{
        .kind = .empty,
        .quality = 1,
        .compressed_hex = "3b",
    },
    .{
        .kind = .empty,
        .quality = 5,
        .compressed_hex = "3b",
    },
    .{
        .kind = .empty,
        .quality = 11,
        .compressed_hex = "3b",
    },
    .{
        .kind = .letter_a,
        .quality = 0,
        .compressed_hex = "0b00806103",
    },
    .{
        .kind = .letter_a,
        .quality = 1,
        .compressed_hex = "0b00806103",
    },
    .{
        .kind = .letter_a,
        .quality = 5,
        .compressed_hex = "0b00806103",
    },
    .{
        .kind = .letter_a,
        .quality = 11,
        .compressed_hex = "0b00806103",
    },
    .{
        .kind = .hello,
        .quality = 0,
        .compressed_hex = "8bab000080aaaaaaeaff7465bb1bd8ed64878b8a999889988999988989daf67f" ++
            "57fd7beeadee19d5e56d0c77c58b8585858d8d55bdcca80e3e7cf831180cc671" ++
            "26ab6a30180c0683c11cea8c484569140e0bed247b4f301136731c1d672d283c" ++
            "4d0fcfbeeb06bd30ceaac30a0a7f764cfe62a9db71c16f0ea430acfc1f469f3b" ++
            "c479e4f87f5ec53c",
    },
    .{
        .kind = .hello,
        .quality = 1,
        .compressed_hex = "8bab000080aaaaaaeaff7425bb1bd8eda4878b9a9998899a899998a9a9dae606" ++
            "b7adfaec43186198e38283f9b031d6d856a0a8983994d6d2672f96b06d0d4185" ++
            "b3a6613de3faec4cfeb2d4edb8f05b3245058bffc7e873e72cd37f651e",
    },
    .{
        .kind = .hello,
        .quality = 5,
        .compressed_hex = "1b5701000402b796ead1192d118af99bc0061cb037e222230f408bfae090a32f" ++
            "90a00581a44d272a24765fce5e3081ce8172b8fb3389cb4bbdc67ab0dc613fcb" ++
            "7878ddfc1f7e498a64",
    },
    .{
        .kind = .hello,
        .quality = 11,
        .compressed_hex = "1b5701e005fedb39adef76d926c34282bafa8501b001070e09ec4fb2f2e4bac7" ++
            "d89235c9e161c49a43a02c1d9f8891c617118de9a64b426dfc0fcff37f54f588" ++
            "14",
    },
    .{
        .kind = .dictionary_phrase,
        .quality = 0,
        .compressed_hex = "8b68000080aaaaaaeaff74a5dbd52e4701505110b98800a8b08182fedf55ff9e" ++
            "7bab7b4675791bc35df1626161616363552f33aa830f1f7e0c0683719cc9aa1a" ++
            "0c0683c16030873a2352511a85c3423bc9de13fc505038bdb15aa8c92287d73f" ++
            "0a1329c2b936ec3e7461c7b1e1a682c841e18f0f62fa697003",
    },
    .{
        .kind = .dictionary_phrase,
        .quality = 1,
        .compressed_hex = "8b68000080aaaaaaeaff74a5dbd52e4701505110b98800a8b08182c2015cfc4a" ++
            "5329a2b1015c02c315144e6fac166ab2c8e1f58fc2448a70ae0dbb0f5dd8716c" ++
            "b8a9207250f8e383d38301",
    },
    .{
        .kind = .dictionary_phrase,
        .quality = 5,
        .compressed_hex = "1bd10000046a6ea95eab94488061f137d139c021871a1067de76c00813e49043" ++
            "56aa098d53b9d84a2021b58cc16a468fb18475a9e0fb6353d1c64fb8e9d014d4" ++
            "ffc6602401",
    },
    .{
        .kind = .dictionary_phrase,
        .quality = 11,
        .compressed_hex = "1bd100f805fe3757aaafd595289c438bc2fcc758c81855100385d31bab0f3559" ++
            "e4f0fa4761224538d786dd872eec3836dc54103928fcb100",
    },
    .{
        .kind = .dictionary_small,
        .quality = 0,
        .compressed_hex = "0b0a8020746865206f6620616e6420746f20696e2069732003",
    },
    .{
        .kind = .dictionary_small,
        .quality = 1,
        .compressed_hex = "0b0a8020746865206f6620616e6420746f20696e2069732003",
    },
    .{
        .kind = .dictionary_small,
        .quality = 5,
        .compressed_hex = "0b0a8020746865206f6620616e6420746f20696e2069732003",
    },
    .{
        .kind = .dictionary_small,
        .quality = 11,
        .compressed_hex = "0b0a8020746865206f6620616e6420746f20696e2069732003",
    },
    .{
        .kind = .random_looking,
        .quality = 0,
        .compressed_hex = "8bff010080aaaaaaeaff74b5755dfeefaa7fcfbdd53da3babc8de1ae78b1b0b0" ++
            "b0b1b1aa9719d5c1870f3f0683c138ce64550d0683c1603098439d11a9288dc2" ++
            "61a19d64ef09fef65d6872ea1c3329b5e1aaf054da3f96dab32f10847ecc4af5" ++
            "09bf1cc07df3748e04238d3b15db6d7ed26ae8bbee1435bdc6a907dd2f092da6" ++
            "9efcc3b28fd57d359ddec891f4506c714cb912065a88629009e5a04162d6916b" ++
            "ebdad4a595ef0e44b0aaee080d0a2bb8f658ed8ee9da08b0a67ffc8ec707590e" ++
            "2bbe3a3d6feab60720919bc42bdc9afcc53af2361b6b2c61e5a8a0a63628cf29" ++
            "06afd6a9b4d0a6b68bbeda1829e37eeaaebb8e984999ae1d1e3ab5a38ed33419" ++
            "f686462ff02defe702abd993e79bc0324af37b2d43dd6d733d006e039275845c" ++
            "e03da16eb6dbb90837fc02d6f859c0875c46613d42c9ded25b2a7474c5b9c420" ++
            "2255491b165610f816e141165f2ea318953aa9cb90b82d173a882b30bd54eb92" ++
            "61e65922ae46fc352e2803c1faba423f5ca1623f7058ba0e28507508f5da96ff" ++
            "d23c55f4a5c63bfdcb2f1575525f65454a167dd02502c388b82b4a1bd88446ce" ++
            "34065cc4c9534d0b019193ef064cb08737397d3182a527eae2e33eca17515ed0" ++
            "78b68bc9dbf4618eed29a73c69a74ed4785cb5c29c5e008cd630a7f9a8180f23" ++
            "7ede4b973827d0f7dd55f0af619ab2ca9776afda7070506b82c8de894a9589c7" ++
            "08a88666fb94aa41e8c98fe0a3f729e508d8c7a21f54c4e1d431c5d9c497043d" ++
            "ae0e90c4023b735c57cbb06f70968dd9a00fa8512e9b5547c3e838f75e631c91" ++
            "8ddfef492a36d27af9f6ee1c8d9d0fa880ae3457cedd49f921c9395253b48b48" ++
            "df5b937550913fc2f6691c69f4353b36cadad0ff0c4dca6cc84cd07bfa92e3be" ++
            "b35e024e6559aa3f74ca4cf5a28f075397a53eb3059cb22558982a7e07c1fd4a" ++
            "a75c38dad30f5e71e1287bc1bf18596319de265c9b1e9b06ed4ba320806d0041" ++
            "fb010c8fa217452f6339f667895ac68c615b341de56c49666fef4ea4591576f4" ++
            "243eee4330e2b9a38a49da16bf6e045e8b562728d7192faa4dc4d171620ce328" ++
            "145d82a0c01e5dbc565b60e3141ebce10f81d991fc648694df4a97bd9d5cf28f" ++
            "e3a2191c8e12926d7845e5aedfe8d55f5358aa86fb7d83ab7b355b1663100807" ++
            "3d61fd884ea0245139",
    },
    .{
        .kind = .random_looking,
        .quality = 1,
        .compressed_hex = "8bff010080aaaaaaeaff74b5655737735b546d5ddc96cd6d71dbdc16368003d7" ++
            "70739c03e04cd877a16b99bb4dbcda463ff816b2feb4512f5e58180589a8d63b" ++
            "794998744fe33e702f755885c469f31da028f0bc316e7a5d421be8e7142899af" ++
            "3da41630755f8dbb3f483cf8164b92089ecae036054d3e155c3a4cad3af61c43" ++
            "1fbbac0abc2f17fe9037105f28ca9e3354ab6b790e85fdb227b986ed266c5754" ++
            "2e034c0b5ad610e7728bbbe4bfaedd89415dcd229a7354b908d75143bf2568be" ++
            "519da933b0f455095063662fef46abe1b9ca47fd18fae6d3633b182c007cd49b" ++
            "3a98c9bfb6ee33893e679e2fb2f882cde3b72fe1df36c789b10ea6da5b2485fe" ++
            "191956bbecb3fc272fcc1e6e1bbba9c32cec532ec5bf7a9510c44792ab2f4a11" ++
            "2a7561a28ac0af22daf8e2ce359a113237f35e3ceb688581b3900473f59b3f8c" ++
            "b59794a7734fcdcaf0cb898101c129158879b0cd360c0c12d526d7bfb67ce6e6" ++
            "ace23b33aff1991fb5a8d3fa282b5eb5c1064a8a24296585b00d1d4ee727c060" ++
            "07b7bf85a625b0d8cd5793e4c4cd1fddbe18f0d2570ce5f44e78c7821f36bee3" ++
            "31da32de8cebf870d7467d37b89a4daa569eb20323e99a94f4805692efc0eeff" ++
            "b94bdd1debfbee28de9769591a7a974e8f1c32dc845f4a69fe4eab95c526148e" ++
            "22ab3d4b647246fa50ece0dfb01c30679b8d4d882556d8c6e433be4b0e0c3f17" ++
            "4b13599c24a9ab35323025db611c3cc0509c6b56d501921ea6de6fcc2d76d8ff" ++
            "b5f3d0a15a3f5fae5502cc7ee210f7d4a972ff9d9a6faa9653b5003c4abdaf9a" ++
            "afc38a7f28b1cf925807c7e43ab4e810cff96db2d7424d1c58b38b1fd655f453" ++
            "7c2ccb123dc4aebdaa8b3e7d52386c744e36b66bb66c3348b9374e7a60070f96" ++
            "eec1c9565234687ef8cce6a7b14d7f918fc5482c1304ea20cb781b12c4ba61df" ++
            "131a45d16b4cce3c9f1495c9cb746c00e25c2cf9cfd57b236f5585139f69c006" ++
            "0449f9de8018555f92cb8bf163d6eb94963af3a2f591db3a4949489626e24396" ++
            "21e983e2b2db8219c6687b9bc137b43afe3d5a9110b4eae12cbb943ec330eba6" ++
            "c4d29cea987e5179bf7bf0ebbb296ca4b341dfb068ad26db7e991c251167549f" ++
            "8a1bc2342e07",
    },
    .{
        .kind = .random_looking,
        .quality = 5,
        .compressed_hex = "1bff030064a89bafafe8c3449fcc9998c8d02e00dfa5a166ee36b14a17fdb50f" ++
            "97f597a3f7c28d845190084ab3e3b78888cf34ee03c32bc3ca25b02b76a04781" ++
            "e78d71db1ba2be817e4e819cf9ea8bab01d5f4f5b8fb83c8825fb92409e72914" ++
            "ea109ac5a69c4b86a9ddc41e348df19bd581f763c2bfee0dd84f13240f0ef5ea" ++
            "da1e24907ff626f7b03d98e30af26d8269d197354499c2666ee934d4273189bb" ++
            "5d046b8e6a57470dbd253fa2667df4265366601bab1ce8ad95f1dea3afa6e7ca" ++
            "b9929bc6e69363379834006cd45b0698f1535df719d7f3ab281649e0b5f6f53b" ++
            "9e3bbbf6b8101a228ab34562e85f916977cb3e4b277e23cef038c8431c56e95c" ++
            "52259cca5d69203e9242e10999ab95858a6a0cbdcb6863cba750498acbdccce3" ++
            "591aaaa589d21a0ee6fa3fe794bd578467306f434bda8f110253039758ead48b" ++
            "6c8e69221a566f52f3efaa776eaf3a7e32eb1edff955ca266d8eaa6615076ca0" ++
            "22709c90574deb42c818ec0428e460f60fd7761812bbc56ae18cb0f9a3db9703" ++
            "5af9b2295fdea53d31e787ad0f3d4a5dc68772a1afedea68ec26d3d049dd4953" ++
            "762038d9e0a2119072f21be8fd9cbfa9bb237dff3dcacf6dd9b6aa7f2ad8eb10" ++
            "0f37ee9f12aabf934a6dd30981ea91dd5d956e3166fa12f4e03f5a3520709bcd" ++
            "8d8b459adbc6241f3f150386bf8ba489244ca2f86d543cb0440752100d103d2e" ++
            "54bbfe029c1ca6de6fad2d86f479efac0689ce2f967b1501b55fa8867aca54bb" ++
            "e7572936452d8886031ea13c77c33661cdbe84d067496c806372212940ecbd7e" ++
            "6dc62fc4c48035bbd9615d053f45c7aaaaf417db55bebec9cbc7b9c3d1afc941" ++
            "76d5911c4a979f8d115fedab1d34d9838baec56850fdf09dadbc752c7f918ec5" ++
            "4c6c0b04ca2049681762d8ba21bf4b33cbb257a9827af354af12de820e007121" ++
            "546c7ef7dec8da7509e32b0de800c309df1b744a3196e4f662f4988d2625c5af" ++
            "7593c6c86c5f514e709ac4e2439234dc07e5ed7425358cd1f6b1825f687fd9cf" ++
            "68475cd029075c76317d8761362c912619055a7e597bff67f09ba72d1ddda083" ++
            "bea5f5b59e1c87b71842c4aea8b96437d4d2b802",
    },
    .{
        .kind = .random_looking,
        .quality = 11,
        .compressed_hex = "1bff03f865a89bafafe8c3449fcc9998c81209bb0862e3d25033779b58a58bfe" ++
            "da87cbfacbd17be146c2284804a5d9f15b44c4671af781e19561e512d8153bd0" ++
            "a3c0f3c6b8ed0d51df403fa740ce7cf5c5d5806afa7adcfd4164c1af5c9284f3" ++
            "140a7508cd6253ce25c3d46e620f9ac6f8cdeac0fb31e15ff706eca709920787" ++
            "7a756d0f12c83f7b937bd81ecc7105f936c1b4e8cb1aa24c6133b7741aea9398" ++
            "c4dd2e823547b5aba386de921f51b33e7a932933b08d550ef4d6ca78efd157d3" ++
            "73e55cc94d63f3c9b11b4c1a0036ea2d03ccf8a9aefb8cebf955148b24f05afb" ++
            "fa1dcf9d5d7b5c080d11c5d92231f4afc8b4bb659fa513bf1167781ce4210eab" ++
            "742ea9124ee5ae34101f49a1f084ccd5ca42453586de65b4b1e553a824c5656e" ++
            "e6f12c0dd5d244690d0773fd9f73cade2bc23398b7a125edc70881a9814b2c75" ++
            "ea4536c734110dab37a9f977d53bb7571d3f99758feffc2a6593364755b38a03" ++
            "365011384ec8aba67521640c7602147230fb876b3b0c89dd62b57046d8fcd1ed" ++
            "cb01ad7cd9942fefd29e98f3c3d6871ea52ee343b9d0d7767534769369e8a4ee" ++
            "a4293b109c6c70d1084839f90df47ecedfd4dd91beff1ee5e7b66c5bd53f15ec" ++
            "7588871bf74f09d5df49a5b6e98440f5c8eeae4ab718337d097af01fad1a10b8" ++
            "cde6c6c522cd6d63928f9f8a01c3df45d244122651fc362a1e58a20329880688" ++
            "1e17aa5d7f014e0e53efb7d61643fabc77568344e717cbbd8a80da2f54433d65" ++
            "aaddf3ab149ba21644c3018f509ebb619bb0665f42e8b32436c031b9901420f6" ++
            "5ebf36e3176262c09addecb0ae829fa2635555fa8bed2a5fdfe4e5e3dce1e8d7" ++
            "e420bbea480ea5cbcfc688aff6d50e9aecc145d76234a87ef8ce56de3a96bf48" ++
            "c76226b60502659024b40b316cdd90dfa59965d9ab5441bd79aa57096f410780" ++
            "b8102a36bf7b6f64edba84f195067480e184ef0d3aa5184b727b317acc469392" ++
            "e2d7ba496364b6af2827384d62f121491aee83f276ba921ac668fb58c12fb4bf" ++
            "ec67b4232ee894032ebb98bec3301b96a819055a7e597bff67f09ba72d1ddda0" ++
            "83bea5f5b59e1c87b71842c4aea8b96437d4d2b802",
    },
    .{
        .kind = .text_100k,
        .quality = 0,
        .compressed_hex = "ab4fc30000a8aaaaaafe67597df68d67d96d6cc297cd66dd6cf6c5cc4dcc446d" ++
            "517113153573b359d6657bdbf27f57fd7beeadee19d5e56d0c77c58b8585858d" ++
            "8d55bdcca80e3e7cf831180cc67126ab6a30180c0683c11cea8c484569140e0b" ++
            "ed247b4ff063cc9d273c6530268cd1dd3a942ab3472d0fb471b807c8440a6342" ++
            "5fac0b2a69f0047303850485af604c1e1a7d80b14a6c18c6845a9482c104c604" ++
            "751369bac99d276cb3f4decbb7ee837ce7decd77ee837cefdecdf7ee83fce0de" ++
            "cd0fee83fce8decd8fee83fce4decd4fee83fcecdecdcfee83fce2decd2fee83" ++
            "fceadecdafee837c2b3cde2fb64f297e946fddfbdd4e7ef85680bc9f6f25c847" ++
            "f95684bc9f6f65c847f95688bc9f6fa5c847f9568cbc9f6fe5c847f95690bc9f" ++
            "6f25c947f95694bc9f6f65c947f95698bc9f6fa5c947f9569cbc9f6fe5c947f9" ++
            "cebd9fefdc47f9cebd9fefdc47f9cebd9fefdc47f9cebd9fefdc47f9cebd9fef" ++
            "dc47f9cebd9fefdc47f9cebd9fefdc47f9cebd9fefdc47f9cebd9fefdc47f9ce" ++
            "bd9fefdc47f9debd9fefdd47f9debd9fefdd47f9debd9fefdd47f9debd9fefdd" ++
            "47f9debd9fefdd47f9debd9fefdd47f9debd9fefdd47f9debd9fefdd47f9debd" ++
            "9fefdd47f9debd9fefdd47f9c1bd9f1fdc47f9c1bd9f1fdc47f9c1bd9f1fdc47" ++
            "f9c1bd9f1fdc47f9c1bd9f1fdc47f9c1bd9f1fdc47f9c1bd9f1fdc47f9c1bd9f" ++
            "1fdc47f9c1bd9f1fdc47f9c1bd9f1fdc47f9d1bd9f1fdd47f9d1bd9f1fdd47f9" ++
            "d1bd9f1fdd47f9d1bd9f1fdd47f9d1bd9f1fdd47f9d1bd9f1fdd47f9d1bd9f1f" ++
            "dd47f9d1bd9f1fdd47f9d1bd9f1fdd47f9d1bd9f1fdd47f9c9bd9f9fdc47f9c9" ++
            "bd9f9fdc47f9c9bd9f9fdc47f9c9bd9f9fdc47f9c9bd9f9fdc47f9c9bd9f9fdc" ++
            "47f9c9bd9f9fdc47f9c9bd9f9fdc47f9c9bd9f9fdc47f9c9bd9f9fdc47f9d9bd" ++
            "9f9fdd47f9d9bd9f9fdd47f9d9bd9f9fdd47f9d9bd9f9fdd47f9d9bd9f9fdd47" ++
            "f9d9bd9f9fdd47f9d9bd9f9fdd47f9d9bd9f9fdd47f9d9bd9f9fdd47f9d9bd9f" ++
            "9fdd47f9c5bd9f5fdc47f9c5bd9f5fdc47f9c5bd9f5fdc47f9c5bd9f5fdc47f9" ++
            "c5bd9f5fdc47f9c5bd9f5fdc47f9c5bd9f5fdc47f9c5bd9f5fdc47f9c5bd9f5f" ++
            "dc47f9c5bd9f5fdc47f9d5bd9f5fdd47f9d5bd9f5fdd47f9d5bd9f5fdd47f9d5" ++
            "bd9f5fdd47f9d5bd9f5fdd47f9d5bd9f5fdd47f9d5bd9f5fdd47f9d5bddf0d99" ++
            "e09ae2e4863c704d69723b1688ed933479bfdbb1406c9fa4c9fbdd8e0562fb24" ++
            "4ddeef762c10db2769f27eb76381d83e4993f7bb9d3a8ded933479bfdba9d3d8" ++
            "3e499377bcdd004a7f9226ef77cbf19afe244fdef1760225b64f12e5fd6e3962" ++
            "f3ba835f6f2853ae3bfaf58642e5bac35f6f2855ae3bfef58662e5ba03606f28" ++
            "57ae3b02f68682e5ba43606f2859ae3a06f68623377d3b08f61d6f3874d3b7a3" ++
            "60dff18663377d3b0cf63d6f2859ae3b0ef68692e5ba03616f2859ae3b12f686" ++
            "92e5ba43616f2859ae3b16f68692e5ba83616f2859ae3a1af68663387d3b1cf6" ++
            "1d6f3888d3b7e361dff186a33863bbaffebce30d25cb7547c4de50b25c7748ec" ++
            "0d25cb75c7c4de50b25c7750ec0d25cb7547c5de50b25c7758ec0d25cb55c7c5" ++
            "de7034a76f07c6bee30d8773fa7664ec3bde703ca76f87c6bee70d25cb75c7c6" ++
            "de50b25c7770ec0d258b1fdcfbdd704ca76f87c7bee70d25cb75c7c7de50b25c" ++
            "7780ec0d25cb5547c8de705ca76f87c8bee30d0776fa768cec3bde7064a76f07" ++
            "c9bee70d25cb7547c9de50b25c7798ec0d25cb75c7c9ded05eb9ee40d91b4a96" ++
            "eb8e94bda164b9ee50d91b4a96ab8e95bde1084fdf0e967dc71b0ef1f4ed68d9" ++
            "77bce1184fdf0e977dcf1b4a96eb8e97bda164b9ee80d91b4a96eb8e98bda164" ++
            "b9ee90d91b4a96eb8e99bda164b9eea0d91b4a96ab8e9abde1584fdf0e9b7dc7" ++
            "1b0ef6f4edb8d977bce1684fdf0e9c7dcf1b4a96eb8e9cbda164b9eed0d91b4a" ++
            "96eb8e9dbda164b9eee0d91b4a96eb8e9ebda164b9eef0d91b4a96ab8e9fbde1" ++
            "a84fdf0ea07dc71b0efbf4ed08da77bce1b84fdf0ea17dcf1b4a96eb8ea1bda1" ++
            "64b9ee20da1b4a96eb8ea2bda164b9ee30da1b4a96eb8ea3bda164b9ee40da1b" ++
            "4a96ab8ea4bde1f84fdf0ea57d47bf8e59f9b0ab8ea5bde10850df0ea67dcf1b" ++
            "4a96eb8ea6bda164b9ee70da1b4a96eb8ea7bda164b9ea80dadb0d03f5ed80da" ++
            "77bc212b5c7540ed0d07825e7540ed2d19e19aa3e06ec907d71c04773b36f0dd" ++
            "90da77bc1d17f86e48ed3bde4eb5fa6e48ed3bde4eb3fa6e48ed3bde4eb1fa6e" ++
            "48ed3bde7020a8efc6d4bee30d0782fa6e50ed3bde7020a8ef46d5bee7ed648a" ++
            "ef46d5bee7ed848aef46d5bee70da5ca7547d5de50ac5c7754ed0de5ca7547d5" ++
            "de50b05c7754ed0d25cb5547d5de7020a8ef46d5bee30d0782fa6e54ed3bde70" ++
            "20a8ef46d5bee70d25cb7547d5de50b25c7754ed0d25cb7547d5de50b25c7754" ++
            "ed0d25cb7547d5de50b25c7754ed0d25cb5547d5de7020a8ef46d5bee30d0782" ++
            "fa6e54ed3bde7020a8ef46d5bee70d25cb7547d5de50b25c7754ed0d25cb7547" ++
            "d5de50b25c7754ed0d25cb7547d5de50b25c7754ed0d25cb5547d5de7020a8ef" ++
            "46d5bee30d0782fa6e54ed3bde7020a8ef46d5bee70d25cb7547d5de50b25c77" ++
            "54ed0d25cb7547d5de50b25c7754ed0d25cb7547d5de50b25c7754ed0d25cb55" ++
            "47d5de7020a8ef46d5bee30d0782fa6e54ed3bde7020a8ef46d5bee70d25cb75" ++
            "47d5de50b25c7754ed0d25cb7547d5de50b25c7754ed0d25cb7547d5de50b25c" ++
            "7754ed0d25cb5547d5de7020a8ef46d5bee30d0782fa6e54ed3bde7020a8ef46" ++
            "d5bee70d25cb7547d5de50b25c7754ed0d25cb7547d5de50b25c7754ed0d25cb" ++
            "7547d5de50b25c7754ed0d25cb5547d5de7020a8ef46d5bee30d0782fa6e54ed" ++
            "3bde7020a8ef46d5bee70d25cb7547d5de50b25c7754ed0d25cb7547d5de50b2" ++
            "5c7754ed0d25cb7547d5de50b25c7754ed0d25cb5547d5de7020a8ef46d5bee3" ++
            "0d0782fa6e54ed3bde7020a8ef46d5bee70d25cb7547d5de50b25c7754ed0d25" ++
            "8b5fdcfbdd7020a8ef46d5bee70d25cb7547d5de50b25c7754ed0d25cb5547d5" ++
            "de7020a8ef46d5bee30d0782fa6e54ed3bfa7508dc47f96e54ed7bde50b25c77" ++
            "54ed0d25cb7547d5de50b25c7754ed0ded95ab8eaabddd4050df0daa7dc7db0d" ++
            "04f5dd98da77bc21275c7548ed0d19e1aa436a6fc807571d527b4b36b8e6aa92" ++
            "b7e4826b0ea9bda16abdea90dadb6956df0fa97dc7db2956df0fa97dc71b0e04" ++
            "f5fd98da77bce14050df0faa7dc71b0e04f5fda8daf7bc9d4cf1fda8daf7bc9d" ++
            "50f1fda8daf7bc9d54f1fda8daf7bc9d58f1fda8daf7bc9d5cf1fda8daf7bca1" ++
            "60b9eea8da1b4a96ab8eaabde14050df8faa7dc71b0e04f5fda8da77bce14050" ++
            "df8faa7dcf1b4a96eb8eaabda164b9eea8da1b4a96eb8eaabda164b9eea8da1b" ++
            "4a96eb8eaabda164b9eea8da1b4a96ab8eaabde14050df8faa7dc71b0e04f5fd" ++
            "a8da77bce14050df8faa7dcf1b4a96eb8eaabda164b9eea8da1b4a96eb8eaabd" ++
            "a164b9eea8da1b4a96eb8eaabda164b9eea8da1b4a96ab8eaabde14050df8faa" ++
            "7dc71b0e04f5fda8da77bce14050df8faa7dcf1b4a96eb8eaabda164b9eea8da" ++
            "1b4a96eb8eaabda164b9eea8da1b4a96eb8eaabda164b9eea8da1b4a96ab8eaa" ++
            "bde14050df8faa7dc71b0e04f5fda8da77bce14050df8faa7dcf1b4a96eb8eaa" ++
            "bda164b9eea8da1b4a96eb8eaabda164b9eea8da1b4a96eb8eaabda164b9eea8" ++
            "da1b4a96ab8eaabde14050df8faa7dc71b0e04f5fda8da77bce14050df8faa7d" ++
            "cf1b4a96eb8eaabda164b9eea8da1b4a96eb8eaabda164b9eea8da1b4a96eb8e" ++
            "aabda164b9eea8da1b4a96ab8eaabde14050df8faa7dc71b0e04f5fda8da77bc" ++
            "e14050df8faa7dcf1b4a96eb8eaabda164b9eea8da1b4a96eb8eaabda164b9ee" ++
            "a8da1b4a96eb8eaabda164b9eea8da1b4a96ab8eaabde14050df8faa7dc71b0e" ++
            "04f5fda8da77bce14050df8faa7dcf1b4a96eb8eaabda164b9eea8da1b4a96eb" ++
            "8eaabda164b9eea8da1b4a96eb8eaabda164b9eea8da1b4a96ab8eaabde14050" ++
            "df8faa7dc71b0e04f5fda8da77bce14050df8faa7dcf1b4a96eb8eaabda164b9" ++
            "eea8da1b4a96eb8eaabda164b9eaa8dadb0d04f5fda0da77bcdd4050df8fa97d" ++
            "c7db0d04f5fd90da77bc21235c7548ed0df9e0aa436a6fc806571d527b432eb8" ++
            "ea90da1baad6ab0ea9bda166bdea90da1b2ad6ab0ea9bde540d0ab8ea9bde140" ++
            "503f0caa7dc71b0e04f5c3a8daf7bc9d4cf1c3a8daf7bc9d50f1c3a8daf7bc9d" ++
            "54f1c3a8daf7bc9d58f1c3a8daf7bc9d5cf1c3a8daf7bc9d60f1c3a8daf7bc9d" ++
            "64f1c3a8da77bce140503f8caa7dc71b0e04f5c3a8da77bce140503f8caa7dcf" ++
            "1b4a96eb8eaabda164b9eea8da1b4a96eb8eaabda164b9eea8da1b4a96eb8eaa" ++
            "bda164b9eea8da1b4a96ab8eaabde140503f8caa7dc71b0e04f5c3a8da77bce1" ++
            "40503f8caa7dcf1b4a96eb8eaabda164b9eea8da1b4a96eb8eaabda164b9eea8" ++
            "da1b4a96eb8eaabda164b9eea8da1b4a96ab8eaabde140503f8caa7dc71b0e04" ++
            "f5c3a8da77bce140503f8caa7dcf1b4a96eb8eaabda164b9eea8da1b4a96eb8e" ++
            "aabda164b9eea8da1b4a96eb8eaabda164b9eea8da1b4a96ab8eaabde140503f" ++
            "8caa7dc71b0e04f5c3a8da77bce140503f8caa7dcf1b4a96eb8eaabda164b9ee" ++
            "a8da1b4a96eb8eaabda164b9eea8da1b4a96eb8eaabda164b9eea8da1b4a96ab" ++
            "8eaabde140503f8caa7dc71b0e04f5c3a8da77bce140503f8caa7dcf1b4a96eb" ++
            "8eaabda164b9eea8da1b4a96eb8eaabda164b9eea8da1b4a96eb8eaabda164b9" ++
            "eea8da1b4a96ab8eaabde140503f8caa7dc71b0e04f5c3a8da77bce140503f8c" ++
            "aa7dcf1b4a96eb8eaabda164b9eea8da1b4a96eb8eaabda164b9eea8da1b4a96" ++
            "eb8eaabda164b9eea8da1b4a96ab8eaabde140503f8caa7dc71b0e04f5c3a8da" ++
            "77bce140503f8caa7dcf1b4a96eb8eaabda164b9eea8da1b4a96eb8eaabda164" ++
            "b9eea8da1b4a96eb8eaabda164b9eea8da1b4a96ab8eaabde140503f8caa7dc7" ++
            "1b0e04f5c3a8da77bce140503f8caa7dcf1b4a96eb8eaabda164b9eea8da1b4a" ++
            "96eb8eaabda164b9eaa8dadb0d04f5c3a0da77bcdd40503f8ca97dc7db0d04f5" ++
            "c390da77bc25235cf321ed37e483ab0ea9bd211b5c7548ed0db9e0aa436a6fa8" ++
            "5aaf3aa4f6869af5aa436a6fa858af3aa4f6860341fd30a6f61d6f3910f4aa83" ++
            "6a6f3910d4af8bd4bedf2d07825e7754eded848a1f47d5bee7eda48a1f47d5be" ++
            "e7edc48a1f47d5bee7ede48a1f47d5bee7ed048b1f47d5bee7ed248b1f47d5be" ++
            "e30d0782fa7154ed3bde7020a81f47d5bee30d0782fa7154ed7bdece52f1e3a8" ++
            "daf7bca164b9eea8da1b4a96eb8eaabda164b9eea8da1b4a96eb8eaabda164b9" ++
            "eea8da1b4a96ab8eaabde140503f8eaa7dc71b0e04f5e3a8da77bce140503f8e" ++
            "aa7dcf1b4a96eb8eaabda164b9eea8da1b4a96eb8eaabda164b9eea8da1b4a96" ++
            "eb8eaabda164b9eea8da1b4a96ab8eaabde140503f8eaa7dc71b0e04f5e3a8da" ++
            "77bce140503f8eaa7dcf1b4a96eb8eaabda164b9eea8da1b4a96eb8eaabda164" ++
            "b9eea8da1b4a96eb8eaabda164b9eea8da1b4a96ab8eaabde140503f8eaa7dc7" ++
            "1b0e04f5e3a8da77bce140503f8eaa7dcf1b4a96eb8eaabda164b9eea8da1b4a" ++
            "96eb8eaabda164b9eea8da1b4a96eb8eaabda164b9eea8da1b4a96ab8eaabde1" ++
            "40503f8eaa7dc71b0e04f5e3a8da77bce140503f8eaa7dcf1b4a96eb8eaabda1" ++
            "64b9eea8da1b4a96eb8eaabda164b9eea8da1b4a96eb8eaabda164b9eea8da1b" ++
            "4a96ab8eaabde140503f8eaa7dc71b0e04f5e3a8da77bce140503f8eaa7dcf1b" ++
            "4a96eb8eaabda164b9eea8da1b4a96eb8eaabda164b9eea8da1b4a96eb8eaabd" ++
            "a164b9eea8da1b4a96ab8eaabde140503f8eaa7dc71b0e04f5e3a8da77bce140" ++
            "503f8eaa7dcf1b4a96eb8eaabda164b9eea8da1b4a96eb8eaabda164b9eea8da" ++
            "1b4a96eb8eaabda164b9eea8da1b4a96ab8eaabde140503f8eaa7dc71b0e04f5" ++
            "e3a8da77bce140503f8eaa7dcf1b4a96eb8eaabda164b9eea8da1b4a96eb8eaa" ++
            "bda164b9eaa8dadb0d04f5e3a0da77bcdd40503f8ea97dc7db0d04f5e390da77" ++
            "bc21235c7548ed2df9e09a0f69bf251b5c730cdc2db9e09a436a6fa85aaf3aa4" ++
            "f6869af5aa436a6fa858af3aa4f6860341fd38a6f61d6f3810d48f836adff186" ++
            "0341fd38aaf63d6f2853ae3baaf68642e5baa36a6f2855ae3baaf68662e5baa3" ++
            "6a6f2757fc34aaf63d6f2758fc34aaf63d6f2759fc34aaf61d6f3810d44fa36a" ++
            "dff1860341fd34aaf61d6f3810d44fa36adff37692c54fa36adff37692c54fa3" ++
            "6adff37692c54fa36adff37692c54fa36adff38692e5baa36a6f2859ae3baaf6" ++
            "8692e5aaa36a6f3810d44fa36adff1860341fd34aaf61d6f3810d44fa36adff3" ++
            "8692e5baa36a6f2859ae3baaf68692e5baa36a6f2859ae3baaf68692e5baa36a" ++
            "6f2859ae3baaf68692e5aaa36a6f3810d44fa36adff1860341fd34aaf61d6f38" ++
            "10d44fa36adff38692e5baa36a6f2859ae3baaf68692e5baa36a6f2859ae3baa" ++
            "f68692e5baa36a6f2859ae3baaf68692e5aaa36a6f3810d44fa36adff1860341" ++
            "fd34aaf61d6f3810d44fa36adff38692e5baa36a6f2859ae3baaf68692e5baa3" ++
            "6a6f2859ae3baaf68692e5baa36a6f2859ae3baaf68692e5aaa36a6f3810d44f" ++
            "a36adff1860341fd34aaf61d6f3810d44fa36adff38692e5baa36a6f2859ae3b" ++
            "aaf68692e5baa36a6f2859ae3baaf68692e5baa36a6f2859ae3baaf68692e5aa" ++
            "a36a6f3810d44fa36adff1860341fd34aaf61d6f3810d44fa36adff38692e5ba" ++
            "a36a6f2859ae3baaf68692e5baa36a6f2859ae3baaf68692e5baa36a6f2859ae" ++
            "3baaf68692e5aaa36a6f3810d44fa36adff1860341fd34aaf61d6f3810d44fa3" ++
            "6adff38692e5baa36a6f2859ae3baaf68692e5baa36a6f2859ae3baaf68692e5" ++
            "baa36a6f2859ae3baaf68692e5aaa36a6f3810d44fa36adff1860341fd34aaf6" ++
            "1d6f3810d44fa36adff38692e5baa36a6f2859ae3baaf68692e5baa36a6f2859" ++
            "ae3aaaf6760341fd34a8f61d6f3710d44f636adff1760341fd34a4f61d6fc808" ++
            "571d527b433eb8ea90da1bb2c15587d4de900bae3aa4f686aaf5aa436a6fa859" ++
            "af3aa4f6868af5aa436a6f3810d44f636adff1860341fd34a8f61d6f3810d44f" ++
            "a36adff38632e5baa36a6f2854ae3baaf68652e5baa36a6f2856ae3baaf68672" ++
            "e5baa36a6f2858ae3baaf68692e5aaa36a6f3810d4cfa36adff1860341fd3caa" ++
            "f61d6f3810d4cfa36adff37692c5cfa36adff37692c5cfa36adff37692c5cfa3" ++
            "6adff37692c5cfa36adff37692c5cfa36adff37692c5cfa36adff37692c5cfa3" ++
            "6adff1860341fd3caaf61d6f3810d4cfa36adff1860341fd3caaf63d6f2859ae" ++
            "3baaf68692e5baa36a6f2859ae3baaf68692e5baa36a6f2859ae3baaf68692e5" ++
            "baa36a6f2859ae3aaaf6860341fd3caaf61d6f3810d4cfa36adff1860341fd3c" ++
            "aaf63d6f2859ae3baaf68692e5baa36a6f2859ae3baaf68692e5baa36a6f2859" ++
            "ae3baaf68692e5baa36a6f2859ae3aaaf6860341fd3caaf61d6f3810d4cfa36a" ++
            "dff1860341fd3caaf63d6f2859ae3baaf68692e5baa36a6f2859ae3baaf68692" ++
            "e5baa36a6f2859ae3baaf68692e5baa36a6f2859ae3aaaf6860341fd3caaf61d" ++
            "6f3810d4cfa36adff1860341fd3caaf63d6f2859ae3baaf68692e5baa36a6f28" ++
            "59ae3baaf68692e5baa36a6f2859ae3baaf68692e5baa36a6f2859ae3aaaf686" ++
            "0341fd3caaf61d6f3810d4cfa36adff1860341fd3caaf63d6f2859ae3baaf686" ++
            "92e5baa36a6f2859ae3baaf68692e5baa36a6f2859ae3baaf68692e5baa36a6f" ++
            "2859ae3aaaf6860341fd3caaf61d6f3810d4cfa36adff1860341fd3caaf63d6f" ++
            "2859ae3baaf68692e5baa36a6f2859ae3baaf68692e5baa36a6f2859ae3baaf6" ++
            "8692e5baa36a6f2859ae3aaaf6860341fd3caaf61d6f3810d4cfa36adff18603" ++
            "41fd3caaf63d6f2859ae3baaf68692e5baa36a6f2859ae3baaf68692e5aaa36a" ++
            "6f3710d4cf836adff1760341fd3ca6f61d6f3710d4cf436adff1868c70d521b5" ++
            "37e483ab0ea9bd211b5c7548ed0db9e0aa436a6fa85aaf3aa4f6869af5aa436a" ++
            "6fa858af3aa4f6860341fd3ca6f61d6f3810d4cf836adff1860341fd3caaf63d" ++
            "6f2853ae3baaf68642e5baa36a6f2855ae3baaf68662e5baa36a6f2857ae3baa" ++
            "f68682e5baa36a6f2859ae3aaaf6960341af3aaaf6960341af3aaaf6960341af" ++
            "3baaf67692c52fa36adff37692c52fa36adff37692c52fa36adff37692c52fa3" ++
            "6adff37692c52fa36adff37692c52fa36adff37692c52fa36adff1860341fd32" ++
            "aaf61d6f3810d42fa36adff1860341fd32aaf63d6f2859ae3baaf68692e5baa3" ++
            "6a6f2859ae3baaf68692e5baa36a6f2859ae3baaf68692e5baa36a6f2859ae3a" ++
            "aaf6860341fd32aaf61d6f3810d42fa36adff1860341fd32aaf63d6f2859ae3b" ++
            "aaf68692e5baa36a6f2859ae3baaf68692e5baa36a6f2859ae3baaf68692e5ba" ++
            "a36a6f2859ae3aaaf6860341fd32aaf61d6f3810d42fa36adff1860341fd32aa" ++
            "f63d6f2859ae3baaf68692e5baa36a6f2859ae3baaf68692e5baa36a6f2859ae" ++
            "3baaf68692e5baa36a6f2859ae3aaaf6860341fd32aaf61d6f3810d42fa36adf" ++
            "f1860341fd32aaf63d6f2859ae3baaf68692e5baa36a6f2859ae3baaf68692c5" ++
            "0feefd6e3810d42fa36adff38692e5baa36a6f2859ae3aaaf6860341fd32aaf6" ++
            "1d6f3810d42fa36adff1860341fd32aaf63d6f2859ae3baaf68692e5baa36a6f" ++
            "2859ae3baaf68692e5baa36a6f68af5c7754ed0d25cb7547d5de50b25c7554ed" ++
            "0d0782fa6554ed3bde7020a85f46d5bee30d0782fa6554ed7bde50b25c7754ed" ++
            "0d25cb7547d5de50b25c7754ed0d25cb7547d5de50b25c7754ed0d25cb7547d5" ++
            "de50b25c7554ed0d0782fa6554ed3bde7020a85f46d5bee30d0782fa6554ed7b" ++
            "de50b25c7754ed0d25cb7547d5de50b25c7754ed0d25cb5547d5de6e20a85f06" ++
            "d5bee3ed0682fa654ced3bde6e20a85f86d4bee32d19e19a0f69bf251f5cf321" ++
            "edb764836b3ea4fd865c70d521b53754ad571d527b43cd7ad521b53754ac571d" ++
            "527bc381a07e1953fb8e371c08ea9741b5ef78c381a07e1955fb9e379429d71d" ++
            "559b0fb06ff3ff43fc32aaf63d6f2855ae3baaf68662e5baa36a6f2857ae3baa" ++
            "f68682e5baa36a6f2859ae3aaaf6860341fd32aaf61d6f3810d42fa36adff186" ++
            "0341fd32aaf63d6f2859ae3baaf686a6ca7547d5de50b25c7754eded248b5f47" ++
            "d5bee7ed248b5f47d5bee7ed248b5f47d5bee73ec932",
    },
    .{
        .kind = .text_100k,
        .quality = 1,
        .compressed_hex = "ab4fc30000a8aaaaaafeef7d3939dc1b1a4c8457a9c3b92e97eaaea88aeceeca" ++
            "ec8e8aac5ea8c08b72fa1ed6c260906e01f55d43d854bc65e8f238d4c2c4a2fd" ++
            "8f3f7ef9faf67a7e787dbebfbdfefdfdcbdffef1faebc7b7ff7c7dfdf2edbfaf" ++
            "bf7fffed5fbfbfbefdf1f6f1fa7c7f7bfdf3a7ffffeff5f3b75f5fcfebf3cb6f" ++
            "6fbffff9f5d3d79f5f9fef6f5f5f1fdfbffefefa7cfff8f6fdd7f7d7e7fbdbeb" ++
            "976f1f6fbf7fbe3ebfbd3edfdf5e1f5ffe78fbf8cb9f7efcf2f5ed353fccab8c" ++
            "91955923908111cad0886464c43236129918a94c8d9ccc1999f0e8ce3c135746" ++
            "67acacce5a810eac508756a4232bd6b195e8c44a756ae574cec8e64967adacce" ++
            "5a599db5b23a6b6575d6caeaac95d5592babb3565667adacce5a810eac400756" ++
            "a0032bd08115e8c00a7460053ab0021d58810eac400756a8432bd4a115ead00a" ++
            "7568853ab4421d5aa10ead508756a8432bd4a115e9c88a7464453ab2221d5991" ++
            "8eac484756a4232bd29115e9c88a7464c53ab6621d5bb18ead58c756ac632bd6" ++
            "b115ebd88a756cc53ab6621d5b894eac442756a2132bd18995e8c44a7462253a" ++
            "b1129d58894eac442756aa532bd5a995ead44a756aa53ab5529d5aa94ead54a7" ++
            "56aa532bd5a995d3392ba773564ee7ac9cce59399db3723a67e574cecae93edc" ++
            "042a339d8fd1b9d37d36f0cc93261d4c9c19199a59199981ecbb2d70e7e1c44c" ++
            "cc48a6662c736622fbb2af799e8eec8c99d3592b1329dd198c9c191d9a591d99" ++
            "818ecd502766a45333d6393391d943caeace746467cc9cce5ad964e9ac99d559" ++
            "33abb3665667cdacce9a599d35b33a6b667560667560667560063a30031d9881" ++
            "0ecc400766a00333d08119e8c00c7468063a34031d9aa10ecd508766a84333d4" ++
            "a119ead00c7568863a34431d99a18ecc504766a42333d29119e9c88c7464463a" ++
            "32231d99918ecc48c766a46333d2b119ebd88c756cc63a36631d9bb18ecd58c7" ++
            "66ac6333d68919ebc48c7562263a31139d98894ecc442766a21333d18999e8c4" ++
            "4c746a263a35139d9aa94ecd54a766aa5333d5a999ead44c756aa63a35539d33" ++
            "53dd8705d03bbddbe5cc9939dd8715d03b372becd0cceac80c746c86b20ff7c2" ++
            "39c9ccfa662cb36622033395a1999391d1d92753baef76c1dd67646274f75999" ++
            "1ad94a6de88cacf0c322a8edd48667668533d65933d18199ead0cce9c8caa44a" ++
            "77c6236746276656a766a0736628b3c794d5d9d19d9d15ce5867cd440766aa43" ++
            "33a7232b9b2c9d35b33a6b6675d6cceaac99d58199d58199d58199d58199d581" ++
            "99d58119e8c00c7460063a30031d98810ecd408766a04333d0a119e8d00c7468" ++
            "863a34431d9aa10ecd508766a82333d49119eac80c7564863a32431d99918ecc" ++
            "484766a42333d29119e9d88c746c463a36231d9b918ecd48c766ac6333d6b119" ++
            "ebd88c756cc63a31639d98b14ecc582766ac1333d68999e8c44c7462263a3113" ++
            "9d98894ecd44a766a25333d1a999e8d44c746aa63a35539d9aa94ecd54a766aa" ++
            "7366aafbb0087ab7f688bb8d47dc6d3de26ecf23ce5eb274cecce93edc0be756" ++
            "662eea573fedd4da8933948119c9d08c656426b22f7781cac4ccc9d4e8e00994" ++
            "f0c38946f66111f4e2598f80526d78661fe80c7560463a34631d99898ecd5427" ++
            "664ea7562658ba3337726664f698b23a18ddd959e10c74d60c7560463a34631d" ++
            "99898ecd5427664ea75636593a6b667560667560667560667560667560667560" ++
            "667560667560667560063a30031d9a810ecd408766a04333d0a119e8d00c7468" ++
            "063a34031d9aa10ecd504766a82333d49119eac80c7564863a32431d99a18ecc" ++
            "504766a42333d2b119e9d88c746c463a36231d9b918ecd48c766a46333d2b119" ++
            "ebd88c7562c63a31639d98b14ecc582766ac1333d68919ebc48c7562263a3113" ++
            "9d9a894ecd44a766a25333d17d5804bd883de222f1888bd4232e721e71d064e9" ++
            "d44c75ce4c751f16412f0a8fb8283de2a2f2888bda232e1a8fb868bde1a2e70d" ++
            "07972b9dbdc95e9d1b194c9c59199a818ccc50c66624133396a999c89c99cabe" ++
            "2c829e3b8f387c12a53bb30f7474f98c0e8c2e9fd5a119e8c80c756c463a3163" ++
            "9d9a89ce99a9cc1ed75797cfc9acd5e1244b67cd8cce9a199d35333a6b6674d6" ++
            "cce8ac99d15933a3b36646076646076656076656076656076656076656076656" ++
            "0766560766560766568766568766a04333d0a119e8d00c7468063a34031d9a81" ++
            "0ecd408766a02333d09119eac80c7564863a32431d99a18ecc504766a82333d4" ++
            "9119ead80c756c463a36231d9b918ecd48c766a46333d2b119e9d88c746c463a" ++
            "31239d98b14ecc582766ac1333d68919ebc48c7562c63a31639d98b14ecd58a7" ++
            "66a25333d1a999e83e2c825e061e71197ac465e41197b1475c261e71997ac465" ++
            "ce230e9b2c9d3353dd877f097fd9f588cbc2232e4b8fb8acbce1b2f686cbc61b" ++
            "2e5b6fb8ec79c3e1854a47d59fd5b991f1c499958919c8d40c65ce8c641f1641" ++
            "2fcf5e712e5ef1db562d18a1128d484946a46423528a1129d58894ce8884f625" ++
            "c0eaeab1cc5a5d3d917d5804bd7aea1157cf79c4d11c55bab3fa76aece8c8ead" ++
            "ceac4eacce40a75667a873566724836499191d98191d98191d98191d98591d98" ++
            "591d98591d98591d98591d98591d9a591d9a591d9a591d9a591d9a810ecd4087" ++
            "66a04333d0a119e8d00c7464063a32031d99818ecc404766a82333d49119eac8" ++
            "0c7564863a32431d9ba18ecd50c766a86333d4b119e9d88c746c463a36231d9b" ++
            "918ecd482766a41333d28919e9c48c7462c63a31639d98b14ecc582766acfbb0" ++
            "087a6579c495ed11578e475cb91e71e5f388a3244ba766a25333d1a999e8d44c" ++
            "746a263a6726ba0f7f0df42af188abd423ae721e71d464e99c99ea9c99ea3edc" ++
            "0ba79099cbded5296576e28c6460c63234131999a9eccb5de06462e512a5d389" ++
            "3323736656f66111943ab5e19959e10c75d68c7460c63a34131d99a98ecd9c4e" ++
            "8c8e9f5ce9ce74e4cce89c9995d963ca8a5bb5e1d93162e1d935622518b1128d" ++
            "584946ac6423568a112bd58895ce8885902c33a30333a30333a30333a30333a3" ++
            "0333a30333a30333ab0333ab0333ab4333ab4333ab4333ab4333ab4333ab4333" ++
            "ab4333ab4333d0a119e8d00c7464063a32031d99818ecc404766a02333d09119" ++
            "e8c80c7564863a32431d9ba18ecd50c766a86333d4b119ead80c756c863a3623" ++
            "1d9b918ecd482766a41333d27d5804bd963ce25af6886bc523ae558fb8d679c4" ++
            "b193a51333d68919ebd48c756ac63a35639d9ab1eec35f03bd763ce2daf5886b" ++
            "9f471c27593a35139d9a89ce9989eec322e875e811d791475cc71e719d78c475" ++
            "ea11d7396f386eb074e6b277753a323b71666560063234431999918ccd582666" ++
            "22533395393327fbb0087a7c81129a15aece8dce9a591d98810ecd504766a463" ++
            "33d68999e8d44c75ceccc9ec717d75f2244b67ad4e1e9db53a7974d64a5ab525" ++
            "1a89928c44c946a2142351aa91289d9108215966460766460766460766460766" ++
            "4607664607664607664607664607664687665687665687665687665687665687" ++
            "66568766568766568766568766564766a02333d09119e8c80c7464063a32031d" ++
            "99818ecc404766a02333d0b119ead80c756c863a36431d9ba1eec322e80de511" ++
            "37b447dc301e71c37ac40dcf234e942c9d98914ecc482766a41333d28919e9c4" ++
            "8c7462463a31239d98914ecd58a766ac5333d6a919eb3e2c82de981e716379c4" ++
            "8ded11378e47dcb81e71e3f38893244bf76111f426e31137598fb8093ce226f4" ++
            "889bc8236e626fb849bce126f5869b9c379c34553abc365f9d8e8c26ceac8ccd" ++
            "402666285333923933967d5804bd693ce2a6f5889b9e479c5ca67467f875599d" ++
            "1b1d599d5b1d5bfdb6552b46a25423513a2311da9700b3739159b39fb66abf2c" ++
            "829e3b8f387d92a5b356a78fce5a9d3e3a6ba5adda528c54a946aa74462a8464" ++
            "599d3e3ab03a7d746075fae8c0cce8c0cce8c0cce8c0cce8c0cce8c0cce8c0cc" ++
            "e8d0cce8d0cce8d0cce8d0ccead0ccead0ccead0ccead0ccead0ccead0cceac8" ++
            "cceac8cceac8cceac80c7464063a32031d99818ecc404766a02333d0b119e8d8" ++
            "0c746c063a36431d9ba18ecd50c766a86333d4b119ead80c7562863a31439d98" ++
            "a14ecc482766a41333d28919e9c48c746246ba0f8ba0b7b247dc2a1e71ab7ac4" ++
            "adce234e9d2cdd8745d05b8f47dc7a3de2d6f0885bd3236e2d8fb8b53de2d6f1" ++
            "885bd7236e7d1e719a64e99c99e89c99e83efc4bf8dbc01b6e436fb88dbce136" ++
            "f686dbc41b6e536fb8cd79c36923a59302c2ea74643a716665ce0c641f16416f" ++
            "4b8fb8ad3ce2b6f688dbc6236e5b8fb8ed79c4e9c54af76111f4f6c6236e6f3d" ++
            "425bb5a17db5383b4799353b27d98745d0dbb3579c8b57fcb6554b46aa6423a7" ++
            "1423a75423a774fe30",
    },
    .{
        .kind = .text_100k,
        .quality = 5,
        .compressed_hex = "5b9f8601408cba84f2135aa0ab9dcef3c02f1242e6ffffff9e0705b07dd09311" ++
            "a022f74e5bcf2adc8016b4a0f40143bcfbc27502b9e4e955592cfc056d3cf4bf" ++
            "7ffaddcf5f3def276f76f1cf6bff7fcfe7bffff2cfcfcfd7bffcfb7cffd74fbf" ++
            "fef1fcf2f757bf7fc9fffaf1b3ffff7bbefce59be77dbef5af23f2c713f337cf" ++
            "ef7ffdfcc7f304feddd7bffcfed51f7f3eef4dffcf1fe95f1f3f5c6f78cece10" ++
            "6718f28c439d69e8330f739661cf3adcd986f7ec96e7e6f1e1e9a7edba3cfddd" ++
            "e9f2f477a7cbd3df9d2e4f7f77ba3cfddde9f2f477a7cbd3df9d2e4f7f777a89" ++
            "3b2c718725eeb0c41d96b8c3127758e20e4bdc61893b2c718725efb8e41d97bc" ++
            "e392775cf28e4bde71c93b2e79c725efb8e41d97bad352775aea4e4bdd69a93b" ++
            "2d75a7a5eeb4d49d96bad352775aface4bdf79e93b2f7de7a5efbcf49d97bef3" ++
            "d2775eface4bdf7999bb2c739765eeb2cc5d96b9cb327759e62ecbdc6599bb2c" ++
            "739765efbaec5d97bdebb2775df6aecbde75d9bb2e7bd765efbaec5d97bbdb72" ++
            "775bee6ecbdd6db9bb2d77b7e5eeb6dcdd96bbdb72775bdebbbbbc777779efee" ++
            "f2dedde5bdbbcb7b7797f7ee2e2f3c042f07ced35785d905ffa3e705f3d287f2" ++
            "d287f6d287f1d287f5d287f3d287d74b725f337def271f9e4b2eef1dde2ebf1e" ++
            "b23c0eb5c4a1973ccc52875dfa70cb1cdea77b6b1fbe963b3ccb7b87b76bb01f" ++
            "d2f21c6a89432f7998a50ebbf4e19639bc4f37d83e7c2d77789657fe77c9d35f" ++
            "7f3e642dcfa19638f4928759eab04b1f6e99c3fb7497edc3d772876779eff076" ++
            "35f6435a9e432d71e8250fb3d461973edc3287f7e956db87afe50ecff2dee1ed" ++
            "92ec87b43c875ae2d04b1e66a9c32e7db8650eefd3fdb60f5fcb1d9ee5bdc3db" ++
            "75d90f69790eb5c4a1973ccc52875dfa70cb1cdea79b6e1fbe963b3ccb7b87b7" ++
            "8bb31fd2f21c6a89432f7998a50ebbf4e19639bc4f77de3e7c2d777896f70e6f" ++
            "57683fa4e539d412875ef2304b1d76e9c32d73788785fb9fe959a585494f60da" ++
            "137867791be86da0e53dbccb0bcfc2d3855a384fc97949ced3d780e0159ffeb1" ++
            "9649b152fb61bcf461bdf4e1bcf4e1f5125c044d112845a016715a705a705a70" ++
            "5a705a705a705280528052805a705a705a705a705a705a705a70528052805280" ++
            "5a705a705a705a705a705a705a705280528052805a705a705a705a705a705a70" ++
            "5a705280528052805a705a705a705a705a705a705a705280528052805a705a70" ++
            "5a705a705a705a705a705280528052805a705a705a705a705a705a705a705280" ++
            "528052805a705a705a705a705a705a705a705280528052805a705a705a705a70" ++
            "5270528cf34fc1e523c58793829302f414f414f49493929312943250ca402de3" ++
            "b4e4b4e4b4e4b4e4b4e4b4e4a404a504a504b5e4b4e4b4e4b4e4b4e4b4e4b4e4" ++
            "a404a504a504b5e4b4e4b4e4b4e4b4e4b4e4b4e4a404a504a504b5e4b4e4b4e4" ++
            "b4e4b4e4b4e4b4e4a404a504a504b5e4b4e4b4e4b4e4b4e4b4e4b4e4a404a504" ++
            "a504b5e4b4e4b4e4b4e4b4e4b4e4b4e4a404a504a504b5e4b4e4b4e4b4e4b4e4" ++
            "b4e4b4e4a404a504a504b5e4b4e4b4e4b4e4b4e4b4e4b4e4a404a504a504b5e4" ++
            "b4e4b4e4b4e4a424cfc2afdc4ab953eba41c27252725272527252725e829e829" ++
            "e969a054815ac569c569c569c569c569c569c549054a054a056ac569c569c569" ++
            "c569c569c569c549054a054a056ac569c569c569c569c569c569c549054a054a" ++
            "056ac569c569c569c569c569c569c549054a054a056ac569c569c569c569c569" ++
            "c569c549054a054a056ac569c569c569c569c569c569c549054a054a056ac569" ++
            "c569c569c569c569c569c549054a054a056ac569c569c569c569c569c569c549" ++
            "054a054a056ac569c569c569c549c54935f228fc4a2bd54aad3c08bf722b5539" ++
            "a938a938a938a938a940a9223d8df436d05b4e6b4e6b4e6b4e6b4e6b4e6a506a" ++
            "506a506b4e6b4e6b4e6b4e6b4e6b4e6b4e6a506a506a506b4e6b4e6b4e6b4e6b" ++
            "4e6b4e6b4e6a506a506a506b4e6b4e6b4e6b4e6b4e6b4e6b4e6a506a506a506b" ++
            "4e6b4e6b4e6b4e6b4e6b4e6b4e6a506a506a506b4e6b4e6b4e6b4e6b4e6b4e6b" ++
            "4e6a506a506a506b4e6b4e6b4e6b4e6b4e6b4e6b4e6a506a506a506b4e6b4e6b" ++
            "4e6b4e6b4e6b4e6b4e6a506a506a506b4e6b4e6b4e6b4e6a4eea71528f937a9c" ++
            "d4e439f89556ea92a7e0576ea52e27352735e81fe3cb47ea4fa8759cd6a0b7a0" ++
            "b7a0b79c369c369c34a034a034a0369c369c369c369c369c369c369c34a034a0" ++
            "34a0369c369c369c369c369c369c369c34a034a034a0369c369c369c369c369c" ++
            "369c369c34a034a034a0369c369c369c369c369c369c369c34a034a034a0369c" ++
            "369c369c369c369c369c369c34a034a034a0369c369c369c369c369c369c369c" ++
            "34a034a034a0369c369c369c369c369c369c369c34a034a034a0369c369c369c" ++
            "369c349c34e3a41927cd3869386938693869386938693869406902a509d4264e" ++
            "1b4e1b4e1b4e1bd05bd05bd053505a505a505b4e5b4e5b4e5b4e5b4e5b4e5b4e" ++
            "5a505a505a505b4e5b4e5b4e5b4e5b4e5b4e5b4e5a505a505a505b4e5b4e5b4e" ++
            "5b4e5b4e5b4e5b4e5a505a505a505b4e5b4e5b4e5b4e5b4e5b4e5b4e5a505a50" ++
            "5a505b4e5b4e5b4e5b4e5b4e5b4e5b4e5a505a505a505b4e5b4e5b4e5b4e5b4e" ++
            "5b4e5b4e5a505a505a505b4e5b4e5b4e5b4e5b4e5b4e5b4e5a505a505a505b4e" ++
            "5b4e5b4e5b4e5af22cfc4a2bed4ead3c09bf722bed4aad939693969396939693" ++
            "969316943650da406de3b4e5b4e5b4e5b4e5b4e5b4e5a4253d253d25bde5b4e3" ++
            "b4e3b4e3b4e3b4e3b4e3a403a503a503b5e3b4e3b4e3b4e3b4e3b4e3b4e3a403" ++
            "a503a503b5e3b4e3b4e3b4e3b4e3b4e3b4e3a403a503a503b5e3b4e3b4e3b4e3" ++
            "b4e3b4e3b4e3a403a503a503b5e3b4e3b4e3b4e3b4e3b4e3b4e3a403a503a503" ++
            "b5e3b4e3b4e3b4e3b4e3b4e3b4e3a403a503a503b5e3b4e3b4e3b4e3b4e3b4e3" ++
            "b4e3a403a503a503b5e3b4e3b4e3b4e3a4e3a41b27dd38e9461e845f69a52b79" ++
            "0c7ee556ba72d271d271d281d2054a17a85d9c769c769c769c769c769c769c74" ++
            "a074a074a076a0b7a0b7a0b79cf672dacb69af7f0f",
    },
    .{
        .kind = .text_100k,
        .quality = 11,
        .compressed_hex = "5b9f8621a21a550067821d0b991e0cf126cf662ba5655ed873ba6929bce5991b" ++
            "5e81cce9e480fdff0e85415ba2819c2a382900ba6a9bb5006aec634fb44d6ef8" ++
            "b9d9559242dc0ecc7c6b47b23dbaffc7195b352faefafc3223867852520d60b2" ++
            "2fd3be2838fcd2b0d5bb214406c88c5099a033c36481cd0a375b78d9c197bd3f" ++
            "c4e43b4c243a487694ea24dd59a68b6c57b9ddcaeb4ebeec0d39771c890e921d" ++
            "a53a497796e922db556eb7f2ba932f7b43cd9d46a2836447a94ed29d65bac876" ++
            "95dbadbceee4cbded073e791e820d951aa937467992eb25de5762baf3bf9b237" ++
            "ccdc65243a487694ea24dd59a68b6c57b9ddcaeb4ebeec0d3b771d890e921da5" ++
            "3a497796e922db556eb7f2ba932f7bc39dbb1d890e921da53a497796e922db55" ++
            "6eb7f2ba932f7bc39bbb1b890e921da53a497796e922db556eb7f2ba932f7bc3" ++
            "37776f243a487694ea24dd59a68b6c57b8ef0d781de0cbf88f98110a22346418" ++
            "a8b0d0e1c284071b3eb81f62222f847c1d97985012a125c34885950e57263cd9" ++
            "f0c13de4c80b215fc72527944468c9305261a5c395094f367c700f35f242c8d7" ++
            "71a90925115a328c5458e97065c2930d1fdc438fbc10f2755c7a424984960c23" ++
            "15563a5c99f064c307f730232f847c1d97995012a125c34885950e57263cd9f0" ++
            "c13decc80b215fc76527944468c9305261a5c395094f367c700f77e48590afe3" ++
            "7227944468c9305261a5c395094f367c700f6fe48590afe3f226944468c93052" ++
            "61a5c395094f367c700fdfc80b215fc7e59b5012a125c34885857e71c084800d" ++
            "093714bcd0f0657990336121c2850c0f2a7cd01f62c884900d293794bcd0f275" ++
            "5962c24a842b199e54f8a00f3932216443ca0d252fb47c5d969cb012e14a8627" ++
            "153ee8438d4c08d9907243c90b2d5f97a526ac44b892e149850ffad023134236" ++
            "a4dc50f242cbd765e9092b11ae647852e1833eccc884900d293794bcd0f27559" ++
            "66c24a842b199e54f8a00f3b32216443ca0d252fb47c5d969db012e14a862715" ++
            "3ee8c31d9910b221e58692175abe2ecb9db012e14a8627153ee8c31b9910b221" ++
            "e58692175abe2ecb9bb012e14a8627153ee8c33732216443ca0d252fb47c5d96" ++
            "6fc242bc3820434085840e05131a360cdcb0f0c2852fbb0735133e880f312443" ++
            "4885940e25135a368cdcb0f2c295afbb25267c10871cc9105221a543c984960d" ++
            "2337acbc70e5eb6ec9091fc4a14632845448e95032a165c3c80d2b2f5cf9ba5b" ++
            "6ac20771e8910c2115523a944c68d93072c3ca0b57beee969ef0411c66244348" ++
            "85940e25135a368cdcb0f2c295afbb65267c10871dc9105221a543c984960d23" ++
            "37acbc70e5eb6ed9091fc4e18e6408a990d2a16442cb86911b565eb8f275b7dc" ++
            "091fc4e18d6408a990d2a16442cb86911b565eb8f275b7bc091fc4e11bc91052" ++
            "21a543c984960d23372cbc17077c1d866f424284820c0d15063a2c4cb8b0e1c1" ++
            "0d1fbc0f31e4cbf0a467424a84920c2d15463aac4cb8b2e1c90d1fbc438e7c1d" ++
            "96989012a124434b85910e2b13ae6c7872c307ef50235f872527a44428c9d052" ++
            "61a4c3ca842b1b9edcf0c13bf4c8d761a90929114a32b45418e9b032e1ca8627" ++
            "377cf00e33f275587a424a84920c2d15463aac4cb8b2e1c90d1fbcc38e7c1d96" ++
            "999012a124434b85910e2b13ae6c7872c307ef7047be0ecb4e48895092a1a5c2" ++
            "4887950957363cb9e1837778235f87e54e48895092a1a5c24887950957363cb9" ++
            "e18377f846be0ecb9b9012a124434b85910e0bf3e2800d013724bc50f0751ebe" ++
            "09031116325ca8f0a0c307f321866c08b921e585922ff3939909231156325ca9" ++
            "f0a4c30773c8910d2137a4bc50f2755e62c24884950c572a3ce9f0c11c6a6443" ++
            "c80d292f947c9d979c30126125c3950a4f3a7c30871ed9107243ca0b255fe7a5" ++
            "268c4458c970a5c2930e1fcc61463684dc90f242c9d779e909231156325ca9f0" ++
            "a4c30773d8910d2137a4bc50f2755e66c24884950c572a3ce9f0c11ceec88690" ++
            "1b525e28f93a2f3b6124c24a862b159e74f8600e6f6443c80d292f947c9d973b" ++
            "6124c24a862b159e74f8600edfc886901b525e28f93a2f6fc24884857c714085" ++
            "800e09130a3634dc30f0c2c2d7edf04d7810e183fc10432a8474489950b2a1e5" ++
            "86911756be6c9fec4c7812e1833ce44885900e29134a36b4dc30f2c2cad7ed12" ++
            "139e44f8200f355221a443ca84920d2d378cbcb0f275bbe48427113ec8438f54" ++
            "08e99032a16443cb0d232fac7cdd2e35e149840ff2302315423aa44c28d9d072" ++
            "c3c80b2b5fb74b4f7812e1833cec4885900e29134a36b4dc30f2c2cad7ed3213" ++
            "9e44f8200f77a44248879409251b5a6e187961e5eb76d9094f227c9087375221" ++
            "a443ca84920d2d378cbcb0f275bbdc094f227c90876fa44248879409251b5a6e" ++
            "187961e17b6f0c6f424084840c05151a3a0c4c58d870e186072f7cf07d87b17c" ++
            "134222a46428a9d0d26164c2ca862b373c79e183ef8cf3e4ce84900829194a2a" ++
            "b4741899b0b2e1ca0d4f5ef8e0bbd32c312124424a86920a2d1d4626ac6cb872" ++
            "c393173ef8ee3c4b4e08899092a1a4424b8791092b1baedcf0e4850fbebbcc52" ++
            "134222a46428a9d0d26164c2ca862b373c79e183efaeb3f484900829194a2ab4" ++
            "741899b0b2e1ca0d4f5ef8e0bbdb5966424884940c25155a3a8c4c58d970e586" ++
            "272f7cf0dddd2c3b2124424a86920a2d1d4626ac6cb872c393173ef8eede2c77" ++
            "424884940c25155a3a8c4c58d81707dc10f042c2d76978131a220c6458a870a1" ++
            "c383091fec87187243c80b295fa7e59bd0126124c34a852b1d9e4cf8600f3972" ++
            "43c80b295fa6276f26b44418c9b052e14a8727133ed8438ddc10f242cad76989" ++
            "092d114632ac54b8d2e1c9840ff6d0233784bc90f2755a72424b84910c2b15ae" ++
            "747832e1833dccc80d212fa47c9d969ad0126124c34a852b1d9e4cf8600f3b72" ++
            "43c80b295fa7a527b44418c9b052e14a8727133ed8c31db921e48594afd33213" ++
            "5a228c6458a970a5c393091fece18ddc10f242cad769d9092d114632ac54b8d2" ++
            "e1c9840ff6f08ddc10f242cad769b9135a228c6458a8170774089890b0a1e086" ++
            "861706beaec39b7021c2830c1fd48718d2216442ca86921b5a5e18f9ba2edf84" ++
            "2b119e64f8a00e39d2216442ca86921b5a5e18f9b23ef966c295084ff2a707",
    },
    .{
        .kind = .zeros_100k,
        .quality = 0,
        .compressed_hex = "ab4fc30000a8aaaaaafe31725db7f5ffaefaf7dc5bdd33aacbdb18ee8a170b0b" ++
            "0b1b1bab7a99511d7cf8f06330188ce34c56d56030180c068339d419918ad228" ++
            "1c16da49f69ec06d7ebfbd0b70ee3700f8ed4a37",
    },
    .{
        .kind = .zeros_100k,
        .quality = 1,
        .compressed_hex = "ab4fc3000002800de0c0359cd46603b80087e52bbf0003",
    },
    .{
        .kind = .zeros_100k,
        .quality = 5,
        .compressed_hex = "5b9f86014002201e0b24cb2f00",
    },
    .{
        .kind = .zeros_100k,
        .quality = 11,
        .compressed_hex = "5b9f86817f02201e0b04b2fc0200",
    },
    .{
        .kind = .utf8_text,
        .quality = 0,
        .compressed_hex = "8b01080080aaaaaaeaff7415b81bd8f16e60aa0066066aaa006606a057355500" ++
            "0383bb01981e0ccc4e76300333b09b011880ddf474530150b0a3fddf55ff9e7b" ++
            "ab7b4675791bc35df1626161616363552f33aa830f1f7e0c0683719cc9aa1a0c" ++
            "0683c16030873a2352511a85c3423bc9de13fc1033b7312640babb6204bc1ac0" ++
            "bddc5da92014bc35507321cb844710c6354cc7b7cf683ad427ea074d8faaa5a5" ++
            "2872f817aba0a175134316ebef6907006e",
    },
    .{
        .kind = .utf8_text,
        .quality = 1,
        .compressed_hex = "8b01080080aaaaaaeaff7465b81bd8f16e60aa0066066aaa0066066057355300" ++
            "0383bb01981d0ccc4e76300333b09b011880ddf474330150b0a3c1015cfc4a53" ++
            "29e6b0015c02c3c5c8ae422894f6ca04c3ab3bd847da33548ce31d0c72a9ca34" ++
            "901e5cbfb871ffb6894c43f541f54da6255df1542531fe79d028785ef888aea7" ++
            "1d0018",
    },
    .{
        .kind = .utf8_text,
        .quality = 5,
        .compressed_hex = "1b031000e4e226e99f77a18f31744cc02c6e5bdb9eac07092672629eb4058037" ++
            "92b785799fade2609a0e24b8fba65851005f1b3700f8ba026ad5e26c06b6bad9" ++
            "0e00a8a8295f28bfa86829cd24cbd135f8fb2e85500a4216ac",
    },
    .{
        .kind = .utf8_text,
        .quality = 11,
        .compressed_hex = "1b0310f88dd4510ddbddd46da98e6e2d8282caff838657737f6a2e14f586c7fd" ++
            "6225fd0e9fdb219f5252a2870e6b16c25006263ab2441c91bba5e19123df7208" ++
            "bc008e7968b582be134a69ca1146e2aebe267ec63d44b31d0008",
    },
    .{
        .kind = .binary_pattern,
        .quality = 0,
        .compressed_hex = "8bff0f0080aaaaaaea7f5dd7edffaefaf7dc5bdd33aacbdb18ee8a170b0b0b1b" ++
            "1bab7a99511d7cf8f06330188ce34c56d56030180c068339d419918ad2281c16" ++
            "da49f69ee01f60010041201130499804954cbd12abc68e8188c5ac937ace5184" ++
            "5dca7750642346414423e650f52adf44d3aef8d3eea5cac12ca619d201ac3724" ++
            "3a690a311261a220a36093308be8baa5b6ed80b358e66da06be45f72441f7265" ++
            "7e1bcc70d712e560e792d4f1ce9bfce5089e27f23d9419101e573a0b225d8c14" ++
            "8558a908b1d0909190d1b08968d845944ddc634a7a375e515835fc4ae73ec954" ++
            "c3baeec9f4b3d6d134b20fc81dba21342a7f142b0075ba30bd76852a91fcaeb5" ++
            "a6f99aa94af073b073f04b685a0566756e03d06ac50efd70fb8cc0ebd481eaf5" ++
            "10863de82f8a0d080e4b2c193e47920c9940b71aa3cc848980cfa69b72c25d8c" ++
            "55c47958682948494829e858f924d54cdda2f2dbe6afc0c924ac13da0fa0392c" ++
            "326700391c6bae28ad6a9f3883e6b0adbae18cbb50ec67a863ee557a48137e6d" ++
            "7615c678db18eb68eb98daf9c695f6ed009229fa359e1318165d30072c51861c" ++
            "8956a304bfda9c999edbbc8560d64b9c45d06f46723d5459503ff646eb32c35c" ++
            "cdb4e4c5f8b9d8d938b805c415b42d3c22731a270e7fb038b57c8b269ff0a4bd" ++
            "aaf790a542fa7fb87dfa4164520f687d6609dc66c902f778f380cce7d88be0fd" ++
            "1e8c37e42784070406452615364d9e02914ab916adc08a858ec3a8977cc85782" ++
            "59ce7354602742454027e254f12edb42d5a8fed7eaa3ccc528a01fd607aa3322" ++
            "3c6d0c351465a424a56495348decbca3b2eb86b75ee069a46de25b7640197463" ++
            "7a1fc874d316e164e396d0f5ca9ff8e30e9823f639921f141a513c0f245b8812" ++
            "815caf0cb7d4969596d5b68d6edc419249da654e7c315a555e33f84ee338cf52" ++
            "c5beeacdf0b7d2d530b60bcc19be27322c79102f0673bc34b970812e97faaab3" ++
            "a2fd9cad4cf475b475f44d6c5c0362736a07d66ec108f974fd8ac6efd085ecf3" ++
            "168039ec2b8e090c0a4f281d3a41940a9f44b31ea5ca808d86c9a29f74c6598a" ++
            "51c27f5c6e2d4e4d4e2dee5cff22d14ad9a6f4dfe2a9c6cd20aa15de0ba43f2a" ++
            "3461063d186faa2ca96e9b3c85e0b6abbce588bf56ea63ac65e8517e4e177a6b" ++
            "7213c27cdd1ced6ced9cdcfdc293f2eb06962ffe3198151c125b36012855821a" ++
            "8f50a502bbde989d9adfb88366d04d9a41d46b40743b505d5639f240ed36c55a" ++
            "c9b2e0c3febddedd3ebc01c211b2293a24771c210a79b63cb17a8d209bf4a0bb" ++
            "acf196a344fe7bbc79fe476254096e7b620dd860cf06f37cf584c8e1de8fe6fb" ++
            "1a8a33e22382030202432213324b9a06974ebf10a9c48c838ac7ae9178cc5386" ++
            "5fc87552662144434621e452f728dd46d1acfad1eca7c8c32ea41bd003ae3526" ++
            "386b08331063a022a162913289eab8a7b4ef82b15ae46fa269e65d70461d7067" ++
            "7c19ce72d510e762e590d6f3cc99fee70a9c25f03f961b121c553809205f8e16" ++
            "875aab0ab3d2929392d3b28b6ada47964fde614878355c535a37fe48e53ccb56" ++
            "c1b8eccbf6b1d4d336b00dca1fb82336287d16290277b832bf74872893feacb7" ++
            "a4fb98ab48f271b271f2496a580764776c01d268c70cff72f98ec2e9d683e8f7" ++
            "12843fea2d880f0a0c492e1b3c45900e9b42b518a1ce868b82cda49970c05f8e" ++
            "57c67b5a6a2b4a4b4a2bea5afb26d74edfa0f0d9e4adc2cb26ae11d80da23b2e" ++
            "3065023b1e69ac2aaf689d3a81e4b2afb8e38eb952ee65aa61ec57784a117c6f" ++
            "7417c47ad91ae96ae99ad8fbc497f4ef02902bf8379c111a145f32052e53841e" ++
            "8b54a106bdd89e9b9cd9be8762d4499e47d26d44703f565b523df444e930c15e" ++
            "cfb6e6c7fabbdadb3aba07c617b62f3e207118250c7db23ab77e89249df2a6bf" ++
            "a8f592a740f87dba7ff84366500d6a7f640bde64cb00f57af182cee5da89e2ff" ++
            "1c8e35e62586050604472417344f9c009348bb14afc288878cc1aa957eca5580" ++
            "5bcc7156622540474225e056f32cd940d7aafcd5e8a1cec72aa21dd405a83120" ++
            "3e6f0e371667a626a76697368feebea1b0e984b55ce26ba66fe05974421b7661" ++
            "781dca76d114e366e194d2f7c89dfae10c9a21f43b901d1618533e0d26598a10" ++
            "835ead0eb5d6949794d7b48f6cde43904bd8674c7e3358575c31fa4ce13acd50" ++
            "c7bce8cff2b5d0d732b409ce1bbc25302e7b122d0471be36bb72832c95f8a8b1" ++
            "a0ff9eaf4ef677b677f64f6e5e0160716805d46cc30afb76ff88c4edd287eef1" ++
            "14823bee298c0b0e084d2a1f384396089d46b11ca7c8828f84cba09d76c45b88" ++
            "53c07d5e6c2f4c4f4c2fec5efd20d348dba4f6dde0abc4cf22a817dc09a63d28" ++
            "3663043f1a6da82eab6c993e87e2b4a9bee78abd54e861ae67ea537c4c157869" ++
            "7011c07edf1eef6eef9edeffc091f0e904942dfc339a171e105934032a578018" ++
            "8d52a700b9dc9a9f98ddba8164d24f9843d669427639525f543bf042ef34c758" ++
            "cbb0e2c1fcbfdcdf3cbe03c013b02b3826751e23087bb43eb3788f2299f6a2b9" ++
            "aef394a146fc79be7bfc4560560b6c79600fda62cd04f17ef786cae3dc8de4f9" ++
            "188831e0218001000075e0efb610006e",
    },
    .{
        .kind = .binary_pattern,
        .quality = 1,
        .compressed_hex = "8bff0f0080aaaaaaea7f5dd70d0ee0e257aa3d318b0de01218e4810500048144" ++
            "c02461125432f54aac1a3b062216b34eea3947117629df41918d1805118d9843" ++
            "d5ab7c134dbbe24fbb972a07b398664807b0de90e8a429c4488489828c824dc2" ++
            "2ca2eb96dab603ce6299b781ae917fc9117dc895f96d30c35d4b94839d4b52c7" ++
            "3b6ff29723789ec8f7506640785ce92c887431521462a522c44243464246c326" ++
            "a261175136718f29e9dd784561d5f02b9dfb24530debba27d3cf5a47d3c83e20" ++
            "77e886d0a8fc51ac00d4e9c2f4da15aa44f2bbd69ae66ba62ac1cfc1cec12fa1" ++
            "691598d5b90d40ab153bf4c3ed3302af5307aad74318f6a0bf283620382cb164" ++
            "f81c49326402dd6a8c321326023e9b6eca0977315611e761a1a5202521a5a063" ++
            "e5935433758bca6f9bbf022793b04e683f80e6b0c89c01e470acb9a2b4aa7de2" ++
            "0c9ac3b6ea8633ee42b19fa18eb957e9214df8b5d95518e36d63aca3ad636ae7" ++
            "1b57dab70348a6e8d7784e605874c11cb0441972245a8d12fc6a73667a6ef316" ++
            "82592f711641bf19c9f5506541fdd81badcb0c7335d39217e3e76267e3e01610" ++
            "57d0b6f088cc699c38fcc1e2d4f22d9a7cc293f6aade43960ae9ffe1f6e90791" ++
            "493da0f59925709b250bdce3cd03329f632f82f77b30de909f101e1018149954" ++
            "d834790a442ae55ab4022b163a0ea35ef2215f096639cf51819d0815019d8853" ++
            "c5bb6c0b55a3fa5fab8f3217a3807e581fa8ce88f0b431d450949192949255d2" ++
            "34b2f38ecaae1bde7a81a791b6896fd90165d08de97d20d34d5b84938d5b42d7" ++
            "2b7fe28f3b608ed8e7487e506844f13c906c214a0472bd32dc525b565a56db36" ++
            "ba71074926699739f1c5685579cde03b8de33c4b15fbaa37c3df4a57c3d82e30" ++
            "67f89ec8b0e441bc18ccf1d2e4c205ba5ceaabce8af673b632d1d7d1d6d137b1" ++
            "710d88cda91d58bb0523e4d3f52b1abf4317b2cf5b00e6b0af382630283ca174" ++
            "e804512a7c12cd7a942a03361a268b7ed21967294609ff71b9b5383539b5b873" ++
            "fd8b442b659bd27f8ba71a3783a856782f90fea8d08419f460bca9b2a4ba6df2" ++
            "1482dbaef29623fe5aa98fb196a147f9395de8adc94d08f37573b4b3b57372f7" ++
            "0b4fcaaf1b58bef8c7605670486cd904a054096a3c42950aec7a63766a7ee30e" ++
            "9a4137690651af01d1ed407559e5c803b5db146b25cb820ffbf77a77fbf00608" ++
            "47c8a6e890dc718428e4d9f2c4ea35826cd283eeb2c65b8e12f9eff1e6f91f89" ++
            "5125b8ed893560833d1bccf3d51322877b3f9aef6b28ce888f080e08080c894c" ++
            "c82c691a5c3afd42a412330e2a1ebb46e2314f197e21d7499985100d1985904b" ++
            "dda3741b45b3ea47b39f220fbb906e400fb8d698e0ac21cc408c818a848a45ca" ++
            "24aae39ed2be0bc66a91bf89a69977c11975c09df16538cb55439c8b95435acf" ++
            "3367fa9f2b7096c0ff586e487054e124807c395a1c6aad2acc4a4b4e4a4ecb2e" ++
            "aa691f593e798721e1d5704d69ddf82395f32c5b05e3b22fdbc7524fdbc03628" ++
            "7fe08ed8a0f459a408dce1cafcd21da24cfab3de92ee63ae22c9c7c9c6c927a9" ++
            "611d90ddb10548a31d33fccbe53b0aa75b0fa2df4b10fea8b7203e283024b96c" ++
            "f014413a6c0ad562843a1b2e0a369366c2017f395e19ef69a9ad282d29ada86b" ++
            "ed9b5c3b7d83c26793b70a2f9bb846603788eeb8c09409ec78a4b1aabca275ea" ++
            "0492cbbee28e3be64ab997a986b15fe12945f0bdd15d10eb656ba4aba56b62ef" ++
            "135fd2bf0b40aee0df704668507cc914b84c117a2c52851af4627b6e7266fb1e" ++
            "8a5127791e49b711c1fd586d49f5d013a5c3047b3ddb9a1febef6a6febe81e18" ++
            "5fd8bef880c4619430f4c9eadcfa259274ca9bfea2d64b9e02e1f7e9fee10f99" ++
            "4135a8fd912d78932d03d4ebc50b3a976b278aff7338d69897181618101c915c" ++
            "d03c71024c22ed52bc0a231e3206ab56fa2957016e31c7598995001d0995805b" ++
            "cdb364035dabf257a3873a1fab88765017a0c680f8bc39dc589c999a9c9a5dda" ++
            "3cbafb86c2a613d67289af99be8167d1096dd885e17528db45538c9b85534adf" ++
            "2377ea87336886d0ef407658604cf934986429420c7ab53ad45a535e525ed33e" ++
            "b2790f412e619f31f9cd605d71c5e83385eb34431df3a23fcbd7425fcbd02638" ++
            "6ff096c0b8ec49b410c4f9daecca0db254e2a3c682fe7bbe3ad9dfd9ded93fb9" ++
            "790580c5a11550b30d2becdbfd2312b74b1fbac75308eeb8a7302e382034a97c" ++
            "e00c5922741ac5729c220b3e122e8376da116f214e01f779b1bd303d31bdb07b" ++
            "f5834c236d93da7783af123f8ba05e702798f6a0d88c11fc68b4a1baacb265fa" ++
            "1c8ad3a6fa9e2bf652a187b99ea94ff13155e0a5c14500fb7d7bbcbbbd7b7aff" ++
            "0347c2a71350b6f0cf685e784064d10ca85c0162344a9d02e4726b7e6276eb06" ++
            "92493f610e59a709d9e5487d51edc00bbdd31c632dc38a07f3ff727ff3f80e00" ++
            "4fc0aee098d4798c20ecd1facce23d8a64da8be6bace53861af1e7f9eef11781" ++
            "592db0e5813d688b3513c4fbdd1b2a8f733792e76320c68087000600007c60b6" ++
            "100006",
    },
    .{
        .kind = .binary_pattern,
        .quality = 5,
        .compressed_hex = "1bff1f0064000e0000b5383542655d2100000041201130499804954cbd12abc6" ++
            "8e8188c5ac937ace51845dca7750642346414423e650f52adf44d3aef8d3eea5" ++
            "cac12ca619d201ac37243a690a311261a220a36093308be8baa5b6ed80b358e6" ++
            "6da06be45f72441f72657e1bcc70d712e560e792d4f1ce9bfce5089e27f23d94" ++
            "19101e573a0b225d8c148558a908b1d0909190d1b08968d845944ddc634a7a37" ++
            "5e515835fc4ae73ec954c3baeec9f4b3d6d134b20fc81dba21342a7f142b0075" ++
            "ba30bd76852a91fcaeb5a6f99aa94af073b073f04b685a0566756e03d06ac50e" ++
            "fd70fb8cc0ebd481eaf510863de82f8a0d080e4b2c193e47920c9940b71aa3cc" ++
            "848980cfa69b72c25d8c55c47958682948494829e858f924d54cdda2f2dbe6af" ++
            "c0c924ac13da0fa0392c326700391c6bae28ad6a9f3883e6b0adbae18cbb50ec" ++
            "67a863ee557a48137e6d7615c678db18eb68eb98daf9c695f6ed009229fa359e" ++
            "1318165d30072c51861c8956a304bfda9c999edbbc8560d64b9c45d06f46723d" ++
            "5459503ff646eb32c35ccdb4e4c5f8b9d8d938b805c415b42d3c22731a270e7f" ++
            "b038b57c8b269ff0a4bdaaf790a542fa7fb87dfa4164520f687d6609dc66c902" ++
            "f778f380cce7d88be0fd1e8c37e42784070406452615364d9e02914ab916adc0" ++
            "8a858ec3a8977cc8578259ce7354602742454027e254f12edb42d5a8fed7eaa3" ++
            "ccc528a01fd607aa33223c6d0c351465a424a56495348decbca3b2eb86b75ee0" ++
            "69a46de25b76401974637a1fc874d316e164e396d0f5ca9ff8e30e9823f63992" ++
            "1f141a513c0f245b8812815caf0cb7d4969596d5b68d6edc419249da654e7c31" ++
            "5a555e33f84ee338cf52c5beeacdf0b7d2d530b60bcc19be27322c79102f0673" ++
            "bc34b970812e97faaab3a2fd9cad4cf475b475f44d6c5c0362736a07d66ec108" ++
            "f974fd8ac6efd085ecf3168039ec2b8e090c0a4f281d3a41940a9f44b31ea5ca" ++
            "808d86c9a29f74c6598a51c27f5c6e2d4e4d4e2dee5cff22d14ad9a6f4dfe2a9" ++
            "c6cd20aa15de0ba43f2a3461063d186faa2ca96e9b3c85e0b6abbce588bf56ea" ++
            "63ac65e8517e4e177a6b7213c27cdd1ced6ced9cdcfdc293f2eb06962ffe3198" ++
            "151c125b36012855821a8f50a502bbde989d9adfb88366d04d9a41d46b40743b" ++
            "505d5639f240ed36c55ac9b2e0c3febddedd3ebc01c211b2293a24771c210a79" ++
            "b63cb17a8d209bf4a0bbacf196a344fe7bbc79fe476254096e7b620dd860cf06" ++
            "f37cf584c8e1de8fe6fb1a8a33e22382030202432213324b9a06974ebf10a9c4" ++
            "8c838ac7ae9178cc53865fc87552662144434621e452f728dd46d1acfad1eca7" ++
            "c8c32ea41bd003ae3526386b08331063a022a162913289eab8a7b4ef82b15ae4" ++
            "6fa269e65d70461d70677c19ce72d510e762e590d6f3cc99fee70a9c25f03f96" ++
            "1b121c553809205f8e16875aab0ab3d2929392d3b28b6ada47964fde61487835" ++
            "5c535a37fe48e53ccb56c1b8eccbf6b1d4d336b00dca1fb82336287d16290277" ++
            "b832bf74872893feacb7a4fb98ab48f271b271f2496a580764776c01d268c70c" ++
            "ff72f98ec2e9d683e8f712843fea2d880f0a0c492e1b3c45900e9b42b518a1ce" ++
            "868b82cda49970c05f8e57c67b5a6a2b4a4b4a2bea5afb26d74edfa0f0d9e4ad" ++
            "c2cb26ae11d80da23b2e3065023b1e69ac2aaf689d3a81e4b2afb8e38eb952ee" ++
            "65aa61ec57784a117c6f7417c47ad91ae96ae99ad8fbc497f4ef02902bf8379c" ++
            "111a145f32052e53841e8b54a106bdd89e9b9cd9be8762d4499e47d26d44703f" ++
            "565b523df444e930c15ecfb6e6c7fabbdadb3aba07c617b62f3e207118250c7d" ++
            "b23ab77e89249df2a6bfa8f592a740f87dba7ff84366500d6a7f640bde64cb00" ++
            "f57af182cee5da89e2ff1c8e35e62586050604472417344f9c009348bb14afc2" ++
            "88878cc1aa957eca55805bcc7156622540474225e056f32cd940d7aafcd5e8a1" ++
            "cec72aa21dd405a831203e6f0e371667a626a76697368feebea1b0e984b55ce2" ++
            "6ba66fe05974421b7661781dca76d114e366e194d2f7c89dfae10c9a21f43b90" ++
            "1d1618533e0d26598a10835ead0eb5d6949794d7b48f6cde43904bd8674c7e33" ++
            "58575c31fa4ce13acd50c7bce8cff2b5d0d732b409ce1bbc25302e7b122d0471" ++
            "be36bb72832c95f8a8b1a0ff9eaf4ef677b677f64f6e5e0160716805d46cc30a" ++
            "fb76ff88c4edd287eef114823bee298c0b0e084d2a1f384396089d46b11ca7c8" ++
            "828f84cba09d76c45b8853c07d5e6c2f4c4f4c2fec5efd20d348dba4f6dde0ab" ++
            "c4cf22a817dc09a63d283663043f1a6da82eab6c993e87e2b4a9bee78abd54e8" ++
            "61ae67ea537c4c1578697011c07edf1eef6eef9edeffc091f0e904942dfc339a" ++
            "171e105934032a5780188d52a700b9dc9a9f98ddba8164d24f9843d669427639" ++
            "525f543bf042ef34c758cbb0e2c1fcbfdcdf3cbe03c013b02b3826751e23087b" ++
            "b43eb3788f2299f6a2b9aef394a146fc79be7bfc4560560b6c79600fda62cd04" ++
            "f17ef786cae3dc8de4f9188831e0218001000041201130499804954cbd0602",
    },
    .{
        .kind = .binary_pattern,
        .quality = 11,
        .compressed_hex = "1bff1ff89f036ef371873e8a8c558468d9a8d85d751cf988b78171d901c0acf6" ++
            "08a18ed0c0b86cf573fa741607900372f3ccc22060609c8e5208f5ac037c8371" ++
            "6a9ce3ab2e040000084112481253105ad5bf9699380471fcbcf59e4b8a477eb3" ++
            "4389b947213ef71cb5b8facd97bcf26fdfa692b0da59e50e80b716ecd4143322" ++
            "9879e43c769d59a2eb4d6d3683b396453eba2eff94e7bbcb8f7e375573d72271" ++
            "ec42348777de3292633e4f15f6969584fbb5ee538fbc2be5d6a9842c1a9944a6" ++
            "b1451a7b0456d9b318ebdf7aa6e81a8c5773efb22c67d7a3ac24bb4ecbcd3d90" ++
            "b7f62272ab7f5255c0c21ea676df9d26196ff3a7ed1faa327e1e3b8f5fa6690f" ++
            "4c17de8ee2eb63fbc3dcbe2e78431dd4d8461856eb2f4a4b0587657586cfb168" ++
            "9909bad13ccf0cb3c127b3954397bc3b3360b56815528954a1b3fa92c8aaeef9" ++
            "60c7e2059c1fe4adb61fa18db59919a0b1adee4a595fff641a9f61d7f7e22a7a" ++
            "28a239c9e26da5471afe6edc4f8ed9be8d0dda0653a76f12badf0c8809071b1e" ++
            "c3ca653973804319928856bdae8f8e0ed373c74008ba59d61121dc8cf97bab5a" ++
            "eadbc17861cfa9e8cb4ff81d2ebbcde10efc4f16d4f6cef99aa7f67f58a626c3" ++
            "f9e4032fa27dd82387edfd7f96c141483471a01d9c6776cff3c776bcc7a09a05" ++
            "c3397ef889b69598f00c3807bd93c9cdca270bbadcb5cc8595860ea7252b7af9" ++
            "8a4d7b9997899d7278a153c12cde65c71452f5bfd138cf8a09d177ab43d95db7" ++
            "66a42c37150d87c2b1745e79f3c0bcb76174e305af89f0576a7b506591bff789" ++
            "5f945cc4c5824bf4e2ca27c7f29e7976d7b171976ca6688e42355104d47553b6" ++
            "95bd9c5ecede2ebfe981c4249d99a32146bdf29cb69f074d1709ff4763357f2b" ++
            "95cdd82eaa317c4fa5eb3cc4b3615f7fa3990b3a5fe97bc8fa8c7fea2b4b0a0b" ++
            "0a4b2a1bbb461bf2ea87566e612c7babf17cfc86ee161d2f808d2d55c782d2e2" ++
            "13656b37245dfce4cb3e862bc0e5a3fc8587c249ed05c5f5d5795f7b5a795a7b" ++
            "d7f5e7c197db66486f21f12413515b782d8abc55e56186d5c69b9a3ad56d4b5f" ++
            "08be5b3390e37cad352ef2320acad7f952ef637ed869f8dfd6dcd4dcde333cd3" ++
            "5ad830b478f14f3417c46bb56d8028d35a3ea1862d5d1f9af6d637cbf814bdb2" ++
            "1592530729eaa2cad78dc7d0e66d7f5d96c54ffff6bf2abf74392e64aea22bb9" ++
            "d58628f6ec6858bd5dc8963674cf306fd9ebfdedd379fec7fc5982dbbe25b20d" ++
            "7b321c186a730b70af078b7dafa5e990db66365bec9e70a6ac6578e1f48b288e" ++
            "d1c6a31397246b7f7cf8495e189f45f8eca38878624fd93d8eaf1fa4896604d3" ++
            "67e912dd7cd930617a14a6897ed41c6a89941135b867707713e4b6fcd5827451" ++
            "ce191573670c86b3fc6ce25c204e5a2fa831fd2f147524181fab4dab928a4980" ++
            "7c3a581eaadf176793b1682c995b52d739b678f28e91d81a149bf5ad1f695c73" ++
            "bd0a33b754ecb372921becd2ca07cbec9a72705938b6e5dafb281a11adff34ec" ++
            "44facc3592424e2ea75052671d02ec340192b209ca5fbefdc425dfb42a0ec29e" ++
            "b7c65af1415199e4b2a92f823e6c99c21a5127a39109665acd813f1dae8df77c" ++
            "d6579597955735b40f4caf9cbea1f8fa3c77263175493074f83aae98514bc7b3" ++
            "b4befa4adbde0d8ae75eb9970f5d9bb7992ca665cd7a4530dc152df87b6dcdba" ++
            "7a5d8b7d20be5072378aa9f26fc908a5e253c679bee9be2fc9420d6b6dcf2d1d" ++
            "b6ef117f8ee4792cd518a17dacb76da9db7c7226ecf964677eacffbfb3a3ab77" ++
            "687461fbe203c951252883fb9d3bdfa290f478fa435d1c9b8238067b7f1c9353" ++
            "d4d2fa9f58d15bac0258dccfb39ee6da45a19fd6d3dcf9e0b073c035125ac83b" ++
            "690746a53dc58b69ce080d565bfaaacc04b7f573560241e89823885b2fa8b341" ++
            "576a466a0ad4e9446a415c774a1888f7abe38dc599a9c9a9d9a5cda3bb6f145b" ++
            "1ec676aee466aff0da4247691f636badd8a5a582b3b8746a4fde3e882b6d4594" ++
            "7491c54baacdf7d269ed39d1fa5c7f9cbf96b194b15670d4f86ec794d9e7e8bf" ++
            "69dd9a82d1d78bebeea38e69f56785f9f4b57481e0bc692041bcec5b6307a95f" ++
            "db3d47564ec9ae66a17f1e2fcef677b677f64f6e5e01588e2c806c9a0e0fecff" ++
            "8802c29da15b5ed2d6f1a8a8283a1056563f98261784ede3e4b619fec4413881" ++
            "6edf0bd4c471f8e09be0aaeaa4eaa2f9d5f82f29ed48ed76e36be227b3922595" ++
            "605aadd8f4bbde9a1b5597354da6cf916081ea7ba1b4bfa2c05cce1537f5bd49" ++
            "9b864b807dbfdcdfdcdf3dbdfec0490c5d00563bb25b5dba236a1bcde93590aa" ++
            "3c31053477b73e69ba7b41d1d48979725533b9edd87acaeae2396e1ac774d7ac" ++
            "106ce447f5a1fe350356d9558e69fca39bd5d7f49eb59d78d4073ef36d41066a" ++
            "cce4f9ee1b8940d78b9a3cd8bd8e256690fe7b30925c567525ec0631038f0003" ++
            "28",
    },
    .{
        .kind = .hello,
        .quality = 5,
        .compressed_hex = "a1b80a002010b8b5548fce688950ccdf0436e080bd11171979005ad407871c7d" ++
            "81042d08246d3a5121b1fb72f68209740e94c3dd9f495c5eea35d683e50efb59" ++
            "c6c3ebe6fff04b522403",
    },
    .{
        .kind = .hello,
        .quality = 5,
        .compressed_hex = "e22a008040e0d6523d3aa32542317f13d88003f6465c64e40168511f1c72f405" ++
            "12b42090b4e94485c4eecbd90b26d039500e777f267179a9d7580f963bec6719" ++
            "0faf9bffc32f49910c",
    },
    .{
        .kind = .hello,
        .quality = 5,
        .compressed_hex = "1b5701000402b796ead1192d118af99bc0061cb037e222230f408bfae090a32f" ++
            "90a00581a44d272a24765fce5e3081ce8172b8fb3389cb4bbdc67ab0dc613fcb" ++
            "7878ddfc1f7e498a64",
    },
    .{
        .kind = .hello,
        .quality = 5,
        .compressed_hex = "1f5701000402b796ead1192d118af99bc0061cb037e222230f408bfae090a32f" ++
            "90a00581a44d272a24765fce5e3081ce8172b8fb3389cb4bbdc67ab0dc613fcb" ++
            "7878ddfc1f7e498a64",
    },
    .{
        .kind = .mixed_segments,
        .quality = 5,
        .compressed_hex = "5b7fa903407c9e6b927ea07bd7db30a2ed229216a069e3098fec80e606070e11" ++
            "e614581e58e0322026b8a7ac04180fd5ce5857d059420cbdcc85eae53013c78f" ++
            "e0a54a088bb585b280ec69230a254cdc0893f371e95d870310881910e2002445" ++
            "332cc7d7ea0df400100768b6da9d6eaf3f188ec693e96cbe58aed69bed6e7f38" ++
            "9ed414b95ee6082eaaf7ed13aa41713cd3c0fff33e53233e1c4012d4df17d5f9" ++
            "0e33",
    },
    .{
        .kind = .mixed_segments,
        .quality = 11,
        .compressed_hex = "5b7fa903c248add5729b3910f09434406d8778cea7077a6d3ce191156883e7d0" ++
            "b7c6ce97e8dde0c021c0202f205b7460181013dc53560a8cbd894f13b8546215" ++
            "d9cb07ce504dc99898d38893fb9899b3b4d8e43f4ade75388020a54088032803" ++
            "408409651c3c00c4018454da58e7434cb9d4d6c75cfb5cf7f37ee2e2cff23e35" ++
            "33f4bd61660e6e9a4721ff73cf4c890f07b04def7bd1f38e17",
    },
};

test "decompress reproduces every Node.js vector byte for byte" {
    assert(vectors.len >= 40);
    for (vectors) |vector| {
        assert(vector.quality <= 11);
        const compressed = try bytes_from_hex(testing.allocator, vector.compressed_hex);
        defer testing.allocator.free(compressed);
        const expected = try build_expected_input(testing.allocator, vector.kind);
        defer testing.allocator.free(expected);
        const output = try core.decompress(testing.allocator, compressed, null);
        defer testing.allocator.free(output);
        try testing.expectEqualSlices(u8, expected, output);
    }
}

test "decompress reads dictionary words in a small window stream" {
    const compressed_hex = "a12002002f50cea9ec395b231f9692983cb41963a988242a056d" ++
        "6132f046fd30a69abafc7e99d45043069f2edb07373a81e458568c2d";
    const compressed = try bytes_from_hex(testing.allocator, compressed_hex);
    defer testing.allocator.free(compressed);
    const output = try core.decompress(testing.allocator, compressed, null);
    defer testing.allocator.free(output);
    const expected = " the of and to in is you that it he was for on are as " ++
        "with his they I";
    try testing.expectEqualSlices(u8, expected, output);
}

test "decompress skips metadata meta-blocks" {
    const streams = [_][]const u8{
        "ac00686903",
        "5a016869",
        "0c03",
    };
    for (streams) |stream_hex| {
        const compressed = try bytes_from_hex(testing.allocator, stream_hex);
        defer testing.allocator.free(compressed);
        const output = try core.decompress(testing.allocator, compressed, null);
        defer testing.allocator.free(output);
        try testing.expectEqual(@as(usize, 0), output.len);
    }
    const with_data = try bytes_from_hex(
        testing.allocator,
        "ac00686920000868656c6c6f03",
    );
    defer testing.allocator.free(with_data);
    const output = try core.decompress(testing.allocator, with_data, null);
    defer testing.allocator.free(output);
    try testing.expectEqualSlices(u8, "hello", output);
}

test "dictionary word transformations follow Appendix B" {
    var buffer: [38]u8 = undefined;
    const identity_length = try core.dictionary_word(0, 4, &buffer);
    try testing.expectEqualSlices(u8, "time", buffer[0..identity_length]);
    const spaced_length = try core.dictionary_word(1 << 10, 4, &buffer);
    try testing.expectEqualSlices(u8, "time ", buffer[0..spaced_length]);
    const omitted_length = try core.dictionary_word(3 << 10, 4, &buffer);
    try testing.expectEqualSlices(u8, "ime", buffer[0..omitted_length]);
    const ferment_length = try core.dictionary_word(9 << 10, 4, &buffer);
    try testing.expectEqualSlices(u8, "Time", buffer[0..ferment_length]);
    const prefixed_length = try core.dictionary_word(41 << 10, 4, &buffer);
    try testing.expectEqualSlices(u8, " the time", buffer[0..prefixed_length]);
    const five_length = try core.dictionary_word(0, 5, &buffer);
    try testing.expectEqualSlices(u8, "first", buffer[0..five_length]);
    try testing.expectError(
        error.InvalidData,
        core.dictionary_word(121 << 10, 4, &buffer),
    );
    try testing.expectError(error.InvalidData, core.dictionary_word(0, 3, &buffer));
    try testing.expectError(error.InvalidData, core.dictionary_word(0, 25, &buffer));
}

test "static dictionary holds the first word of each length" {
    const first_words = [_][]const u8{
        "time",
        "first",
        "&quot;",
        "profile",
        "position",
        "resources",
        "categories",
        "sByTagName(",
        "line-height:",
        "entertainment",
        "\"><div class=\"",
        "cursor:pointer;",
        "rss+xml\" title=\"",
        "robots\" content=\"",
        "position:absolute;",
        "keywords\" content=\"",
        "%3E%3C/script%3E\"));",
        "html; charset=UTF-8\" ",
        "description\" content=\"",
        "<!DOCTYPE html PUBLIC \"",
        "<script type=\"text/javas",
    };
    assert(first_words.len == 21);
    for (first_words, 0..) |word, word_index| {
        const length: u32 = @intCast(word_index + 4);
        assert(word.len == length);
        const offset = core.dictionary_offsets[length];
        var byte_index: u32 = 0;
        while (byte_index < length) {
            try testing.expectEqual(
                word[byte_index],
                core.dictionary_byte(offset + byte_index),
            );
            byte_index += 1;
        }
    }
    try testing.expectEqual(@as(usize, 121), core.transform_prefixes.len);
    try testing.expectEqual(@as(usize, 121), core.transform_suffixes.len);
    try testing.expectEqual(@as(usize, 121), core.transform_kinds.len);
    try testing.expectEqual(@as(u32, 122784), core.dictionary_length);
}

test "compress_stored writes the exact empty and one byte streams" {
    const empty_stream = try core.compress_stored(testing.allocator, "");
    defer testing.allocator.free(empty_stream);
    try testing.expectEqualSlices(u8, &[_]u8{0x06}, empty_stream);
    const letter_stream = try core.compress_stored(testing.allocator, "a");
    defer testing.allocator.free(letter_stream);
    const expected = [_]u8{ 0x00, 0x00, 0x10, 'a', 0x03 };
    try testing.expectEqualSlices(u8, &expected, letter_stream);
}

test "compress_stored round trips through decompress at chunk edges" {
    const sizes = [_]usize{
        0, 1, 2, 100, 65535, 65536, 65537, 100000, 1048576, 1048577,
    };
    for (sizes) |size| {
        const input = try testing.allocator.alloc(u8, size);
        defer testing.allocator.free(input);
        for (input, 0..) |*byte, index| {
            byte.* = @intCast((index * 31 + 7) % 256);
        }
        const stored = try core.compress_stored(testing.allocator, input);
        defer testing.allocator.free(stored);
        assert(stored.len >= input.len + 1);
        assert(stored.len <= input.len + 32);
        const output = try core.decompress(testing.allocator, stored, null);
        defer testing.allocator.free(output);
        try testing.expectEqualSlices(u8, input, output);
    }
}

test "compress_stored round trips every expected input kind" {
    const kinds = [_]InputKind{
        .empty,
        .letter_a,
        .hello,
        .dictionary_phrase,
        .dictionary_small,
        .random_looking,
        .text_100k,
        .zeros_100k,
        .utf8_text,
        .binary_pattern,
        .mixed_segments,
    };
    for (kinds) |kind| {
        const input = try build_expected_input(testing.allocator, kind);
        defer testing.allocator.free(input);
        const stored = try core.compress_stored(testing.allocator, input);
        defer testing.allocator.free(stored);
        const output = try core.decompress(testing.allocator, stored, null);
        defer testing.allocator.free(output);
        try testing.expectEqualSlices(u8, input, output);
    }
}

test "decompress enforces the output limit at the exact boundary" {
    const compressed = try bytes_from_hex(
        testing.allocator,
        "1b5701e005fedb39adef76d926c34282bafa8501b001070e09ec4fb2f2e4bac7" ++
            "d89235c9e161c49a43a02c1d9f8891c617118de9a64b426dfc0fcff37f54f588" ++
            "14",
    );
    defer testing.allocator.free(compressed);
    const expected = try build_expected_input(testing.allocator, .hello);
    defer testing.allocator.free(expected);
    const output = try core.decompress(
        testing.allocator,
        compressed,
        expected.len,
    );
    defer testing.allocator.free(output);
    try testing.expectEqualSlices(u8, expected, output);
    try testing.expectError(
        error.OutputTooLarge,
        core.decompress(testing.allocator, compressed, expected.len - 1),
    );
    try testing.expectError(
        error.OutputTooLarge,
        core.decompress(testing.allocator, compressed, 0),
    );
}

test "decompress rejects invalid and truncated streams" {
    try testing.expectError(
        error.InvalidData,
        core.decompress(testing.allocator, "", null),
    );
    const invalid_streams = [_][]const u8{
        "0e",
        "11",
        "03",
        "ac006869",
        "00001061",
        "ffffffffffffffff",
    };
    for (invalid_streams) |stream_hex| {
        const compressed = try bytes_from_hex(testing.allocator, stream_hex);
        defer testing.allocator.free(compressed);
        try testing.expectError(
            error.InvalidData,
            core.decompress(testing.allocator, compressed, null),
        );
    }
    const hello = try bytes_from_hex(
        testing.allocator,
        "1b5701000402b796ead1192d118af99bc0061cb037e222230f408bfae090a32f" ++
            "90a00581a44d272a24765fce5e3081ce8172b8fb3389cb4bbdc67ab0dc613fcb" ++
            "7878ddfc1f7e498a64",
    );
    defer testing.allocator.free(hello);
    var cut_length: usize = 1;
    while (cut_length < hello.len) {
        const result = core.decompress(
            testing.allocator,
            hello[0..cut_length],
            null,
        );
        if (result) |output| {
            testing.allocator.free(output);
            return error.TestUnexpectedResult;
        } else |err| {
            try testing.expectEqual(error.InvalidData, err);
        }
        cut_length += 1;
    }
}

test "context identifiers follow the four literal modes" {
    try testing.expectEqual(@as(u32, 0x21), core.literal_context_id(0, 0xe1, 0));
    try testing.expectEqual(@as(u32, 0x38), core.literal_context_id(1, 0xe1, 0));
    try testing.expectEqual(@as(u32, 0), core.literal_context_id(2, 0, 0));
    try testing.expectEqual(@as(u32, 0), core.literal_context_id(3, 0, 0));
    try testing.expectEqual(@as(u32, 0), core.distance_context_id(2));
    try testing.expectEqual(@as(u32, 1), core.distance_context_id(3));
    try testing.expectEqual(@as(u32, 2), core.distance_context_id(4));
    try testing.expectEqual(@as(u32, 3), core.distance_context_id(5));
    try testing.expectEqual(@as(u32, 3), core.distance_context_id(1000));
}

//
// Decompresses one fixed stream with the allocator a
// checkAllAllocationFailures test passes, so every allocation failure point
// in the decoder is exercised and every partial allocation is freed.
//
fn decompress_with_allocator(gpa: std.mem.Allocator) !void {
    const compressed_hex = "1b5701e005fedb39adef76d926c34282bafa8501b001070e09ec4fb2f2e4bac7" ++
        "d89235c9e161c49a43a02c1d9f8891c617118de9a64b426dfc0fcff37f54f588" ++
        "14";
    var compressed_buffer: [128]u8 = undefined;
    const compressed = try std.fmt.hexToBytes(
        compressed_buffer[0 .. compressed_hex.len / 2],
        compressed_hex,
    );
    const output = try core.decompress(gpa, compressed, null);
    defer gpa.free(output);
    assert(output.len == 344);
}

test "decompress frees its working memory at every allocation failure" {
    try testing.checkAllAllocationFailures(
        testing.allocator,
        decompress_with_allocator,
        .{},
    );
}

//
// Encodes one fixed input with the allocator a checkAllAllocationFailures
// test passes, so every allocation failure point in the stored encoder is
// exercised.
//
fn compress_stored_with_allocator(gpa: std.mem.Allocator) !void {
    const input = "hello hello hello, brotli brotli brotli! " ++
        "The quick brown fox jumps over the lazy dog. ";
    const stored = try core.compress_stored(gpa, input);
    defer gpa.free(stored);
    assert(stored.len > input.len);
}

test "compress_stored frees its output at every allocation failure" {
    try testing.checkAllAllocationFailures(
        testing.allocator,
        compress_stored_with_allocator,
        .{},
    );
}
