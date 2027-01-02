//
// The calls bun-global.test.zig makes of the Bun global's functions: a function, its arguments
// as JSON in the small language that file reads, and what Bun 1.4.5 gives for them as text.
//

//
// The calls that give the same on every system, in the order of docs/bun-global.md.
//
pub const cases = [_][3][]const u8{
    .{
        "color",
        "[\"red\",\"css\"]",
        "red",
    },
    .{
        "color",
        "[\"red\",\"hex\"]",
        "#ff0000",
    },
    .{
        "color",
        "[\"#f00\",\"css\"]",
        "red",
    },
    .{
        "color",
        "[\"#f00\",\"hex\"]",
        "#ff0000",
    },
    .{
        "color",
        "[\"#ff000080\",\"css\"]",
        "#ff000080",
    },
    .{
        "color",
        "[\"#ff000080\",\"hex\"]",
        "#ff0000",
    },
    .{
        "color",
        "[\"#f008\",\"css\"]",
        "#f008",
    },
    .{
        "color",
        "[\"#f008\",\"hex\"]",
        "#ff0000",
    },
    .{
        "color",
        "[\"rgb(1,2,3)\",\"css\"]",
        "#010203",
    },
    .{
        "color",
        "[\"rgb(1,2,3)\",\"hex\"]",
        "#010203",
    },
    .{
        "color",
        "[\"rgb(1 2 3 / 50%)\",\"css\"]",
        "#01020380",
    },
    .{
        "color",
        "[\"rgb(1 2 3 / 50%)\",\"hex\"]",
        "#010203",
    },
    .{
        "color",
        "[\"rgba(1,2,3,.4)\",\"css\"]",
        "#01020366",
    },
    .{
        "color",
        "[\"rgba(1,2,3,.4)\",\"hex\"]",
        "#010203",
    },
    .{
        "color",
        "[\"hsl(120,50%,50%)\",\"css\"]",
        "#40bf40",
    },
    .{
        "color",
        "[\"hsl(120,50%,50%)\",\"hex\"]",
        "#40bf40",
    },
    .{
        "color",
        "[\"hsla(120deg 50% 50% / .3)\",\"css\"]",
        "#40bf404d",
    },
    .{
        "color",
        "[\"hsla(120deg 50% 50% / .3)\",\"hex\"]",
        "#40bf40",
    },
    .{
        "color",
        "[\"hwb(194 0% 0% / .5)\",\"css\"]",
        "#00c4ff80",
    },
    .{
        "color",
        "[\"hwb(194 0% 0% / .5)\",\"hex\"]",
        "#00c4ff",
    },
    .{
        "color",
        "[\"lab(50% 40 59.5)\",\"css\"]",
        "lab(50% 40 59.5)",
    },
    .{
        "color",
        "[\"lab(50% 40 59.5)\",\"hex\"]",
        "#bf5700",
    },
    .{
        "color",
        "[\"lch(52.2% 72.2 50)\",\"css\"]",
        "lch(52.2% 72.2 50)",
    },
    .{
        "color",
        "[\"lch(52.2% 72.2 50)\",\"hex\"]",
        "#cd561a",
    },
    .{
        "color",
        "[\"oklab(59% 0.1 0.1)\",\"css\"]",
        "oklab(59% .1 .1)",
    },
    .{
        "color",
        "[\"oklab(59% 0.1 0.1)\",\"hex\"]",
        "#c05d2b",
    },
    .{
        "color",
        "[\"oklch(60% 0.15 50)\",\"css\"]",
        "oklch(60% .15 50)",
    },
    .{
        "color",
        "[\"oklch(60% 0.15 50)\",\"hex\"]",
        "#c46016",
    },
    .{
        "color",
        "[\"color(srgb 1 0.5 0)\",\"css\"]",
        "color(srgb 1 .5 0)",
    },
    .{
        "color",
        "[\"color(srgb 1 0.5 0)\",\"hex\"]",
        "color(srgb 1 .5 0)",
    },
    .{
        "color",
        "[\"color(display-p3 1 0.5 0)\",\"css\"]",
        "color(display-p3 1 .5 0)",
    },
    .{
        "color",
        "[\"color(display-p3 1 0.5 0)\",\"hex\"]",
        "color(display-p3 1 .5 0)",
    },
    .{
        "color",
        "[\"color(a98-rgb 0.4 0.5 0.1)\",\"css\"]",
        "null",
    },
    .{
        "color",
        "[\"color(a98-rgb 0.4 0.5 0.1)\",\"hex\"]",
        "null",
    },
    .{
        "color",
        "[\"color(prophoto-rgb 0.4 0.5 0.1)\",\"css\"]",
        "color(prophoto-rgb .4 .5 .1)",
    },
    .{
        "color",
        "[\"color(prophoto-rgb 0.4 0.5 0.1)\",\"hex\"]",
        "color(prophoto-rgb .4 .5 .1)",
    },
    .{
        "color",
        "[\"color(rec2020 0.4 0.5 0.1)\",\"css\"]",
        "color(rec2020 .4 .5 .1)",
    },
    .{
        "color",
        "[\"color(rec2020 0.4 0.5 0.1)\",\"hex\"]",
        "color(rec2020 .4 .5 .1)",
    },
    .{
        "color",
        "[\"color(xyz-d50 0.4 0.5 0.1)\",\"css\"]",
        "color(xyz-d50 .4 .5 .1)",
    },
    .{
        "color",
        "[\"color(xyz-d50 0.4 0.5 0.1)\",\"hex\"]",
        "color(xyz-d50 .4 .5 .1)",
    },
    .{
        "color",
        "[\"color(xyz-d65 0.4 0.5 0.1)\",\"css\"]",
        "color(xyz .4 .5 .1)",
    },
    .{
        "color",
        "[\"color(xyz-d65 0.4 0.5 0.1)\",\"hex\"]",
        "color(xyz .4 .5 .1)",
    },
    .{
        "color",
        "[\"color(srgb-linear 0.4 0.5 0.1)\",\"css\"]",
        "color(srgb-linear .4 .5 .1)",
    },
    .{
        "color",
        "[\"color(srgb-linear 0.4 0.5 0.1)\",\"hex\"]",
        "color(srgb-linear .4 .5 .1)",
    },
    .{
        "color",
        "[\"rgb(calc(1 + 2*3) min(4,5) max(1,2))\",\"css\"]",
        "null",
    },
    .{
        "color",
        "[\"rgb(calc(1 + 2*3) min(4,5) max(1,2))\",\"hex\"]",
        "null",
    },
    .{
        "color",
        "[\"rgb(calc(100/3) clamp(1,20,30) abs(-4))\",\"css\"]",
        "null",
    },
    .{
        "color",
        "[\"rgb(calc(100/3) clamp(1,20,30) abs(-4))\",\"hex\"]",
        "null",
    },
    .{
        "color",
        "[\"hsl(calc(10deg + 1rad) 50% 50%)\",\"css\"]",
        "#b0bf40",
    },
    .{
        "color",
        "[\"hsl(calc(10deg + 1rad) 50% 50%)\",\"hex\"]",
        "#b0bf40",
    },
    .{
        "color",
        "[\"hsl(0.5turn 50% 50%)\",\"css\"]",
        "#40bfbf",
    },
    .{
        "color",
        "[\"hsl(0.5turn 50% 50%)\",\"hex\"]",
        "#40bfbf",
    },
    .{
        "color",
        "[\"hsl(100grad 50% 50%)\",\"css\"]",
        "#80bf40",
    },
    .{
        "color",
        "[\"hsl(100grad 50% 50%)\",\"hex\"]",
        "#80bf40",
    },
    .{
        "color",
        "[\"color-mix(in srgb, red, blue)\",\"css\"]",
        "purple",
    },
    .{
        "color",
        "[\"color-mix(in srgb, red, blue)\",\"hex\"]",
        "#800080",
    },
    .{
        "color",
        "[\"color-mix(in oklch, red 20%, blue)\",\"css\"]",
        "oklch(48.7202% .302108 289.088)",
    },
    .{
        "color",
        "[\"color-mix(in oklch, red 20%, blue)\",\"hex\"]",
        "#6900f0",
    },
    .{
        "color",
        "[\"color-mix(in hsl longer hue, red, blue 30%)\",\"css\"]",
        "#cf0",
    },
    .{
        "color",
        "[\"color-mix(in hsl longer hue, red, blue 30%)\",\"hex\"]",
        "#ccff00",
    },
    .{
        "color",
        "[\"color-mix(in lab, white, black)\",\"css\"]",
        "lab(50% 0 .00000596046)",
    },
    .{
        "color",
        "[\"color-mix(in lab, white, black)\",\"hex\"]",
        "#777777",
    },
    .{
        "color",
        "[\"light-dark(red, blue)\",\"css\"]",
        "light-dark(red, #00f)",
    },
    .{
        "color",
        "[\"light-dark(red, blue)\",\"hex\"]",
        "light-dark(red, #00f)",
    },
    .{
        "color",
        "[\"rgb(from red r g b)\",\"css\"]",
        "red",
    },
    .{
        "color",
        "[\"rgb(from red r g b)\",\"hex\"]",
        "#ff0000",
    },
    .{
        "color",
        "[\"rgb(from blue calc(r + 10) g b / 50%)\",\"css\"]",
        "#ff00ff80",
    },
    .{
        "color",
        "[\"rgb(from blue calc(r + 10) g b / 50%)\",\"hex\"]",
        "#ff00ff",
    },
    .{
        "color",
        "[\"hsl(from red h s calc(l / 2))\",\"css\"]",
        "maroon",
    },
    .{
        "color",
        "[\"hsl(from red h s calc(l / 2))\",\"hex\"]",
        "#800000",
    },
    .{
        "color",
        "[\"oklch(from green l c h)\",\"css\"]",
        "oklch(51.9752% .176858 142.495)",
    },
    .{
        "color",
        "[\"oklch(from green l c h)\",\"hex\"]",
        "#008000",
    },
    .{
        "color",
        "[\"rgb(none 1 2)\",\"css\"]",
        "#000102",
    },
    .{
        "color",
        "[\"rgb(none 1 2)\",\"hex\"]",
        "#000102",
    },
    .{
        "color",
        "[\"transparent\",\"css\"]",
        "#0000",
    },
    .{
        "color",
        "[\"transparent\",\"hex\"]",
        "#000000",
    },
    .{
        "color",
        "[\"currentcolor\",\"css\"]",
        "currentColor",
    },
    .{
        "color",
        "[\"currentcolor\",\"hex\"]",
        "currentColor",
    },
    .{
        "color",
        "[\"nocolor\",\"css\"]",
        "null",
    },
    .{
        "color",
        "[\"nocolor\",\"hex\"]",
        "null",
    },
    .{
        "color",
        "[\"rgb(1,2)\",\"css\"]",
        "null",
    },
    .{
        "color",
        "[\"rgb(1,2)\",\"hex\"]",
        "null",
    },
    .{
        "color",
        "[\"#12\",\"css\"]",
        "null",
    },
    .{
        "color",
        "[\"#12\",\"hex\"]",
        "null",
    },
    .{
        "color",
        "[\"rgb(round(up, 101, 10) mod(18,5) rem(-18,5))\",\"css\"]",
        "#6e0302",
    },
    .{
        "color",
        "[\"rgb(round(up, 101, 10) mod(18,5) rem(-18,5))\",\"hex\"]",
        "#6e0302",
    },
    .{
        "color",
        "[\"rgb(pow(2,3) sqrt(16) hypot(3,4))\",\"css\"]",
        "#080405",
    },
    .{
        "color",
        "[\"rgb(pow(2,3) sqrt(16) hypot(3,4))\",\"hex\"]",
        "#080405",
    },
    .{
        "color",
        "[\"hsl(asin(1) 50% 50%)\",\"css\"]",
        "#80bf40",
    },
    .{
        "color",
        "[\"hsl(asin(1) 50% 50%)\",\"hex\"]",
        "#80bf40",
    },
    .{
        "color",
        "[\"hsl(atan2(1,1) 50% 50%)\",\"css\"]",
        "#bf9f40",
    },
    .{
        "color",
        "[\"hsl(atan2(1,1) 50% 50%)\",\"hex\"]",
        "#bf9f40",
    },
    .{
        "color",
        "[\"rgb(calc(10*sin(90deg)) calc(10*cos(0)) calc(10*tan(45deg)))\",\"css\"]",
        "#0a0a0a",
    },
    .{
        "color",
        "[\"rgb(calc(10*sin(90deg)) calc(10*cos(0)) calc(10*tan(45deg)))\",\"hex\"]",
        "#0a0a0a",
    },
    .{
        "color",
        "[\"hsl(acos(0) 50% 50%)\",\"css\"]",
        "#80bf40",
    },
    .{
        "color",
        "[\"hsl(acos(0) 50% 50%)\",\"hex\"]",
        "#80bf40",
    },
    .{
        "color",
        "[\"rgb(exp(1) log(100,10) sign(5))\",\"css\"]",
        "#030201",
    },
    .{
        "color",
        "[\"rgb(exp(1) log(100,10) sign(5))\",\"hex\"]",
        "#030201",
    },
    .{
        "color",
        "[\"rgb(calc(pi * 10) calc(e * 10) 1)\",\"css\"]",
        "#1f1b01",
    },
    .{
        "color",
        "[\"rgb(calc(pi * 10) calc(e * 10) 1)\",\"hex\"]",
        "#1f1b01",
    },
    .{
        "color",
        "[\"rgb(round(nearest, 14, 5) round(down, 14, 5) round(to-zero, 14, 5))\",\"css\"]",
        "#0f0a0a",
    },
    .{
        "color",
        "[\"rgb(round(nearest, 14, 5) round(down, 14, 5) round(to-zero, 14, 5))\",\"hex\"]",
        "#0f0a0a",
    },
    .{
        "color",
        "[\"hsl(calc(1turn - 90deg) 10% 20%)\",\"css\"]",
        "#332e38",
    },
    .{
        "color",
        "[\"hsl(calc(1turn - 90deg) 10% 20%)\",\"hex\"]",
        "#332e38",
    },
    .{
        "color",
        "[\"rgb(calc(50% + 10%) 20% 30%)\",\"css\"]",
        "#99334d",
    },
    .{
        "color",
        "[\"rgb(calc(50% + 10%) 20% 30%)\",\"hex\"]",
        "#99334d",
    },
    .{
        "color",
        "[\"rgb(max(10%,20%) min(30%, 40%) clamp(10%, 5%, 90%))\",\"css\"]",
        "#334d1a",
    },
    .{
        "color",
        "[\"rgb(max(10%,20%) min(30%, 40%) clamp(10%, 5%, 90%))\",\"hex\"]",
        "#334d1a",
    },
    .{
        "color",
        "[\"orange\",\"ansi\"]",
        "\x1b[91m",
    },
    .{
        "color",
        "[\"rgba(10,200,30,.5)\",\"ansi\"]",
        "\x1b[92m",
    },
    .{
        "color",
        "[\"#808080\",\"ansi\"]",
        "\x1b[37m",
    },
    .{
        "color",
        "[\"orange\",\"ansi-16\"]",
        "\x1b[91m",
    },
    .{
        "color",
        "[\"rgba(10,200,30,.5)\",\"ansi-16\"]",
        "\x1b[92m",
    },
    .{
        "color",
        "[\"#808080\",\"ansi-16\"]",
        "\x1b[37m",
    },
    .{
        "color",
        "[\"orange\",\"ansi-256\"]",
        "\x1b[38;5;214m",
    },
    .{
        "color",
        "[\"rgba(10,200,30,.5)\",\"ansi-256\"]",
        "\x1b[38;5;40m",
    },
    .{
        "color",
        "[\"#808080\",\"ansi-256\"]",
        "\x1b[38;5;244m",
    },
    .{
        "color",
        "[\"orange\",\"ansi-16m\"]",
        "\x1b[38;2;255;165;0m",
    },
    .{
        "color",
        "[\"rgba(10,200,30,.5)\",\"ansi-16m\"]",
        "\x1b[38;2;10;200;30m",
    },
    .{
        "color",
        "[\"#808080\",\"ansi-16m\"]",
        "\x1b[38;2;128;128;128m",
    },
    .{
        "color",
        "[\"orange\",\"ansi-24bit\"]",
        "\x1b[38;2;255;165;0m",
    },
    .{
        "color",
        "[\"rgba(10,200,30,.5)\",\"ansi-24bit\"]",
        "\x1b[38;2;10;200;30m",
    },
    .{
        "color",
        "[\"#808080\",\"ansi-24bit\"]",
        "\x1b[38;2;128;128;128m",
    },
    .{
        "color",
        "[\"orange\",\"ansi256\"]",
        "\x1b[38;5;214m",
    },
    .{
        "color",
        "[\"rgba(10,200,30,.5)\",\"ansi256\"]",
        "\x1b[38;5;40m",
    },
    .{
        "color",
        "[\"#808080\",\"ansi256\"]",
        "\x1b[38;5;244m",
    },
    .{
        "color",
        "[\"orange\",\"number\"]",
        "16753920",
    },
    .{
        "color",
        "[\"rgba(10,200,30,.5)\",\"number\"]",
        "706590",
    },
    .{
        "color",
        "[\"#808080\",\"number\"]",
        "8421504",
    },
    .{
        "color",
        "[\"orange\",\"HEX\"]",
        "#FFA500",
    },
    .{
        "color",
        "[\"rgba(10,200,30,.5)\",\"HEX\"]",
        "#0AC81E",
    },
    .{
        "color",
        "[\"#808080\",\"HEX\"]",
        "#808080",
    },
    .{
        "color",
        "[\"orange\",\"rgb\"]",
        "rgb(255, 165, 0)",
    },
    .{
        "color",
        "[\"rgba(10,200,30,.5)\",\"rgb\"]",
        "rgb(10, 200, 30)",
    },
    .{
        "color",
        "[\"#808080\",\"rgb\"]",
        "rgb(128, 128, 128)",
    },
    .{
        "color",
        "[\"orange\",\"rgba\"]",
        "rgba(255, 165, 0, 1)",
    },
    .{
        "color",
        "[\"rgba(10,200,30,.5)\",\"rgba\"]",
        "rgba(10, 200, 30, 0.5019608)",
    },
    .{
        "color",
        "[\"#808080\",\"rgba\"]",
        "rgba(128, 128, 128, 1)",
    },
    .{
        "color",
        "[\"orange\",\"hsl\"]",
        "hsl(38.823532, 100%, 50%)",
    },
    .{
        "color",
        "[\"rgba(10,200,30,.5)\",\"hsl\"]",
        "hsl(126.315796, 90.47619%, 41.17647%)",
    },
    .{
        "color",
        "[\"#808080\",\"hsl\"]",
        "hsl(0, 0%, 50.196083%)",
    },
    .{
        "color",
        "[\"orange\",\"lab\"]",
        "lab(75.5899% 27.516127 79.120865)",
    },
    .{
        "color",
        "[\"rgba(10,200,30,.5)\",\"lab\"]",
        "lab(70.561104% -64.99988 63.33773)",
    },
    .{
        "color",
        "[\"#808080\",\"lab\"]",
        "lab(53.585022% -0.000029802322 0.000011920929)",
    },
    .{
        "color",
        "[\"orange\",\"[rgb]\"]",
        "[255,165,0]",
    },
    .{
        "color",
        "[\"rgba(10,200,30,.5)\",\"[rgb]\"]",
        "[10,200,30]",
    },
    .{
        "color",
        "[\"#808080\",\"[rgb]\"]",
        "[128,128,128]",
    },
    .{
        "color",
        "[\"orange\",\"[rgba]\"]",
        "[255,165,0,255]",
    },
    .{
        "color",
        "[\"rgba(10,200,30,.5)\",\"[rgba]\"]",
        "[10,200,30,128]",
    },
    .{
        "color",
        "[\"#808080\",\"[rgba]\"]",
        "[128,128,128,255]",
    },
    .{
        "color",
        "[\"orange\",\"{rgb}\"]",
        "{\"r\":255,\"g\":165,\"b\":0}",
    },
    .{
        "color",
        "[\"rgba(10,200,30,.5)\",\"{rgb}\"]",
        "{\"r\":10,\"g\":200,\"b\":30}",
    },
    .{
        "color",
        "[\"#808080\",\"{rgb}\"]",
        "{\"r\":128,\"g\":128,\"b\":128}",
    },
    .{
        "color",
        "[\"orange\",\"{rgba}\"]",
        "{\"r\":255,\"g\":165,\"b\":0,\"a\":1}",
    },
    .{
        "color",
        "[\"rgba(10,200,30,.5)\",\"{rgba}\"]",
        "{\"r\":10,\"g\":200,\"b\":30,\"a\":0.501960813999176}",
    },
    .{
        "color",
        "[\"#808080\",\"{rgba}\"]",
        "{\"r\":128,\"g\":128,\"b\":128,\"a\":1}",
    },
    .{
        "color",
        "[\"orange\",\"[r,g,b]\"]",
        "throws TypeError: format must be one of '[r,g,b,a]', '[rgb]', '[rgba]', '{r,g,b}'," ++
            " '{rgb}', '{rgba}', 'ansi_256', 'ansi-256', 'ansi_16', 'ansi-16', 'ansi_16m', 'ans" ++
            "i-16m', 'ansi-24bit', 'ansi-truecolor', 'ansi', 'ansi256', 'css', 'hex', 'HEX', 'h" ++
            "sl', 'lab', 'number', 'rgb' or 'rgba'",
    },
    .{
        "color",
        "[\"rgba(10,200,30,.5)\",\"[r,g,b]\"]",
        "throws TypeError: format must be one of '[r,g,b,a]', '[rgb]', '[rgba]', '{r,g,b}'," ++
            " '{rgb}', '{rgba}', 'ansi_256', 'ansi-256', 'ansi_16', 'ansi-16', 'ansi_16m', 'ans" ++
            "i-16m', 'ansi-24bit', 'ansi-truecolor', 'ansi', 'ansi256', 'css', 'hex', 'HEX', 'h" ++
            "sl', 'lab', 'number', 'rgb' or 'rgba'",
    },
    .{
        "color",
        "[\"#808080\",\"[r,g,b]\"]",
        "throws TypeError: format must be one of '[r,g,b,a]', '[rgb]', '[rgba]', '{r,g,b}'," ++
            " '{rgb}', '{rgba}', 'ansi_256', 'ansi-256', 'ansi_16', 'ansi-16', 'ansi_16m', 'ans" ++
            "i-16m', 'ansi-24bit', 'ansi-truecolor', 'ansi', 'ansi256', 'css', 'hex', 'HEX', 'h" ++
            "sl', 'lab', 'number', 'rgb' or 'rgba'",
    },
    .{
        "color",
        "[\"orange\",\"other\"]",
        "throws TypeError: format must be one of '[r,g,b,a]', '[rgb]', '[rgba]', '{r,g,b}'," ++
            " '{rgb}', '{rgba}', 'ansi_256', 'ansi-256', 'ansi_16', 'ansi-16', 'ansi_16m', 'ans" ++
            "i-16m', 'ansi-24bit', 'ansi-truecolor', 'ansi', 'ansi256', 'css', 'hex', 'HEX', 'h" ++
            "sl', 'lab', 'number', 'rgb' or 'rgba'",
    },
    .{
        "color",
        "[\"rgba(10,200,30,.5)\",\"other\"]",
        "throws TypeError: format must be one of '[r,g,b,a]', '[rgb]', '[rgba]', '{r,g,b}'," ++
            " '{rgb}', '{rgba}', 'ansi_256', 'ansi-256', 'ansi_16', 'ansi-16', 'ansi_16m', 'ans" ++
            "i-16m', 'ansi-24bit', 'ansi-truecolor', 'ansi', 'ansi256', 'css', 'hex', 'HEX', 'h" ++
            "sl', 'lab', 'number', 'rgb' or 'rgba'",
    },
    .{
        "color",
        "[\"#808080\",\"other\"]",
        "throws TypeError: format must be one of '[r,g,b,a]', '[rgb]', '[rgba]', '{r,g,b}'," ++
            " '{rgb}', '{rgba}', 'ansi_256', 'ansi-256', 'ansi_16', 'ansi-16', 'ansi_16m', 'ans" ++
            "i-16m', 'ansi-24bit', 'ansi-truecolor', 'ansi', 'ansi256', 'css', 'hex', 'HEX', 'h" ++
            "sl', 'lab', 'number', 'rgb' or 'rgba'",
    },
    .{
        "color",
        "[16746496,\"hex\"]",
        "#ff8800",
    },
    .{
        "color",
        "[[1,2,3],\"css\"]",
        "#010203",
    },
    .{
        "color",
        "[[1,2,3,0.5],\"rgba\"]",
        "rgba(1, 2, 3, 0)",
    },
    .{
        "color",
        "[{\"r\":1,\"g\":2,\"b\":3},\"css\"]",
        "#010203",
    },
    .{
        "color",
        "[{\"r\":1,\"g\":2,\"b\":3,\"a\":0.5},\"hex\"]",
        "#010203",
    },
    .{
        "color",
        "[[1],\"css\"]",
        "throws Error: Expected array length 3 or 4",
    },
    .{
        "color",
        "[{\"r\":1},\"css\"]",
        "throws TypeError: Expected g to be a integer for 'color'.",
    },
    .{
        "color",
        "[]",
        "throws TypeError: Expected input to be a string, number, or object for 'color'.",
    },
    .{
        "color",
        "[{\"$new\":[\"String\",\"red\"]},\"css\"]",
        "throws TypeError: Expected r to be a integer for 'color'.",
    },
    .{
        "color",
        "[\"aliceblue\",\"lab\"]",
        "lab(97.12299% -1.7736256 -4.332721)",
    },
    .{
        "inspect",
        "[1]",
        "1",
    },
    .{
        "inspect",
        "[1,{\"depth\":1,\"compact\":true}]",
        "1",
    },
    .{
        "inspect",
        "[{\"x\":[1]},{\"sorted\":true,\"colors\":true}]",
        "{\n  \x1b[0mx\x1b[2m:\x1b[0m [\n    \x1b[0m\x1b[33m1\x1b[0m\n  ]\x1b[0m\x1b[2m," ++
            "\x1b[0m\n}",
    },
    .{
        "inspect",
        "[{\"$number\":\"-0\"}]",
        "-0",
    },
    .{
        "inspect",
        "[{\"$number\":\"-0\"},{\"depth\":1,\"compact\":true}]",
        "-0",
    },
    .{
        "inspect",
        "[{\"x\":[{\"$number\":\"-0\"}]},{\"sorted\":true,\"colors\":true}]",
        "{\n  \x1b[0mx\x1b[2m:\x1b[0m [\n    \x1b[0m\x1b[33m-0\x1b[0m\n  ]\x1b[0m\x1b[2m," ++
            "\x1b[0m\n}",
    },
    .{
        "inspect",
        "[{\"$number\":\"NaN\"}]",
        "NaN",
    },
    .{
        "inspect",
        "[{\"$number\":\"NaN\"},{\"depth\":1,\"compact\":true}]",
        "NaN",
    },
    .{
        "inspect",
        "[{\"x\":[{\"$number\":\"NaN\"}]},{\"sorted\":true,\"colors\":true}]",
        "{\n  \x1b[0mx\x1b[2m:\x1b[0m [\n    \x1b[0m\x1b[33mNaN\x1b[0m\n  ]\x1b[0m\x1b[2m," ++
            "\x1b[0m\n}",
    },
    .{
        "inspect",
        "[\"a\\n'\\\"\"]",
        "\"a\\n'\\\"\"",
    },
    .{
        "inspect",
        "[\"a\\n'\\\"\",{\"depth\":1,\"compact\":true}]",
        "\"a\\n'\\\"\"",
    },
    .{
        "inspect",
        "[{\"x\":[\"a\\n'\\\"\"]},{\"sorted\":true,\"colors\":true}]",
        "{\n  \x1b[0mx\x1b[2m:\x1b[0m [\n    \x1b[0m\x1b[32m\"a\\n'\\\"\"\x1b[0m\x1b[0m\n  " ++
            "]\x1b[0m\x1b[2m,\x1b[0m\n}",
    },
    .{
        "inspect",
        "[null]",
        "null",
    },
    .{
        "inspect",
        "[null,{\"depth\":1,\"compact\":true}]",
        "null",
    },
    .{
        "inspect",
        "[{\"x\":[null]},{\"sorted\":true,\"colors\":true}]",
        "{\n  \x1b[0mx\x1b[2m:\x1b[0m [\n    \x1b[0m\x1b[33mnull\x1b[0m\n  ]\x1b[0m\x1b[2m," ++
            "\x1b[0m\n}",
    },
    .{
        "inspect",
        "[{\"$undefined\":0}]",
        "undefined",
    },
    .{
        "inspect",
        "[{\"$undefined\":0},{\"depth\":1,\"compact\":true}]",
        "undefined",
    },
    .{
        "inspect",
        "[{\"x\":[{\"$undefined\":0}]},{\"sorted\":true,\"colors\":true}]",
        "{\n  \x1b[0mx\x1b[2m:\x1b[0m [\n    \x1b[0m\x1b[2mundefined\x1b[0m\n  ]\x1b[0m\x1b" ++
            "[2m,\x1b[0m\n}",
    },
    .{
        "inspect",
        "[true]",
        "true",
    },
    .{
        "inspect",
        "[true,{\"depth\":1,\"compact\":true}]",
        "true",
    },
    .{
        "inspect",
        "[{\"x\":[true]},{\"sorted\":true,\"colors\":true}]",
        "{\n  \x1b[0mx\x1b[2m:\x1b[0m [\n    \x1b[0m\x1b[33mtrue\x1b[0m\n  ]\x1b[0m\x1b[2m," ++
            "\x1b[0m\n}",
    },
    .{
        "inspect",
        "[{\"$call\":[\"BigInt\",\"12\"]}]",
        "12n",
    },
    .{
        "inspect",
        "[{\"$call\":[\"BigInt\",\"12\"]},{\"depth\":1,\"compact\":true}]",
        "12n",
    },
    .{
        "inspect",
        "[{\"x\":[{\"$call\":[\"BigInt\",\"12\"]}]},{\"sorted\":true,\"colors\":true}]",
        "{\n  \x1b[0mx\x1b[2m:\x1b[0m [\n    \x1b[0m\x1b[33m12n\x1b[0m\n  ]\x1b[0m\x1b[2m," ++
            "\x1b[0m\n}",
    },
    .{
        "inspect",
        "[[1,2,[3,[4,[5]]]]]",
        "[ 1, 2, [ 3, [ 4, [ 5 ] ] ] ]",
    },
    .{
        "inspect",
        "[[1,2,[3,[4,[5]]]],{\"depth\":1,\"compact\":true}]",
        "[ 1, 2, [ 3, [Array ...] ] ]",
    },
    .{
        "inspect",
        "[{\"x\":[[1,2,[3,[4,[5]]]]]},{\"sorted\":true,\"colors\":true}]",
        "{\n  \x1b[0mx\x1b[2m:\x1b[0m [\n    [\n      \x1b[0m\x1b[33m1\x1b[0m\x1b[0m\x1b[2m" ++
            ",\x1b[0m\n      \x1b[0m\x1b[33m2\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      [\n        " ++
            "\x1b[0m\x1b[33m3\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n        [\n          \x1b[0m\x1b[33" ++
            "m4\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n          [\n            \x1b[0m\x1b[33m5\x1b[0m" ++
            "\n          ]\n        ]\n      ]\n    ]\n  ]\x1b[0m\x1b[2m,\x1b[0m\n}",
    },
    .{
        "inspect",
        "[{\"a\":1,\"b c\":{\"d\":[1,\"x\"]}}]",
        "{\n  a: 1,\n  \"b c\": {\n    d: [ 1, \"x\" ],\n  },\n}",
    },
    .{
        "inspect",
        "[{\"a\":1,\"b c\":{\"d\":[1,\"x\"]}},{\"depth\":1,\"compact\":true}]",
        "{ a: 1, \"b c\": { d: [Array ...] } }",
    },
    .{
        "inspect",
        "[{\"x\":[{\"a\":1,\"b c\":{\"d\":[1,\"x\"]}}]},{\"sorted\":true,\"colors\":true}]",
        "{\n  \x1b[0mx\x1b[2m:\x1b[0m [\n    {\n      \x1b[0ma\x1b[2m:\x1b[0m \x1b[0m\x1b[3" ++
            "3m1\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[32m\"b c\"\x1b[0m\x1b[2m:\x1b[" ++
            "0m {\n        \x1b[0md\x1b[2m:\x1b[0m [\n          \x1b[0m\x1b[33m1\x1b[0m\x1b[0m" ++
            "\x1b[2m,\x1b[0m\n          \x1b[0m\x1b[32m\"x\"\x1b[0m\x1b[0m\n        ]\x1b[0m" ++
            "\x1b[2m,\x1b[0m\n      }\x1b[0m\x1b[2m,\x1b[0m\n    }\n  ]\x1b[0m\x1b[2m,\x1b[0m\n" ++
            "}",
    },
    .{
        "inspect",
        "[[]]",
        "[]",
    },
    .{
        "inspect",
        "[[],{\"depth\":1,\"compact\":true}]",
        "[]",
    },
    .{
        "inspect",
        "[{\"x\":[[]]},{\"sorted\":true,\"colors\":true}]",
        "{\n  \x1b[0mx\x1b[2m:\x1b[0m [\n    []\n  ]\x1b[0m\x1b[2m,\x1b[0m\n}",
    },
    .{
        "inspect",
        "[{}]",
        "{}",
    },
    .{
        "inspect",
        "[{},{\"depth\":1,\"compact\":true}]",
        "{}",
    },
    .{
        "inspect",
        "[{\"x\":[{}]},{\"sorted\":true,\"colors\":true}]",
        "{\n  \x1b[0mx\x1b[2m:\x1b[0m [\n    {}\n  ]\x1b[0m\x1b[2m,\x1b[0m\n}",
    },
    .{
        "inspect",
        "[{\"$new\":[\"Map\",[[\"a\",1],[{\"k\":1},[2]]]]}]",
        "Map(2) {\n  \"a\": 1,\n  {\n    k: 1,\n  }: [ 2 ],\n}",
    },
    .{
        "inspect",
        "[{\"$new\":[\"Map\",[[\"a\",1],[{\"k\":1},[2]]]]},{\"depth\":1,\"compact\":true}]",
        "Map(2) { \"a\": 1, { k: 1 }: [ 2 ] }",
    },
    .{
        "inspect",
        "[{\"x\":[{\"$new\":[\"Map\",[[\"a\",1],[{\"k\":1},[2]]]]}]},{\"sorted\":true,\"col" ++
            "ors\":true}]",
        "{\n  \x1b[0mx\x1b[2m:\x1b[0m [\n    Map(2) {\n      \x1b[0m\x1b[32m\"a\"\x1b[0m: " ++
            "\x1b[0m\x1b[33m1\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      {\n        \x1b[0mk\x1b[2m:" ++
            "\x1b[0m \x1b[0m\x1b[33m1\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      }: [\n        \x1b[0m" ++
            "\x1b[33m2\x1b[0m\n      ]\x1b[0m\x1b[2m,\x1b[0m\n    }\n  ]\x1b[0m\x1b[2m,\x1b[0m" ++
            "\n}",
    },
    .{
        "inspect",
        "[{\"$new\":[\"Set\",[1,\"b\",{}]]}]",
        "Set(3) {\n  1,\n  \"b\",\n  {},\n}",
    },
    .{
        "inspect",
        "[{\"$new\":[\"Set\",[1,\"b\",{}]]},{\"depth\":1,\"compact\":true}]",
        "Set(3) { 1, \"b\", {} }",
    },
    .{
        "inspect",
        "[{\"x\":[{\"$new\":[\"Set\",[1,\"b\",{}]]}]},{\"sorted\":true,\"colors\":true}]",
        "{\n  \x1b[0mx\x1b[2m:\x1b[0m [\n    Set(3) {\n      \x1b[0m\x1b[33m1\x1b[0m\x1b[0m" ++
            "\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[32m\"b\"\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      {}" ++
            "\x1b[0m\x1b[2m,\x1b[0m\n    }\n  ]\x1b[0m\x1b[2m,\x1b[0m\n}",
    },
    .{
        "inspect",
        "[{\"$new\":[\"Map\"]}]",
        "Map {}",
    },
    .{
        "inspect",
        "[{\"$new\":[\"Map\"]},{\"depth\":1,\"compact\":true}]",
        "Map {}",
    },
    .{
        "inspect",
        "[{\"x\":[{\"$new\":[\"Map\"]}]},{\"sorted\":true,\"colors\":true}]",
        "{\n  \x1b[0mx\x1b[2m:\x1b[0m [\n    Map {}\n  ]\x1b[0m\x1b[2m,\x1b[0m\n}",
    },
    .{
        "inspect",
        "[{\"$new\":[\"Set\"]}]",
        "Set {}",
    },
    .{
        "inspect",
        "[{\"$new\":[\"Set\"]},{\"depth\":1,\"compact\":true}]",
        "Set {}",
    },
    .{
        "inspect",
        "[{\"x\":[{\"$new\":[\"Set\"]}]},{\"sorted\":true,\"colors\":true}]",
        "{\n  \x1b[0mx\x1b[2m:\x1b[0m [\n    Set {}\n  ]\x1b[0m\x1b[2m,\x1b[0m\n}",
    },
    .{
        "inspect",
        "[{\"$new\":[\"Date\",0]}]",
        "1970-01-01T00:00:00.000Z",
    },
    .{
        "inspect",
        "[{\"$new\":[\"Date\",0]},{\"depth\":1,\"compact\":true}]",
        "1970-01-01T00:00:00.000Z",
    },
    .{
        "inspect",
        "[{\"x\":[{\"$new\":[\"Date\",0]}]},{\"sorted\":true,\"colors\":true}]",
        "{\n  \x1b[0mx\x1b[2m:\x1b[0m [\n    \x1b[0m\x1b[35m1970-01-01T00:00:00.000Z\x1b[0m" ++
            "\n  ]\x1b[0m\x1b[2m,\x1b[0m\n}",
    },
    .{
        "inspect",
        "[{\"$new\":[\"Date\",{\"$number\":\"NaN\"}]}]",
        "Invalid Date",
    },
    .{
        "inspect",
        "[{\"$new\":[\"Date\",{\"$number\":\"NaN\"}]},{\"depth\":1,\"compact\":true}]",
        "Invalid Date",
    },
    .{
        "inspect",
        "[{\"x\":[{\"$new\":[\"Date\",{\"$number\":\"NaN\"}]}]},{\"sorted\":true,\"colors\"" ++
            ":true}]",
        "{\n  \x1b[0mx\x1b[2m:\x1b[0m [\n    \x1b[0m\x1b[35mInvalid Date\x1b[0m\n  ]\x1b[0m" ++
            "\x1b[2m,\x1b[0m\n}",
    },
    .{
        "inspect",
        "[{\"$new\":[\"RegExp\",\"a+\",\"gi\"]}]",
        "/a+/gi",
    },
    .{
        "inspect",
        "[{\"$new\":[\"RegExp\",\"a+\",\"gi\"]},{\"depth\":1,\"compact\":true}]",
        "/a+/gi",
    },
    .{
        "inspect",
        "[{\"x\":[{\"$new\":[\"RegExp\",\"a+\",\"gi\"]}]},{\"sorted\":true,\"colors\":true}" ++
            "]",
        "{\n  \x1b[0mx\x1b[2m:\x1b[0m [\n    \x1b[0m\x1b[31m/a+/gi\x1b[0m\n  ]\x1b[0m\x1b[2" ++
            "m,\x1b[0m\n}",
    },
    .{
        "inspect",
        "[{\"$bytes\":[1,2,3]}]",
        "Uint8Array(3) [ 1, 2, 3 ]",
    },
    .{
        "inspect",
        "[{\"$bytes\":[1,2,3]},{\"depth\":1,\"compact\":true}]",
        "Uint8Array(3) [ 1, 2, 3 ]",
    },
    .{
        "inspect",
        "[{\"x\":[{\"$bytes\":[1,2,3]}]},{\"sorted\":true,\"colors\":true}]",
        "{\n  \x1b[0mx\x1b[2m:\x1b[0m [\n    Uint8Array(3) [ \x1b[0m\x1b[33m1\x1b[0m\x1b[0m" ++
            "\x1b[2m,\x1b[0m \x1b[0m\x1b[33m2\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m3\x1b" ++
            "[0m ]\n  ]\x1b[0m\x1b[2m,\x1b[0m\n}",
    },
    .{
        "inspect",
        "[{\"$new\":[\"Float32Array\",[1.5,2]]}]",
        "Float32Array(2) [ 1.5, 2 ]",
    },
    .{
        "inspect",
        "[{\"$new\":[\"Float32Array\",[1.5,2]]},{\"depth\":1,\"compact\":true}]",
        "Float32Array(2) [ 1.5, 2 ]",
    },
    .{
        "inspect",
        "[{\"x\":[{\"$new\":[\"Float32Array\",[1.5,2]]}]},{\"sorted\":true,\"colors\":true}" ++
            "]",
        "{\n  \x1b[0mx\x1b[2m:\x1b[0m [\n    Float32Array(2) [ \x1b[0m\x1b[33m1.5\x1b[0m" ++
            "\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m2\x1b[0m ]\n  ]\x1b[0m\x1b[2m,\x1b[0m\n}",
    },
    .{
        "inspect",
        "[{\"$new\":[\"BigInt64Array\",1]}]",
        "BigInt64Array(1) [ 0n ]",
    },
    .{
        "inspect",
        "[{\"$new\":[\"BigInt64Array\",1]},{\"depth\":1,\"compact\":true}]",
        "BigInt64Array(1) [ 0n ]",
    },
    .{
        "inspect",
        "[{\"x\":[{\"$new\":[\"BigInt64Array\",1]}]},{\"sorted\":true,\"colors\":true}]",
        "{\n  \x1b[0mx\x1b[2m:\x1b[0m [\n    BigInt64Array(1) [ \x1b[0m\x1b[33m0n\x1b[0m ]" ++
            "\n  ]\x1b[0m\x1b[2m,\x1b[0m\n}",
    },
    .{
        "inspect",
        "[{\"$new\":[\"ArrayBuffer\",3]}]",
        "ArrayBuffer(3) [ 0, 0, 0 ]",
    },
    .{
        "inspect",
        "[{\"$new\":[\"ArrayBuffer\",3]},{\"depth\":1,\"compact\":true}]",
        "ArrayBuffer(3) [ 0, 0, 0 ]",
    },
    .{
        "inspect",
        "[{\"x\":[{\"$new\":[\"ArrayBuffer\",3]}]},{\"sorted\":true,\"colors\":true}]",
        "{\n  \x1b[0mx\x1b[2m:\x1b[0m [\n    ArrayBuffer(3) [ \x1b[0m\x1b[33m0\x1b[0m\x1b[0" ++
            "m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0" ++
            "\x1b[0m ]\n  ]\x1b[0m\x1b[2m,\x1b[0m\n}",
    },
    .{
        "inspect",
        "[{\"$new\":[\"DataView\",{\"$new\":[\"ArrayBuffer\",2]}]}]",
        "DataView(2) [ 0, 0 ]",
    },
    .{
        "inspect",
        "[{\"$new\":[\"DataView\",{\"$new\":[\"ArrayBuffer\",2]}]},{\"depth\":1,\"compact\"" ++
            ":true}]",
        "DataView(2) [ 0, 0 ]",
    },
    .{
        "inspect",
        "[{\"x\":[{\"$new\":[\"DataView\",{\"$new\":[\"ArrayBuffer\",2]}]}]},{\"sorted\":tr" ++
            "ue,\"colors\":true}]",
        "{\n  \x1b[0mx\x1b[2m:\x1b[0m [\n    DataView(2) [ \x1b[0m\x1b[33m0\x1b[0m\x1b[0m" ++
            "\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m ]\n  ]\x1b[0m\x1b[2m,\x1b[0m\n}",
    },
    .{
        "inspect",
        "[{\"$new\":[\"WeakMap\"]}]",
        "WeakMap {}",
    },
    .{
        "inspect",
        "[{\"$new\":[\"WeakMap\"]},{\"depth\":1,\"compact\":true}]",
        "WeakMap {}",
    },
    .{
        "inspect",
        "[{\"x\":[{\"$new\":[\"WeakMap\"]}]},{\"sorted\":true,\"colors\":true}]",
        "{\n  \x1b[0mx\x1b[2m:\x1b[0m [\n    WeakMap {}\n  ]\x1b[0m\x1b[2m,\x1b[0m\n}",
    },
    .{
        "inspect",
        "[{\"$new\":[\"WeakSet\"]}]",
        "WeakSet {}",
    },
    .{
        "inspect",
        "[{\"$new\":[\"WeakSet\"]},{\"depth\":1,\"compact\":true}]",
        "WeakSet {}",
    },
    .{
        "inspect",
        "[{\"x\":[{\"$new\":[\"WeakSet\"]}]},{\"sorted\":true,\"colors\":true}]",
        "{\n  \x1b[0mx\x1b[2m:\x1b[0m [\n    WeakSet {}\n  ]\x1b[0m\x1b[2m,\x1b[0m\n}",
    },
    .{
        "inspect",
        "[{\"$call\":[\"Promise.resolve\",1]}]",
        "Promise { <resolved> }",
    },
    .{
        "inspect",
        "[{\"$call\":[\"Promise.resolve\",1]},{\"depth\":1,\"compact\":true}]",
        "Promise { <resolved> }",
    },
    .{
        "inspect",
        "[{\"x\":[{\"$call\":[\"Promise.resolve\",1]}]},{\"sorted\":true,\"colors\":true}]",
        "{\n  \x1b[0mx\x1b[2m:\x1b[0m [\n    Promise { \x1b[0m\x1b[36m<resolved>\x1b[0m }\n" ++
            "  ]\x1b[0m\x1b[2m,\x1b[0m\n}",
    },
    .{
        "inspect",
        "[{\"$call\":[\"Symbol.for\",\"s\"]}]",
        "Symbol(s)",
    },
    .{
        "inspect",
        "[{\"$call\":[\"Symbol.for\",\"s\"]},{\"depth\":1,\"compact\":true}]",
        "Symbol(s)",
    },
    .{
        "inspect",
        "[{\"x\":[{\"$call\":[\"Symbol.for\",\"s\"]}]},{\"sorted\":true,\"colors\":true}]",
        "{\n  \x1b[0mx\x1b[2m:\x1b[0m [\n    \x1b[0m\x1b[34mSymbol(s)\x1b[0m\n  ]\x1b[0m" ++
            "\x1b[2m,\x1b[0m\n}",
    },
    .{
        "inspect",
        "[{\"$get\":\"Math.max\"}]",
        "[Function: max]",
    },
    .{
        "inspect",
        "[{\"$get\":\"Math.max\"},{\"depth\":1,\"compact\":true}]",
        "[Function: max]",
    },
    .{
        "inspect",
        "[{\"x\":[{\"$get\":\"Math.max\"}]},{\"sorted\":true,\"colors\":true}]",
        "{\n  \x1b[0mx\x1b[2m:\x1b[0m [\n    \x1b[36m[Function: max]\x1b[0m\n  ]\x1b[0m\x1b" ++
            "[2m,\x1b[0m\n}",
    },
    .{
        "inspect",
        "[{\"$get\":\"Map\"}]",
        "[class Map]",
    },
    .{
        "inspect",
        "[{\"$get\":\"Map\"},{\"depth\":1,\"compact\":true}]",
        "[class Map]",
    },
    .{
        "inspect",
        "[{\"x\":[{\"$get\":\"Map\"}]},{\"sorted\":true,\"colors\":true}]",
        "{\n  \x1b[0mx\x1b[2m:\x1b[0m [\n    \x1b[36m[class Map]\x1b[0m\n  ]\x1b[0m\x1b[2m," ++
            "\x1b[0m\n}",
    },
    .{
        "inspect",
        "[{\"x\":[{\"$get\":\"JSON\"}]},{\"sorted\":true,\"colors\":true}]",
        "{\n  \x1b[0mx\x1b[2m:\x1b[0m [\n    JSON {\n      \x1b[0misRawJSON\x1b[2m:\x1b[0m " ++
            "\x1b[36m[Function: isRawJSON]\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0mparse\x1b" ++
            "[2m:\x1b[0m \x1b[36m[Function: parse]\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0mr" ++
            "awJSON\x1b[2m:\x1b[0m \x1b[36m[Function: rawJSON]\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n  " ++
            "    \x1b[0mstringify\x1b[2m:\x1b[0m \x1b[36m[Function: stringify]\x1b[0m\x1b[0m" ++
            "\x1b[2m,\x1b[0m\n    }\n  ]\x1b[0m\x1b[2m,\x1b[0m\n}",
    },
    .{
        "inspect",
        "[{\"$new\":[\"Number\",1]}]",
        "[Number: 1]",
    },
    .{
        "inspect",
        "[{\"$new\":[\"Number\",1]},{\"depth\":1,\"compact\":true}]",
        "[Number: 1]",
    },
    .{
        "inspect",
        "[{\"x\":[{\"$new\":[\"Number\",1]}]},{\"sorted\":true,\"colors\":true}]",
        "{\n  \x1b[0mx\x1b[2m:\x1b[0m [\n    \x1b[0m\x1b[33m[Number: 1]\x1b[0m\n  ]\x1b[0m" ++
            "\x1b[2m,\x1b[0m\n}",
    },
    .{
        "inspect",
        "[{\"$new\":[\"String\",\"ab\"]}]",
        "\"ab\"",
    },
    .{
        "inspect",
        "[{\"$new\":[\"String\",\"ab\"]},{\"depth\":1,\"compact\":true}]",
        "\"ab\"",
    },
    .{
        "inspect",
        "[{\"x\":[{\"$new\":[\"String\",\"ab\"]}]},{\"sorted\":true,\"colors\":true}]",
        "{\n  \x1b[0mx\x1b[2m:\x1b[0m [\n    \x1b[0m\x1b[32m\"ab\"\x1b[0m\x1b[0m\n  ]\x1b[0" ++
            "m\x1b[2m,\x1b[0m\n}",
    },
    .{
        "inspect",
        "[{\"$new\":[\"Boolean\",false]}]",
        "[Boolean: false]",
    },
    .{
        "inspect",
        "[{\"$new\":[\"Boolean\",false]},{\"depth\":1,\"compact\":true}]",
        "[Boolean: false]",
    },
    .{
        "inspect",
        "[{\"x\":[{\"$new\":[\"Boolean\",false]}]},{\"sorted\":true,\"colors\":true}]",
        "{\n  \x1b[0mx\x1b[2m:\x1b[0m [\n    \x1b[0m\x1b[33m[Boolean: false]\x1b[0m\n  ]" ++
            "\x1b[0m\x1b[2m,\x1b[0m\n}",
    },
    .{
        "inspect",
        "[{\"$call\":[\"Object.create\",null]}]",
        "[Object: null prototype] {}",
    },
    .{
        "inspect",
        "[{\"$call\":[\"Object.create\",null]},{\"depth\":1,\"compact\":true}]",
        "[Object: null prototype] {}",
    },
    .{
        "inspect",
        "[{\"x\":[{\"$call\":[\"Object.create\",null]}]},{\"sorted\":true,\"colors\":true}]",
        "{\n  \x1b[0mx\x1b[2m:\x1b[0m [\n    [Object: null prototype] {}\n  ]\x1b[0m\x1b[2m" ++
            ",\x1b[0m\n}",
    },
    .{
        "inspect",
        "[{\"$new\":[\"Array\",3]}]",
        "[ 3 x empty items ]",
    },
    .{
        "inspect",
        "[{\"$new\":[\"Array\",3]},{\"depth\":1,\"compact\":true}]",
        "[ 3 x empty items ]",
    },
    .{
        "inspect",
        "[{\"x\":[{\"$new\":[\"Array\",3]}]},{\"sorted\":true,\"colors\":true}]",
        "{\n  \x1b[0mx\x1b[2m:\x1b[0m [\n    [\n      \x1b[0m\x1b[2m3 x empty items\x1b[0m" ++
            "\n    ]\n  ]\x1b[0m\x1b[2m,\x1b[0m\n}",
    },
    .{
        "inspect",
        "[[{\"$new\":[\"Array\",2]},1]]",
        "[\n  [ 2 x empty items ], 1\n]",
    },
    .{
        "inspect",
        "[[{\"$new\":[\"Array\",2]},1],{\"depth\":1,\"compact\":true}]",
        "[ [ 2 x empty items ], 1 ]",
    },
    .{
        "inspect",
        "[{\"x\":[[{\"$new\":[\"Array\",2]},1]]},{\"sorted\":true,\"colors\":true}]",
        "{\n  \x1b[0mx\x1b[2m:\x1b[0m [\n    [\n      [\n        \x1b[0m\x1b[2m2 x empty it" ++
            "ems\x1b[0m\n      ]\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[33m1\x1b[0m\n    ]\n " ++
            " ]\x1b[0m\x1b[2m,\x1b[0m\n}",
    },
    .{
        "inspect",
        "[\"xxxxx\"]",
        "\"xxxxx\"",
    },
    .{
        "inspect",
        "[\"xxxxx\",{\"depth\":1,\"compact\":true}]",
        "\"xxxxx\"",
    },
    .{
        "inspect",
        "[{\"x\":[\"xxxxx\"]},{\"sorted\":true,\"colors\":true}]",
        "{\n  \x1b[0mx\x1b[2m:\x1b[0m [\n    \x1b[0m\x1b[32m\"xxxxx\"\x1b[0m\x1b[0m\n  ]" ++
            "\x1b[0m\x1b[2m,\x1b[0m\n}",
    },
    .{
        "inspect",
        "[{\"$call\":[\"Array.from\",{\"length\":120}]}]",
        "[\n  undefined, undefined, undefined, undefined, undefined, undefined, undefined, " ++
            "undefined,\n  undefined, undefined, undefined, undefined, undefined, undefined, un" ++
            "defined, undefined,\n  undefined, undefined, undefined, undefined, undefined, unde" ++
            "fined, undefined, undefined,\n  undefined, undefined, undefined, undefined, undefi" ++
            "ned, undefined, undefined, undefined,\n  undefined, undefined, undefined, undefine" ++
            "d, undefined, undefined, undefined, undefined,\n  undefined, undefined, undefined," ++
            " undefined, undefined, undefined, undefined, undefined,\n  undefined, undefined, u" ++
            "ndefined, undefined, undefined, undefined, undefined, undefined,\n  undefined, und" ++
            "efined, undefined, undefined, undefined, undefined, undefined, undefined,\n  undef" ++
            "ined, undefined, undefined, undefined, undefined, undefined, undefined, undefined," ++
            "\n  undefined, undefined, undefined, undefined, undefined, undefined, undefined, u" ++
            "ndefined,\n  undefined, undefined, undefined, undefined, undefined, undefined, und" ++
            "efined, undefined,\n  undefined, undefined, undefined, undefined, undefined, undef" ++
            "ined, undefined, undefined,\n  undefined, undefined, undefined, undefined,\n  ... " ++
            "20 more items\n]",
    },
    .{
        "inspect",
        "[{\"$call\":[\"Array.from\",{\"length\":120}]},{\"depth\":1,\"compact\":true}]",
        "[ undefined, undefined, undefined, undefined, undefined, undefined, undefined, und" ++
            "efined, undefined, undefined, undefined, undefined, undefined, undefined, undefine" ++
            "d, undefined, undefined, undefined, undefined, undefined, undefined, undefined, un" ++
            "defined, undefined, undefined, undefined, undefined, undefined, undefined, undefin" ++
            "ed, undefined, undefined, undefined, undefined, undefined, undefined, undefined, u" ++
            "ndefined, undefined, undefined, undefined, undefined, undefined, undefined, undefi" ++
            "ned, undefined, undefined, undefined, undefined, undefined, undefined, undefined, " ++
            "undefined, undefined, undefined, undefined, undefined, undefined, undefined, undef" ++
            "ined, undefined, undefined, undefined, undefined, undefined, undefined, undefined," ++
            " undefined, undefined, undefined, undefined, undefined, undefined, undefined, unde" ++
            "fined, undefined, undefined, undefined, undefined, undefined, undefined, undefined" ++
            ", undefined, undefined, undefined, undefined, undefined, undefined, undefined, und" ++
            "efined, undefined, undefined, undefined, undefined, undefined, undefined, undefine" ++
            "d, undefined, undefined, undefined,\n  ... 20 more items ]",
    },
    .{
        "inspect",
        "[{\"x\":[{\"$call\":[\"Array.from\",{\"length\":120}]}]},{\"sorted\":true,\"colors" ++
            "\":true}]",
        "{\n  \x1b[0mx\x1b[2m:\x1b[0m [\n    [\n      \x1b[0m\x1b[2mundefined\x1b[0m\x1b[0m" ++
            "\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n     " ++
            " \x1b[0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2mundefin" ++
            "ed\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2" ++
            "m,\x1b[0m\n      \x1b[0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[" ++
            "0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2mundefined\x1b" ++
            "[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b" ++
            "[0m\n      \x1b[0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b" ++
            "[2mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2mundefined\x1b[0m" ++
            "\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m" ++
            "\n      \x1b[0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2m" ++
            "undefined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2mundefined\x1b[0m\x1b[0" ++
            "m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n    " ++
            "  \x1b[0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2mundefi" ++
            "ned\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[" ++
            "2m,\x1b[0m\n      \x1b[0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b" ++
            "[0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2mundefined" ++
            "\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2m," ++
            "\x1b[0m\n      \x1b[0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0m" ++
            "\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2mundefined\x1b[0" ++
            "m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b[0" ++
            "m\n      \x1b[0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2" ++
            "mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2mundefined\x1b[0m\x1b[" ++
            "0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n   " ++
            "   \x1b[0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2mundef" ++
            "ined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b" ++
            "[2m,\x1b[0m\n      \x1b[0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      " ++
            "\x1b[0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2mundefine" ++
            "d\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2m" ++
            ",\x1b[0m\n      \x1b[0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0" ++
            "m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2mundefined\x1b[" ++
            "0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b[" ++
            "0m\n      \x1b[0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[" ++
            "2mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2mundefined\x1b[0m\x1b" ++
            "[0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n  " ++
            "    \x1b[0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2munde" ++
            "fined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2mundefined\x1b[0m\x1b[0m" ++
            "\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n     " ++
            " \x1b[0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2mundefin" ++
            "ed\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2" ++
            "m,\x1b[0m\n      \x1b[0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[" ++
            "0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2mundefined\x1b" ++
            "[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b" ++
            "[0m\n      \x1b[0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b" ++
            "[2mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2mundefined\x1b[0m" ++
            "\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m" ++
            "\n      \x1b[0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2m" ++
            "undefined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2mundefined\x1b[0m\x1b[0" ++
            "m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n    " ++
            "  \x1b[0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2mundefi" ++
            "ned\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[" ++
            "2m,\x1b[0m\n      \x1b[0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b" ++
            "[0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2mundefined" ++
            "\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2m," ++
            "\x1b[0m\n      \x1b[0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0m" ++
            "\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2mundefined\x1b[0" ++
            "m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b[0" ++
            "m\n      \x1b[0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2" ++
            "mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2mundefined\x1b[0m\x1b[" ++
            "0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n   " ++
            "   \x1b[0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2mundef" ++
            "ined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b" ++
            "[2m,\x1b[0m\n      \x1b[0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      " ++
            "\x1b[0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2mundefine" ++
            "d\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2m" ++
            ",\x1b[0m\n      \x1b[0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0" ++
            "m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2mundefined\x1b[" ++
            "0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b[" ++
            "0m\n      \x1b[0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[" ++
            "2mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2mundefined\x1b[0m\x1b" ++
            "[0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n  " ++
            "    \x1b[0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2munde" ++
            "fined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2mundefined\x1b[0m\x1b[0m" ++
            "\x1b[2m,\x1b[0m\n      \x1b[0m\x1b[2mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n     " ++
            " \x1b[0m\x1b[2m... 20 more items\x1b[0m\n    ]\n  ]\x1b[0m\x1b[2m,\x1b[0m\n}",
    },
    .{
        "inspect",
        "[{\"$call\":[\"Object.freeze\",{\"a\":{\"b\":{\"c\":{\"d\":{\"e\":{\"f\":1}}}}}}]}" ++
            "]",
        "{\n  a: {\n    b: {\n      c: {\n        d: {\n          e: {\n            f: 1,\n" ++
            "          },\n        },\n      },\n    },\n  },\n}",
    },
    .{
        "inspect",
        "[{\"$call\":[\"Object.freeze\",{\"a\":{\"b\":{\"c\":{\"d\":{\"e\":{\"f\":1}}}}}}]}" ++
            ",{\"depth\":1,\"compact\":true}]",
        "{ a: { b:  [Object ...] } }",
    },
    .{
        "inspect",
        "[{\"x\":[{\"$call\":[\"Object.freeze\",{\"a\":{\"b\":{\"c\":{\"d\":{\"e\":{\"f\":1" ++
            "}}}}}}]}]},{\"sorted\":true,\"colors\":true}]",
        "{\n  \x1b[0mx\x1b[2m:\x1b[0m [\n    {\n      \x1b[0ma\x1b[2m:\x1b[0m {\n        " ++
            "\x1b[0mb\x1b[2m:\x1b[0m {\n          \x1b[0mc\x1b[2m:\x1b[0m {\n            \x1b[0" ++
            "md\x1b[2m:\x1b[0m {\n              \x1b[0me\x1b[2m:\x1b[0m {\n                \x1b" ++
            "[0mf\x1b[2m:\x1b[0m \x1b[0m\x1b[33m1\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n              }" ++
            "\x1b[0m\x1b[2m,\x1b[0m\n            }\x1b[0m\x1b[2m,\x1b[0m\n          }\x1b[0m" ++
            "\x1b[2m,\x1b[0m\n        }\x1b[0m\x1b[2m,\x1b[0m\n      }\x1b[0m\x1b[2m,\x1b[0m\n " ++
            "   }\n  ]\x1b[0m\x1b[2m,\x1b[0m\n}",
    },
    .{
        "inspect",
        "[{\"a\":{\"$undefined\":0},\"b\":null,\"c\":{\"$get\":\"Math.min\"}}]",
        "{\n  a: undefined,\n  b: null,\n  c: [Function: min],\n}",
    },
    .{
        "inspect",
        "[{\"a\":{\"$undefined\":0},\"b\":null,\"c\":{\"$get\":\"Math.min\"}},{\"depth\":1," ++
            "\"compact\":true}]",
        "{ a: undefined, b: null, c: [Function: min] }",
    },
    .{
        "inspect",
        "[{\"x\":[{\"a\":{\"$undefined\":0},\"b\":null,\"c\":{\"$get\":\"Math.min\"}}]},{\"" ++
            "sorted\":true,\"colors\":true}]",
        "{\n  \x1b[0mx\x1b[2m:\x1b[0m [\n    {\n      \x1b[0ma\x1b[2m:\x1b[0m \x1b[0m\x1b[2" ++
            "mundefined\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0mb\x1b[2m:\x1b[0m \x1b[0m\x1b" ++
            "[33mnull\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0mc\x1b[2m:\x1b[0m \x1b[36m[Func" ++
            "tion: min]\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n    }\n  ]\x1b[0m\x1b[2m,\x1b[0m\n}",
    },
    .{
        "inspect",
        "[{\"$call\":[\"Object.entries\",{\"a\":1}]}]",
        "[\n  [ \"a\", 1 ]\n]",
    },
    .{
        "inspect",
        "[{\"$call\":[\"Object.entries\",{\"a\":1}]},{\"depth\":1,\"compact\":true}]",
        "[ [ \"a\", 1 ] ]",
    },
    .{
        "inspect",
        "[{\"x\":[{\"$call\":[\"Object.entries\",{\"a\":1}]}]},{\"sorted\":true,\"colors\":" ++
            "true}]",
        "{\n  \x1b[0mx\x1b[2m:\x1b[0m [\n    [\n      [\n        \x1b[0m\x1b[32m\"a\"\x1b[0" ++
            "m\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n        \x1b[0m\x1b[33m1\x1b[0m\n      ]\n    ]\n " ++
            " ]\x1b[0m\x1b[2m,\x1b[0m\n}",
    },
    .{
        "inspect",
        "[{\"$$typeof\":{\"$call\":[\"Symbol.for\",\"react.element\"]},\"type\":\"div\",\"p" ++
            "rops\":{\"id\":\"a\",\"n\":1,\"children\":[\"t\",{\"$$typeof\":{\"$call\":[\"Symbo" ++
            "l.for\",\"react.element\"]},\"type\":\"b\",\"props\":{}}]}}]",
        "<div id=\"a\" n=1>\n  t\n  <b />\n</div>",
    },
    .{
        "inspect",
        "[{\"$$typeof\":{\"$call\":[\"Symbol.for\",\"react.element\"]},\"type\":\"div\",\"p" ++
            "rops\":{\"id\":\"a\",\"n\":1,\"children\":[\"t\",{\"$$typeof\":{\"$call\":[\"Symbo" ++
            "l.for\",\"react.element\"]},\"type\":\"b\",\"props\":{}}]}},{\"depth\":1,\"compact" ++
            "\":true}]",
        "<div id=\"a\" n=1 />",
    },
    .{
        "inspect",
        "[{\"x\":[{\"$$typeof\":{\"$call\":[\"Symbol.for\",\"react.element\"]},\"type\":\"d" ++
            "iv\",\"props\":{\"id\":\"a\",\"n\":1,\"children\":[\"t\",{\"$$typeof\":{\"$call\":" ++
            "[\"Symbol.for\",\"react.element\"]},\"type\":\"b\",\"props\":{}}]}}]},{\"sorted\":" ++
            "true,\"colors\":true}]",
        "{\n  \x1b[0mx\x1b[2m:\x1b[0m [\n    \x1b[0m<\x1b[32mdiv\x1b[0m \x1b[0m\x1b[34mid" ++
            "\x1b[2m=\x1b[0m\x1b[0m\x1b[32m\x1b[0m\x1b[32m\"a\"\x1b[0m\x1b[0m \x1b[0m\x1b[34mn" ++
            "\x1b[2m=\x1b[0m\x1b[0m\x1b[33m1\x1b[0m>\n      t\n      \x1b[0m<\x1b[32mb\x1b[0m /" ++
            ">\n    </\x1b[0m\x1b[32mdiv\x1b[0m>\n  ]\x1b[0m\x1b[2m,\x1b[0m\n}",
    },
    .{
        "inspect",
        "[{\"$new\":[\"Int8Array\",200]}]",
        "Int8Array(200) [ 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0," ++
            " 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, " ++
            "0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0" ++
            ", 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0," ++
            " 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, " ++
            "0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0" ++
            ", 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0," ++
            " 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 ]",
    },
    .{
        "inspect",
        "[{\"$new\":[\"Int8Array\",200]},{\"depth\":1,\"compact\":true}]",
        "Int8Array(200) [ 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0," ++
            " 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, " ++
            "0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0" ++
            ", 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0," ++
            " 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, " ++
            "0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0" ++
            ", 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0," ++
            " 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 ]",
    },
    .{
        "inspect",
        "[{\"x\":[{\"$new\":[\"Int8Array\",200]}]},{\"sorted\":true,\"colors\":true}]",
        "{\n  \x1b[0mx\x1b[2m:\x1b[0m [\n    Int8Array(200) [ \x1b[0m\x1b[33m0\x1b[0m\x1b[0" ++
            "m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0" ++
            "\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0" ++
            "m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b" ++
            "[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m" ++
            "\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b" ++
            "[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m" ++
            "\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[" ++
            "0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m" ++
            "\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b" ++
            "[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m" ++
            "\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[" ++
            "0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m" ++
            "\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b" ++
            "[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m" ++
            "\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[" ++
            "0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m" ++
            "\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b" ++
            "[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m" ++
            "\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[" ++
            "0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m" ++
            "\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b" ++
            "[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m" ++
            "\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[" ++
            "0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m" ++
            "\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b" ++
            "[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m" ++
            "\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[" ++
            "0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m" ++
            "\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b" ++
            "[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m" ++
            "\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[" ++
            "0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m" ++
            "\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b" ++
            "[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m" ++
            "\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[" ++
            "0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m" ++
            "\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b" ++
            "[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m" ++
            "\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[" ++
            "0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m" ++
            "\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b" ++
            "[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m" ++
            "\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[" ++
            "0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m" ++
            "\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b" ++
            "[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m" ++
            "\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[" ++
            "0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m" ++
            "\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b" ++
            "[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m" ++
            "\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[" ++
            "0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m" ++
            "\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b" ++
            "[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m" ++
            "\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[" ++
            "0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m" ++
            "\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b" ++
            "[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m" ++
            "\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[" ++
            "0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m" ++
            "\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b" ++
            "[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m" ++
            "\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[" ++
            "0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m" ++
            "\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b" ++
            "[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m" ++
            "\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[" ++
            "0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m" ++
            "\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b" ++
            "[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m" ++
            "\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[" ++
            "0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m" ++
            "\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b" ++
            "[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m" ++
            "\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[" ++
            "0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m" ++
            "\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b" ++
            "[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m" ++
            "\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[" ++
            "0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m" ++
            "\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b" ++
            "[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m" ++
            "\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[" ++
            "0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m" ++
            "\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b" ++
            "[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m" ++
            "\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[" ++
            "0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m" ++
            "\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b" ++
            "[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m" ++
            "\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[" ++
            "0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m" ++
            "\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b" ++
            "[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m" ++
            "\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[" ++
            "0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m" ++
            "\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b" ++
            "[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m" ++
            "\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[" ++
            "0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m" ++
            "\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b" ++
            "[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m" ++
            "\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[" ++
            "0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m" ++
            "\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b" ++
            "[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m" ++
            "\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[" ++
            "0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m" ++
            "\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b" ++
            "[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m" ++
            "\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[" ++
            "0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m" ++
            "\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b" ++
            "[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0\x1b[0m ]\n  ]\x1b[0m\x1b[2m,\x1b[0m\n}",
    },
    .{
        "inspect",
        "[[[\"a\",\"b\"],[\"c\"]]]",
        "[\n  [ \"a\", \"b\" ], [ \"c\" ]\n]",
    },
    .{
        "inspect",
        "[[[\"a\",\"b\"],[\"c\"]],{\"depth\":1,\"compact\":true}]",
        "[ [ \"a\", \"b\" ], [ \"c\" ] ]",
    },
    .{
        "inspect",
        "[{\"x\":[[[\"a\",\"b\"],[\"c\"]]]},{\"sorted\":true,\"colors\":true}]",
        "{\n  \x1b[0mx\x1b[2m:\x1b[0m [\n    [\n      [\n        \x1b[0m\x1b[32m\"a\"\x1b[0" ++
            "m\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n        \x1b[0m\x1b[32m\"b\"\x1b[0m\x1b[0m\n      " ++
            "]\x1b[0m\x1b[2m,\x1b[0m\n      [\n        \x1b[0m\x1b[32m\"c\"\x1b[0m\x1b[0m\n    " ++
            "  ]\n    ]\n  ]\x1b[0m\x1b[2m,\x1b[0m\n}",
    },
    .{
        "inspect",
        "[{\"$call\":[\"Object.fromEntries\",[[\"a\",1],[\"b\",[1,2]],[\"c\",\"long text he" ++
            "re to wrap the line over eighty columns\"],[\"d\",\"another long text here to wrap" ++
            "\"]]]}]",
        "{\n  a: 1,\n  b: [ 1, 2 ],\n  c: \"long text here to wrap the line over eighty col" ++
            "umns\",\n  d: \"another long text here to wrap\",\n}",
    },
    .{
        "inspect",
        "[{\"$call\":[\"Object.fromEntries\",[[\"a\",1],[\"b\",[1,2]],[\"c\",\"long text he" ++
            "re to wrap the line over eighty columns\"],[\"d\",\"another long text here to wrap" ++
            "\"]]]},{\"depth\":1,\"compact\":true}]",
        "{ a: 1, b: [ 1, 2 ], c: \"long text here to wrap the line over eighty columns\", d" ++
            ": \"another long text here to wrap\" }",
    },
    .{
        "inspect",
        "[{\"x\":[{\"$call\":[\"Object.fromEntries\",[[\"a\",1],[\"b\",[1,2]],[\"c\",\"long" ++
            " text here to wrap the line over eighty columns\"],[\"d\",\"another long text here" ++
            " to wrap\"]]]}]},{\"sorted\":true,\"colors\":true}]",
        "{\n  \x1b[0mx\x1b[2m:\x1b[0m [\n    {\n      \x1b[0ma\x1b[2m:\x1b[0m \x1b[0m\x1b[3" ++
            "3m1\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0mb\x1b[2m:\x1b[0m [\n        \x1b[0m" ++
            "\x1b[33m1\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n        \x1b[0m\x1b[33m2\x1b[0m\n      ]" ++
            "\x1b[0m\x1b[2m,\x1b[0m\n      \x1b[0mc\x1b[2m:\x1b[0m \x1b[0m\x1b[32m\x1b[0m\x1b[3" ++
            "2m\"long text here to wrap the line over eighty columns\"\x1b[0m\x1b[0m\x1b[0m\x1b" ++
            "[2m,\x1b[0m\n      \x1b[0md\x1b[2m:\x1b[0m \x1b[0m\x1b[32m\x1b[0m\x1b[32m\"another" ++
            " long text here to wrap\"\x1b[0m\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n    }\n  ]\x1b[0m" ++
            "\x1b[2m,\x1b[0m\n}",
    },
    .{
        "inspect",
        "[{\"b\":1,\"a\":2},{\"sorted\":true}]",
        "{\n  a: 2,\n  b: 1,\n}",
    },
    .{
        "inspect",
        "[[1],{\"depth\":-1}]",
        "throws TypeError: expected depth to be greater than or equal to 0, got -1",
    },
    .{
        "inspect",
        "[1,2,3]",
        "\x1b[0m\x1b[33m1\x1b[0m",
    },
    .{
        "inspect.table",
        "[[{\"a\":1,\"b\":\"two\"},{\"a\":{\"$new\":[\"Map\"]},\"c\":[1]}]]",
        "\u{250c}\u{2500}\u{2500}\u{2500}\u{252c}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}" ++
            "\u{2500}\u{2500}\u{2500}\u{252c}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{252c}" ++
            "\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2510}\n\u{2502}   " ++
            "\u{2502} a      \u{2502} b   \u{2502} c     \u{2502}\n\u{251c}\u{2500}\u{2500}" ++
            "\u{2500}\u{253c}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}" ++
            "\u{253c}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{253c}\u{2500}\u{2500}\u{2500}" ++
            "\u{2500}\u{2500}\u{2500}\u{2500}\u{2524}\n\u{2502} 0 \u{2502} 1      \u{2502} two " ++
            "\u{2502}       \u{2502}\n\u{2502} 1 \u{2502} Map {} \u{2502}     \u{2502} [ 1 ] " ++
            "\u{2502}\n\u{2514}\u{2500}\u{2500}\u{2500}\u{2534}\u{2500}\u{2500}\u{2500}\u{2500}" ++
            "\u{2500}\u{2500}\u{2500}\u{2500}\u{2534}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}" ++
            "\u{2534}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2518}\n",
    },
    .{
        "inspect.table",
        "[[{\"a\":1,\"b\":\"two\"},{\"a\":{\"$new\":[\"Map\"]},\"c\":[1]}],[\"a\"]]",
        "\u{250c}\u{2500}\u{2500}\u{2500}\u{252c}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}" ++
            "\u{2500}\u{2500}\u{2500}\u{2510}\n\u{2502}   \u{2502} a      \u{2502}\n\u{251c}" ++
            "\u{2500}\u{2500}\u{2500}\u{253c}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}" ++
            "\u{2500}\u{2500}\u{2524}\n\u{2502} 0 \u{2502} 1      \u{2502}\n\u{2502} 1 \u{2502}" ++
            " Map {} \u{2502}\n\u{2514}\u{2500}\u{2500}\u{2500}\u{2534}\u{2500}\u{2500}\u{2500}" ++
            "\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2518}\n",
    },
    .{
        "inspect.table",
        "[[{\"a\":1,\"b\":\"two\"},{\"a\":{\"$new\":[\"Map\"]},\"c\":[1]}],[\"a\",\"c\"],{" ++
            "\"colors\":true}]",
        "\u{250c}\u{2500}\u{2500}\u{2500}\u{252c}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}" ++
            "\u{2500}\u{2500}\u{2500}\u{252c}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}" ++
            "\u{2500}\u{2510}\n\u{2502} \x1b[0m\x1b[1m \x1b[0m \u{2502} \x1b[0m\x1b[1ma\x1b[0m " ++
            "     \u{2502} \x1b[0m\x1b[1mc\x1b[0m     \u{2502}\n\u{251c}\u{2500}\u{2500}" ++
            "\u{2500}\u{253c}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}" ++
            "\u{253c}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2524}\n\u{2502}" ++
            " 0 \u{2502} \x1b[0m\x1b[33m1\x1b[0m      \u{2502}       \u{2502}\n\u{2502} 1 " ++
            "\u{2502} Map {} \u{2502} [ \x1b[0m\x1b[33m1\x1b[0m ] \u{2502}\n\u{2514}\u{2500}" ++
            "\u{2500}\u{2500}\u{2534}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}" ++
            "\u{2500}\u{2534}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2518}\n",
    },
    .{
        "inspect.table",
        "[[[1,2],[3]]]",
        "\u{250c}\u{2500}\u{2500}\u{2500}\u{252c}\u{2500}\u{2500}\u{2500}\u{252c}\u{2500}" ++
            "\u{2500}\u{2500}\u{2510}\n\u{2502}   \u{2502} 0 \u{2502} 1 \u{2502}\n\u{251c}" ++
            "\u{2500}\u{2500}\u{2500}\u{253c}\u{2500}\u{2500}\u{2500}\u{253c}\u{2500}\u{2500}" ++
            "\u{2500}\u{2524}\n\u{2502} 0 \u{2502} 1 \u{2502} 2 \u{2502}\n\u{2502} 1 \u{2502} 3" ++
            " \u{2502}   \u{2502}\n\u{2514}\u{2500}\u{2500}\u{2500}\u{2534}\u{2500}\u{2500}" ++
            "\u{2500}\u{2534}\u{2500}\u{2500}\u{2500}\u{2518}\n",
    },
    .{
        "inspect.table",
        "[5]",
        "",
    },
    .{
        "inspect.table",
        "[{\"x\":{\"y\":1},\"z\":2}]",
        "\u{250c}\u{2500}\u{2500}\u{2500}\u{252c}\u{2500}\u{2500}\u{2500}\u{252c}\u{2500}" ++
            "\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2510}\n\u{2502}   " ++
            "\u{2502} y \u{2502} Values \u{2502}\n\u{251c}\u{2500}\u{2500}\u{2500}\u{253c}" ++
            "\u{2500}\u{2500}\u{2500}\u{253c}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}" ++
            "\u{2500}\u{2500}\u{2524}\n\u{2502} x \u{2502} 1 \u{2502}        \u{2502}\n\u{2502}" ++
            " z \u{2502}   \u{2502} 2      \u{2502}\n\u{2514}\u{2500}\u{2500}\u{2500}\u{2534}" ++
            "\u{2500}\u{2500}\u{2500}\u{2534}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}" ++
            "\u{2500}\u{2500}\u{2518}\n",
    },
    .{
        "inspect.table",
        "[{\"$new\":[\"Map\",[[\"k\",{\"v\":1}]]]}]",
        "\u{250c}\u{2500}\u{2500}\u{2500}\u{252c}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}" ++
            "\u{252c}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}" ++
            "\u{2500}\u{2510}\n\u{2502}   \u{2502} Key \u{2502} Values   \u{2502}\n\u{251c}" ++
            "\u{2500}\u{2500}\u{2500}\u{253c}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{253c}" ++
            "\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}" ++
            "\u{2524}\n\u{2502} 0 \u{2502} k   \u{2502} { v: 1 } \u{2502}\n\u{2514}\u{2500}" ++
            "\u{2500}\u{2500}\u{2534}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2534}\u{2500}" ++
            "\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2518}\n",
    },
    .{
        "inspect.table",
        "[{\"$new\":[\"Set\",[1,2]]}]",
        "\u{250c}\u{2500}\u{2500}\u{2500}\u{252c}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}" ++
            "\u{2500}\u{2500}\u{2500}\u{2510}\n\u{2502}   \u{2502} Values \u{2502}\n\u{251c}" ++
            "\u{2500}\u{2500}\u{2500}\u{253c}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}" ++
            "\u{2500}\u{2500}\u{2524}\n\u{2502} 0 \u{2502} 1      \u{2502}\n\u{2502} 1 \u{2502}" ++
            " 2      \u{2502}\n\u{2514}\u{2500}\u{2500}\u{2500}\u{2534}\u{2500}\u{2500}\u{2500}" ++
            "\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2518}\n",
    },
    .{
        "inspect.table",
        "[[\"a\",null,{\"$undefined\":0}]]",
        "\u{250c}\u{2500}\u{2500}\u{2500}\u{252c}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}" ++
            "\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2510}\n\u{2502}   \u{2502} Valu" ++
            "es    \u{2502}\n\u{251c}\u{2500}\u{2500}\u{2500}\u{253c}\u{2500}\u{2500}\u{2500}" ++
            "\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2524}\n\u{2502}" ++
            " 0 \u{2502} a         \u{2502}\n\u{2502} 1 \u{2502} null      \u{2502}\n\u{2502} 2" ++
            " \u{2502} undefined \u{2502}\n\u{2514}\u{2500}\u{2500}\u{2500}\u{2534}\u{2500}" ++
            "\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}" ++
            "\u{2518}\n",
    },
    .{
        "deepEquals",
        "[1,1]",
        "true",
    },
    .{
        "deepEquals",
        "[1,1,true]",
        "true",
    },
    .{
        "deepMatch",
        "[1,1]",
        "throws TypeError: Expected 2 objects to match",
    },
    .{
        "deepEquals",
        "[1,2]",
        "false",
    },
    .{
        "deepEquals",
        "[1,2,true]",
        "false",
    },
    .{
        "deepMatch",
        "[1,2]",
        "throws TypeError: Expected 2 objects to match",
    },
    .{
        "deepEquals",
        "[{\"$number\":\"NaN\"},{\"$number\":\"NaN\"}]",
        "true",
    },
    .{
        "deepEquals",
        "[{\"$number\":\"NaN\"},{\"$number\":\"NaN\"},true]",
        "true",
    },
    .{
        "deepMatch",
        "[{\"$number\":\"NaN\"},{\"$number\":\"NaN\"}]",
        "throws TypeError: Expected 2 objects to match",
    },
    .{
        "deepEquals",
        "[{\"$number\":\"-0\"},0]",
        "false",
    },
    .{
        "deepEquals",
        "[{\"$number\":\"-0\"},0,true]",
        "false",
    },
    .{
        "deepMatch",
        "[{\"$number\":\"-0\"},0]",
        "throws TypeError: Expected 2 objects to match",
    },
    .{
        "deepEquals",
        "[[1,2],[1,2]]",
        "true",
    },
    .{
        "deepEquals",
        "[[1,2],[1,2],true]",
        "true",
    },
    .{
        "deepMatch",
        "[[1,2],[1,2]]",
        "true",
    },
    .{
        "deepEquals",
        "[[1,2],[1]]",
        "false",
    },
    .{
        "deepEquals",
        "[[1,2],[1],true]",
        "false",
    },
    .{
        "deepMatch",
        "[[1,2],[1]]",
        "false",
    },
    .{
        "deepEquals",
        "[{\"a\":1},{\"a\":1}]",
        "true",
    },
    .{
        "deepEquals",
        "[{\"a\":1},{\"a\":1},true]",
        "true",
    },
    .{
        "deepMatch",
        "[{\"a\":1},{\"a\":1}]",
        "true",
    },
    .{
        "deepEquals",
        "[{\"a\":1},{\"a\":1,\"b\":{\"$undefined\":0}}]",
        "true",
    },
    .{
        "deepEquals",
        "[{\"a\":1},{\"a\":1,\"b\":{\"$undefined\":0}},true]",
        "false",
    },
    .{
        "deepMatch",
        "[{\"a\":1},{\"a\":1,\"b\":{\"$undefined\":0}}]",
        "true",
    },
    .{
        "deepEquals",
        "[{\"a\":{\"$undefined\":0}},{}]",
        "true",
    },
    .{
        "deepEquals",
        "[{\"a\":{\"$undefined\":0}},{},true]",
        "false",
    },
    .{
        "deepMatch",
        "[{\"a\":{\"$undefined\":0}},{}]",
        "false",
    },
    .{
        "deepEquals",
        "[{\"$new\":[\"Map\",[[\"a\",{\"b\":1}]]]},{\"$new\":[\"Map\",[[\"a\",{\"b\":1}]]]}" ++
            "]",
        "true",
    },
    .{
        "deepEquals",
        "[{\"$new\":[\"Map\",[[\"a\",{\"b\":1}]]]},{\"$new\":[\"Map\",[[\"a\",{\"b\":1}]]]}" ++
            ",true]",
        "true",
    },
    .{
        "deepMatch",
        "[{\"$new\":[\"Map\",[[\"a\",{\"b\":1}]]]},{\"$new\":[\"Map\",[[\"a\",{\"b\":1}]]]}" ++
            "]",
        "true",
    },
    .{
        "deepEquals",
        "[{\"$new\":[\"Map\",[[{\"a\":1},1]]]},{\"$new\":[\"Map\",[[{\"a\":1},1]]]}]",
        "true",
    },
    .{
        "deepEquals",
        "[{\"$new\":[\"Map\",[[{\"a\":1},1]]]},{\"$new\":[\"Map\",[[{\"a\":1},1]]]},true]",
        "true",
    },
    .{
        "deepMatch",
        "[{\"$new\":[\"Map\",[[{\"a\":1},1]]]},{\"$new\":[\"Map\",[[{\"a\":1},1]]]}]",
        "true",
    },
    .{
        "deepEquals",
        "[{\"$new\":[\"Map\",[[\"a\",1]]]},{\"$new\":[\"Map\",[[\"b\",1]]]}]",
        "false",
    },
    .{
        "deepEquals",
        "[{\"$new\":[\"Map\",[[\"a\",1]]]},{\"$new\":[\"Map\",[[\"b\",1]]]},true]",
        "false",
    },
    .{
        "deepMatch",
        "[{\"$new\":[\"Map\",[[\"a\",1]]]},{\"$new\":[\"Map\",[[\"b\",1]]]}]",
        "true",
    },
    .{
        "deepEquals",
        "[{\"$new\":[\"Set\",[1,{\"a\":1}]]},{\"$new\":[\"Set\",[1,{\"a\":1}]]}]",
        "true",
    },
    .{
        "deepEquals",
        "[{\"$new\":[\"Set\",[1,{\"a\":1}]]},{\"$new\":[\"Set\",[1,{\"a\":1}]]},true]",
        "true",
    },
    .{
        "deepMatch",
        "[{\"$new\":[\"Set\",[1,{\"a\":1}]]},{\"$new\":[\"Set\",[1,{\"a\":1}]]}]",
        "true",
    },
    .{
        "deepEquals",
        "[{\"$new\":[\"Set\",[1]]},{\"$new\":[\"Set\",[2]]}]",
        "false",
    },
    .{
        "deepEquals",
        "[{\"$new\":[\"Set\",[1]]},{\"$new\":[\"Set\",[2]]},true]",
        "false",
    },
    .{
        "deepMatch",
        "[{\"$new\":[\"Set\",[1]]},{\"$new\":[\"Set\",[2]]}]",
        "true",
    },
    .{
        "deepEquals",
        "[{\"$new\":[\"Set\",[1]]},{\"$new\":[\"Set\",[1,2]]}]",
        "false",
    },
    .{
        "deepEquals",
        "[{\"$new\":[\"Set\",[1]]},{\"$new\":[\"Set\",[1,2]]},true]",
        "false",
    },
    .{
        "deepMatch",
        "[{\"$new\":[\"Set\",[1]]},{\"$new\":[\"Set\",[1,2]]}]",
        "true",
    },
    .{
        "deepEquals",
        "[{\"$new\":[\"Date\",1]},{\"$new\":[\"Date\",1]}]",
        "true",
    },
    .{
        "deepEquals",
        "[{\"$new\":[\"Date\",1]},{\"$new\":[\"Date\",1]},true]",
        "true",
    },
    .{
        "deepMatch",
        "[{\"$new\":[\"Date\",1]},{\"$new\":[\"Date\",1]}]",
        "true",
    },
    .{
        "deepEquals",
        "[{\"$new\":[\"Date\",1]},{\"$new\":[\"Date\",2]}]",
        "false",
    },
    .{
        "deepEquals",
        "[{\"$new\":[\"Date\",1]},{\"$new\":[\"Date\",2]},true]",
        "false",
    },
    .{
        "deepMatch",
        "[{\"$new\":[\"Date\",1]},{\"$new\":[\"Date\",2]}]",
        "true",
    },
    .{
        "deepEquals",
        "[{\"$new\":[\"RegExp\",\"a\"]},{\"$new\":[\"RegExp\",\"a\"]}]",
        "true",
    },
    .{
        "deepEquals",
        "[{\"$new\":[\"RegExp\",\"a\"]},{\"$new\":[\"RegExp\",\"a\"]},true]",
        "true",
    },
    .{
        "deepMatch",
        "[{\"$new\":[\"RegExp\",\"a\"]},{\"$new\":[\"RegExp\",\"a\"]}]",
        "true",
    },
    .{
        "deepEquals",
        "[{\"$new\":[\"RegExp\",\"a\"]},{\"$new\":[\"RegExp\",\"a\",\"g\"]}]",
        "false",
    },
    .{
        "deepEquals",
        "[{\"$new\":[\"RegExp\",\"a\"]},{\"$new\":[\"RegExp\",\"a\",\"g\"]},true]",
        "false",
    },
    .{
        "deepMatch",
        "[{\"$new\":[\"RegExp\",\"a\"]},{\"$new\":[\"RegExp\",\"a\",\"g\"]}]",
        "true",
    },
    .{
        "deepEquals",
        "[{\"$new\":[\"Error\",\"a\"]},{\"$new\":[\"Error\",\"a\"]}]",
        "true",
    },
    .{
        "deepEquals",
        "[{\"$new\":[\"Error\",\"a\"]},{\"$new\":[\"Error\",\"a\"]},true]",
        "true",
    },
    .{
        "deepMatch",
        "[{\"$new\":[\"Error\",\"a\"]},{\"$new\":[\"Error\",\"a\"]}]",
        "true",
    },
    .{
        "deepEquals",
        "[{\"$new\":[\"Error\",\"a\"]},{\"$new\":[\"Error\",\"b\"]}]",
        "false",
    },
    .{
        "deepEquals",
        "[{\"$new\":[\"Error\",\"a\"]},{\"$new\":[\"Error\",\"b\"]},true]",
        "false",
    },
    .{
        "deepMatch",
        "[{\"$new\":[\"Error\",\"a\"]},{\"$new\":[\"Error\",\"b\"]}]",
        "true",
    },
    .{
        "deepEquals",
        "[{\"$bytes\":[1,2]},{\"$bytes\":[1,2]}]",
        "true",
    },
    .{
        "deepEquals",
        "[{\"$bytes\":[1,2]},{\"$bytes\":[1,2]},true]",
        "true",
    },
    .{
        "deepMatch",
        "[{\"$bytes\":[1,2]},{\"$bytes\":[1,2]}]",
        "true",
    },
    .{
        "deepEquals",
        "[{\"$bytes\":[1,2]},{\"$bytes\":[1,3]}]",
        "false",
    },
    .{
        "deepEquals",
        "[{\"$bytes\":[1,2]},{\"$bytes\":[1,3]},true]",
        "false",
    },
    .{
        "deepMatch",
        "[{\"$bytes\":[1,2]},{\"$bytes\":[1,3]}]",
        "false",
    },
    .{
        "deepEquals",
        "[{\"$new\":[\"Float32Array\",[0]]},{\"$new\":[\"Float32Array\",[{\"$number\":\"-0" ++
            "\"}]]}]",
        "true",
    },
    .{
        "deepEquals",
        "[{\"$new\":[\"Float32Array\",[0]]},{\"$new\":[\"Float32Array\",[{\"$number\":\"-0" ++
            "\"}]]},true]",
        "false",
    },
    .{
        "deepMatch",
        "[{\"$new\":[\"Float32Array\",[0]]},{\"$new\":[\"Float32Array\",[{\"$number\":\"-0" ++
            "\"}]]}]",
        "false",
    },
    .{
        "deepEquals",
        "[{\"$new\":[\"Float64Array\",[1]]},{\"$new\":[\"Float32Array\",[1]]}]",
        "false",
    },
    .{
        "deepEquals",
        "[{\"$new\":[\"Float64Array\",[1]]},{\"$new\":[\"Float32Array\",[1]]},true]",
        "false",
    },
    .{
        "deepMatch",
        "[{\"$new\":[\"Float64Array\",[1]]},{\"$new\":[\"Float32Array\",[1]]}]",
        "true",
    },
    .{
        "deepEquals",
        "[{\"$new\":[\"ArrayBuffer\",2]},{\"$new\":[\"ArrayBuffer\",2]}]",
        "true",
    },
    .{
        "deepEquals",
        "[{\"$new\":[\"ArrayBuffer\",2]},{\"$new\":[\"ArrayBuffer\",2]},true]",
        "true",
    },
    .{
        "deepMatch",
        "[{\"$new\":[\"ArrayBuffer\",2]},{\"$new\":[\"ArrayBuffer\",2]}]",
        "true",
    },
    .{
        "deepEquals",
        "[{\"$new\":[\"ArrayBuffer\",2]},{\"$new\":[\"ArrayBuffer\",3]}]",
        "false",
    },
    .{
        "deepEquals",
        "[{\"$new\":[\"ArrayBuffer\",2]},{\"$new\":[\"ArrayBuffer\",3]},true]",
        "false",
    },
    .{
        "deepMatch",
        "[{\"$new\":[\"ArrayBuffer\",2]},{\"$new\":[\"ArrayBuffer\",3]}]",
        "true",
    },
    .{
        "deepEquals",
        "[{\"$new\":[\"String\",\"a\"]},{\"$new\":[\"String\",\"a\"]}]",
        "true",
    },
    .{
        "deepEquals",
        "[{\"$new\":[\"String\",\"a\"]},{\"$new\":[\"String\",\"a\"]},true]",
        "true",
    },
    .{
        "deepMatch",
        "[{\"$new\":[\"String\",\"a\"]},{\"$new\":[\"String\",\"a\"]}]",
        "true",
    },
    .{
        "deepEquals",
        "[{\"$new\":[\"Number\",1]},{\"$new\":[\"Number\",2]}]",
        "false",
    },
    .{
        "deepEquals",
        "[{\"$new\":[\"Number\",1]},{\"$new\":[\"Number\",2]},true]",
        "false",
    },
    .{
        "deepMatch",
        "[{\"$new\":[\"Number\",1]},{\"$new\":[\"Number\",2]}]",
        "true",
    },
    .{
        "deepEquals",
        "[{\"$new\":[\"Boolean\",true]},{\"$new\":[\"Boolean\",true]}]",
        "true",
    },
    .{
        "deepEquals",
        "[{\"$new\":[\"Boolean\",true]},{\"$new\":[\"Boolean\",true]},true]",
        "true",
    },
    .{
        "deepMatch",
        "[{\"$new\":[\"Boolean\",true]},{\"$new\":[\"Boolean\",true]}]",
        "true",
    },
    .{
        "deepEquals",
        "[{\"$new\":[\"URL\",\"http://a\"]},{\"$new\":[\"URL\",\"http://a\"]}]",
        "true",
    },
    .{
        "deepEquals",
        "[{\"$new\":[\"URL\",\"http://a\"]},{\"$new\":[\"URL\",\"http://a\"]},true]",
        "true",
    },
    .{
        "deepMatch",
        "[{\"$new\":[\"URL\",\"http://a\"]},{\"$new\":[\"URL\",\"http://a\"]}]",
        "true",
    },
    .{
        "deepEquals",
        "[{\"$new\":[\"URL\",\"http://a\"]},{\"$new\":[\"URL\",\"http://b\"]}]",
        "false",
    },
    .{
        "deepEquals",
        "[{\"$new\":[\"URL\",\"http://a\"]},{\"$new\":[\"URL\",\"http://b\"]},true]",
        "false",
    },
    .{
        "deepMatch",
        "[{\"$new\":[\"URL\",\"http://a\"]},{\"$new\":[\"URL\",\"http://b\"]}]",
        "false",
    },
    .{
        "deepEquals",
        "[{\"$new\":[\"Headers\",[[\"a\",\"1\"]]]},{\"$new\":[\"Headers\",[[\"a\",\"1\"]]]}" ++
            "]",
        "true",
    },
    .{
        "deepEquals",
        "[{\"$new\":[\"Headers\",[[\"a\",\"1\"]]]},{\"$new\":[\"Headers\",[[\"a\",\"1\"]]]}" ++
            ",true]",
        "true",
    },
    .{
        "deepMatch",
        "[{\"$new\":[\"Headers\",[[\"a\",\"1\"]]]},{\"$new\":[\"Headers\",[[\"a\",\"1\"]]]}" ++
            "]",
        "true",
    },
    .{
        "deepEquals",
        "[{\"$new\":[\"URLSearchParams\",\"a=1\"]},{\"$new\":[\"URLSearchParams\",\"a=2\"]}" ++
            "]",
        "false",
    },
    .{
        "deepEquals",
        "[{\"$new\":[\"URLSearchParams\",\"a=1\"]},{\"$new\":[\"URLSearchParams\",\"a=2\"]}" ++
            ",true]",
        "false",
    },
    .{
        "deepMatch",
        "[{\"$new\":[\"URLSearchParams\",\"a=1\"]},{\"$new\":[\"URLSearchParams\",\"a=2\"]}" ++
            "]",
        "true",
    },
    .{
        "deepEquals",
        "[{\"$get\":\"Math.max\"},{\"$get\":\"Math.max\"}]",
        "true",
    },
    .{
        "deepEquals",
        "[{\"$get\":\"Math.max\"},{\"$get\":\"Math.max\"},true]",
        "true",
    },
    .{
        "deepMatch",
        "[{\"$get\":\"Math.max\"},{\"$get\":\"Math.max\"}]",
        "true",
    },
    .{
        "deepEquals",
        "[{\"$get\":\"Math.max\"},{\"$get\":\"Math.min\"}]",
        "false",
    },
    .{
        "deepEquals",
        "[{\"$get\":\"Math.max\"},{\"$get\":\"Math.min\"},true]",
        "false",
    },
    .{
        "deepMatch",
        "[{\"$get\":\"Math.max\"},{\"$get\":\"Math.min\"}]",
        "true",
    },
    .{
        "deepEquals",
        "[\"a\",\"a\"]",
        "true",
    },
    .{
        "deepEquals",
        "[\"a\",\"a\",true]",
        "true",
    },
    .{
        "deepMatch",
        "[\"a\",\"a\"]",
        "throws TypeError: Expected 2 objects to match",
    },
    .{
        "deepEquals",
        "[\"a\",\"b\"]",
        "false",
    },
    .{
        "deepEquals",
        "[\"a\",\"b\",true]",
        "false",
    },
    .{
        "deepMatch",
        "[\"a\",\"b\"]",
        "throws TypeError: Expected 2 objects to match",
    },
    .{
        "deepEquals",
        "[{\"$call\":[\"BigInt\",\"1\"]},{\"$call\":[\"BigInt\",\"1\"]}]",
        "true",
    },
    .{
        "deepEquals",
        "[{\"$call\":[\"BigInt\",\"1\"]},{\"$call\":[\"BigInt\",\"1\"]},true]",
        "true",
    },
    .{
        "deepMatch",
        "[{\"$call\":[\"BigInt\",\"1\"]},{\"$call\":[\"BigInt\",\"1\"]}]",
        "throws TypeError: Expected 2 objects to match",
    },
    .{
        "deepEquals",
        "[{\"$call\":[\"BigInt\",\"1\"]},1]",
        "false",
    },
    .{
        "deepEquals",
        "[{\"$call\":[\"BigInt\",\"1\"]},1,true]",
        "false",
    },
    .{
        "deepMatch",
        "[{\"$call\":[\"BigInt\",\"1\"]},1]",
        "throws TypeError: Expected 2 objects to match",
    },
    .{
        "deepEquals",
        "[null,{\"$undefined\":0}]",
        "false",
    },
    .{
        "deepEquals",
        "[null,{\"$undefined\":0},true]",
        "false",
    },
    .{
        "deepMatch",
        "[null,{\"$undefined\":0}]",
        "throws TypeError: Expected 2 objects to match",
    },
    .{
        "deepEquals",
        "[[1,null,3],[1,{\"$undefined\":0},3]]",
        "false",
    },
    .{
        "deepEquals",
        "[[1,null,3],[1,{\"$undefined\":0},3],true]",
        "false",
    },
    .{
        "deepMatch",
        "[[1,null,3],[1,{\"$undefined\":0},3]]",
        "false",
    },
    .{
        "deepEquals",
        "[{\"$new\":[\"Array\",2]},[{\"$undefined\":0},{\"$undefined\":0}]]",
        "true",
    },
    .{
        "deepEquals",
        "[{\"$new\":[\"Array\",2]},[{\"$undefined\":0},{\"$undefined\":0}],true]",
        "false",
    },
    .{
        "deepMatch",
        "[{\"$new\":[\"Array\",2]},[{\"$undefined\":0},{\"$undefined\":0}]]",
        "false",
    },
    .{
        "deepEquals",
        "[{\"$call\":[\"Symbol.for\",\"a\"]},{\"$call\":[\"Symbol.for\",\"a\"]}]",
        "true",
    },
    .{
        "deepEquals",
        "[{\"$call\":[\"Symbol.for\",\"a\"]},{\"$call\":[\"Symbol.for\",\"a\"]},true]",
        "true",
    },
    .{
        "deepMatch",
        "[{\"$call\":[\"Symbol.for\",\"a\"]},{\"$call\":[\"Symbol.for\",\"a\"]}]",
        "throws TypeError: Expected 2 objects to match",
    },
    .{
        "deepEquals",
        "[{\"a\":[{\"b\":{\"$new\":[\"Set\",[[1]]]}}]},{\"a\":[{\"b\":{\"$new\":[\"Set\",[[" ++
            "1]]]}}]}]",
        "true",
    },
    .{
        "deepEquals",
        "[{\"a\":[{\"b\":{\"$new\":[\"Set\",[[1]]]}}]},{\"a\":[{\"b\":{\"$new\":[\"Set\",[[" ++
            "1]]]}}]},true]",
        "true",
    },
    .{
        "deepMatch",
        "[{\"a\":[{\"b\":{\"$new\":[\"Set\",[[1]]]}}]},{\"a\":[{\"b\":{\"$new\":[\"Set\",[[" ++
            "1]]]}}]}]",
        "true",
    },
    .{
        "deepEquals",
        "[[],{}]",
        "false",
    },
    .{
        "deepEquals",
        "[[],{},true]",
        "false",
    },
    .{
        "deepEquals",
        "[{\"$call\":[\"Object.create\",null]},{}]",
        "true",
    },
    .{
        "deepEquals",
        "[{\"$call\":[\"Object.create\",null]},{},true]",
        "true",
    },
    .{
        "deepMatch",
        "[{\"$call\":[\"Object.create\",null]},{}]",
        "true",
    },
    .{
        "deepEquals",
        "[{\"$new\":[\"DataView\",{\"$new\":[\"ArrayBuffer\",1]}]},{\"$new\":[\"DataView\"," ++
            "{\"$new\":[\"ArrayBuffer\",1]}]}]",
        "true",
    },
    .{
        "deepEquals",
        "[{\"$new\":[\"DataView\",{\"$new\":[\"ArrayBuffer\",1]}]},{\"$new\":[\"DataView\"," ++
            "{\"$new\":[\"ArrayBuffer\",1]}]},true]",
        "true",
    },
    .{
        "deepMatch",
        "[{\"$new\":[\"DataView\",{\"$new\":[\"ArrayBuffer\",1]}]},{\"$new\":[\"DataView\"," ++
            "{\"$new\":[\"ArrayBuffer\",1]}]}]",
        "true",
    },
    .{
        "deepMatch",
        "[{\"a\":1},{\"a\":1,\"b\":2}]",
        "true",
    },
    .{
        "deepMatch",
        "[{\"a\":{\"b\":1}},{\"a\":{\"b\":1,\"c\":2}}]",
        "true",
    },
    .{
        "deepMatch",
        "[{\"a\":1},{\"b\":1}]",
        "false",
    },
    .{
        "deepMatch",
        "[[1],[1,2]]",
        "false",
    },
    .{
        "deepMatch",
        "[1,1]",
        "throws TypeError: Expected 2 objects to match",
    },
    .{
        "deepMatch",
        "[]",
        "throws TypeError: Expected 2 values to compare",
    },
    .{
        "sliceAnsi",
        "[\"\\u001b[31mred\\u001b[39m \\u001b[1mbold\\u001b[22m \u{4f60}\u{597d} \u{1f469}" ++
            "\u{200d}\u{1f469}\u{200d}\u{1f467} \\u001b]8;;http://a\\u0007link\\u001b]8;;\\u000" ++
            "7 \u{e9} end\",0,3]",
        "\x1b[31mred\x1b[39m",
    },
    .{
        "sliceAnsi",
        "[\"plain \u{4f60}\u{597d} text\",0,3]",
        "pla",
    },
    .{
        "sliceAnsi",
        "[\"\\u001b[31mred\\u001b[39m \\u001b[1mbold\\u001b[22m \u{4f60}\u{597d} \u{1f469}" ++
            "\u{200d}\u{1f469}\u{200d}\u{1f467} \\u001b]8;;http://a\\u0007link\\u001b]8;;\\u000" ++
            "7 \u{e9} end\",0,3,\"\u{2026}\"]",
        "\x1b[31mre\u{2026}\x1b[39m",
    },
    .{
        "sliceAnsi",
        "[\"\\u001b[31mred\\u001b[39m \\u001b[1mbold\\u001b[22m \u{4f60}\u{597d} \u{1f469}" ++
            "\u{200d}\u{1f469}\u{200d}\u{1f467} \\u001b]8;;http://a\\u0007link\\u001b]8;;\\u000" ++
            "7 \u{e9} end\",2,9]",
        "\x1b[31md\x1b[39m \x1b[1mbold\x1b[22m ",
    },
    .{
        "sliceAnsi",
        "[\"plain \u{4f60}\u{597d} text\",2,9]",
        "ain \u{4f60}\u{597d}",
    },
    .{
        "sliceAnsi",
        "[\"\\u001b[31mred\\u001b[39m \\u001b[1mbold\\u001b[22m \u{4f60}\u{597d} \u{1f469}" ++
            "\u{200d}\u{1f469}\u{200d}\u{1f467} \\u001b]8;;http://a\\u0007link\\u001b]8;;\\u000" ++
            "7 \u{e9} end\",2,9,\"\u{2026}\"]",
        "\u{2026} \x1b[1mbold\x1b[22m\u{2026}",
    },
    .{
        "sliceAnsi",
        "[\"\\u001b[31mred\\u001b[39m \\u001b[1mbold\\u001b[22m \u{4f60}\u{597d} \u{1f469}" ++
            "\u{200d}\u{1f469}\u{200d}\u{1f467} \\u001b]8;;http://a\\u0007link\\u001b]8;;\\u000" ++
            "7 \u{e9} end\",4,30]",
        "\x1b[1mbold\x1b[22m \u{4f60}\u{597d} \u{1f469}\u{200d}\u{1f469}\u{200d}\u{1f467} " ++
            "\x1b]8;;http://a\x07link\x1b]8;;\x07 \u{e9} end",
    },
    .{
        "sliceAnsi",
        "[\"plain \u{4f60}\u{597d} text\",4,30]",
        "n \u{4f60}\u{597d} text",
    },
    .{
        "sliceAnsi",
        "[\"\\u001b[31mred\\u001b[39m \\u001b[1mbold\\u001b[22m \u{4f60}\u{597d} \u{1f469}" ++
            "\u{200d}\u{1f469}\u{200d}\u{1f467} \\u001b]8;;http://a\\u0007link\\u001b]8;;\\u000" ++
            "7 \u{e9} end\",4,30,\"\u{2026}\"]",
        "\x1b[1m\u{2026}old\x1b[22m \u{4f60}\u{597d} \u{1f469}\u{200d}\u{1f469}\u{200d}" ++
            "\u{1f467} \x1b]8;;http://a\x07link\x1b]8;;\x07 \u{e9} end",
    },
    .{
        "sliceAnsi",
        "[\"\\u001b[31mred\\u001b[39m \\u001b[1mbold\\u001b[22m \u{4f60}\u{597d} \u{1f469}" ++
            "\u{200d}\u{1f469}\u{200d}\u{1f467} \\u001b]8;;http://a\\u0007link\\u001b]8;;\\u000" ++
            "7 \u{e9} end\",-6,{\"$undefined\":0}]",
        " \u{e9} end",
    },
    .{
        "sliceAnsi",
        "[\"plain \u{4f60}\u{597d} text\",-6,{\"$undefined\":0}]",
        " text",
    },
    .{
        "sliceAnsi",
        "[\"\\u001b[31mred\\u001b[39m \\u001b[1mbold\\u001b[22m \u{4f60}\u{597d} \u{1f469}" ++
            "\u{200d}\u{1f469}\u{200d}\u{1f467} \\u001b]8;;http://a\\u0007link\\u001b]8;;\\u000" ++
            "7 \u{e9} end\",-6,{\"$undefined\":0},\"\u{2026}\"]",
        "\u{2026}\u{e9} end",
    },
    .{
        "sliceAnsi",
        "[\"\\u001b[31mred\\u001b[39m \\u001b[1mbold\\u001b[22m \u{4f60}\u{597d} \u{1f469}" ++
            "\u{200d}\u{1f469}\u{200d}\u{1f467} \\u001b]8;;http://a\\u0007link\\u001b]8;;\\u000" ++
            "7 \u{e9} end\",0,-4]",
        "\x1b[31mred\x1b[39m \x1b[1mbold\x1b[22m \u{4f60}\u{597d} \u{1f469}\u{200d}" ++
            "\u{1f469}\u{200d}\u{1f467} \x1b]8;;http://a\x07link\x1b]8;;\x07 \u{e9}",
    },
    .{
        "sliceAnsi",
        "[\"plain \u{4f60}\u{597d} text\",0,-4]",
        "plain \u{4f60}\u{597d} ",
    },
    .{
        "sliceAnsi",
        "[\"\\u001b[31mred\\u001b[39m \\u001b[1mbold\\u001b[22m \u{4f60}\u{597d} \u{1f469}" ++
            "\u{200d}\u{1f469}\u{200d}\u{1f467} \\u001b]8;;http://a\\u0007link\\u001b]8;;\\u000" ++
            "7 \u{e9} end\",0,-4,\"\u{2026}\"]",
        "\x1b[31mred\x1b[39m \x1b[1mbold\x1b[22m \u{4f60}\u{597d} \u{1f469}\u{200d}" ++
            "\u{1f469}\u{200d}\u{1f467} \x1b]8;;http://a\x07link\x1b]8;;\x07 \u{2026}",
    },
    .{
        "sliceAnsi",
        "[\"\\u001b[31mred\\u001b[39m \\u001b[1mbold\\u001b[22m \u{4f60}\u{597d} \u{1f469}" ++
            "\u{200d}\u{1f469}\u{200d}\u{1f467} \\u001b]8;;http://a\\u0007link\\u001b]8;;\\u000" ++
            "7 \u{e9} end\",12,16]",
        " \u{1f469}\u{200d}\u{1f469}\u{200d}\u{1f467}",
    },
    .{
        "sliceAnsi",
        "[\"plain \u{4f60}\u{597d} text\",12,16]",
        "ext",
    },
    .{
        "sliceAnsi",
        "[\"\\u001b[31mred\\u001b[39m \\u001b[1mbold\\u001b[22m \u{4f60}\u{597d} \u{1f469}" ++
            "\u{200d}\u{1f469}\u{200d}\u{1f467} \\u001b]8;;http://a\\u0007link\\u001b]8;;\\u000" ++
            "7 \u{e9} end\",12,16,\"\u{2026}\"]",
        "\u{2026} \u{1f469}\u{200d}\u{1f469}\u{200d}\u{1f467}\u{2026}",
    },
    .{
        "sliceAnsi",
        "[\"\\u001b[31mred\\u001b[39m \\u001b[1mbold\\u001b[22m \u{4f60}\u{597d} \u{1f469}" ++
            "\u{200d}\u{1f469}\u{200d}\u{1f467} \\u001b]8;;http://a\\u0007link\\u001b]8;;\\u000" ++
            "7 \u{e9} end\",3,3]",
        "",
    },
    .{
        "sliceAnsi",
        "[\"plain \u{4f60}\u{597d} text\",3,3]",
        "",
    },
    .{
        "sliceAnsi",
        "[\"\\u001b[31mred\\u001b[39m \\u001b[1mbold\\u001b[22m \u{4f60}\u{597d} \u{1f469}" ++
            "\u{200d}\u{1f469}\u{200d}\u{1f467} \\u001b]8;;http://a\\u0007link\\u001b]8;;\\u000" ++
            "7 \u{e9} end\",3,3,\"\u{2026}\"]",
        "",
    },
    .{
        "sliceAnsi",
        "[\"\\u001b[31mred\\u001b[39m \\u001b[1mbold\\u001b[22m \u{4f60}\u{597d} \u{1f469}" ++
            "\u{200d}\u{1f469}\u{200d}\u{1f467} \\u001b]8;;http://a\\u0007link\\u001b]8;;\\u000" ++
            "7 \u{e9} end\",30,{\"$undefined\":0}]",
        "",
    },
    .{
        "sliceAnsi",
        "[\"plain \u{4f60}\u{597d} text\",30,{\"$undefined\":0}]",
        "",
    },
    .{
        "sliceAnsi",
        "[\"\\u001b[31mred\\u001b[39m \\u001b[1mbold\\u001b[22m \u{4f60}\u{597d} \u{1f469}" ++
            "\u{200d}\u{1f469}\u{200d}\u{1f467} \\u001b]8;;http://a\\u0007link\\u001b]8;;\\u000" ++
            "7 \u{e9} end\",30,{\"$undefined\":0},\"\u{2026}\"]",
        "",
    },
    .{
        "sliceAnsi",
        "[\"\\u001b[31mred\\u001b[39m \\u001b[1mbold\\u001b[22m \u{4f60}\u{597d} \u{1f469}" ++
            "\u{200d}\u{1f469}\u{200d}\u{1f467} \\u001b]8;;http://a\\u0007link\\u001b]8;;\\u000" ++
            "7 \u{e9} end\",1,2]",
        "\x1b[31me\x1b[39m",
    },
    .{
        "sliceAnsi",
        "[\"plain \u{4f60}\u{597d} text\",1,2]",
        "l",
    },
    .{
        "sliceAnsi",
        "[\"\\u001b[31mred\\u001b[39m \\u001b[1mbold\\u001b[22m \u{4f60}\u{597d} \u{1f469}" ++
            "\u{200d}\u{1f469}\u{200d}\u{1f467} \\u001b]8;;http://a\\u0007link\\u001b]8;;\\u000" ++
            "7 \u{e9} end\",1,2,\"\u{2026}\"]",
        "\u{2026}",
    },
    .{
        "sliceAnsi",
        "[\"\\u001b[31mred\\u001b[39m \\u001b[1mbold\\u001b[22m \u{4f60}\u{597d} \u{1f469}" ++
            "\u{200d}\u{1f469}\u{200d}\u{1f467} \\u001b]8;;http://a\\u0007link\\u001b]8;;\\u000" ++
            "7 \u{e9} end\",13,15]",
        " \u{1f469}\u{200d}\u{1f469}\u{200d}\u{1f467}",
    },
    .{
        "sliceAnsi",
        "[\"plain \u{4f60}\u{597d} text\",13,15]",
        "xt",
    },
    .{
        "sliceAnsi",
        "[\"\\u001b[31mred\\u001b[39m \\u001b[1mbold\\u001b[22m \u{4f60}\u{597d} \u{1f469}" ++
            "\u{200d}\u{1f469}\u{200d}\u{1f467} \\u001b]8;;http://a\\u0007link\\u001b]8;;\\u000" ++
            "7 \u{e9} end\",13,15,\"\u{2026}\"]",
        "\u{2026}\u{1f469}\u{200d}\u{1f469}\u{200d}\u{1f467}",
    },
    .{
        "sliceAnsi",
        "[\"\\u001b[31mred\\u001b[39m \\u001b[1mbold\\u001b[22m \u{4f60}\u{597d} \u{1f469}" ++
            "\u{200d}\u{1f469}\u{200d}\u{1f467} \\u001b]8;;http://a\\u0007link\\u001b]8;;\\u000" ++
            "7 \u{e9} end\",14,22]",
        "\u{1f469}\u{200d}\u{1f469}\u{200d}\u{1f467} \x1b]8;;http://a\x07link\x1b]8;;\x07 ",
    },
    .{
        "sliceAnsi",
        "[\"plain \u{4f60}\u{597d} text\",14,22]",
        "t",
    },
    .{
        "sliceAnsi",
        "[\"\\u001b[31mred\\u001b[39m \\u001b[1mbold\\u001b[22m \u{4f60}\u{597d} \u{1f469}" ++
            "\u{200d}\u{1f469}\u{200d}\u{1f467} \\u001b]8;;http://a\\u0007link\\u001b]8;;\\u000" ++
            "7 \u{e9} end\",14,22,\"\u{2026}\"]",
        "\u{2026} \x1b]8;;http://a\x07link\x1b]8;;\x07\u{2026}",
    },
    .{
        "sliceAnsi",
        "[\"\\u001b[31mred\\u001b[39m \\u001b[1mbold\\u001b[22m \u{4f60}\u{597d} \u{1f469}" ++
            "\u{200d}\u{1f469}\u{200d}\u{1f467} \\u001b]8;;http://a\\u0007link\\u001b]8;;\\u000" ++
            "7 \u{e9} end\",2,9,{\"ellipsis\":\"...\"}]",
        "\x1b[1m...o...\x1b[22m",
    },
    .{
        "sliceAnsi",
        "[\"\\u001b[38;5;200mx\\u001b[48;2;1;2;3myy\\u001b[0mzz\",1,4]",
        "\x1b[38;5;200m\x1b[48;2;1;2;3myy\x1b[0mz",
    },
    .{
        "sliceAnsi",
        "[\"a\\u001b[4:3mb\u{9b}31mc\\u001b[mxx\",1,3]",
        "\x1b[4:3mb\u{9b}31mc\x1b[m",
    },
    .{
        "wrapAnsi",
        "[\"\\u001b[31mred\\u001b[39m \\u001b[1mbold\\u001b[22m \u{4f60}\u{597d} \u{1f469}" ++
            "\u{200d}\u{1f469}\u{200d}\u{1f467} \\u001b]8;;http://a\\u0007link\\u001b]8;;\\u000" ++
            "7 \u{e9} end\",10]",
        "\x1b[31mred\x1b[39m \x1b[1mbold\x1b[22m\n\u{4f60}\u{597d} \u{1f469}\u{200d}" ++
            "\u{1f469}\u{200d}\u{1f467}\n\x1b]8;;http://a\x07link\x1b]8;;\x07 \u{e9} end",
    },
    .{
        "wrapAnsi",
        "[\"\\u001b[31mred\\u001b[39m \\u001b[1mbold\\u001b[22m \u{4f60}\u{597d} \u{1f469}" ++
            "\u{200d}\u{1f469}\u{200d}\u{1f467} \\u001b]8;;http://a\\u0007link\\u001b]8;;\\u000" ++
            "7 \u{e9} end\",4,{\"hard\":true}]",
        "\x1b[31mred\x1b[39m\n\x1b[1mbold\x1b[22m\n\u{4f60}\u{597d}\n\u{1f469}\u{200d}" ++
            "\u{1f469}\u{200d}\u{1f467}\n\x1b]8;;http://a\x07link\x1b]8;;\x07\n\u{e9}\nend",
    },
    .{
        "wrapAnsi",
        "[\"\\u001b[31mred\\u001b[39m \\u001b[1mbold\\u001b[22m \u{4f60}\u{597d} \u{1f469}" ++
            "\u{200d}\u{1f469}\u{200d}\u{1f467} \\u001b]8;;http://a\\u0007link\\u001b]8;;\\u000" ++
            "7 \u{e9} end\",6,{\"wordWrap\":false}]",
        "\x1b[31mred\x1b[39m \x1b[1mbo\x1b[22m\n\x1b[1mld\x1b[22m \u{4f60}\n\u{597d} " ++
            "\u{1f469}\u{200d}\u{1f469}\u{200d}\u{1f467}\n\x1b]8;;http://a\x07link\x1b]8;;\x07 " ++
            "\u{e9}\nend",
    },
    .{
        "wrapAnsi",
        "[\"  a b  c\",3,{\"trim\":false}]",
        "  a\n b \n c",
    },
    .{
        "stringWidth",
        "[\"\\u001b[31mred\\u001b[39m \\u001b[1mbold\\u001b[22m \u{4f60}\u{597d} \u{1f469}" ++
            "\u{200d}\u{1f469}\u{200d}\u{1f467} \\u001b]8;;http://a\\u0007link\\u001b]8;;\\u000" ++
            "7 \u{e9} end\"]",
        "27",
    },
    .{
        "stringWidth",
        "[\"\\u001b[31mred\\u001b[39m \\u001b[1mbold\\u001b[22m \u{4f60}\u{597d} \u{1f469}" ++
            "\u{200d}\u{1f469}\u{200d}\u{1f467} \\u001b]8;;http://a\\u0007link\\u001b]8;;\\u000" ++
            "7 \u{e9} end\",{\"countAnsiEscapeCodes\":true}]",
        "58",
    },
    .{
        "stringWidth",
        "[\"\u{b7}\",{\"ambiguousIsNarrow\":false}]",
        "2",
    },
    .{
        "stripANSI",
        "[\"\\u001b[31mred\\u001b[39m \\u001b[1mbold\\u001b[22m \u{4f60}\u{597d} \u{1f469}" ++
            "\u{200d}\u{1f469}\u{200d}\u{1f467} \\u001b]8;;http://a\\u0007link\\u001b]8;;\\u000" ++
            "7 \u{e9} end\"]",
        "red bold \u{4f60}\u{597d} \u{1f469}\u{200d}\u{1f469}\u{200d}\u{1f467} link \u{e9} " ++
            "end",
    },
    .{
        "escapeHTML",
        "[\"<a href='x'>&\\\"</a>\"]",
        "&lt;a href=&#x27;x&#x27;&gt;&amp;&quot;&lt;/a&gt;",
    },
    .{
        "escapeHTML",
        "[5]",
        "5",
    },
    .{
        "indexOfLine",
        "[{\"$bytes\":[97,10,98]},0]",
        "1",
    },
    .{
        "indexOfLine",
        "[\"ab\"]",
        "throws TypeError: buffer must be an ArrayBuffer or ArrayBufferView",
    },
    .{
        "which",
        "[\"jsn-none\"]",
        "null",
    },
    .{
        "which",
        "[\"sh\",{\"PATH\":\"\"}]",
        "null",
    },
    .{
        "which",
        "[\"./none\",{\"cwd\":\"/\"}]",
        "null",
    },
    .{
        "which",
        "[\"\"]",
        "null",
    },
    .{
        "which",
        "[]",
        "null",
    },
    .{
        "concatArrayBuffers",
        "[[{\"$bytes\":[1,2]},{\"$new\":[\"ArrayBuffer\",2]},{\"$new\":[\"Uint16Array\",[1]" ++
            "]}]]",
        "bytes 1,2,0,0,1,0",
    },
    .{
        "concatArrayBuffers",
        "[[{\"$bytes\":[1,2]},{\"$bytes\":[3]}],2,true]",
        "bytes 1,2",
    },
    .{
        "concatArrayBuffers",
        "[[{\"$bytes\":[1,2]},{\"$bytes\":[3]}],{\"$number\":\"Infinity\"},false]",
        "bytes 1,2,3",
    },
    .{
        "concatArrayBuffers",
        "[[1]]",
        "throws TypeError: Expected TypedArray",
    },
    .{
        "concatArrayBuffers",
        "[[]]",
        "bytes ",
    },
    .{
        "concatArrayBuffers",
        "[]",
        "throws TypeError: Expected at least one argument",
    },
    .{
        "concatArrayBuffers",
        "[[{\"$bytes\":[1]}],-1]",
        "throws RangeError: Maximum length must be >= 0",
    },
    .{
        "allocUnsafe",
        "[0]",
        "bytes ",
    },
    .{
        "allocUnsafe",
        "[-1]",
        "throws RangeError: The value of \"size\" is out of range. It must be >= 0 && <= 42" ++
            "94967295. Received -1",
    },
    .{
        "allocUnsafe",
        "[]",
        "throws TypeError: The \"size\" argument must be of type number. Received undefined",
    },
    .{
        "allocUnsafe",
        "[\"x\"]",
        "throws TypeError: The \"size\" argument must be of type number. Received type stri" ++
            "ng ('x')",
    },
    .{
        "fileURLToPath",
        "[\"http://a\"]",
        "throws TypeError: The URL must be of scheme file",
    },
    .{
        "fileURLToPath",
        "[1]",
        "throws TypeError: The \"url\" argument must be of type string. Received type numbe" ++
            "r (1)",
    },
    .{
        "fileURLToPath",
        "[]",
        "throws TypeError: The \"url\" argument must be of type string. Received undefined",
    },
    .{
        "peek",
        "[1]",
        "1",
    },
    .{
        "peek",
        "[{\"$call\":[\"Promise.resolve\",2]}]",
        "2",
    },
    .{
        "peek.status",
        "[{\"$call\":[\"Promise.resolve\",2]}]",
        "fulfilled",
    },
    .{
        "peek.status",
        "[{\"$new\":[\"Promise\",{\"$get\":\"Math.max\"}]}]",
        "pending",
    },
    .{
        "peek.status",
        "[3]",
        "fulfilled",
    },
    .{
        "sleep",
        "[1]",
        "undefined",
    },
    .{
        "sleep",
        "[{\"$new\":[\"Date\",0]}]",
        "undefined",
    },
    .{
        "sleep",
        "[\"x\"]",
        "throws TypeError: sleep expects a number (milliseconds)",
    },
    .{
        "sleep",
        "[]",
        "throws TypeError: sleep expects a number (milliseconds)",
    },
    .{
        "sleepSync",
        "[1]",
        "undefined",
    },
    .{
        "sleepSync",
        "[-1]",
        "throws TypeError: argument to sleepSync must not be negative, got -1",
    },
    .{
        "sleepSync",
        "[\"x\"]",
        "throws TypeError: milliseconds must be a number",
    },
    .{
        "sleepSync",
        "[]",
        "throws TypeError: milliseconds must be a number",
    },
    .{
        "randomUUIDv7.length",
        "[\"hex\"]",
        "36",
    },
    .{
        "randomUUIDv5",
        "[\"www.example.com\",\"dns\",\"hex\"]",
        "2ed6657d-e927-568b-95e1-2665a8aea6a2",
    },
    .{
        "randomUUIDv7.length",
        "[\"buffer\"]",
        "16",
    },
    .{
        "randomUUIDv5",
        "[\"www.example.com\",\"dns\",\"buffer\"]",
        "bytes 46,214,101,125,233,39,86,139,149,225,38,101,168,174,166,162",
    },
    .{
        "randomUUIDv7.length",
        "[\"base64\"]",
        "24",
    },
    .{
        "randomUUIDv5",
        "[\"www.example.com\",\"dns\",\"base64\"]",
        "LtZlfeknVouV4SZlqK6mog==",
    },
    .{
        "randomUUIDv7.length",
        "[\"base64url\"]",
        "22",
    },
    .{
        "randomUUIDv5",
        "[\"www.example.com\",\"dns\",\"base64url\"]",
        "LtZlfeknVouV4SZlqK6mog",
    },
    .{
        "randomUUIDv7.length",
        "[\"other\"]",
        "throws TypeError: Encoding must be one of base64, base64url, hex, or buffer",
    },
    .{
        "randomUUIDv5",
        "[\"www.example.com\",\"dns\",\"other\"]",
        "throws TypeError: Encoding must be one of base64, base64url, hex, or buffer",
    },
    .{
        "randomUUIDv5",
        "[\"a\",\"url\"]",
        "e1407479-3136-56c0-9908-bb02fb0339e2",
    },
    .{
        "randomUUIDv5",
        "[\"a\",\"6ba7b811-9dad-11d1-80b4-00c04fd430c8\"]",
        "e1407479-3136-56c0-9908-bb02fb0339e2",
    },
    .{
        "randomUUIDv5",
        "[\"a\",{\"$bytes\":[1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16]}]",
        "7b5f1156-aa03-5c5f-ae95-300a02e8af80",
    },
    .{
        "randomUUIDv5",
        "[\"a\",{\"$bytes\":[1]}]",
        "throws TypeError: Namespace must be exactly 16 bytes",
    },
    .{
        "randomUUIDv5",
        "[\"a\",\"nope\"]",
        "throws TypeError: Invalid UUID format for namespace",
    },
    .{
        "randomUUIDv5",
        "[\"a\"]",
        "throws TypeError: namespace must be a string, ArrayBuffer or ArrayBufferView",
    },
    .{
        "randomUUIDv5",
        "[]",
        "throws TypeError: name must be a string, ArrayBuffer or ArrayBufferView",
    },
    .{
        "randomUUIDv5",
        "[{\"$bytes\":[97]},\"oid\"]",
        "d720e32d-4765-5177-b65b-42dd7f6e6445",
    },
    .{
        "randomUUIDv7.slice",
        "[\"hex\",1700000000000]",
        "018bcfe5-6800",
    },
    .{
        "randomUUIDv7.slice",
        "[1700000000000]",
        "018bcfe5-6800",
    },
    .{
        "randomUUIDv7.slice",
        "[\"hex\",{\"$new\":[\"Date\",5]}]",
        "00000000-0005",
    },
    .{
        "randomUUIDv7.slice",
        "[\"hex\",-1]",
        "throws RangeError: The value of \"timestamp\" is out of range. It must be >= 0 and" ++
            " <= 281474976710655. Received -1",
    },
    .{
        "gunzipSync(gzipSync)",
        "[\"hello hello hello\"]",
        "bytes 104,101,108,108,111,32,104,101,108,108,111,32,104,101,108,108,111",
    },
    .{
        "gunzipSync(gzipSync)",
        "[\"hello hello hello\",{\"level\":1}]",
        "bytes 104,101,108,108,111,32,104,101,108,108,111,32,104,101,108,108,111",
    },
    .{
        "gunzipSync(gzipSync)",
        "[{\"$bytes\":[1,2,3]}]",
        "bytes 1,2,3",
    },
    .{
        "gunzipSync",
        "[\"garbage\"]",
        "throws Error: incorrect header check",
    },
    .{
        "gzipSync",
        "[]",
        "throws TypeError: data must be a string, ArrayBuffer or ArrayBufferView",
    },
    .{
        "gunzipSync",
        "[]",
        "throws TypeError: data must be a string, ArrayBuffer or ArrayBufferView",
    },
    .{
        "gzipSync",
        "[5]",
        "throws TypeError: data must be a string, ArrayBuffer or ArrayBufferView",
    },
    .{
        "gzipSync",
        "[\"hello hello hello\",{\"level\":99}]",
        "throws Error: Zlib error: Invalid argument",
    },
    .{
        "inflateSync(deflateSync)",
        "[\"hello hello hello\"]",
        "bytes 104,101,108,108,111,32,104,101,108,108,111,32,104,101,108,108,111",
    },
    .{
        "inflateSync(deflateSync)",
        "[\"hello hello hello\",{\"level\":1}]",
        "bytes 104,101,108,108,111,32,104,101,108,108,111,32,104,101,108,108,111",
    },
    .{
        "inflateSync(deflateSync)",
        "[{\"$bytes\":[1,2,3]}]",
        "bytes 1,2,3",
    },
    .{
        "inflateSync",
        "[\"garbage\"]",
        "throws Error: invalid block type",
    },
    .{
        "deflateSync",
        "[]",
        "throws TypeError: data must be a string, ArrayBuffer or ArrayBufferView",
    },
    .{
        "inflateSync",
        "[]",
        "throws TypeError: data must be a string, ArrayBuffer or ArrayBufferView",
    },
    .{
        "deflateSync",
        "[5]",
        "throws TypeError: data must be a string, ArrayBuffer or ArrayBufferView",
    },
    .{
        "deflateSync",
        "[\"hello hello hello\",{\"level\":99}]",
        "throws Error: Zlib error: Invalid argument",
    },
    .{
        "zstdDecompressSync(zstdCompressSync)",
        "[\"hello hello hello\"]",
        "bytes 104,101,108,108,111,32,104,101,108,108,111,32,104,101,108,108,111",
    },
    .{
        "zstdDecompressSync(zstdCompressSync)",
        "[\"hello hello hello\",{\"level\":1}]",
        "bytes 104,101,108,108,111,32,104,101,108,108,111,32,104,101,108,108,111",
    },
    .{
        "zstdDecompressSync(zstdCompressSync)",
        "[{\"$bytes\":[1,2,3]}]",
        "bytes 1,2,3",
    },
    .{
        "zstdDecompressSync",
        "[\"garbage\"]",
        "throws Error: Decompression failed: InvalidZstdData",
    },
    .{
        "zstdCompressSync",
        "[]",
        "throws TypeError: data must be a string, ArrayBuffer or ArrayBufferView",
    },
    .{
        "zstdDecompressSync",
        "[]",
        "throws TypeError: data must be a string, ArrayBuffer or ArrayBufferView",
    },
    .{
        "zstdCompressSync",
        "[5]",
        "throws TypeError: data must be a string, ArrayBuffer or ArrayBufferView",
    },
    .{
        "zstdCompressSync",
        "[\"hello hello hello\",{\"level\":99}]",
        "throws TypeError: Compression level must be between 1 and 22",
    },
    .{
        "zstdDecompress(zstdCompress)",
        "[\"hello hello hello\"]",
        "bytes 104,101,108,108,111,32,104,101,108,108,111,32,104,101,108,108,111",
    },
    .{
        "zstdDecompress(zstdCompress)",
        "[\"hello hello hello\",{\"level\":1}]",
        "bytes 104,101,108,108,111,32,104,101,108,108,111,32,104,101,108,108,111",
    },
    .{
        "zstdDecompress(zstdCompress)",
        "[{\"$bytes\":[1,2,3]}]",
        "bytes 1,2,3",
    },
    .{
        "zstdDecompress",
        "[\"garbage\"]",
        "throws Error: Decompression failed: InvalidZstdData",
    },
    .{
        "zstdCompress",
        "[]",
        "throws TypeError: data must be a string, ArrayBuffer or ArrayBufferView",
    },
    .{
        "zstdDecompress",
        "[]",
        "throws TypeError: data must be a string, ArrayBuffer or ArrayBufferView",
    },
    .{
        "zstdCompress",
        "[5]",
        "throws TypeError: data must be a string, ArrayBuffer or ArrayBufferView",
    },
    .{
        "zstdCompress",
        "[\"hello hello hello\",{\"level\":99}]",
        "throws TypeError: Compression level must be between 1 and 22",
    },
    .{
        "inflateSync(deflateSync)",
        "[\"hello hello hello\",{\"windowBits\":-15}]",
        "bytes 104,101,108,108,111,32,104,101,108,108,111,32,104,101,108,108,111",
    },
    .{
        "gzipSync",
        "[\"hello hello hello\",{\"library\":\"other\"}]",
        "throws TypeError: Expected library to be one of 'zlib' or 'libdeflate'",
    },
    .{
        "CSRF.verify(CSRF.generate)",
        "[\"s\"]",
        "true",
    },
    .{
        "CSRF.verify(CSRF.generate)",
        "[\"s\",{\"encoding\":\"hex\"}]",
        "true",
    },
    .{
        "CSRF.verify(CSRF.generate)",
        "[\"s\",{\"encoding\":\"base64\"}]",
        "true",
    },
    .{
        "CSRF.verify(CSRF.generate)",
        "[\"s\",{\"algorithm\":\"sha512\"}]",
        "true",
    },
    .{
        "CSRF.verify(CSRF.generate)",
        "[\"s\",{\"algorithm\":\"blake2b256\"}]",
        "true",
    },
    .{
        "CSRF.verify(CSRF.generate)",
        "[\"s\",{\"expiresIn\":1000}]",
        "true",
    },
    .{
        "CSRF.verify(CSRF.generate)",
        "[\"s\",{\"encoding\":\"nope\"}]",
        "throws TypeError: Invalid format: must be 'base64', 'base64url', or 'hex'",
    },
    .{
        "CSRF.verify(CSRF.generate)",
        "[\"s\",{\"algorithm\":\"nope\"}]",
        "throws TypeError: Algorithm not supported",
    },
    .{
        "CSRF.verify(CSRF.generate)",
        "[\"s\",{\"expiresIn\":-1}]",
        "throws RangeError: The value of \"CSRFGenerateOptions.expiresIn\" is out of range." ++
            " It must be >= 0 && <= 9007199254740991. Received -1",
    },
    .{
        "CSRF.verify(CSRF.generate)",
        "[\"s\",{\"sessionId\":\"a\"}]",
        "true",
    },
    .{
        "CSRF.verify",
        "[\"x\",{\"secret\":\"s\"}]",
        "false",
    },
    .{
        "CSRF.verify",
        "[\"\",{\"secret\":\"s\"}]",
        "throws TypeError: Token must be a non-empty string",
    },
    .{
        "CSRF.verify",
        "[]",
        "throws TypeError: token must be a string",
    },
    .{
        "CSRF.verify",
        "[\"x\",{\"secret\":\"\"}]",
        "throws TypeError: Secret must be a non-empty string",
    },
    .{
        "CSRF.generate",
        "[\"\"]",
        "throws TypeError: Secret must be a non-empty string",
    },
    .{
        "CSRF.generate",
        "[5]",
        "throws TypeError: secret must be a string",
    },
    .{
        "CSRF.verify",
        "[\"AAAA\",{\"secret\":\"s\",\"encoding\":\"hex\"}]",
        "false",
    },
    .{
        "CSRF.verify",
        "[\"x\",{\"secret\":\"s\",\"maxAge\":-1}]",
        "throws RangeError: The value of \"CSRFVerifyOptions.maxAge\" is out of range. It m" ++
            "ust be >= 0 && <= 9007199254740991. Received -1",
    },
    .{
        "readableStreamToArray",
        "[{\"$call\":[\"ReadableStream.from\",[\"x\",\"y\"]]}]",
        "[\"x\",\"y\"]",
    },
    .{
        "readableStreamToArray",
        "[1]",
        "throws TypeError: The \"stream\" argument must be of type ReadableStream. Received" ++
            " type number (1)",
    },
    .{
        "readableStreamToArrayBuffer",
        "[{\"$call\":[\"ReadableStream.from\",[\"\u{e9}\",{\"$bytes\":[1,2]}]]}]",
        "bytes 195,169,1,2",
    },
    .{
        "readableStreamToArrayBuffer",
        "[{\"$call\":[\"ReadableStream.from\",[{}]]}]",
        "throws TypeError: Expected an ArrayBuffer, ArrayBufferView, or string chunk",
    },
    .{
        "readableStreamToFormData",
        "[{\"$call\":[\"ReadableStream.from\",[\"a=1&\",\"b=2\"]]}]",
        "a,1,b,2",
    },
    .{
        "readableStreamToFormData",
        "[{\"$call\":[\"ReadableStream.from\",[\"--x\\r\\nContent-Disposition: form-data; n" ++
            "ame=\\\"k\\\"\\r\\n\\r\\nv\\r\\n--x--\\r\\n\"]]},\"x\"]",
        "k,v",
    },
    .{
        "readableStreamToArray",
        "[]",
        "throws TypeError: The \"stream\" argument must be of type ReadableStream. Received" ++
            " undefined",
    },
    .{
        "YAML.stringify",
        "[{\"a\":1,\"b\":[1,{\"c\":null}],\"d e\":\"x: y\",\"f\":\"\",\"g\":\"true\",\"h\":" ++
            "\"12\",\"i\":\"multi\\nline\",\"j\":[],\"k\":{},\"l\":1.5}]",
        "{a: 1,b: [1,{c: null}],d e: \"x: y\",f: \"\",g: \"true\",h: \"12\",i: \"multi\\nli" ++
            "ne\",j: [],k: {},l: 1.5}",
    },
    .{
        "YAML.stringify",
        "[{\"a\":1,\"b\":[1,{\"c\":null}],\"d e\":\"x: y\",\"f\":\"\",\"g\":\"true\",\"h\":" ++
            "\"12\",\"i\":\"multi\\nline\",\"j\":[],\"k\":{},\"l\":1.5},null,2]",
        "a: 1\nb:\n  - 1\n  - c: null\nd e: \"x: y\"\nf: \"\"\ng: \"true\"\nh: \"12\"\ni: " ++
            "\"multi\\nline\"\nj: []\nk: {}\nl: 1.5",
    },
    .{
        "YAML.stringify",
        "[{\"a\":1,\"b\":[1,{\"c\":null}],\"d e\":\"x: y\",\"f\":\"\",\"g\":\"true\",\"h\":" ++
            "\"12\",\"i\":\"multi\\nline\",\"j\":[],\"k\":{},\"l\":1.5},null,\"  \"]",
        "a: 1\nb:\n  - 1\n  - c: null\nd e: \"x: y\"\nf: \"\"\ng: \"true\"\nh: \"12\"\ni: " ++
            "\"multi\\nline\"\nj: []\nk: {}\nl: 1.5",
    },
    .{
        "JSON5.stringify",
        "[{\"a\":1,\"b\":[1,{\"c\":null}],\"d e\":\"x: y\",\"f\":\"\",\"g\":\"true\",\"h\":" ++
            "\"12\",\"i\":\"multi\\nline\",\"j\":[],\"k\":{},\"l\":1.5},null,2]",
        "{\n  a: 1,\n  b: [\n    1,\n    {\n      c: null,\n    },\n  ],\n  'd e': 'x: y'," ++
            "\n  f: '',\n  g: 'true',\n  h: '12',\n  i: 'multi\\nline',\n  j: [],\n  k: {},\n  " ++
            "l: 1.5,\n}",
    },
    .{
        "JSON5.stringify",
        "[{\"a\":1,\"b\":[1,{\"c\":null}],\"d e\":\"x: y\",\"f\":\"\",\"g\":\"true\",\"h\":" ++
            "\"12\",\"i\":\"multi\\nline\",\"j\":[],\"k\":{},\"l\":1.5}]",
        "{a:1,b:[1,{c:null}],'d e':'x: y',f:'',g:'true',h:'12',i:'multi\\nline',j:[],k:{},l" ++
            ":1.5}",
    },
    .{
        "YAML.stringify",
        "[[1,\"- a\",\"#x\",\" lead\",\"'q'\",\"null\",\"~\"]]",
        "[1,\"- a\",\"#x\",\" lead\",\"'q'\",\"null\",\"~\"]",
    },
    .{
        "YAML.stringify",
        "[[1,\"- a\",\"#x\",\" lead\",\"'q'\",\"null\",\"~\"],null,2]",
        "- 1\n- \"- a\"\n- \"#x\"\n- \" lead\"\n- \"'q'\"\n- \"null\"\n- \"~\"",
    },
    .{
        "YAML.stringify",
        "[[1,\"- a\",\"#x\",\" lead\",\"'q'\",\"null\",\"~\"],null,\"  \"]",
        "- 1\n- \"- a\"\n- \"#x\"\n- \" lead\"\n- \"'q'\"\n- \"null\"\n- \"~\"",
    },
    .{
        "JSON5.stringify",
        "[[1,\"- a\",\"#x\",\" lead\",\"'q'\",\"null\",\"~\"],null,2]",
        "[\n  1,\n  '- a',\n  '#x',\n  ' lead',\n  '\\'q\\'',\n  'null',\n  '~',\n]",
    },
    .{
        "JSON5.stringify",
        "[[1,\"- a\",\"#x\",\" lead\",\"'q'\",\"null\",\"~\"]]",
        "[1,'- a','#x',' lead','\\'q\\'','null','~']",
    },
    .{
        "YAML.stringify",
        "[\"text\"]",
        "text",
    },
    .{
        "YAML.stringify",
        "[\"text\",null,2]",
        "text",
    },
    .{
        "YAML.stringify",
        "[\"text\",null,\"  \"]",
        "text",
    },
    .{
        "JSON5.stringify",
        "[\"text\",null,2]",
        "'text'",
    },
    .{
        "JSON5.stringify",
        "[\"text\"]",
        "'text'",
    },
    .{
        "YAML.stringify",
        "[[[1],[2,[3]]]]",
        "[[1],[2,[3]]]",
    },
    .{
        "YAML.stringify",
        "[[[1],[2,[3]]],null,2]",
        "- - 1\n- - 2\n  - - 3",
    },
    .{
        "YAML.stringify",
        "[[[1],[2,[3]]],null,\"  \"]",
        "- - 1\n- - 2\n  - - 3",
    },
    .{
        "JSON5.stringify",
        "[[[1],[2,[3]]],null,2]",
        "[\n  [\n    1,\n  ],\n  [\n    2,\n    [\n      3,\n    ],\n  ],\n]",
    },
    .{
        "JSON5.stringify",
        "[[[1],[2,[3]]]]",
        "[[1],[2,[3]]]",
    },
    .{
        "YAML.stringify",
        "[null]",
        "null",
    },
    .{
        "YAML.stringify",
        "[null,null,2]",
        "null",
    },
    .{
        "YAML.stringify",
        "[null,null,\"  \"]",
        "null",
    },
    .{
        "JSON5.stringify",
        "[null,null,2]",
        "null",
    },
    .{
        "JSON5.stringify",
        "[null]",
        "null",
    },
    .{
        "YAML.stringify",
        "[{\"$new\":[\"Date\",0]}]",
        "{}",
    },
    .{
        "YAML.stringify",
        "[{\"$new\":[\"Date\",0]},null,2]",
        "{}",
    },
    .{
        "YAML.stringify",
        "[{\"$new\":[\"Date\",0]},null,\"  \"]",
        "{}",
    },
    .{
        "JSON5.stringify",
        "[{\"$new\":[\"Date\",0]},null,2]",
        "{}",
    },
    .{
        "JSON5.stringify",
        "[{\"$new\":[\"Date\",0]}]",
        "{}",
    },
    .{
        "YAML.stringify",
        "[[{\"$new\":[\"Date\",0]},{\"$undefined\":0},{\"$number\":\"NaN\"},{\"$number\":\"" ++
            "-Infinity\"}]]",
        "[{},.nan,-.inf]",
    },
    .{
        "YAML.stringify",
        "[[{\"$new\":[\"Date\",0]},{\"$undefined\":0},{\"$number\":\"NaN\"},{\"$number\":\"" ++
            "-Infinity\"}],null,2]",
        "- {}\n- .nan\n- -.inf",
    },
    .{
        "YAML.stringify",
        "[[{\"$new\":[\"Date\",0]},{\"$undefined\":0},{\"$number\":\"NaN\"},{\"$number\":\"" ++
            "-Infinity\"}],null,\"  \"]",
        "- {}\n- .nan\n- -.inf",
    },
    .{
        "JSON5.stringify",
        "[[{\"$new\":[\"Date\",0]},{\"$undefined\":0},{\"$number\":\"NaN\"},{\"$number\":\"" ++
            "-Infinity\"}],null,2]",
        "[\n  {},\n  null,\n  NaN,\n  -Infinity,\n]",
    },
    .{
        "JSON5.stringify",
        "[[{\"$new\":[\"Date\",0]},{\"$undefined\":0},{\"$number\":\"NaN\"},{\"$number\":\"" ++
            "-Infinity\"}]]",
        "[{},null,NaN,-Infinity]",
    },
    .{
        "YAML.parse",
        "[\"a: 1\\nb: [x, 2.5, true, null, ~]\\nc: &q {z: 0x1F}\\nd: *q\\ne: |\\n  l1\\n  l" ++
            "2\\nf: >-\\n  a\\n  b\"]",
        "{\"a\":1,\"b\":[\"x\",2.5,true,null,null],\"c\":{\"z\":31},\"d\":{\"z\":31},\"e\":" ++
            "\"l1\\nl2\\n\",\"f\":\"a b\"}",
    },
    .{
        "YAML.parse",
        "[\"- 1\\n- - 2\\n  - 3\\n- {a: b}\"]",
        "[1,[2,3],{\"a\":\"b\"}]",
    },
    .{
        "YAML.parse",
        "[\"--- a\\n--- b\\n\"]",
        "[\"a\",\"b\"]",
    },
    .{
        "YAML.parse",
        "[\"<<: {a: 1}\\nb: 2\"]",
        "{\"a\":1,\"b\":2}",
    },
    .{
        "YAML.parse",
        "[\"a: !!str 1\\nb: !!int '2'\\nc: !!float 3\"]",
        "{\"a\":\"1\",\"b\":\"2\",\"c\":3}",
    },
    .{
        "YAML.parse",
        "[\"x: .inf\\ny: -.inf\\nz: .nan\\no: 0o17\\nd: 2020-01-01\"]",
        "{\"x\":null,\"y\":null,\"z\":null,\"o\":15,\"d\":\"2020-01-01\"}",
    },
    .{
        "YAML.parse",
        "[\"*none\"]",
        "throws SyntaxError: YAML Parse error: Unresolved alias",
    },
    .{
        "YAML.parse",
        "[\"? [a]\\n: b\"]",
        "{\"a\":\"b\"}",
    },
    .{
        "XML.parse",
        "[\"<a x=\\\"1\\\"><b>t</b><b>u</b><c/><!-- n --><![CDATA[<z>]]></a>\"]",
        "{\"a\":{\"@x\":\"1\",\"b\":[\"t\",\"u\"],\"c\":\"\",\"#text\":\"<z>\"}}",
    },
    .{
        "XML.parse",
        "[\"<a>&lt;&amp;&#65;</a>\"]",
        "{\"a\":\"<&A\"}",
    },
    .{
        "XML.parse",
        "[\"<a:b xmlns:a='u'>x</a:b>\"]",
        "{\"a:b\":{\"@xmlns:a\":\"u\",\"#text\":\"x\"}}",
    },
    .{
        "XML.parse",
        "[\"<?xml version='1.0'?><r> <s> 1 </s> </r>\"]",
        "{\"r\":{\"s\":\" 1 \"}}",
    },
    .{
        "TOML.parse",
        "[\"a = 1\\n[b]\\nc = [1, 2.5]\\nd = 'x'\\n[[e]]\\nf = true\\n[[e]]\\nf = 0x1F\"]",
        "{\"a\":1,\"b\":{\"c\":[1,2.5],\"d\":\"x\"},\"e\":[{\"f\":true},{\"f\":31}]}",
    },
    .{
        "TOML.parse",
        "[\"a = 1979-05-27T07:32:00Z\\nb = 07:32:00\\nc = 1979-05-27\\nd = 1979-05-27T07:32" ++
            ":00\"]",
        "{\"a\":\"1979-05-27T07:32:00Z\",\"b\":\"07:32:00\",\"c\":\"1979-05-27\",\"d\":\"19" ++
            "79-05-27T07:32:00\"}",
    },
    .{
        "TOML.parse",
        "[\"a = inf\\nb = nan\\nc = \\\"\\\\u00e9\\\"\\nd = {x = 1}\"]",
        "{\"a\":null,\"b\":null,\"c\":\"\u{e9}\",\"d\":{\"x\":1}}",
    },
    .{
        "TOML.parse",
        "[\"a.b.c = 1\"]",
        "{\"a\":{\"b\":{\"c\":1}}}",
    },
    .{
        "JSONL.parse",
        "[\"{\\\"a\\\":1}\\n{\\\"b\\\":2}\\n\"]",
        "[{\"a\":1},{\"b\":2}]",
    },
    .{
        "JSONL.parseChunk",
        "[\"{\\\"a\\\":1}\\n{\\\"b\\\":2}\\n\"]",
        "{\"values\":[{\"a\":1},{\"b\":2}],\"read\":15,\"done\":true,\"error\":null}",
    },
    .{
        "JSONL.parse",
        "[\"{\\\"a\\\":1}\\nx\\n\"]",
        "[{\"a\":1}]",
    },
    .{
        "JSONL.parseChunk",
        "[\"{\\\"a\\\":1}\\nx\\n\"]",
        "{\"values\":[{\"a\":1}],\"read\":7,\"done\":false,\"error\":{}}",
    },
    .{
        "JSONL.parse",
        "[\"1 2\"]",
        "[1]",
    },
    .{
        "JSONL.parseChunk",
        "[\"1 2\"]",
        "{\"values\":[1],\"read\":1,\"done\":false,\"error\":{}}",
    },
    .{
        "JSONL.parse",
        "[\"\"]",
        "[]",
    },
    .{
        "JSONL.parseChunk",
        "[\"\"]",
        "{\"values\":[],\"read\":0,\"done\":true,\"error\":null}",
    },
    .{
        "JSONL.parse",
        "[{\"$bytes\":[49,10,50]}]",
        "[1,2]",
    },
    .{
        "JSONL.parseChunk",
        "[{\"$bytes\":[49,10,50]}]",
        "{\"values\":[1,2],\"read\":3,\"done\":true,\"error\":null}",
    },
    .{
        "JSONC.parse",
        "[\"{/*c*/\\\"a\\\":1,}//x\"]",
        "{\"a\":1}",
    },
    .{
        "JSONC.parse",
        "[\"[1,2,]\"]",
        "[1,2]",
    },
    .{
        "JSONC.parse",
        "[\"{a:1}\"]",
        "throws SyntaxError: JSONC Parse error: Expected string but found \"a\"",
    },
    .{
        "JSONC.parse",
        "[\"\\\"\\\\u00e9\\\\n\\\"\"]",
        "\u{e9}\n",
    },
    .{
        "JSONC.parse",
        "[\"[1e5,-2,0.5,true,false,null]\"]",
        "[100000,-2,0.5,true,false,null]",
    },
    .{
        "JSONC.parse",
        "[\"\"]",
        "throws SyntaxError: JSONC Parse error: Unexpected end of input",
    },
    .{
        "semver.satisfies",
        "[\"1.2.3\",\"^1.0.0\"]",
        "true",
    },
    .{
        "semver.satisfies",
        "[\"1.2.3\",\">=2 || <1.3\"]",
        "true",
    },
    .{
        "semver.satisfies",
        "[\"1.2.3-beta.1\",\"~1.2.3-alpha\"]",
        "true",
    },
    .{
        "semver.satisfies",
        "[\"2.0.0\",\"1.x - 3\"]",
        "true",
    },
    .{
        "semver.satisfies",
        "[\"a\",\"*\"]",
        "false",
    },
    .{
        "semver.satisfies",
        "[\"1.2.3\",\"1.2\"]",
        "true",
    },
    .{
        "semver.order",
        "[\"1.0.0\",\"1.0.1\"]",
        "-1",
    },
    .{
        "semver.order",
        "[\"1.0.0-a.1\",\"1.0.0-a.b\"]",
        "-1",
    },
    .{
        "semver.order",
        "[\"x\",\"1.0.0\"]",
        "1",
    },
    .{
        "markdown.html",
        "[\"# Title *x*\\n\\ntext **bold** ~~gone~~ `code` [link](http://a \\\"t\\\") ![i](" ++
            "http://img)\\n\\n- a\\n  - b\\n- [x] c\\n- [ ] d\\n\\n1. one\\n2. two\\n\\n> quote" ++
            "\\n> > deep\\n\\n```js\\nconst a = `x${1}` // c\\nfunction f(b) { return \\\"s\\\"" ++
            " + 1.5 }\\n/* m */ class A extends B {}\\n```\\n\\n```py\\ndef f(a): # c\\n  retur" ++
            "n 'x'\\n```\\n\\n| a | b |\\n|:--|--:|\\n| 1 | long cell |\\n\\n---\\n\\nhard  \\n" ++
            "break &amp; <b>h</b> http://auto.link\\n\\nSetext\\n===\\n\\n### h3\\n\\n```json\\" ++
            "n{\\\"a\\\": [1, true, null]}\\n```\\n\\n```sh\\necho \\\"$A\\\" # c\\n```\\n\"]",
        "<h1>Title <em>x</em></h1>\n<p>text <strong>bold</strong> <del>gone</del> <code>cod" ++
            "e</code> <a href=\"http://a\" title=\"t\">link</a> <img src=\"http://img\" alt=\"i" ++
            "\" /></p>\n<ul>\n<li>a\n<ul>\n<li>b</li>\n</ul>\n</li>\n<li class=\"task-list-item" ++
            "\"><input type=\"checkbox\" class=\"task-list-item-checkbox\" disabled checked>c</" ++
            "li>\n<li class=\"task-list-item\"><input type=\"checkbox\" class=\"task-list-item-" ++
            "checkbox\" disabled>d</li>\n</ul>\n<ol>\n<li>one</li>\n<li>two</li>\n</ol>\n<block" ++
            "quote>\n<p>quote</p>\n<blockquote>\n<p>deep</p>\n</blockquote>\n</blockquote>\n<pr" ++
            "e><code class=\"language-js\">const a = `x${1}` // c\nfunction f(b) { return &quot" ++
            ";s&quot; + 1.5 }\n/* m */ class A extends B {}\n</code></pre>\n<pre><code class=\"" ++
            "language-py\">def f(a): # c\n  return 'x'\n</code></pre>\n<table>\n<thead>\n<tr><t" ++
            "h align=\"left\">a</th><th align=\"right\">b</th></tr>\n</thead>\n<tbody>\n<tr><td" ++
            " align=\"left\">1</td><td align=\"right\">long cell</td></tr>\n</tbody>\n</table>" ++
            "\n<hr />\n<p>hard<br />\nbreak &amp; <b>h</b> http://auto.link</p>\n<h1>Setext</h1" ++
            ">\n<h3>h3</h3>\n<pre><code class=\"language-json\">{&quot;a&quot;: [1, true, null]" ++
            "}\n</code></pre>\n<pre><code class=\"language-sh\">echo &quot;$A&quot; # c\n</code" ++
            "></pre>\n",
    },
    .{
        "markdown.html",
        "[\"# Title *x*\\n\\ntext **bold** ~~gone~~ `code` [link](http://a \\\"t\\\") ![i](" ++
            "http://img)\\n\\n- a\\n  - b\\n- [x] c\\n- [ ] d\\n\\n1. one\\n2. two\\n\\n> quote" ++
            "\\n> > deep\\n\\n```js\\nconst a = `x${1}` // c\\nfunction f(b) { return \\\"s\\\"" ++
            " + 1.5 }\\n/* m */ class A extends B {}\\n```\\n\\n```py\\ndef f(a): # c\\n  retur" ++
            "n 'x'\\n```\\n\\n| a | b |\\n|:--|--:|\\n| 1 | long cell |\\n\\n---\\n\\nhard  \\n" ++
            "break &amp; <b>h</b> http://auto.link\\n\\nSetext\\n===\\n\\n### h3\\n\\n```json\\" ++
            "n{\\\"a\\\": [1, true, null]}\\n```\\n\\n```sh\\necho \\\"$A\\\" # c\\n```\\n\",{" ++
            "\"tables\":false,\"strikethrough\":false,\"tasklists\":false}]",
        "<h1>Title <em>x</em></h1>\n<p>text <strong>bold</strong> ~~gone~~ <code>code</code" ++
            "> <a href=\"http://a\" title=\"t\">link</a> <img src=\"http://img\" alt=\"i\" /></" ++
            "p>\n<ul>\n<li>a\n<ul>\n<li>b</li>\n</ul>\n</li>\n<li>[x] c</li>\n<li>[ ] d</li>\n<" ++
            "/ul>\n<ol>\n<li>one</li>\n<li>two</li>\n</ol>\n<blockquote>\n<p>quote</p>\n<blockq" ++
            "uote>\n<p>deep</p>\n</blockquote>\n</blockquote>\n<pre><code class=\"language-js\"" ++
            ">const a = `x${1}` // c\nfunction f(b) { return &quot;s&quot; + 1.5 }\n/* m */ cla" ++
            "ss A extends B {}\n</code></pre>\n<pre><code class=\"language-py\">def f(a): # c\n" ++
            "  return 'x'\n</code></pre>\n<p>| a | b |\n|:--|--:|\n| 1 | long cell |</p>\n<hr /" ++
            ">\n<p>hard<br />\nbreak &amp; <b>h</b> http://auto.link</p>\n<h1>Setext</h1>\n<h3>" ++
            "h3</h3>\n<pre><code class=\"language-json\">{&quot;a&quot;: [1, true, null]}\n</co" ++
            "de></pre>\n<pre><code class=\"language-sh\">echo &quot;$A&quot; # c\n</code></pre>" ++
            "\n",
    },
    .{
        "markdown.html",
        "[\"# Title *x*\\n\\ntext **bold** ~~gone~~ `code` [link](http://a \\\"t\\\") ![i](" ++
            "http://img)\\n\\n- a\\n  - b\\n- [x] c\\n- [ ] d\\n\\n1. one\\n2. two\\n\\n> quote" ++
            "\\n> > deep\\n\\n```js\\nconst a = `x${1}` // c\\nfunction f(b) { return \\\"s\\\"" ++
            " + 1.5 }\\n/* m */ class A extends B {}\\n```\\n\\n```py\\ndef f(a): # c\\n  retur" ++
            "n 'x'\\n```\\n\\n| a | b |\\n|:--|--:|\\n| 1 | long cell |\\n\\n---\\n\\nhard  \\n" ++
            "break &amp; <b>h</b> http://auto.link\\n\\nSetext\\n===\\n\\n### h3\\n\\n```json\\" ++
            "n{\\\"a\\\": [1, true, null]}\\n```\\n\\n```sh\\necho \\\"$A\\\" # c\\n```\\n\",{" ++
            "\"headings\":{\"ids\":true}}]",
        "<h1 id=\"title-x\">Title <em>x</em></h1>\n<p>text <strong>bold</strong> <del>gone<" ++
            "/del> <code>code</code> <a href=\"http://a\" title=\"t\">link</a> <img src=\"http:" ++
            "//img\" alt=\"i\" /></p>\n<ul>\n<li>a\n<ul>\n<li>b</li>\n</ul>\n</li>\n<li class=" ++
            "\"task-list-item\"><input type=\"checkbox\" class=\"task-list-item-checkbox\" disa" ++
            "bled checked>c</li>\n<li class=\"task-list-item\"><input type=\"checkbox\" class=" ++
            "\"task-list-item-checkbox\" disabled>d</li>\n</ul>\n<ol>\n<li>one</li>\n<li>two</l" ++
            "i>\n</ol>\n<blockquote>\n<p>quote</p>\n<blockquote>\n<p>deep</p>\n</blockquote>\n<" ++
            "/blockquote>\n<pre><code class=\"language-js\">const a = `x${1}` // c\nfunction f(" ++
            "b) { return &quot;s&quot; + 1.5 }\n/* m */ class A extends B {}\n</code></pre>\n<p" ++
            "re><code class=\"language-py\">def f(a): # c\n  return 'x'\n</code></pre>\n<table>" ++
            "\n<thead>\n<tr><th align=\"left\">a</th><th align=\"right\">b</th></tr>\n</thead>" ++
            "\n<tbody>\n<tr><td align=\"left\">1</td><td align=\"right\">long cell</td></tr>\n<" ++
            "/tbody>\n</table>\n<hr />\n<p>hard<br />\nbreak &amp; <b>h</b> http://auto.link</p" ++
            ">\n<h1 id=\"setext\">Setext</h1>\n<h3 id=\"h3\">h3</h3>\n<pre><code class=\"langua" ++
            "ge-json\">{&quot;a&quot;: [1, true, null]}\n</code></pre>\n<pre><code class=\"lang" ++
            "uage-sh\">echo &quot;$A&quot; # c\n</code></pre>\n",
    },
    .{
        "markdown.html",
        "[\"# Title *x*\\n\\ntext **bold** ~~gone~~ `code` [link](http://a \\\"t\\\") ![i](" ++
            "http://img)\\n\\n- a\\n  - b\\n- [x] c\\n- [ ] d\\n\\n1. one\\n2. two\\n\\n> quote" ++
            "\\n> > deep\\n\\n```js\\nconst a = `x${1}` // c\\nfunction f(b) { return \\\"s\\\"" ++
            " + 1.5 }\\n/* m */ class A extends B {}\\n```\\n\\n```py\\ndef f(a): # c\\n  retur" ++
            "n 'x'\\n```\\n\\n| a | b |\\n|:--|--:|\\n| 1 | long cell |\\n\\n---\\n\\nhard  \\n" ++
            "break &amp; <b>h</b> http://auto.link\\n\\nSetext\\n===\\n\\n### h3\\n\\n```json\\" ++
            "n{\\\"a\\\": [1, true, null]}\\n```\\n\\n```sh\\necho \\\"$A\\\" # c\\n```\\n\",{" ++
            "\"autolinks\":true,\"tagFilter\":true,\"hardSoftBreaks\":true}]",
        "<h1>Title <em>x</em></h1>\n<p>text <strong>bold</strong> <del>gone</del> <code>cod" ++
            "e</code> <a href=\"http://a\" title=\"t\">link</a> <img src=\"http://img\" alt=\"i" ++
            "\" /></p>\n<ul>\n<li>a\n<ul>\n<li>b</li>\n</ul>\n</li>\n<li class=\"task-list-item" ++
            "\"><input type=\"checkbox\" class=\"task-list-item-checkbox\" disabled checked>c</" ++
            "li>\n<li class=\"task-list-item\"><input type=\"checkbox\" class=\"task-list-item-" ++
            "checkbox\" disabled>d</li>\n</ul>\n<ol>\n<li>one</li>\n<li>two</li>\n</ol>\n<block" ++
            "quote>\n<p>quote</p>\n<blockquote>\n<p>deep</p>\n</blockquote>\n</blockquote>\n<pr" ++
            "e><code class=\"language-js\">const a = `x${1}` // c\nfunction f(b) { return &quot" ++
            ";s&quot; + 1.5 }\n/* m */ class A extends B {}\n</code></pre>\n<pre><code class=\"" ++
            "language-py\">def f(a): # c\n  return 'x'\n</code></pre>\n<table>\n<thead>\n<tr><t" ++
            "h align=\"left\">a</th><th align=\"right\">b</th></tr>\n</thead>\n<tbody>\n<tr><td" ++
            " align=\"left\">1</td><td align=\"right\">long cell</td></tr>\n</tbody>\n</table>" ++
            "\n<hr />\n<p>hard<br />\nbreak &amp; <b>h</b> <a href=\"http://auto.link\">http://" ++
            "auto.link</a></p>\n<h1>Setext</h1>\n<h3>h3</h3>\n<pre><code class=\"language-json" ++
            "\">{&quot;a&quot;: [1, true, null]}\n</code></pre>\n<pre><code class=\"language-sh" ++
            "\">echo &quot;$A&quot; # c\n</code></pre>\n",
    },
    .{
        "markdown.ansi",
        "[\"# Title *x*\\n\\ntext **bold** ~~gone~~ `code` [link](http://a \\\"t\\\") ![i](" ++
            "http://img)\\n\\n- a\\n  - b\\n- [x] c\\n- [ ] d\\n\\n1. one\\n2. two\\n\\n> quote" ++
            "\\n> > deep\\n\\n```js\\nconst a = `x${1}` // c\\nfunction f(b) { return \\\"s\\\"" ++
            " + 1.5 }\\n/* m */ class A extends B {}\\n```\\n\\n```py\\ndef f(a): # c\\n  retur" ++
            "n 'x'\\n```\\n\\n| a | b |\\n|:--|--:|\\n| 1 | long cell |\\n\\n---\\n\\nhard  \\n" ++
            "break &amp; <b>h</b> http://auto.link\\n\\nSetext\\n===\\n\\n### h3\\n\\n```json\\" ++
            "n{\\\"a\\\": [1, true, null]}\\n```\\n\\n```sh\\necho \\\"$A\\\" # c\\n```\\n\",{" ++
            "\"$undefined\":0}]",
        "\x1b[1m\x1b[35mTitle \x1b[3mx\x1b[23m\x1b[1m\x1b[35m\x1b[0m\n\x1b[2m\u{2550}" ++
            "\u{2550}\u{2550}\u{2550}\u{2550}\u{2550}\u{2550}\x1b[0m\n\ntext \x1b[1mbold\x1b[22" ++
            "m \x1b[9mgone\x1b[29m \x1b[48;5;236m\x1b[38;5;215mcode\x1b[39m\x1b[49m \x1b[34m" ++
            "\x1b[4mlink\x1b[24m\x1b[39m\x1b[2m (http://a\x1b[2m)\x1b[39m\x1b[22m \x1b[35m" ++
            "\u{1f4f7} i\x1b[0m\x1b[0m\n  \x1b[36m\u{2022} \x1b[0ma\n      \x1b[36m\u{2022} " ++
            "\x1b[0mb\n  \x1b[32m\u{2612} \x1b[0mc\n  \x1b[2m\u{2610} \x1b[0md\n   \x1b[36m1. " ++
            "\x1b[0mone\n   \x1b[36m2. \x1b[0mtwo\n\n\x1b[38;5;242m\u{2502} \x1b[39mquote\x1b[0" ++
            "m\n\x1b[38;5;242m\u{2502}\x1b[39m\n\x1b[38;5;242m\u{2502} \u{2502} \x1b[39mdeep" ++
            "\x1b[0m\n\n\x1b[2m\u{250c}\u{2500} \x1b[0m\x1b[2m\x1b[3mjs\x1b[0m\n\x1b[2m\u{2502}" ++
            " \x1b[0m\x1b[0m\x1b[35mconst\x1b[0m a = \x1b[0m\x1b[32m`x\x1b[0m${\x1b[0m\x1b[33m1" ++
            "\x1b[0m}\x1b[0m\x1b[32m`\x1b[0m \x1b[0m\x1b[2m// c\x1b[0m\n\x1b[2m\u{2502} \x1b[0m" ++
            "\x1b[0m\x1b[35mfunction\x1b[0m f(b) { \x1b[0m\x1b[35mreturn\x1b[0m \x1b[0m\x1b[32m" ++
            "\"s\"\x1b[0m + \x1b[0m\x1b[33m1.5\x1b[0m }\n\x1b[2m\u{2502} \x1b[0m\x1b[0m\x1b[2m/" ++
            "* m */\x1b[0m \x1b[0m\x1b[35mclass\x1b[0m A \x1b[0m\x1b[35mextends\x1b[0m B {}\n" ++
            "\x1b[2m\u{2514}\u{2500}\x1b[0m\n\n\x1b[2m\u{250c}\u{2500} \x1b[0m\x1b[2m\x1b[3mpy" ++
            "\x1b[0m\n\x1b[2m\u{2502} \x1b[0mdef f(a): # c\n\x1b[2m\u{2502} \x1b[0m  return 'x'" ++
            "\n\x1b[2m\u{2514}\u{2500}\x1b[0m\n\n\x1b[2m\u{250c}\u{2500}\u{2500}\u{2500}" ++
            "\u{2500}\u{2500}\u{252c}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}" ++
            "\u{2500}\u{2500}\u{2500}\u{2500}\u{2510}\x1b[0m\n\x1b[2m\u{2502}\x1b[0m \x1b[1ma" ++
            "\x1b[0m   \x1b[2m\u{2502}\x1b[0m \x1b[1m        b\x1b[0m \x1b[2m\u{2502}\x1b[0m\n" ++
            "\x1b[2m\u{251c}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{253c}\u{2500}\u{2500}" ++
            "\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2524}" ++
            "\x1b[0m\n\x1b[2m\u{2502}\x1b[0m 1   \x1b[2m\u{2502}\x1b[0m long cell \x1b[2m" ++
            "\u{2502}\x1b[0m\n\x1b[2m\u{2514}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2534}" ++
            "\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}" ++
            "\u{2500}\u{2518}\x1b[0m\n\n\x1b[2m\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}" ++
            "\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}" ++
            "\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}" ++
            "\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}" ++
            "\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}" ++
            "\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}" ++
            "\u{2500}\u{2500}\u{2500}\u{2500}\x1b[0m\n\nhard\nbreak & \x1b[2m<b>\x1b[22mh\x1b[2" ++
            "m</b>\x1b[22m \x1b[34m\x1b[4mhttp://auto.link\x1b[24m\x1b[39m\x1b[2m (http://auto." ++
            "link\x1b[2m)\x1b[39m\x1b[22m\x1b[0m\n\n\x1b[1m\x1b[35mSetext\x1b[0m\n\x1b[2m" ++
            "\u{2550}\u{2550}\u{2550}\u{2550}\u{2550}\u{2550}\x1b[0m\n\n\x1b[1m\x1b[33mh3\x1b[0" ++
            "m\n\n\x1b[2m\u{250c}\u{2500} \x1b[0m\x1b[2m\x1b[3mjson\x1b[0m\n\x1b[2m\u{2502} " ++
            "\x1b[0m{\"a\": [1, true, null]}\n\x1b[2m\u{2514}\u{2500}\x1b[0m\n\n\x1b[2m\u{250c}" ++
            "\u{2500} \x1b[0m\x1b[2m\x1b[3msh\x1b[0m\n\x1b[2m\u{2502} \x1b[0mecho \"$A\" # c\n" ++
            "\x1b[2m\u{2514}\u{2500}\x1b[0m\n",
    },
    .{
        "markdown.ansi",
        "[\"# Title *x*\\n\\ntext **bold** ~~gone~~ `code` [link](http://a \\\"t\\\") ![i](" ++
            "http://img)\\n\\n- a\\n  - b\\n- [x] c\\n- [ ] d\\n\\n1. one\\n2. two\\n\\n> quote" ++
            "\\n> > deep\\n\\n```js\\nconst a = `x${1}` // c\\nfunction f(b) { return \\\"s\\\"" ++
            " + 1.5 }\\n/* m */ class A extends B {}\\n```\\n\\n```py\\ndef f(a): # c\\n  retur" ++
            "n 'x'\\n```\\n\\n| a | b |\\n|:--|--:|\\n| 1 | long cell |\\n\\n---\\n\\nhard  \\n" ++
            "break &amp; <b>h</b> http://auto.link\\n\\nSetext\\n===\\n\\n### h3\\n\\n```json\\" ++
            "n{\\\"a\\\": [1, true, null]}\\n```\\n\\n```sh\\necho \\\"$A\\\" # c\\n```\\n\",{" ++
            "\"columns\":40}]",
        "\x1b[1m\x1b[35mTitle \x1b[3mx\x1b[23m\x1b[1m\x1b[35m\x1b[0m\n\x1b[2m\u{2550}" ++
            "\u{2550}\u{2550}\u{2550}\u{2550}\u{2550}\u{2550}\x1b[0m\n\ntext \x1b[1mbold\x1b[22" ++
            "m \x1b[9mgone\x1b[29m \x1b[48;5;236m\x1b[38;5;215mcode\x1b[39m\x1b[49m \x1b[34m" ++
            "\x1b[4mlink\x1b[24m\x1b[39m\x1b[2m (http://a\x1b[2m)\x1b[39m\x1b[22m \x1b[35m" ++
            "\u{1f4f7} i\x1b[0m\x1b[0m\n  \x1b[36m\u{2022} \x1b[0ma\n      \x1b[36m\u{2022} " ++
            "\x1b[0mb\n  \x1b[32m\u{2612} \x1b[0mc\n  \x1b[2m\u{2610} \x1b[0md\n   \x1b[36m1. " ++
            "\x1b[0mone\n   \x1b[36m2. \x1b[0mtwo\n\n\x1b[38;5;242m\u{2502} \x1b[39mquote\x1b[0" ++
            "m\n\x1b[38;5;242m\u{2502}\x1b[39m\n\x1b[38;5;242m\u{2502} \u{2502} \x1b[39mdeep" ++
            "\x1b[0m\n\n\x1b[2m\u{250c}\u{2500} \x1b[0m\x1b[2m\x1b[3mjs\x1b[0m\n\x1b[2m\u{2502}" ++
            " \x1b[0m\x1b[0m\x1b[35mconst\x1b[0m a = \x1b[0m\x1b[32m`x\x1b[0m${\x1b[0m\x1b[33m1" ++
            "\x1b[0m}\x1b[0m\x1b[32m`\x1b[0m \x1b[0m\x1b[2m// c\x1b[0m\n\x1b[2m\u{2502} \x1b[0m" ++
            "\x1b[0m\x1b[35mfunction\x1b[0m f(b) { \x1b[0m\x1b[35mreturn\x1b[0m \x1b[0m\x1b[32m" ++
            "\"s\"\x1b[0m + \x1b[0m\x1b[33m1.5\x1b[0m }\n\x1b[2m\u{2502} \x1b[0m\x1b[0m\x1b[2m/" ++
            "* m */\x1b[0m \x1b[0m\x1b[35mclass\x1b[0m A \x1b[0m\x1b[35mextends\x1b[0m B {}\n" ++
            "\x1b[2m\u{2514}\u{2500}\x1b[0m\n\n\x1b[2m\u{250c}\u{2500} \x1b[0m\x1b[2m\x1b[3mpy" ++
            "\x1b[0m\n\x1b[2m\u{2502} \x1b[0mdef f(a): # c\n\x1b[2m\u{2502} \x1b[0m  return 'x'" ++
            "\n\x1b[2m\u{2514}\u{2500}\x1b[0m\n\n\x1b[2m\u{250c}\u{2500}\u{2500}\u{2500}" ++
            "\u{2500}\u{2500}\u{252c}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}" ++
            "\u{2500}\u{2500}\u{2500}\u{2500}\u{2510}\x1b[0m\n\x1b[2m\u{2502}\x1b[0m \x1b[1ma" ++
            "\x1b[0m   \x1b[2m\u{2502}\x1b[0m \x1b[1m        b\x1b[0m \x1b[2m\u{2502}\x1b[0m\n" ++
            "\x1b[2m\u{251c}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{253c}\u{2500}\u{2500}" ++
            "\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2524}" ++
            "\x1b[0m\n\x1b[2m\u{2502}\x1b[0m 1   \x1b[2m\u{2502}\x1b[0m long cell \x1b[2m" ++
            "\u{2502}\x1b[0m\n\x1b[2m\u{2514}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2534}" ++
            "\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}" ++
            "\u{2500}\u{2518}\x1b[0m\n\n\x1b[2m\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}" ++
            "\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}" ++
            "\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}" ++
            "\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}" ++
            "\u{2500}\u{2500}\u{2500}\u{2500}\x1b[0m\n\nhard\nbreak & \x1b[2m<b>\x1b[22mh\x1b[2" ++
            "m</b>\x1b[22m\n\x1b[34m\x1b[4mhttp://auto.link\x1b[24m\x1b[39m\x1b[2m (http://auto" ++
            ".link\x1b[2m)\x1b[39m\x1b[22m\x1b[0m\n\n\x1b[1m\x1b[35mSetext\x1b[0m\n\x1b[2m" ++
            "\u{2550}\u{2550}\u{2550}\u{2550}\u{2550}\u{2550}\x1b[0m\n\n\x1b[1m\x1b[33mh3\x1b[0" ++
            "m\n\n\x1b[2m\u{250c}\u{2500} \x1b[0m\x1b[2m\x1b[3mjson\x1b[0m\n\x1b[2m\u{2502} " ++
            "\x1b[0m{\"a\": [1, true, null]}\n\x1b[2m\u{2514}\u{2500}\x1b[0m\n\n\x1b[2m\u{250c}" ++
            "\u{2500} \x1b[0m\x1b[2m\x1b[3msh\x1b[0m\n\x1b[2m\u{2502} \x1b[0mecho \"$A\" # c\n" ++
            "\x1b[2m\u{2514}\u{2500}\x1b[0m\n",
    },
    .{
        "markdown.ansi",
        "[\"# Title *x*\\n\\ntext **bold** ~~gone~~ `code` [link](http://a \\\"t\\\") ![i](" ++
            "http://img)\\n\\n- a\\n  - b\\n- [x] c\\n- [ ] d\\n\\n1. one\\n2. two\\n\\n> quote" ++
            "\\n> > deep\\n\\n```js\\nconst a = `x${1}` // c\\nfunction f(b) { return \\\"s\\\"" ++
            " + 1.5 }\\n/* m */ class A extends B {}\\n```\\n\\n```py\\ndef f(a): # c\\n  retur" ++
            "n 'x'\\n```\\n\\n| a | b |\\n|:--|--:|\\n| 1 | long cell |\\n\\n---\\n\\nhard  \\n" ++
            "break &amp; <b>h</b> http://auto.link\\n\\nSetext\\n===\\n\\n### h3\\n\\n```json\\" ++
            "n{\\\"a\\\": [1, true, null]}\\n```\\n\\n```sh\\necho \\\"$A\\\" # c\\n```\\n\",{" ++
            "\"colors\":false}]",
        "Title x\n=======\n\ntext bold gone code link (http://a) [img] i\n  * a\n      * b" ++
            "\n  [x] c\n  [ ] d\n   1. one\n   2. two\n\n| quote\n|\n| | deep\n\n+- js\n| const" ++
            " a = `x${1}` // c\n| function f(b) { return \"s\" + 1.5 }\n| /* m */ class A exten" ++
            "ds B {}\n+-\n\n+- py\n| def f(a): # c\n|   return 'x'\n+-\n\n+-----+-----------+\n" ++
            "| a   |         b |\n+-----+-----------+\n| 1   | long cell |\n+-----+-----------+" ++
            "\n\n------------------------------------------------------------\n\nhard\nbreak & " ++
            "<b>h</b> http://auto.link (http://auto.link)\n\nSetext\n======\n\nh3\n\n+- json\n|" ++
            " {\"a\": [1, true, null]}\n+-\n\n+- sh\n| echo \"$A\" # c\n+-\n",
    },
    .{
        "markdown.ansi",
        "[\"# Title *x*\\n\\ntext **bold** ~~gone~~ `code` [link](http://a \\\"t\\\") ![i](" ++
            "http://img)\\n\\n- a\\n  - b\\n- [x] c\\n- [ ] d\\n\\n1. one\\n2. two\\n\\n> quote" ++
            "\\n> > deep\\n\\n```js\\nconst a = `x${1}` // c\\nfunction f(b) { return \\\"s\\\"" ++
            " + 1.5 }\\n/* m */ class A extends B {}\\n```\\n\\n```py\\ndef f(a): # c\\n  retur" ++
            "n 'x'\\n```\\n\\n| a | b |\\n|:--|--:|\\n| 1 | long cell |\\n\\n---\\n\\nhard  \\n" ++
            "break &amp; <b>h</b> http://auto.link\\n\\nSetext\\n===\\n\\n### h3\\n\\n```json\\" ++
            "n{\\\"a\\\": [1, true, null]}\\n```\\n\\n```sh\\necho \\\"$A\\\" # c\\n```\\n\",{" ++
            "\"hyperlinks\":true,\"columns\":30}]",
        "\x1b[1m\x1b[35mTitle \x1b[3mx\x1b[23m\x1b[1m\x1b[35m\x1b[0m\n\x1b[2m\u{2550}" ++
            "\u{2550}\u{2550}\u{2550}\u{2550}\u{2550}\u{2550}\x1b[0m\n\ntext \x1b[1mbold\x1b[22" ++
            "m \x1b[9mgone\x1b[29m \x1b[48;5;236m\x1b[38;5;215mcode\x1b[39m\x1b[49m \x1b]8;;htt" ++
            "p://a\x1b\\\x1b[34m\x1b[4mlink\x1b[24m\x1b[39m\x1b]8;;\x1b\\ \x1b]8;;http://img" ++
            "\x1b\\\x1b[35m\u{1f4f7} i\x1b[0m\x1b]8;;\x1b\\\x1b[0m\n  \x1b[36m\u{2022} \x1b[0ma" ++
            "\n      \x1b[36m\u{2022} \x1b[0mb\n  \x1b[32m\u{2612} \x1b[0mc\n  \x1b[2m\u{2610} " ++
            "\x1b[0md\n   \x1b[36m1. \x1b[0mone\n   \x1b[36m2. \x1b[0mtwo\n\n\x1b[38;5;242m" ++
            "\u{2502} \x1b[39mquote\x1b[0m\n\x1b[38;5;242m\u{2502}\x1b[39m\n\x1b[38;5;242m" ++
            "\u{2502} \u{2502} \x1b[39mdeep\x1b[0m\n\n\x1b[2m\u{250c}\u{2500} \x1b[0m\x1b[2m" ++
            "\x1b[3mjs\x1b[0m\n\x1b[2m\u{2502} \x1b[0m\x1b[0m\x1b[35mconst\x1b[0m a = \x1b[0m" ++
            "\x1b[32m`x\x1b[0m${\x1b[0m\x1b[33m1\x1b[0m}\x1b[0m\x1b[32m`\x1b[0m \x1b[0m\x1b[2m/" ++
            "/ c\x1b[0m\n\x1b[2m\u{2502} \x1b[0m\x1b[0m\x1b[35mfunction\x1b[0m f(b) { \x1b[0m" ++
            "\x1b[35mreturn\x1b[0m \x1b[0m\x1b[32m\"s\"\x1b[0m + \x1b[0m\x1b[33m1.5\x1b[0m }\n" ++
            "\x1b[2m\u{2502} \x1b[0m\x1b[0m\x1b[2m/* m */\x1b[0m \x1b[0m\x1b[35mclass\x1b[0m A " ++
            "\x1b[0m\x1b[35mextends\x1b[0m B {}\n\x1b[2m\u{2514}\u{2500}\x1b[0m\n\n\x1b[2m" ++
            "\u{250c}\u{2500} \x1b[0m\x1b[2m\x1b[3mpy\x1b[0m\n\x1b[2m\u{2502} \x1b[0mdef f(a): " ++
            "# c\n\x1b[2m\u{2502} \x1b[0m  return 'x'\n\x1b[2m\u{2514}\u{2500}\x1b[0m\n\n\x1b[2" ++
            "m\u{250c}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{252c}\u{2500}\u{2500}\u{2500}" ++
            "\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2510}\x1b[0m\n" ++
            "\x1b[2m\u{2502}\x1b[0m \x1b[1ma\x1b[0m   \x1b[2m\u{2502}\x1b[0m \x1b[1m        b" ++
            "\x1b[0m \x1b[2m\u{2502}\x1b[0m\n\x1b[2m\u{251c}\u{2500}\u{2500}\u{2500}\u{2500}" ++
            "\u{2500}\u{253c}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}" ++
            "\u{2500}\u{2500}\u{2500}\u{2524}\x1b[0m\n\x1b[2m\u{2502}\x1b[0m 1   \x1b[2m" ++
            "\u{2502}\x1b[0m long cell \x1b[2m\u{2502}\x1b[0m\n\x1b[2m\u{2514}\u{2500}\u{2500}" ++
            "\u{2500}\u{2500}\u{2500}\u{2534}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}" ++
            "\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2518}\x1b[0m\n\n\x1b[2m\u{2500}\u{2500}" ++
            "\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}" ++
            "\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}" ++
            "\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\x1b[0m\n\nhard\nb" ++
            "reak & \x1b[2m<b>\x1b[22mh\x1b[2m</b>\x1b[22m\n\x1b]8;;http://auto.link\x1b\\\x1b[" ++
            "34m\x1b[4mhttp://auto.link\x1b[24m\x1b[39m\x1b]8;;\x1b\\\x1b[0m\n\n\x1b[1m\x1b[35m" ++
            "Setext\x1b[0m\n\x1b[2m\u{2550}\u{2550}\u{2550}\u{2550}\u{2550}\u{2550}\x1b[0m\n\n" ++
            "\x1b[1m\x1b[33mh3\x1b[0m\n\n\x1b[2m\u{250c}\u{2500} \x1b[0m\x1b[2m\x1b[3mjson\x1b[" ++
            "0m\n\x1b[2m\u{2502} \x1b[0m{\"a\": [1, true, null]}\n\x1b[2m\u{2514}\u{2500}\x1b[0" ++
            "m\n\n\x1b[2m\u{250c}\u{2500} \x1b[0m\x1b[2m\x1b[3msh\x1b[0m\n\x1b[2m\u{2502} \x1b[" ++
            "0mecho \"$A\" # c\n\x1b[2m\u{2514}\u{2500}\x1b[0m\n",
    },
    .{
        "markdown.ansi",
        "[\"# Title *x*\\n\\ntext **bold** ~~gone~~ `code` [link](http://a \\\"t\\\") ![i](" ++
            "http://img)\\n\\n- a\\n  - b\\n- [x] c\\n- [ ] d\\n\\n1. one\\n2. two\\n\\n> quote" ++
            "\\n> > deep\\n\\n```js\\nconst a = `x${1}` // c\\nfunction f(b) { return \\\"s\\\"" ++
            " + 1.5 }\\n/* m */ class A extends B {}\\n```\\n\\n```py\\ndef f(a): # c\\n  retur" ++
            "n 'x'\\n```\\n\\n| a | b |\\n|:--|--:|\\n| 1 | long cell |\\n\\n---\\n\\nhard  \\n" ++
            "break &amp; <b>h</b> http://auto.link\\n\\nSetext\\n===\\n\\n### h3\\n\\n```json\\" ++
            "n{\\\"a\\\": [1, true, null]}\\n```\\n\\n```sh\\necho \\\"$A\\\" # c\\n```\\n\",{" ++
            "\"light\":true}]",
        "\x1b[1m\x1b[35mTitle \x1b[3mx\x1b[23m\x1b[1m\x1b[35m\x1b[0m\n\x1b[2m\u{2550}" ++
            "\u{2550}\u{2550}\u{2550}\u{2550}\u{2550}\u{2550}\x1b[0m\n\ntext \x1b[1mbold\x1b[22" ++
            "m \x1b[9mgone\x1b[29m \x1b[48;5;254m\x1b[38;5;124mcode\x1b[39m\x1b[49m \x1b[34m" ++
            "\x1b[4mlink\x1b[24m\x1b[39m\x1b[2m (http://a\x1b[2m)\x1b[39m\x1b[22m \x1b[35m" ++
            "\u{1f4f7} i\x1b[0m\x1b[0m\n  \x1b[36m\u{2022} \x1b[0ma\n      \x1b[36m\u{2022} " ++
            "\x1b[0mb\n  \x1b[32m\u{2612} \x1b[0mc\n  \x1b[2m\u{2610} \x1b[0md\n   \x1b[36m1. " ++
            "\x1b[0mone\n   \x1b[36m2. \x1b[0mtwo\n\n\x1b[38;5;242m\u{2502} \x1b[39mquote\x1b[0" ++
            "m\n\x1b[38;5;242m\u{2502}\x1b[39m\n\x1b[38;5;242m\u{2502} \u{2502} \x1b[39mdeep" ++
            "\x1b[0m\n\n\x1b[2m\u{250c}\u{2500} \x1b[0m\x1b[2m\x1b[3mjs\x1b[0m\n\x1b[2m\u{2502}" ++
            " \x1b[0m\x1b[0m\x1b[35mconst\x1b[0m a = \x1b[0m\x1b[32m`x\x1b[0m${\x1b[0m\x1b[33m1" ++
            "\x1b[0m}\x1b[0m\x1b[32m`\x1b[0m \x1b[0m\x1b[2m// c\x1b[0m\n\x1b[2m\u{2502} \x1b[0m" ++
            "\x1b[0m\x1b[35mfunction\x1b[0m f(b) { \x1b[0m\x1b[35mreturn\x1b[0m \x1b[0m\x1b[32m" ++
            "\"s\"\x1b[0m + \x1b[0m\x1b[33m1.5\x1b[0m }\n\x1b[2m\u{2502} \x1b[0m\x1b[0m\x1b[2m/" ++
            "* m */\x1b[0m \x1b[0m\x1b[35mclass\x1b[0m A \x1b[0m\x1b[35mextends\x1b[0m B {}\n" ++
            "\x1b[2m\u{2514}\u{2500}\x1b[0m\n\n\x1b[2m\u{250c}\u{2500} \x1b[0m\x1b[2m\x1b[3mpy" ++
            "\x1b[0m\n\x1b[2m\u{2502} \x1b[0mdef f(a): # c\n\x1b[2m\u{2502} \x1b[0m  return 'x'" ++
            "\n\x1b[2m\u{2514}\u{2500}\x1b[0m\n\n\x1b[2m\u{250c}\u{2500}\u{2500}\u{2500}" ++
            "\u{2500}\u{2500}\u{252c}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}" ++
            "\u{2500}\u{2500}\u{2500}\u{2500}\u{2510}\x1b[0m\n\x1b[2m\u{2502}\x1b[0m \x1b[1ma" ++
            "\x1b[0m   \x1b[2m\u{2502}\x1b[0m \x1b[1m        b\x1b[0m \x1b[2m\u{2502}\x1b[0m\n" ++
            "\x1b[2m\u{251c}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{253c}\u{2500}\u{2500}" ++
            "\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2524}" ++
            "\x1b[0m\n\x1b[2m\u{2502}\x1b[0m 1   \x1b[2m\u{2502}\x1b[0m long cell \x1b[2m" ++
            "\u{2502}\x1b[0m\n\x1b[2m\u{2514}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2534}" ++
            "\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}" ++
            "\u{2500}\u{2518}\x1b[0m\n\n\x1b[2m\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}" ++
            "\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}" ++
            "\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}" ++
            "\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}" ++
            "\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}" ++
            "\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}" ++
            "\u{2500}\u{2500}\u{2500}\u{2500}\x1b[0m\n\nhard\nbreak & \x1b[2m<b>\x1b[22mh\x1b[2" ++
            "m</b>\x1b[22m \x1b[34m\x1b[4mhttp://auto.link\x1b[24m\x1b[39m\x1b[2m (http://auto." ++
            "link\x1b[2m)\x1b[39m\x1b[22m\x1b[0m\n\n\x1b[1m\x1b[35mSetext\x1b[0m\n\x1b[2m" ++
            "\u{2550}\u{2550}\u{2550}\u{2550}\u{2550}\u{2550}\x1b[0m\n\n\x1b[1m\x1b[33mh3\x1b[0" ++
            "m\n\n\x1b[2m\u{250c}\u{2500} \x1b[0m\x1b[2m\x1b[3mjson\x1b[0m\n\x1b[2m\u{2502} " ++
            "\x1b[0m{\"a\": [1, true, null]}\n\x1b[2m\u{2514}\u{2500}\x1b[0m\n\n\x1b[2m\u{250c}" ++
            "\u{2500} \x1b[0m\x1b[2m\x1b[3msh\x1b[0m\n\x1b[2m\u{2502} \x1b[0mecho \"$A\" # c\n" ++
            "\x1b[2m\u{2514}\u{2500}\x1b[0m\n",
    },
    .{
        "markdown.ansi",
        "[\"# Title *x*\\n\\ntext **bold** ~~gone~~ `code` [link](http://a \\\"t\\\") ![i](" ++
            "http://img)\\n\\n- a\\n  - b\\n- [x] c\\n- [ ] d\\n\\n1. one\\n2. two\\n\\n> quote" ++
            "\\n> > deep\\n\\n```js\\nconst a = `x${1}` // c\\nfunction f(b) { return \\\"s\\\"" ++
            " + 1.5 }\\n/* m */ class A extends B {}\\n```\\n\\n```py\\ndef f(a): # c\\n  retur" ++
            "n 'x'\\n```\\n\\n| a | b |\\n|:--|--:|\\n| 1 | long cell |\\n\\n---\\n\\nhard  \\n" ++
            "break &amp; <b>h</b> http://auto.link\\n\\nSetext\\n===\\n\\n### h3\\n\\n```json\\" ++
            "n{\\\"a\\\": [1, true, null]}\\n```\\n\\n```sh\\necho \\\"$A\\\" # c\\n```\\n\",{" ++
            "\"kittyGraphics\":true}]",
        "\x1b[1m\x1b[35mTitle \x1b[3mx\x1b[23m\x1b[1m\x1b[35m\x1b[0m\n\x1b[2m\u{2550}" ++
            "\u{2550}\u{2550}\u{2550}\u{2550}\u{2550}\u{2550}\x1b[0m\n\ntext \x1b[1mbold\x1b[22" ++
            "m \x1b[9mgone\x1b[29m \x1b[48;5;236m\x1b[38;5;215mcode\x1b[39m\x1b[49m \x1b[34m" ++
            "\x1b[4mlink\x1b[24m\x1b[39m\x1b[2m (http://a\x1b[2m)\x1b[39m\x1b[22m \x1b[35m" ++
            "\u{1f4f7} i\x1b[0m\x1b[0m\n  \x1b[36m\u{2022} \x1b[0ma\n      \x1b[36m\u{2022} " ++
            "\x1b[0mb\n  \x1b[32m\u{2612} \x1b[0mc\n  \x1b[2m\u{2610} \x1b[0md\n   \x1b[36m1. " ++
            "\x1b[0mone\n   \x1b[36m2. \x1b[0mtwo\n\n\x1b[38;5;242m\u{2502} \x1b[39mquote\x1b[0" ++
            "m\n\x1b[38;5;242m\u{2502}\x1b[39m\n\x1b[38;5;242m\u{2502} \u{2502} \x1b[39mdeep" ++
            "\x1b[0m\n\n\x1b[2m\u{250c}\u{2500} \x1b[0m\x1b[2m\x1b[3mjs\x1b[0m\n\x1b[2m\u{2502}" ++
            " \x1b[0m\x1b[0m\x1b[35mconst\x1b[0m a = \x1b[0m\x1b[32m`x\x1b[0m${\x1b[0m\x1b[33m1" ++
            "\x1b[0m}\x1b[0m\x1b[32m`\x1b[0m \x1b[0m\x1b[2m// c\x1b[0m\n\x1b[2m\u{2502} \x1b[0m" ++
            "\x1b[0m\x1b[35mfunction\x1b[0m f(b) { \x1b[0m\x1b[35mreturn\x1b[0m \x1b[0m\x1b[32m" ++
            "\"s\"\x1b[0m + \x1b[0m\x1b[33m1.5\x1b[0m }\n\x1b[2m\u{2502} \x1b[0m\x1b[0m\x1b[2m/" ++
            "* m */\x1b[0m \x1b[0m\x1b[35mclass\x1b[0m A \x1b[0m\x1b[35mextends\x1b[0m B {}\n" ++
            "\x1b[2m\u{2514}\u{2500}\x1b[0m\n\n\x1b[2m\u{250c}\u{2500} \x1b[0m\x1b[2m\x1b[3mpy" ++
            "\x1b[0m\n\x1b[2m\u{2502} \x1b[0mdef f(a): # c\n\x1b[2m\u{2502} \x1b[0m  return 'x'" ++
            "\n\x1b[2m\u{2514}\u{2500}\x1b[0m\n\n\x1b[2m\u{250c}\u{2500}\u{2500}\u{2500}" ++
            "\u{2500}\u{2500}\u{252c}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}" ++
            "\u{2500}\u{2500}\u{2500}\u{2500}\u{2510}\x1b[0m\n\x1b[2m\u{2502}\x1b[0m \x1b[1ma" ++
            "\x1b[0m   \x1b[2m\u{2502}\x1b[0m \x1b[1m        b\x1b[0m \x1b[2m\u{2502}\x1b[0m\n" ++
            "\x1b[2m\u{251c}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{253c}\u{2500}\u{2500}" ++
            "\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2524}" ++
            "\x1b[0m\n\x1b[2m\u{2502}\x1b[0m 1   \x1b[2m\u{2502}\x1b[0m long cell \x1b[2m" ++
            "\u{2502}\x1b[0m\n\x1b[2m\u{2514}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2534}" ++
            "\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}" ++
            "\u{2500}\u{2518}\x1b[0m\n\n\x1b[2m\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}" ++
            "\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}" ++
            "\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}" ++
            "\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}" ++
            "\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}" ++
            "\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}" ++
            "\u{2500}\u{2500}\u{2500}\u{2500}\x1b[0m\n\nhard\nbreak & \x1b[2m<b>\x1b[22mh\x1b[2" ++
            "m</b>\x1b[22m \x1b[34m\x1b[4mhttp://auto.link\x1b[24m\x1b[39m\x1b[2m (http://auto." ++
            "link\x1b[2m)\x1b[39m\x1b[22m\x1b[0m\n\n\x1b[1m\x1b[35mSetext\x1b[0m\n\x1b[2m" ++
            "\u{2550}\u{2550}\u{2550}\u{2550}\u{2550}\u{2550}\x1b[0m\n\n\x1b[1m\x1b[33mh3\x1b[0" ++
            "m\n\n\x1b[2m\u{250c}\u{2500} \x1b[0m\x1b[2m\x1b[3mjson\x1b[0m\n\x1b[2m\u{2502} " ++
            "\x1b[0m{\"a\": [1, true, null]}\n\x1b[2m\u{2514}\u{2500}\x1b[0m\n\n\x1b[2m\u{250c}" ++
            "\u{2500} \x1b[0m\x1b[2m\x1b[3msh\x1b[0m\n\x1b[2m\u{2502} \x1b[0mecho \"$A\" # c\n" ++
            "\x1b[2m\u{2514}\u{2500}\x1b[0m\n",
    },
    .{
        "markdown.html",
        "[]",
        "throws TypeError: Expected a string or buffer to render",
    },
    .{
        "markdown.ansi",
        "[]",
        "throws TypeError: Expected a string or buffer to render",
    },
    .{
        "inspect",
        "[{\"$new\":[\"Proxy\",{\"a\":1},{}]},{\"colors\":true}]",
        "{\n  \x1b[0ma\x1b[2m:\x1b[0m \x1b[0m\x1b[33m1\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n}",
    },
    .{
        "inspect",
        "[[{\"$new\":[\"Proxy\",{\"a\":1},{}]}],{\"depth\":0}]",
        "[\n  [Object ...]\n]",
    },
    .{
        "inspect",
        "[{\"$new\":[\"Uint16Array\",[1,2]]},{\"colors\":true}]",
        "Uint16Array(2) [ \x1b[0m\x1b[33m1\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m2" ++
            "\x1b[0m ]",
    },
    .{
        "inspect",
        "[[{\"$new\":[\"Uint16Array\",[1,2]]}],{\"depth\":0}]",
        "[\n  Uint16Array(2) [ 1, 2 ]\n]",
    },
    .{
        "inspect",
        "[{\"$new\":[\"Float64Array\",[1.5,{\"$number\":\"-0\"},{\"$number\":\"NaN\"}]]},{" ++
            "\"colors\":true}]",
        "Float64Array(3) [ \x1b[0m\x1b[33m1.5\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m0" ++
            "\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33mNaN\x1b[0m ]",
    },
    .{
        "inspect",
        "[[{\"$new\":[\"Float64Array\",[1.5,{\"$number\":\"-0\"},{\"$number\":\"NaN\"}]]}]," ++
            "{\"depth\":0}]",
        "[\n  Float64Array(3) [ 1.5, 0, NaN ]\n]",
    },
    .{
        "inspect",
        "[{\"$new\":[\"BigUint64Array\",[{\"$call\":[\"BigInt\",\"3\"]}]]},{\"colors\":true" ++
            "}]",
        "BigUint64Array(1) [ \x1b[0m\x1b[33m3n\x1b[0m ]",
    },
    .{
        "inspect",
        "[[{\"$new\":[\"BigUint64Array\",[{\"$call\":[\"BigInt\",\"3\"]}]]}],{\"depth\":0}]",
        "[\n  BigUint64Array(1) [ 3n ]\n]",
    },
    .{
        "inspect",
        "[\"caf\u{e9}\\u0001\u{2028}'\\\"`\",{\"colors\":true}]",
        "\x1b[0m\x1b[32m\"caf\u{e9}\\u0001\u{2028}'\\\"`\"\x1b[0m",
    },
    .{
        "inspect",
        "[[\"caf\u{e9}\\u0001\u{2028}'\\\"`\"],{\"depth\":0}]",
        "[ \"caf\u{e9}\\u0001\u{2028}'\\\"`\" ]",
    },
    .{
        "inspect",
        "[[\"\u{4f60}\\n\u{2028}\\\\\"],{\"colors\":true}]",
        "[ \x1b[0m\x1b[32m\"\u{4f60}\\n\u{2028}\\\\\"\x1b[0m\x1b[0m ]",
    },
    .{
        "inspect",
        "[[[\"\u{4f60}\\n\u{2028}\\\\\"]],{\"depth\":0}]",
        "[\n  [Array ...]\n]",
    },
    .{
        "inspect",
        "[{\"\u{4f60}\":1,\"a-b\":\"\\t\"},{\"colors\":true}]",
        "{\n  \x1b[0m\x1b[32m\"\u{4f60}\"\x1b[0m\x1b[2m:\x1b[0m \x1b[0m\x1b[33m1\x1b[0m\x1b" ++
            "[0m\x1b[2m,\x1b[0m\n  \x1b[0m\x1b[32m\"a-b\"\x1b[0m\x1b[2m:\x1b[0m \x1b[0m\x1b[32m" ++
            "\x1b[0m\x1b[32m\"\\t\"\x1b[0m\x1b[0m\x1b[0m\x1b[2m,\x1b[0m\n}",
    },
    .{
        "inspect",
        "[[{\"\u{4f60}\":1,\"a-b\":\"\\t\"}],{\"depth\":0}]",
        "[\n  [Object ...]\n]",
    },
    .{
        "inspect",
        "[{\"$new\":[\"String\",\"x\"]},{\"colors\":true}]",
        "\x1b[0m\x1b[32m\"x\"\x1b[0m",
    },
    .{
        "inspect",
        "[[{\"$new\":[\"String\",\"x\"]}],{\"depth\":0}]",
        "[ \"x\" ]",
    },
    .{
        "inspect",
        "[{\"$new\":[\"Number\",2]},{\"colors\":true}]",
        "\x1b[0m\x1b[33m[Number: 2]\x1b[0m",
    },
    .{
        "inspect",
        "[[{\"$new\":[\"Number\",2]}],{\"depth\":0}]",
        "[ [Number: 2] ]",
    },
    .{
        "inspect",
        "[[{\"$call\":[\"Object\",{\"$call\":[\"Symbol.for\",\"z\"]}]}],{\"depth\":0}]",
        "[\n  [Symbol ...]\n]",
    },
    .{
        "inspect",
        "[[{\"$call\":[\"Object\",{\"$call\":[\"BigInt\",\"5\"]}]}],{\"depth\":0}]",
        "[\n  [BigInt ...]\n]",
    },
    .{
        "inspect",
        "[[{\"$get\":\"Map.prototype\"}],{\"depth\":0}]",
        "[\n  [Map ...]\n]",
    },
    .{
        "inspect",
        "[{\"$call\":[\"Object.assign\",[1,2],{\"x\":1}]},{\"colors\":true}]",
        "[ \x1b[0m\x1b[33m1\x1b[0m\x1b[0m\x1b[2m,\x1b[0m \x1b[0m\x1b[33m2\x1b[0m\x1b[0m\x1b" ++
            "[2m,\x1b[0m \x1b[0mx\x1b[2m:\x1b[0m \x1b[0m\x1b[33m1\x1b[0m ]",
    },
    .{
        "inspect",
        "[[{\"$call\":[\"Object.assign\",[1,2],{\"x\":1}]}],{\"depth\":0}]",
        "[\n  [Array ...]\n]",
    },
    .{
        "inspect",
        "[{\"a\":[],\"b\":{},\"c\":{\"$new\":[\"Map\"]}},{\"colors\":true}]",
        "{\n  \x1b[0ma\x1b[2m:\x1b[0m []\x1b[0m\x1b[2m,\x1b[0m\n  \x1b[0mb\x1b[2m:\x1b[0m {" ++
            "}\x1b[0m\x1b[2m,\x1b[0m\n  \x1b[0mc\x1b[2m:\x1b[0m Map {}\x1b[0m\x1b[2m,\x1b[0m\n}",
    },
    .{
        "inspect",
        "[[{\"a\":[],\"b\":{},\"c\":{\"$new\":[\"Map\"]}}],{\"depth\":0}]",
        "[\n  [Object ...]\n]",
    },
    .{
        "YAML.parse",
        "[\"a: \\\"q\\\\n\\\\u00e9\\\\x41\\\"\\nb: 'it''s'\\nc: plain text # c\\nd: -0x1\\n" ++
            "f: +5\\ng: 1e3\\nh: .5\\ni: yes\\nj: Null\\nk: TRUE\\nl: ''\"]",
        "{\"a\":\"q\\n\u{e9}A\",\"b\":\"it's\",\"c\":\"plain text\",\"d\":-1,\"f\":5,\"g\":" ++
            "1000,\"h\":0.5,\"i\":\"yes\",\"j\":null,\"k\":true,\"l\":\"\"}",
    },
    .{
        "YAML.parse",
        "[\"- &a [1]\\n- *a\\n- !!null ''\\n- !!bool true\\n- !x y\\n- !!seq [1]\\n- !!map " ++
            "{a: 1}\"]",
        "[[1],[1],\"\",true,\"y\",[1],{\"a\":1}]",
    },
    .{
        "YAML.parse",
        "[\"<<: [{a: 1}, {a: 2, c: 3}]\\nc: 4\"]",
        "{\"a\":1,\"c\":4}",
    },
    .{
        "YAML.parse",
        "[\"{a: 1, 2: b, null: c, 1.5: d}\"]",
        "{\"2\":\"b\",\"a\":1,\"null\":\"c\",\"1.5\":\"d\"}",
    },
    .{
        "YAML.parse",
        "[\"\"]",
        "null",
    },
    .{
        "YAML.parse",
        "[\"# only\"]",
        "null",
    },
    .{
        "YAML.parse",
        "[\"a:\\n  - b: 1\\n    c: 2\\n  - d\\n\"]",
        "{\"a\":[{\"b\":1,\"c\":2},\"d\"]}",
    },
    .{
        "YAML.parse",
        "[\"a: >\\n  x\\n  y\\n\\n  z\\n\"]",
        "{\"a\":\"x y\\nz\\n\"}",
    },
    .{
        "YAML.parse",
        "[\"[a, b: c, {d: e}]\"]",
        "[\"a\",{\"b\":\"c\"},{\"d\":\"e\"}]",
    },
    .{
        "YAML.stringify",
        "[{\"a\":\"- x\",\"b\":\"a: b\",\"c\":\"a #b\",\"d\":\"no\",\"e\":\"0x1f\",\"f\":\"" ++
            "1e5\",\"g\":\"\\u0007bell\",\"h\":\"tab\\t\",\"i\":\"{x}\",\"j\":\"[x]\",\"k\":\"&" ++
            "a\",\"l\":\"*a\",\"m\":\"!t\",\"n\":\"|\",\"o\":\">\",\"p\":\"%d\",\"q\":\"@x\",\"" ++
            "r\":\"`x\",\"s\":\"? x\",\"t\":\": x\",\"u\":\"trail \",\"v\":\"\u{e9}\u{4f60}\"," ++
            "\"w\":\"null\",\"x\":\"~\",\"y\":\"2020-01-01\",\"z\":\".inf\",\"a b\":[[],{},[[]]" ++
            ",[{\"x\":1,\"y\":[2]}]]}]",
        "{a: \"- x\",b: \"a: b\",c: \"a #b\",d: \"no\",e: \"0x1f\",f: \"1e5\",g: \"\\abell" ++
            "\",h: \"tab\\t\",i: \"{x}\",j: \"[x]\",k: \"&a\",l: \"*a\",m: \"!t\",\"n\": \"|\"," ++
            "o: \">\",p: \"%d\",q: \"@x\",r: \"`x\",s: \"? x\",t: \": x\",u: \"trail \",v: " ++
            "\u{e9}\u{4f60},w: \"null\",x: \"~\",\"y\": 2020-01-01,z: \".inf\",a b: [[],{},[[]]" ++
            ",[{x: 1,\"y\": [2]}]]}",
    },
    .{
        "YAML.stringify",
        "[{\"a\":\"- x\",\"b\":\"a: b\",\"c\":\"a #b\",\"d\":\"no\",\"e\":\"0x1f\",\"f\":\"" ++
            "1e5\",\"g\":\"\\u0007bell\",\"h\":\"tab\\t\",\"i\":\"{x}\",\"j\":\"[x]\",\"k\":\"&" ++
            "a\",\"l\":\"*a\",\"m\":\"!t\",\"n\":\"|\",\"o\":\">\",\"p\":\"%d\",\"q\":\"@x\",\"" ++
            "r\":\"`x\",\"s\":\"? x\",\"t\":\": x\",\"u\":\"trail \",\"v\":\"\u{e9}\u{4f60}\"," ++
            "\"w\":\"null\",\"x\":\"~\",\"y\":\"2020-01-01\",\"z\":\".inf\",\"a b\":[[],{},[[]]" ++
            ",[{\"x\":1,\"y\":[2]}]]},null,2]",
        "a: \"- x\"\nb: \"a: b\"\nc: \"a #b\"\nd: \"no\"\ne: \"0x1f\"\nf: \"1e5\"\ng: \"\\a" ++
            "bell\"\nh: \"tab\\t\"\ni: \"{x}\"\nj: \"[x]\"\nk: \"&a\"\nl: \"*a\"\nm: \"!t\"\n\"" ++
            "n\": \"|\"\no: \">\"\np: \"%d\"\nq: \"@x\"\nr: \"`x\"\ns: \"? x\"\nt: \": x\"\nu: " ++
            "\"trail \"\nv: \u{e9}\u{4f60}\nw: \"null\"\nx: \"~\"\n\"y\": 2020-01-01\nz: \".inf" ++
            "\"\na b:\n  - []\n  - {}\n  - - []\n  - - x: 1\n      \"y\":\n        - 2",
    },
    .{
        "YAML.stringify",
        "[[{\"$new\":[\"String\",\"s\"]},{\"$new\":[\"Number\",1]},{\"$new\":[\"Boolean\",t" ++
            "rue]},{\"$new\":[\"Map\"]}],null,2]",
        "- s\n- 1\n- true\n- {}",
    },
    .{
        "YAML.stringify",
        "[]",
        "undefined",
    },
    .{
        "YAML.parse",
        "[]",
        "undefined",
    },
    .{
        "YAML.parse",
        "[5]",
        "5",
    },
    .{
        "YAML.parse",
        "[{\"$bytes\":[97,58,32,49]}]",
        "{\"a\":1}",
    },
    .{
        "JSONC.parse",
        "[\"{\\\"a\\\":{\\\"b\\\":[1,{\\\"c\\\":\\\"d\\\"}]}}\"]",
        "{\"a\":{\"b\":[1,{\"c\":\"d\"}]}}",
    },
    .{
        "JSON5.parse",
        "[\"{\\\"a\\\":{\\\"b\\\":[1,{\\\"c\\\":\\\"d\\\"}]}}\"]",
        "{\"a\":{\"b\":[1,{\"c\":\"d\"}]}}",
    },
    .{
        "JSONC.parse",
        "[\"// x\\n/* y */ 5\"]",
        "5",
    },
    .{
        "JSON5.parse",
        "[\"// x\\n/* y */ 5\"]",
        "5",
    },
    .{
        "JSONC.parse",
        "[\"'a'\"]",
        "a",
    },
    .{
        "JSON5.parse",
        "[\"'a'\"]",
        "a",
    },
    .{
        "JSONC.parse",
        "[\"{\\\"a\\\":1 \\\"b\\\"}\"]",
        "throws SyntaxError: JSONC Parse error: Expected \",\" but found \"\"b\"\"",
    },
    .{
        "JSON5.parse",
        "[\"{\\\"a\\\":1 \\\"b\\\"}\"]",
        "throws SyntaxError: JSON5 Parse error: Expected ','",
    },
    .{
        "JSONC.parse",
        "[\"[1 2]\"]",
        "throws SyntaxError: JSONC Parse error: Expected \",\" but found \"2\"",
    },
    .{
        "JSON5.parse",
        "[\"[1 2]\"]",
        "throws SyntaxError: JSON5 Parse error: Expected ','",
    },
    .{
        "JSONC.parse",
        "[\"{\\\"a\\\"}\"]",
        "throws SyntaxError: JSONC Parse error: Expected \":\" but found \"}\"",
    },
    .{
        "JSON5.parse",
        "[\"{\\\"a\\\"}\"]",
        "throws SyntaxError: JSON5 Parse error: Expected ':' after object key",
    },
    .{
        "JSONC.parse",
        "[\"\\\"abc\"]",
        "throws SyntaxError: JSONC Parse error: Unterminated string literal",
    },
    .{
        "JSON5.parse",
        "[\"\\\"abc\"]",
        "throws SyntaxError: JSON5 Parse error: Unterminated string",
    },
    .{
        "JSONC.parse",
        "[\"\\\"\\\\q\\\"\"]",
        "throws SyntaxError: JSONC Parse error: Syntax Error",
    },
    .{
        "JSON5.parse",
        "[\"\\\"\\\\q\\\"\"]",
        "q",
    },
    .{
        "JSONC.parse",
        "[\"\\\"\\\\u12\\\"\"]",
        "throws SyntaxError: JSONC Parse error: Syntax Error",
    },
    .{
        "JSON5.parse",
        "[\"\\\"\\\\u12\\\"\"]",
        "throws SyntaxError: JSON5 Parse error: Invalid unicode escape: expected 4 hex digi" ++
            "ts",
    },
    .{
        "JSONC.parse",
        "[\"/* x\"]",
        "throws SyntaxError: JSONC Parse error: Expected \"*/\" to terminate multi-line com" ++
            "ment",
    },
    .{
        "JSON5.parse",
        "[\"/* x\"]",
        "throws SyntaxError: JSON5 Parse error: Unterminated multi-line comment",
    },
    .{
        "JSONC.parse",
        "[\"tru\"]",
        "throws SyntaxError: JSONC Parse error: Unexpected tru",
    },
    .{
        "JSON5.parse",
        "[\"tru\"]",
        "throws SyntaxError: JSON5 Parse error: Unexpected token",
    },
    .{
        "JSONC.parse",
        "[\"-\"]",
        "throws SyntaxError: JSONC Parse error: Expected number but found end of file",
    },
    .{
        "JSON5.parse",
        "[\"-\"]",
        "throws SyntaxError: JSON5 Parse error: Unexpected end of input",
    },
    .{
        "JSONC.parse",
        "[\"1.\"]",
        "1",
    },
    .{
        "JSON5.parse",
        "[\"1.\"]",
        "1",
    },
    .{
        "JSONC.parse",
        "[\"{\\\"a\\\":1}}\"]",
        "{\"a\":1}",
    },
    .{
        "JSON5.parse",
        "[\"{\\\"a\\\":1}}\"]",
        "throws SyntaxError: JSON5 Parse error: Unexpected token after JSON5 value",
    },
    .{
        "JSONC.parse",
        "[\"[\"]",
        "throws SyntaxError: JSONC Parse error: Expected \"]\" but found end of file",
    },
    .{
        "JSON5.parse",
        "[\"[\"]",
        "throws SyntaxError: JSON5 Parse error: Unexpected end of input",
    },
    .{
        "JSONC.parse",
        "[\"{\"]",
        "throws SyntaxError: JSONC Parse error: Expected \"}\" but found end of file",
    },
    .{
        "JSON5.parse",
        "[\"{\"]",
        "throws SyntaxError: JSON5 Parse error: Unexpected end of input",
    },
    .{
        "JSONC.parse",
        "[\"\\\"\\\\ud83d\\\\ude00\\\\t\\\\b\\\\f\\\\r\\\\/\\\\\\\\\\\"\"]",
        "\u{1f600}\t\x08\x0c\r/\\",
    },
    .{
        "JSON5.parse",
        "[\"\\\"\\\\ud83d\\\\ude00\\\\t\\\\b\\\\f\\\\r\\\\/\\\\\\\\\\\"\"]",
        "\u{1f600}\t\x08\x0c\r/\\",
    },
    .{
        "JSONC.parse",
        "[\"1E+2\"]",
        "100",
    },
    .{
        "JSON5.parse",
        "[\"1E+2\"]",
        "100",
    },
    .{
        "JSONC.parse",
        "[\"{\\\"a\\\":1,\\\"a\\\":2}\"]",
        "{\"a\":2}",
    },
    .{
        "JSON5.parse",
        "[\"{\\\"a\\\":1,\\\"a\\\":2}\"]",
        "{\"a\":2}",
    },
    .{
        "JSONC.parse",
        "[\"\\\"\u{4f60}\\\"\"]",
        "\u{4f60}",
    },
    .{
        "JSON5.parse",
        "[\"\\\"\u{4f60}\\\"\"]",
        "\u{4f60}",
    },
    .{
        "JSONC.parse",
        "[\"[1,,2]\"]",
        "throws SyntaxError: JSONC Parse error: Unexpected ,",
    },
    .{
        "JSON5.parse",
        "[\"[1,,2]\"]",
        "throws SyntaxError: JSON5 Parse error: Unexpected token",
    },
    .{
        "JSONC.parse",
        "[\"@\"]",
        "throws SyntaxError: JSONC Parse error: Unsupported syntax: Decorators are not allo" ++
            "wed in JSON",
    },
    .{
        "JSON5.parse",
        "[\"@\"]",
        "throws SyntaxError: JSON5 Parse error: Unexpected character",
    },
    .{
        "JSON5.parse",
        "[\"{a:'x',b:+1,c:.5,d:5.,e:0xFF,f:Infinity,g:-Infinity,h:NaN,}\"]",
        "{\"a\":\"x\",\"b\":1,\"c\":0.5,\"d\":5,\"e\":255,\"f\":null,\"g\":null,\"h\":null}",
    },
    .{
        "JSON5.parse",
        "[\"{$a_1:1,\u{e9}:2,'q r':3}\"]",
        "{\"$a_1\":1,\"\u{e9}\":2,\"q r\":3}",
    },
    .{
        "JSON5.parse",
        "[\"{a b}\"]",
        "throws SyntaxError: JSON5 Parse error: Expected ':' after object key",
    },
    .{
        "JSON5.parse",
        "[\"0x\"]",
        "throws SyntaxError: JSON5 Parse error: Invalid hex number",
    },
    .{
        "JSON5.parse",
        "[\"'\\\\1'\"]",
        "throws SyntaxError: JSON5 Parse error: Octal escape sequences are not allowed in J" ++
            "SON5",
    },
    .{
        "JSON5.parse",
        "[\"+\"]",
        "throws SyntaxError: JSON5 Parse error: Unexpected end of input",
    },
    .{
        "JSON5.stringify",
        "[\"a'b\"]",
        "'a\\'b'",
    },
    .{
        "JSON5.stringify",
        "[\"a'b\",null,\"--\"]",
        "'a\\'b'",
    },
    .{
        "JSON5.stringify",
        "[\"a\\\"b'\"]",
        "'a\"b\\''",
    },
    .{
        "JSON5.stringify",
        "[\"a\\\"b'\",null,\"--\"]",
        "'a\"b\\''",
    },
    .{
        "JSON5.stringify",
        "[\"\u{2028}\\u0000\"]",
        "'\\u2028\\0'",
    },
    .{
        "JSON5.stringify",
        "[\"\u{2028}\\u0000\",null,\"--\"]",
        "'\\u2028\\0'",
    },
    .{
        "JSON5.stringify",
        "[{\"a-b\":1,\"$c\":2,\"1x\":3}]",
        "{'a-b':1,$c:2,'1x':3}",
    },
    .{
        "JSON5.stringify",
        "[{\"a-b\":1,\"$c\":2,\"1x\":3},null,\"--\"]",
        "{\n--'a-b': 1,\n--$c: 2,\n--'1x': 3,\n}",
    },
    .{
        "JSON5.stringify",
        "[[{\"$number\":\"NaN\"},{\"$number\":\"Infinity\"},{\"$number\":\"-0\"}]]",
        "[NaN,Infinity,0]",
    },
    .{
        "JSON5.stringify",
        "[[{\"$number\":\"NaN\"},{\"$number\":\"Infinity\"},{\"$number\":\"-0\"}],null,\"--" ++
            "\"]",
        "[\n--NaN,\n--Infinity,\n--0,\n]",
    },
    .{
        "JSON5.stringify",
        "[{\"a\":{\"$undefined\":0}}]",
        "{}",
    },
    .{
        "JSON5.stringify",
        "[{\"a\":{\"$undefined\":0}},null,\"--\"]",
        "{}",
    },
    .{
        "JSON5.stringify",
        "[{\"$new\":[\"Date\",0]}]",
        "{}",
    },
    .{
        "JSON5.stringify",
        "[{\"$new\":[\"Date\",0]},null,\"--\"]",
        "{}",
    },
    .{
        "JSON5.stringify",
        "[[[],{}]]",
        "[[],{}]",
    },
    .{
        "JSON5.stringify",
        "[[[],{}],null,\"--\"]",
        "[\n--[],\n--{},\n]",
    },
    .{
        "semver.satisfies",
        "[\"1.0.0\",\"\"]",
        "true",
    },
    .{
        "semver.satisfies",
        "[\"1.0.0\",\"1.2.x\"]",
        "false",
    },
    .{
        "semver.satisfies",
        "[\"1.0.0\",\">=1.2.3-alpha <1.2.3\"]",
        "false",
    },
    .{
        "semver.satisfies",
        "[\"1.2.3\",\"\"]",
        "true",
    },
    .{
        "semver.satisfies",
        "[\"1.2.3\",\"1.2.x\"]",
        "true",
    },
    .{
        "semver.satisfies",
        "[\"1.2.3\",\">=1.2.3-alpha <1.2.3\"]",
        "false",
    },
    .{
        "semver.satisfies",
        "[\"1.2.3-alpha.1\",\"^0.2\"]",
        "false",
    },
    .{
        "semver.satisfies",
        "[\"1.2.3-alpha.1\",\"~1.2\"]",
        "false",
    },
    .{
        "semver.satisfies",
        "[\"1.2.3-alpha.1\",\">=0.0.0-0\"]",
        "false",
    },
    .{
        "semver.satisfies",
        "[\"1.2.3-alpha.beta\",\"1.x\"]",
        "false",
    },
    .{
        "semver.satisfies",
        "[\"1.2.3-alpha.beta\",\">1.0.0 <2.0.0\"]",
        "false",
    },
    .{
        "semver.satisfies",
        "[\"1.2.3-alpha.beta\",\"<=1\"]",
        "false",
    },
    .{
        "semver.satisfies",
        "[\"1.2.3+build\",\"1.x\"]",
        "true",
    },
    .{
        "semver.satisfies",
        "[\"1.2.3+build\",\">1.0.0 <2.0.0\"]",
        "true",
    },
    .{
        "semver.satisfies",
        "[\"1.2.3+build\",\"<=1\"]",
        "true",
    },
    .{
        "semver.satisfies",
        "[\"2.0.0-rc.1\",\"\"]",
        "false",
    },
    .{
        "semver.satisfies",
        "[\"2.0.0-rc.1\",\"1.2.x\"]",
        "false",
    },
    .{
        "semver.satisfies",
        "[\"2.0.0-rc.1\",\">=1.2.3-alpha <1.2.3\"]",
        "false",
    },
    .{
        "semver.satisfies",
        "[\"0.0.3\",\"\"]",
        "true",
    },
    .{
        "semver.satisfies",
        "[\"0.0.3\",\"1.2.x\"]",
        "false",
    },
    .{
        "semver.satisfies",
        "[\"0.0.3\",\">=1.2.3-alpha <1.2.3\"]",
        "false",
    },
    .{
        "semver.satisfies",
        "[\"0.2.5\",\"\"]",
        "true",
    },
    .{
        "semver.satisfies",
        "[\"0.2.5\",\"1.2.x\"]",
        "false",
    },
    .{
        "semver.satisfies",
        "[\"0.2.5\",\">=1.2.3-alpha <1.2.3\"]",
        "false",
    },
    .{
        "semver.satisfies",
        "[\"v1.2.3\",\"1.x\"]",
        "true",
    },
    .{
        "semver.satisfies",
        "[\"v1.2.3\",\">1.0.0 <2.0.0\"]",
        "true",
    },
    .{
        "semver.satisfies",
        "[\"v1.2.3\",\"<=1\"]",
        "true",
    },
    .{
        "semver.satisfies",
        "[\"=1.2.3\",\"1.x\"]",
        "true",
    },
    .{
        "semver.satisfies",
        "[\"=1.2.3\",\">1.0.0 <2.0.0\"]",
        "true",
    },
    .{
        "semver.satisfies",
        "[\"=1.2.3\",\"<=1\"]",
        "true",
    },
    .{
        "semver.satisfies",
        "[\" 1.2.3 \",\"^0.0.3\"]",
        "false",
    },
    .{
        "semver.satisfies",
        "[\" 1.2.3 \",\"*\"]",
        "true",
    },
    .{
        "semver.satisfies",
        "[\" 1.2.3 \",\"1.0.0 - 1.9\"]",
        "true",
    },
    .{
        "semver.satisfies",
        "[\" 1.2.3 \",\"=1.2.3\"]",
        "true",
    },
    .{
        "semver.satisfies",
        "[\" 1.2.3 \",\"latest\"]",
        "true",
    },
    .{
        "semver.satisfies",
        "[\" 1.2.3 \",\"1.2.3 || garbage\"]",
        "true",
    },
    .{
        "semver.satisfies",
        "[\"1.2\",\"^0.2\"]",
        "false",
    },
    .{
        "semver.satisfies",
        "[\"1.2\",\"~1.2\"]",
        "false",
    },
    .{
        "semver.satisfies",
        "[\"1.2\",\">=0.0.0-0\"]",
        "false",
    },
    .{
        "semver.satisfies",
        "[\"x\",\"1.x\"]",
        "false",
    },
    .{
        "semver.satisfies",
        "[\"x\",\">1.0.0 <2.0.0\"]",
        "false",
    },
    .{
        "semver.satisfies",
        "[\"x\",\"<=1\"]",
        "false",
    },
    .{
        "semver.order",
        "[\"1.0.0\",\"2.0.0-rc.1\"]",
        "-1",
    },
    .{
        "semver.order",
        "[\"1.0.0\",\"1.2\"]",
        "-1",
    },
    .{
        "semver.order",
        "[\"1.2.3\",\"2.0.0-rc.1\"]",
        "-1",
    },
    .{
        "semver.order",
        "[\"1.2.3\",\"1.2\"]",
        "-1",
    },
    .{
        "semver.order",
        "[\"1.2.3-alpha.1\",\"1.0.0\"]",
        "1",
    },
    .{
        "semver.order",
        "[\"1.2.3-alpha.1\",\"1.2.3\"]",
        "-1",
    },
    .{
        "semver.order",
        "[\"1.2.3-alpha.1\",\"0.0.3\"]",
        "1",
    },
    .{
        "semver.order",
        "[\"1.2.3-alpha.1\",\"0.2.5\"]",
        "1",
    },
    .{
        "semver.order",
        "[\"1.2.3-alpha.beta\",\"1.2.3+build\"]",
        "-1",
    },
    .{
        "semver.order",
        "[\"1.2.3+build\",\"x\"]",
        "-1",
    },
    .{
        "semver.order",
        "[\"2.0.0-rc.1\",\"1.2.3-alpha.1\"]",
        "1",
    },
    .{
        "semver.order",
        "[\"2.0.0-rc.1\",\"v1.2.3\"]",
        "1",
    },
    .{
        "semver.order",
        "[\"2.0.0-rc.1\",\"=1.2.3\"]",
        "1",
    },
    .{
        "semver.order",
        "[\"0.0.3\",\"2.0.0-rc.1\"]",
        "-1",
    },
    .{
        "semver.order",
        "[\"0.0.3\",\"1.2\"]",
        "-1",
    },
    .{
        "semver.order",
        "[\"0.2.5\",\"2.0.0-rc.1\"]",
        "-1",
    },
    .{
        "semver.order",
        "[\"0.2.5\",\"1.2\"]",
        "-1",
    },
    .{
        "semver.order",
        "[\"v1.2.3\",\"1.0.0\"]",
        "1",
    },
    .{
        "semver.order",
        "[\"v1.2.3\",\"1.2.3\"]",
        "0",
    },
    .{
        "semver.order",
        "[\"v1.2.3\",\"0.0.3\"]",
        "1",
    },
    .{
        "semver.order",
        "[\"v1.2.3\",\"0.2.5\"]",
        "1",
    },
    .{
        "semver.order",
        "[\"=1.2.3\",\"1.0.0\"]",
        "1",
    },
    .{
        "semver.order",
        "[\"=1.2.3\",\"1.2.3\"]",
        "0",
    },
    .{
        "semver.order",
        "[\"=1.2.3\",\"0.0.3\"]",
        "1",
    },
    .{
        "semver.order",
        "[\"=1.2.3\",\"0.2.5\"]",
        "1",
    },
    .{
        "semver.order",
        "[\" 1.2.3 \",\" 1.2.3 \"]",
        "0",
    },
    .{
        "semver.order",
        "[\"1.2\",\"1.2.3-alpha.1\"]",
        "1",
    },
    .{
        "semver.order",
        "[\"1.2\",\"v1.2.3\"]",
        "1",
    },
    .{
        "semver.order",
        "[\"1.2\",\"=1.2.3\"]",
        "1",
    },
    .{
        "semver.order",
        "[\"x\",\"1.2.3-alpha.beta\"]",
        "1",
    },
    .{
        "XML.parse",
        "[\"<a>1<b/>2</a>\"]",
        "{\"a\":{\"#text\":\"12\",\"b\":\"\"}}",
    },
    .{
        "XML.parse",
        "[\"<a b='1' c=\\\"&quot;&#x41;\\\"/>\"]",
        "{\"a\":{\"@b\":\"1\",\"@c\":\"\\\"A\"}}",
    },
    .{
        "XML.parse",
        "[\"<!DOCTYPE a [<!ENTITY e 'v'>]><a>&e;</a>\"]",
        "{\"a\":\"v\"}",
    },
    .{
        "XML.parse",
        "[\"<?pi x?><a><?q?></a>\"]",
        "{\"a\":\"\"}",
    },
    .{
        "XML.parse",
        "[\"<a>\\n <b>1</b>\\n</a>\"]",
        "{\"a\":{\"b\":\"1\"}}",
    },
    .{
        "XML.stringify",
        "[{\"a\":1}]",
        "<a>1</a>",
    },
    .{
        "XML.stringify",
        "[{\"a\":1},null,2]",
        "<a>1</a>",
    },
    .{
        "XML.stringify",
        "[{\"r\":{\"@x\":1,\"b\":[1,2],\"c\":null,\"#text\":\"t<&>\"}}]",
        "<r x=\"1\"><b>1</b><b>2</b><c/>t&lt;&amp;&gt;</r>",
    },
    .{
        "XML.stringify",
        "[{\"r\":{\"@x\":1,\"b\":[1,2],\"c\":null,\"#text\":\"t<&>\"}},null,2]",
        "<r x=\"1\"><b>1</b><b>2</b><c/>t&lt;&amp;&gt;</r>",
    },
    .{
        "XML.stringify",
        "[{\"r\":\"s\"}]",
        "<r>s</r>",
    },
    .{
        "XML.stringify",
        "[{\"r\":\"s\"},null,2]",
        "<r>s</r>",
    },
    .{
        "XML.stringify",
        "[{\"r\":{}}]",
        "<r/>",
    },
    .{
        "XML.stringify",
        "[{\"r\":{}},null,2]",
        "<r/>",
    },
    .{
        "XML.stringify",
        "[{\"r\":[1]}]",
        "throws Error: XML.stringify: the root element 'r' cannot be an array (an XML docum" ++
            "ent has exactly one root element)",
    },
    .{
        "XML.stringify",
        "[{\"r\":[1]},null,2]",
        "throws Error: XML.stringify: the root element 'r' cannot be an array (an XML docum" ++
            "ent has exactly one root element)",
    },
    .{
        "XML.stringify",
        "[{}]",
        "throws Error: XML.stringify: the top-level object must have one key naming the roo" ++
            "t element",
    },
    .{
        "XML.stringify",
        "[{},null,2]",
        "throws Error: XML.stringify: the top-level object must have one key naming the roo" ++
            "t element",
    },
    .{
        "XML.stringify",
        "[[1]]",
        "throws Error: XML.stringify expects an object: a { name, attributes, children } no" ++
            "de or an object with a single root element key",
    },
    .{
        "XML.stringify",
        "[[1],null,2]",
        "throws Error: XML.stringify expects an object: a { name, attributes, children } no" ++
            "de or an object with a single root element key",
    },
    .{
        "XML.stringify",
        "[\"s\"]",
        "throws Error: XML.stringify expects an object: a { name, attributes, children } no" ++
            "de or an object with a single root element key",
    },
    .{
        "XML.stringify",
        "[\"s\",null,2]",
        "throws Error: XML.stringify expects an object: a { name, attributes, children } no" ++
            "de or an object with a single root element key",
    },
    .{
        "TOML.stringify",
        "[{\"a\":1,\"b\":\"x\\ny\",\"c\":[1,\"z\",1.5],\"d\":{\"e\":true,\"f\":{\"g\":[]}}," ++
            "\"h\":[{\"i\":1},{\"i\":2}],\"k y\":\"\\u0001\\\"\"}]",
        "a = 1\nb = \"x\\ny\"\nc = [1, \"z\", 1.5]\n\"k y\" = \"\\u0001\\\"\"\n\n[d]\ne = t" ++
            "rue\n\n[d.f]\ng = []\n\n[[h]]\ni = 1\n\n[[h]]\ni = 2\n",
    },
    .{
        "TOML.stringify",
        "[{\"a\":{\"$number\":\"NaN\"},\"c\":{\"$new\":[\"Date\",0]}}]",
        "a = nan\nc = 1970-01-01T00:00:00Z\n",
    },
    .{
        "TOML.stringify",
        "[{\"a\":null}]",
        "throws Error: TOML cannot represent null (key 'a'); remove the key or use a sentin" ++
            "el value",
    },
    .{
        "TOML.stringify",
        "[[1]]",
        "throws Error: TOML.stringify expects an object at the top level (a TOML document i" ++
            "s a table)",
    },
    .{
        "TOML.stringify",
        "[5]",
        "throws Error: TOML.stringify expects an object at the top level (a TOML document i" ++
            "s a table)",
    },
    .{
        "TOML.parse",
        "[\"a = '''x\\ny'''\\nb = \\\"\\\"\\\"z\\\\\\n  w\\\"\\\"\\\"\\nc = 0o17\\nd = 0b11" ++
            "\\ne = 1_000\\nf = -1.5e3\\n[x.\\\"y z\\\"]\\nq = []\"]",
        "{\"a\":\"x\\ny\",\"b\":\"zw\",\"c\":15,\"d\":3,\"e\":1000,\"f\":-1500,\"x\":{\"y z" ++
            "\":{\"q\":[]}}}",
    },
    .{
        "TOML.parse",
        "[\"a = [1, 'x', {b = 2}]\"]",
        "{\"a\":[1,\"x\",{\"b\":2}]}",
    },
    .{
        "TOML.parse",
        "[\"[[a]]\\n[[a.b]]\\nc = 1\"]",
        "{\"a\":[{\"b\":[{\"c\":1}]}]}",
    },
    .{
        "markdown.html",
        "[\"- averyveryverylongwordaveryveryverylongwordaveryveryverylongwordaveryveryveryl" ++
            "ongword and **bold `c` *it* xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx**\\" ++
            "n\\n| cell cell cell cell cell cell cell cell cell cell cell cell | b |\\n|:-:|---" ++
            "|\\n| **q** `r` | \u{4f60}\u{597d}\u{4f60}\u{597d}\u{4f60}\u{597d} |\\n\\n> - a\\n" ++
            ">   1. b\\n>\\n> ```\\n> code\\n> ```\\n\\n![alt](a.png) ![](b.png \\\"t\\\") <htt" ++
            "p://x.y> [a **b**](<u v>)\\n\\n~a~ \\\\* line\\\\\\nnext\\n\\n<div>\\nraw\\n</div>" ++
            "\\n\\n#### h4\\n##### h5\\n###### h6\\n\\n\\u001b[1mwordwordwordwordwordwordwordwo" ++
            "rdwordwordwordword\\u001b[0m\\n\"]",
        "<ul>\n<li>averyveryverylongwordaveryveryverylongwordaveryveryverylongwordaveryvery" ++
            "verylongword and <strong>bold <code>c</code> <em>it</em> xxxxxxxxxxxxxxxxxxxxxxxxx" ++
            "xxxxxxxxxxxxxxxxxxxxxxxxx</strong></li>\n</ul>\n<table>\n<thead>\n<tr><th align=\"" ++
            "center\">cell cell cell cell cell cell cell cell cell cell cell cell</th><th>b</th" ++
            "></tr>\n</thead>\n<tbody>\n<tr><td align=\"center\"><strong>q</strong> <code>r</co" ++
            "de></td><td>\u{4f60}\u{597d}\u{4f60}\u{597d}\u{4f60}\u{597d}</td></tr>\n</tbody>\n" ++
            "</table>\n<blockquote>\n<ul>\n<li>a\n<ol>\n<li>b</li>\n</ol>\n</li>\n</ul>\n<pre><" ++
            "code>code\n</code></pre>\n</blockquote>\n<p><img src=\"a.png\" alt=\"alt\" /> <img" ++
            " src=\"b.png\" alt=\"\" title=\"t\" /> <a href=\"http://x.y\">http://x.y</a> <a hr" ++
            "ef=\"u%20v\">a <strong>b</strong></a></p>\n<p><del>a</del> * line<br />\nnext</p>" ++
            "\n<div>\nraw\n</div>\n<h4>h4</h4>\n<h5>h5</h5>\n<h6>h6</h6>\n<p>\x1b[1mwordwordwor" ++
            "dwordwordwordwordwordwordwordwordword\x1b[0m</p>\n",
    },
    .{
        "color",
        "[\"rgb(calc(1px / 1px * 9) 1 1)\",\"css\"]",
        "null",
    },
    .{
        "color",
        "[\"rgb(calc(1px / 1px * 9) 1 1)\",\"{rgba}\"]",
        "null",
    },
    .{
        "color",
        "[\"hsl(calc(sign(-3) * -10deg) 50% 50%)\",\"css\"]",
        "#bf5540",
    },
    .{
        "color",
        "[\"hsl(calc(sign(-3) * -10deg) 50% 50%)\",\"{rgba}\"]",
        "{\"r\":191,\"g\":85,\"b\":64,\"a\":1}",
    },
    .{
        "color",
        "[\"hsl(hypot(3deg,4deg) 50% 50%)\",\"css\"]",
        "#bf4a40",
    },
    .{
        "color",
        "[\"hsl(hypot(3deg,4deg) 50% 50%)\",\"{rgba}\"]",
        "{\"r\":191,\"g\":74,\"b\":64,\"a\":1}",
    },
    .{
        "color",
        "[\"hsl(calc(min(10deg, 1rad) + max(5deg, 2deg)) 50% 50%)\",\"css\"]",
        "#bf6040",
    },
    .{
        "color",
        "[\"hsl(calc(min(10deg, 1rad) + max(5deg, 2deg)) 50% 50%)\",\"{rgba}\"]",
        "{\"r\":191,\"g\":96,\"b\":64,\"a\":1}",
    },
    .{
        "color",
        "[\"hsl(atan(1) 50% 50%)\",\"css\"]",
        "#bf9f40",
    },
    .{
        "color",
        "[\"hsl(atan(1) 50% 50%)\",\"{rgba}\"]",
        "{\"r\":191,\"g\":159,\"b\":64,\"a\":1}",
    },
    .{
        "color",
        "[\"rgb(calc(1 - -2) calc((3 + 4) * 2) calc(-1 * (2 - 5)))\",\"css\"]",
        "#030e03",
    },
    .{
        "color",
        "[\"rgb(calc(1 - -2) calc((3 + 4) * 2) calc(-1 * (2 - 5)))\",\"{rgba}\"]",
        "{\"r\":3,\"g\":14,\"b\":3,\"a\":1}",
    },
    .{
        "color",
        "[\"rgb(calc(10% + 5) 1 1)\",\"css\"]",
        "#000101",
    },
    .{
        "color",
        "[\"rgb(calc(10% + 5) 1 1)\",\"{rgba}\"]",
        "{\"r\":0,\"g\":1,\"b\":1,\"a\":1}",
    },
    .{
        "color",
        "[\"rgb(min(1, 2%) 1 1)\",\"css\"]",
        "null",
    },
    .{
        "color",
        "[\"rgb(min(1, 2%) 1 1)\",\"{rgba}\"]",
        "null",
    },
    .{
        "color",
        "[\"rgb(clamp(none, 5, 10) 1 1)\",\"css\"]",
        "null",
    },
    .{
        "color",
        "[\"rgb(clamp(none, 5, 10) 1 1)\",\"{rgba}\"]",
        "null",
    },
    .{
        "color",
        "[\"hsl(round(up, 14deg, 5deg) 50% 50%)\",\"css\"]",
        "#bf6040",
    },
    .{
        "color",
        "[\"hsl(round(up, 14deg, 5deg) 50% 50%)\",\"{rgba}\"]",
        "{\"r\":191,\"g\":96,\"b\":64,\"a\":1}",
    },
    .{
        "color",
        "[\"hsl(mod(370deg, 360deg) 50% 50%)\",\"css\"]",
        "#bf5540",
    },
    .{
        "color",
        "[\"hsl(mod(370deg, 360deg) 50% 50%)\",\"{rgba}\"]",
        "{\"r\":191,\"g\":85,\"b\":64,\"a\":1}",
    },
    .{
        "color",
        "[\"hsl(rem(-370deg, 360deg) 50% 50%)\",\"css\"]",
        "#bf4055",
    },
    .{
        "color",
        "[\"hsl(rem(-370deg, 360deg) 50% 50%)\",\"{rgba}\"]",
        "{\"r\":191,\"g\":64,\"b\":85,\"a\":1}",
    },
    .{
        "color",
        "[\"hsl(abs(-20deg) 50% 50%)\",\"css\"]",
        "#bf6a40",
    },
    .{
        "color",
        "[\"hsl(abs(-20deg) 50% 50%)\",\"{rgba}\"]",
        "{\"r\":191,\"g\":106,\"b\":64,\"a\":1}",
    },
    .{
        "color",
        "[\"hsl(clamp(10deg, 5deg, 20deg) 50% 50%)\",\"css\"]",
        "#bf5540",
    },
    .{
        "color",
        "[\"hsl(clamp(10deg, 5deg, 20deg) 50% 50%)\",\"{rgba}\"]",
        "{\"r\":191,\"g\":85,\"b\":64,\"a\":1}",
    },
    .{
        "color",
        "[\"rgb(calc(1 / 0) 1 1)\",\"css\"]",
        "null",
    },
    .{
        "color",
        "[\"rgb(calc(1 / 0) 1 1)\",\"{rgba}\"]",
        "null",
    },
    .{
        "color",
        "[\"rgb(calc(infinity) calc(-infinity) calc(NaN))\",\"css\"]",
        "red",
    },
    .{
        "color",
        "[\"rgb(calc(infinity) calc(-infinity) calc(NaN))\",\"{rgba}\"]",
        "{\"r\":255,\"g\":0,\"b\":0,\"a\":1}",
    },
    .{
        "color",
        "[\"rgb(calc(2 * 3px) 1 1)\",\"css\"]",
        "null",
    },
    .{
        "color",
        "[\"rgb(calc(2 * 3px) 1 1)\",\"{rgba}\"]",
        "null",
    },
    .{
        "color",
        "[\"hsl(atan2(1px, 1px) 50% 50%)\",\"css\"]",
        "#bf9f40",
    },
    .{
        "color",
        "[\"hsl(atan2(1px, 1px) 50% 50%)\",\"{rgba}\"]",
        "{\"r\":191,\"g\":159,\"b\":64,\"a\":1}",
    },
    .{
        "color",
        "[\"hsl(calc(sign(1px - 2px) * -9deg) 50% 50%)\",\"css\"]",
        "null",
    },
    .{
        "color",
        "[\"hsl(calc(sign(1px - 2px) * -9deg) 50% 50%)\",\"{rgba}\"]",
        "null",
    },
    .{
        "color",
        "[\"color-mix(in lch decreasing hue, red, blue)\",\"css\"]",
        "lch(41.9294% 119.019 351.111)",
    },
    .{
        "color",
        "[\"color-mix(in lch decreasing hue, red, blue)\",\"{rgba}\"]",
        "{\"r\":203,\"g\":0,\"b\":126,\"a\":1}",
    },
    .{
        "color",
        "[\"color-mix(in hwb increasing hue, red, blue)\",\"css\"]",
        "#0f0",
    },
    .{
        "color",
        "[\"color-mix(in hwb increasing hue, red, blue)\",\"{rgba}\"]",
        "{\"r\":0,\"g\":255,\"b\":0,\"a\":1}",
    },
    .{
        "color",
        "[\"color-mix(in xyz, red 0%, blue 0%)\",\"css\"]",
        "null",
    },
    .{
        "color",
        "[\"color-mix(in xyz, red 0%, blue 0%)\",\"{rgba}\"]",
        "null",
    },
    .{
        "color",
        "[\"color-mix(in oklab, red 30%, blue 30%)\",\"css\"]",
        "oklab(53.9985% .096203 -.0928409 / .6)",
    },
    .{
        "color",
        "[\"color-mix(in oklab, red 30%, blue 30%)\",\"{rgba}\"]",
        "{\"r\":140,\"g\":83,\"b\":162,\"a\":0.6000000238418579}",
    },
    .{
        "color",
        "[\"color-mix(in hsl shorter hue, red, blue)\",\"css\"]",
        "#f0f",
    },
    .{
        "color",
        "[\"color-mix(in hsl shorter hue, red, blue)\",\"{rgba}\"]",
        "{\"r\":255,\"g\":0,\"b\":255,\"a\":1}",
    },
    .{
        "color",
        "[\"RED\",\"css\"]",
        "null",
    },
    .{
        "color",
        "[\"RED\",\"{rgba}\"]",
        "null",
    },
    .{
        "color",
        "[\"\\\\72 ed\",\"css\"]",
        "red",
    },
    .{
        "color",
        "[\"\\\\72 ed\",\"{rgba}\"]",
        "{\"r\":255,\"g\":0,\"b\":0,\"a\":1}",
    },
    .{
        "color",
        "[\"/* c */ red\",\"css\"]",
        "red",
    },
    .{
        "color",
        "[\"/* c */ red\",\"{rgba}\"]",
        "{\"r\":255,\"g\":0,\"b\":0,\"a\":1}",
    },
    .{
        "color",
        "[\"rgb(/**/1,2,3)\",\"css\"]",
        "#010203",
    },
    .{
        "color",
        "[\"rgb(/**/1,2,3)\",\"{rgba}\"]",
        "{\"r\":1,\"g\":2,\"b\":3,\"a\":1}",
    },
    .{
        "color",
        "[\"rgb(1e1 2.5 +3)\",\"css\"]",
        "#0a0303",
    },
    .{
        "color",
        "[\"rgb(1e1 2.5 +3)\",\"{rgba}\"]",
        "{\"r\":10,\"g\":3,\"b\":3,\"a\":1}",
    },
    .{
        "color",
        "[\"rgb(1,2,3\",\"css\"]",
        "#010203",
    },
    .{
        "color",
        "[\"rgb(1,2,3\",\"{rgba}\"]",
        "{\"r\":1,\"g\":2,\"b\":3,\"a\":1}",
    },
    .{
        "color",
        "[\"rgb(\\\"1\\\" 2 3)\",\"css\"]",
        "null",
    },
    .{
        "color",
        "[\"rgb(\\\"1\\\" 2 3)\",\"{rgba}\"]",
        "null",
    },
    .{
        "color",
        "[\"url(x)\",\"css\"]",
        "null",
    },
    .{
        "color",
        "[\"url(x)\",\"{rgba}\"]",
        "null",
    },
    .{
        "color",
        "[\"color(unknown 1 2 3)\",\"css\"]",
        "null",
    },
    .{
        "color",
        "[\"color(unknown 1 2 3)\",\"{rgba}\"]",
        "null",
    },
    .{
        "color",
        "[\"hwb(none 10% 20%)\",\"css\"]",
        "#cc1a1a",
    },
    .{
        "color",
        "[\"hwb(none 10% 20%)\",\"{rgba}\"]",
        "{\"r\":204,\"g\":26,\"b\":26,\"a\":1}",
    },
    .{
        "color",
        "[\"lab(calc(10% + 20%) 10 10)\",\"css\"]",
        "lab(30% 10 10)",
    },
    .{
        "color",
        "[\"lab(calc(10% + 20%) 10 10)\",\"{rgba}\"]",
        "{\"r\":89,\"g\":65,\"b\":56,\"a\":1}",
    },
    .{
        "color",
        "[\"lch(50% 30 none / none)\",\"css\"]",
        "lch(50% 30 none / none)",
    },
    .{
        "color",
        "[\"lch(50% 30 none / none)\",\"{rgba}\"]",
        "{\"r\":166,\"g\":98,\"b\":120,\"a\":0}",
    },
    .{
        "color",
        "[\"oklch(from red calc(l * 0.9) c h / alpha)\",\"css\"]",
        "oklch(56.516% .257683 29.2339)",
    },
    .{
        "color",
        "[\"oklch(from red calc(l * 0.9) c h / alpha)\",\"{rgba}\"]",
        "{\"r\":225,\"g\":0,\"b\":0,\"a\":1}",
    },
    .{
        "color",
        "[\"lab(from red l a b)\",\"css\"]",
        "lab(54.2905% 80.8049 69.891)",
    },
    .{
        "color",
        "[\"lab(from red l a b)\",\"{rgba}\"]",
        "{\"r\":255,\"g\":0,\"b\":0,\"a\":1}",
    },
    .{
        "color",
        "[\"hwb(from red h w b)\",\"css\"]",
        "red",
    },
    .{
        "color",
        "[\"hwb(from red h w b)\",\"{rgba}\"]",
        "{\"r\":255,\"g\":0,\"b\":0,\"a\":1}",
    },
    .{
        "color",
        "[\"color(from red srgb r g b)\",\"css\"]",
        "color(srgb 1 0 0)",
    },
    .{
        "color",
        "[\"color(from red srgb r g b)\",\"{rgba}\"]",
        "color(srgb 1 0 0)",
    },
    .{
        "color",
        "[\"light-dark(red\",\"css\"]",
        "null",
    },
    .{
        "color",
        "[\"light-dark(red\",\"{rgba}\"]",
        "null",
    },
    .{
        "color",
        "[\"Canvas\",\"css\"]",
        "canvas",
    },
    .{
        "color",
        "[\"Canvas\",\"{rgba}\"]",
        "canvas",
    },
    .{
        "color",
        "[\"inherit\",\"css\"]",
        "null",
    },
    .{
        "color",
        "[\"inherit\",\"{rgba}\"]",
        "null",
    },
    .{
        "sliceAnsi",
        "[\"\\u001b[3;4;9;53mstyled\\u001b[23;24m text\",2,9]",
        "\x1b[3m\x1b[4m\x1b[9m\x1b[53myled\x1b[23;24m te\x1b[55m\x1b[29m",
    },
    .{
        "stripANSI",
        "[\"\\u001b[3;4;9;53mstyled\\u001b[23;24m text\"]",
        "styled text",
    },
    .{
        "stringWidth",
        "[\"\\u001b[3;4;9;53mstyled\\u001b[23;24m text\"]",
        "11",
    },
    .{
        "wrapAnsi",
        "[\"\\u001b[3;4;9;53mstyled\\u001b[23;24m text\",2,{\"hard\":true}]",
        "\x1b[3;4;9;53mst\nyl\ned\x1b[23;24m\nte\nxt",
    },
    .{
        "sliceAnsi",
        "[\"\\u001b[38:2::1:2:3mcolon\\u001b[39m\",1,3]",
        "\x1b[38:2::1:2:3mol\x1b[39m",
    },
    .{
        "stripANSI",
        "[\"\\u001b[38:2::1:2:3mcolon\\u001b[39m\"]",
        "colon",
    },
    .{
        "stringWidth",
        "[\"\\u001b[38:2::1:2:3mcolon\\u001b[39m\"]",
        "5",
    },
    .{
        "wrapAnsi",
        "[\"\\u001b[38:2::1:2:3mcolon\\u001b[39m\",2,{\"hard\":true}]",
        "\x1b[38:2::1:2:3mco\nlo\nn\x1b[39m",
    },
    .{
        "sliceAnsi",
        "[\"\\u001b]0;title\\u0007abc\",1,2]",
        "b",
    },
    .{
        "stripANSI",
        "[\"\\u001b]0;title\\u0007abc\"]",
        "abc",
    },
    .{
        "stringWidth",
        "[\"\\u001b]0;title\\u0007abc\"]",
        "3",
    },
    .{
        "wrapAnsi",
        "[\"\\u001b]0;title\\u0007abc\",2,{\"hard\":true}]",
        "\x1b]0;title\x07ab\nc",
    },
    .{
        "sliceAnsi",
        "[\"\\u001b]8;id=1;u\\u001b\\\\link\\u001b]8;;\\u001b\\\\ z\",1,3]",
        "\x1b]8;id=1;u\x1b\\in\x1b]8;;\x1b\\",
    },
    .{
        "stripANSI",
        "[\"\\u001b]8;id=1;u\\u001b\\\\link\\u001b]8;;\\u001b\\\\ z\"]",
        "link z",
    },
    .{
        "stringWidth",
        "[\"\\u001b]8;id=1;u\\u001b\\\\link\\u001b]8;;\\u001b\\\\ z\"]",
        "6",
    },
    .{
        "wrapAnsi",
        "[\"\\u001b]8;id=1;u\\u001b\\\\link\\u001b]8;;\\u001b\\\\ z\",2,{\"hard\":true}]",
        "\x1b]8;id=1;u\x1b\\li\x1b]8;;\x07\n\x1b]8;id=1;u\x07nk\x1b]8;;\x1b\\\nz",
    },
    .{
        "sliceAnsi",
        "[\"a\u{301}e\u{301}\",0,1]",
        "a\u{301}",
    },
    .{
        "stripANSI",
        "[\"a\u{301}e\u{301}\"]",
        "a\u{301}e\u{301}",
    },
    .{
        "stringWidth",
        "[\"a\u{301}e\u{301}\"]",
        "2",
    },
    .{
        "wrapAnsi",
        "[\"a\u{301}e\u{301}\",2,{\"hard\":true}]",
        "a\u{301}e\u{301}",
    },
    .{
        "sliceAnsi",
        "[\"\\u001b[97;104mhi\\u001b[39;49mx\",0,1]",
        "\x1b[97m\x1b[104mh\x1b[49m\x1b[39m",
    },
    .{
        "stripANSI",
        "[\"\\u001b[97;104mhi\\u001b[39;49mx\"]",
        "hix",
    },
    .{
        "stringWidth",
        "[\"\\u001b[97;104mhi\\u001b[39;49mx\"]",
        "3",
    },
    .{
        "wrapAnsi",
        "[\"\\u001b[97;104mhi\\u001b[39;49mx\",2,{\"hard\":true}]",
        "\x1b[97;104mhi\n\x1b[39;49mx",
    },
    .{
        "sliceAnsi",
        "[\"\\u001bPq\\u001b\\\\d\",0,1]",
        "d",
    },
    .{
        "stripANSI",
        "[\"\\u001bPq\\u001b\\\\d\"]",
        "d",
    },
    .{
        "stringWidth",
        "[\"\\u001bPq\\u001b\\\\d\"]",
        "1",
    },
    .{
        "wrapAnsi",
        "[\"\\u001bPq\\u001b\\\\d\",2,{\"hard\":true}]",
        "\x1bPq\x1b\\d",
    },
    .{
        "sliceAnsi",
        "[\"\",0,1]",
        "",
    },
    .{
        "stripANSI",
        "[\"\"]",
        "",
    },
    .{
        "stringWidth",
        "[\"\"]",
        "0",
    },
    .{
        "wrapAnsi",
        "[\"\",2,{\"hard\":true}]",
        "",
    },
};

//
// The calls whose results are Linux's, because they give or take a path of the system.
//
pub const linux_cases = [_][3][]const u8{
    .{
        "which",
        "[\"/bin/sh\"]",
        "/bin/sh",
    },
    .{
        "which",
        "[\"sh\",{\"PATH\":\"/bin:/usr/bin\"}]",
        "/bin/sh",
    },
    .{
        "pathToFileURL",
        "[\"/a b\"]",
        "\"file:///a%20b\"",
    },
    .{
        "fileURLToPath",
        "[\"file:///a%20b\"]",
        "/a b",
    },
    .{
        "fileURLToPath",
        "[{\"$new\":[\"URL\",\"file:///x\"]}]",
        "/x",
    },
    .{
        "fileURLToPath",
        "[\"file://host/a\"]",
        "throws TypeError: File URL host must be \"localhost\" or empty on linux",
    },
};
