#!/usr/bin/env python3
"""Writes src/runtime/builtins/node-crypto-ec-curves.zig, the elliptic curves node's
crypto.getCurves lists, with their parameters and object identifiers, and the short names
of every OpenSSL object, from OpenSSL's crypto/ec/ec_curve.c and include/openssl/obj_mac.h.

Usage: scripts/generate-ec-curves.py <openssl source folder> <output file>

The source is OpenSSL 3.5.10, the version node v26.15.0 links; scripts/generate-ec-curves.md
explains the script.
"""

import re
import sys


def read_objects(path):
    """Returns the short name, nid and object identifier of each OpenSSL object, by its
    identifier in obj_mac.h, and the short names in the order of their nids."""
    text = open(path).read()
    short = dict(re.findall(r'^#define SN_(\w+)\s+"([^"]*)"', text, re.M))
    nid = {k: int(v) for k, v in re.findall(r'^#define NID_(\w+)\s+(\d+)', text, re.M)}
    raw = dict(re.findall(r'^#define OBJ_(\w+)\s+(.+?)\s*$', text, re.M))
    resolved = {}

    def arcs(name):
        if name in resolved:
            return resolved[name]
        parts = []
        for piece in raw[name].split(','):
            piece = piece.strip()
            if piece.startswith('OBJ_'):
                parts.extend(arcs(piece[4:]))
            else:
                parts.append(int(piece.rstrip('L')))
        resolved[name] = parts
        return parts

    oids = {}
    for name in raw:
        try:
            oids[name] = arcs(name)
        except (KeyError, ValueError):
            pass
    return short, nid, oids


def oid_bytes(arcs):
    """The DER content bytes of an object identifier."""
    out = [40 * arcs[0] + arcs[1]]
    for arc in arcs[2:]:
        chunk = [arc & 0x7f]
        arc >>= 7
        while arc:
            chunk.append(0x80 | (arc & 0x7f))
            arc >>= 7
        out.extend(reversed(chunk))
    return bytes(out)


def read_curves(path):
    """Returns the parameters of each curve data struct in ec_curve.c, by its name, and the
    NID identifier and data name of each entry of the curve list OpenSSL builds outside its
    FIPS module, in order."""
    text = open(path).read()
    data = {}
    pattern = re.compile(
        r'\}\s*(_EC_\w+)\s*=\s*\{\s*\{\s*(NID_\w+)\s*,\s*(\d+)\s*,\s*(\d+)\s*,\s*(0x[0-9A-Fa-f]+|\d+)\s*\}\s*,\s*\{(.*?)\}\s*\};',
        re.S)
    for match in pattern.finditer(text):
        name, field, seed_length, length, cofactor, body = match.groups()
        body = re.sub(r'/\*.*?\*/', '', body, flags=re.S)
        values = bytes(int(v, 16) for v in re.findall(r'0x([0-9A-Fa-f]{2})', body))
        seed_length, length = int(seed_length), int(length)
        values = values[seed_length:]
        assert len(values) >= 6 * length, name
        parts = [values[i * length:(i + 1) * length] for i in range(6)]
        data[name] = {
            'field': 'prime' if field == 'NID_X9_62_prime_field' else 'binary',
            'cofactor': int(cofactor, 0),
            'p': parts[0], 'a': parts[1], 'b': parts[2],
            'gx': parts[3], 'gy': parts[4], 'n': parts[5],
        }
    lists = [m.start() for m in re.finditer(r'static const ec_list_element curve_list\[\] = \{', text)]
    assert len(lists) == 2
    start = lists[1]
    end = text.index('};', start)
    entries = re.findall(r'\{\s*(NID_\w+)\s*,\s*&(_EC_\w+)\.h', text[start:end])
    # An #if in the list gives some curves one entry for each build choice, with the same
    # data; the curve counts once.
    unique = []
    for entry in entries:
        if all(entry[0] != seen[0] for seen in unique):
            unique.append(entry)
    return data, unique


def zig_bytes(value):
    """A Zig string literal holding `value`."""
    return '"' + ''.join('\\x%02x' % b for b in value) + '"'


