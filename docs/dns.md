# node:dns

`node:dns` and `node:dns/promises` resolve hostnames and DNS records.
Both modules are native Zig: `src/runtime/builtins/node-dns.zig` is a
faithful port of node's `lib/dns.js`, `lib/internal/dns/utils.js`,
`lib/internal/dns/callback_resolver.js` and
`lib/internal/dns/promises.js`, function by function, with the same
argument checks in the same order and the same errors.
`src/runtime/builtins/node-dns-core.zig` holds the DNS wire format:
building a query, reading a response with its name compression, and
decoding each record type. It allocates nothing and works in fixed
buffers. The platform layer sends one UDP datagram to a nameserver and
waits for the answer, through raw syscalls on Linux and the system
socket functions on macOS and Windows.

```mermaid
flowchart LR
    program["dns.resolve4('example.com', callback)"] --> glue["node-dns.zig<br>validation, queued task"]
    glue --> core["node-dns-core.zig<br>build the query"]
    core --> platform["platform dns_exchange<br>one UDP datagram"]
    platform --> server["nameserver"]
    server --> platform
    platform --> parse["node-dns-core.zig<br>read the response"]
    parse --> callback["callback(null, addresses)"]
```

## What a program gets

- `lookup` and `lookupService`, in callback and promise forms, with
  node's options: `family`, `hints` (`ADDRCONFIG`, `ALL`, `V4MAPPED`),
  `all`, `verbatim` and `order`, and `getDefaultResultOrder` /
  `setDefaultResultOrder`.
- `resolve` and the typed queries `resolve4`, `resolve6`, `resolveAny`,
  `resolveCaa`, `resolveCname`, `resolveMx`, `resolveNaptr`,
  `resolveNs`, `resolvePtr`, `resolveSoa`, `resolveSrv`, `resolveTlsa`
  and `resolveTxt`, with the `ttl` option on `resolve4` and `resolve6`.
- `reverse`, `getServers` and `setServers` on the default resolver,
  and the `Resolver` class with its `timeout`, `tries` and `maxTimeout`
  options, `cancel` and `setLocalAddress`.
- The error code constants, from `NODATA` to `CANCELLED`, and errors
  with node's `code`, `errno`, `syscall` and `hostname` properties.
- `dns.promises`, the same object `node:dns/promises` gives.

The default resolver reads its servers from the system resolver
configuration, `/etc/resolv.conf` on Linux and macOS. `lookup` reads
the hosts file first, then asks the system nameservers, as the system
resolver does. `setServers` does not change where `lookup` asks, as in
node, where `lookup` goes through the system resolver and the query
functions go through c-ares.

## Where jsn differs from node

- The work runs on the runtime's immediate queue, one query at a time,
  where node runs it on the thread pool and in c-ares. A callback or a
  promise settlement therefore comes after the current turn, as node's
  does, but a slow nameserver holds up the program while it answers,
  and several queries run one after another rather than together.
- `lookup` reads the hosts file and asks the nameservers itself,
  where node calls the system `getaddrinfo`. Name service switch
  modules beyond the hosts file and DNS, such as mDNS or LDAP, are not
  consulted, and search domains from the resolver configuration are
  not appended to a short name.
- A truncated UDP answer is read as far as its complete records reach.
  Node retries over TCP; jsn does not open a TCP connection yet.
- On Windows there is no resolver configuration file to read, so the
  default resolver starts with no servers until `setServers` names
  some. Node reads them from the system.
- `setLocalAddress` validates and keeps its addresses, but queries do
  not bind to them yet.
- The `perf_hooks` DNS observers and the `AsyncResource` binding node
  puts on its request objects are not there. The request objects
  themselves carry node's keys: `callback`, `family`, `hostname` and
  `oncomplete` for `lookup`, and `bindingName`, `callback`, `hostname`,
  `oncomplete` and `ttl` for a query.