def main():
    if len(sys.argv) != 3:
        print('Usage: scripts/generate-ec-curves.py <openssl source folder> <output file>', file=sys.stderr)
        sys.exit(2)
    source, output = sys.argv[1], sys.argv[2]
    short, nid, oids = read_objects(source + '/include/openssl/obj_mac.h')
    data, entries = read_curves(source + '/crypto/ec/ec_curve.c')
    curves = []
    for nid_name, data_name in entries:
        key = nid_name[4:]
        # The Oakley curves have no object identifier, so their oid is empty, as OBJ_length gives 0.
        oid = oid_bytes(oids[key]) if key in oids else b''
        curves.append((short[key], nid[key], oid, data[data_name]))
    curves.sort(key=lambda curve: curve[0].encode())
    names = sorted(set(short.values()), key=lambda name: name.encode())
    lines = [
        '//',
        '// The elliptic curves node\'s crypto.getCurves lists, with their parameters and object',
        '// identifiers, and the short name of every OpenSSL object, which OBJ_sn2nid looks names up',
        '// in. Written by scripts/generate-ec-curves.py from OpenSSL 3.5.10\'s crypto/ec/ec_curve.c and',
        '// include/openssl/obj_mac.h; run it again rather than editing this file.',
        '//',
        '',
        '//',
        '// Which field a curve is over: the integers modulo a prime, or the binary polynomials',
        '// modulo an irreducible polynomial.',
        '//',
        'pub const FieldKind = enum { prime, binary };',
        '',
        '//',
        '// One curve: y^2 = x^3 + ax + b over a prime field, or y^2 + xy = x^3 + ax^2 + b over a',
        '// binary field, with its base point (gx, gy) of order n and the cofactor. Each number is',
        '// big-endian, as long as the field\'s bytes; p is the prime or the reduction polynomial.',
        '//',
        'pub const Curve = struct {',
        '    //',
        '    // The short name OpenSSL gives the curve, which node takes as the curve\'s name.',
        '    //',
        '    name: []const u8,',
        '',
        '    //',
        '    // OpenSSL\'s number for the curve.',
        '    //',
        '    nid: u32,',
        '',
        '    //',
        '    // The DER content bytes of the curve\'s object identifier, empty for a curve that has none.',
        '    //',
        '    oid: []const u8,',
        '',
        '    //',
        '    // Which field the curve is over.',
        '    //',
        '    field: FieldKind,',
        '',
        '    //',
        '    // The number of points of the curve divided by n.',
        '    //',
        '    cofactor: u32,',
        '',
        '    //',
        '    // The prime, or the reduction polynomial of a binary field.',
        '    //',
        '    p: []const u8,',
        '',
        '    //',
        '    // The coefficients of the curve\'s equation.',
        '    //',
        '    a: []const u8,',
        '    b: []const u8,',
        '',
        '    //',
        '    // The base point.',
        '    //',
        '    gx: []const u8,',
        '    gy: []const u8,',
        '',
        '    //',
        '    // The order of the base point.',
        '    //',
        '    n: []const u8,',
        '};',
        '',
        '//',
        '// The curves, in the order getCurves gives their names.',
        '//',
        'pub const curves = [_]Curve{',
    ]
    for name, number, oid, values in curves:
        lines.append('    .{')
        lines.append('        .name = "%s",' % name)
        lines.append('        .nid = %d,' % number)
        lines.append('        .oid = %s,' % zig_bytes(oid))
        lines.append('        .field = .%s,' % values['field'])
        lines.append('        .cofactor = %d,' % values['cofactor'])
        for part in ('p', 'a', 'b', 'gx', 'gy', 'n'):
            lines.append('        .%s = %s,' % (part, zig_bytes(values[part])))
        lines.append('    },')
    lines += [
        '};',
        '',
        '//',
        '// The short name of every OpenSSL object, sorted by byte, which OBJ_sn2nid finds a name',
        '// among: node tells a name that names no object from one that names an object that is no',
        '// curve, with different errors.',
        '//',
        'pub const short_names = [_][]const u8{',
    ]
    lines += ['    "%s",' % name.replace('\\', '\\\\').replace('"', '\\"') for name in names]
    lines += ['};', '']
    open(output, 'w').write('\n'.join(lines))


main()
