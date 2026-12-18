// node:https surface: the classes, the global agent and their relation to
// the http and net classes. TLS connections are not implemented yet, so
// no example opens one, as docs/http.md records.
import https from 'node:https';
import http from 'node:http';
import net from 'node:net';

console.log(Object.keys(https).join(','));
console.log(https.globalAgent.protocol, https.globalAgent.defaultPort);
console.log(new https.Agent() instanceof http.Agent);
console.log(new https.Server() instanceof net.Server);
console.log(typeof https.createServer, typeof https.request, typeof https.get);
console.log(https.Agent.name, https.Server.name, https.request.length);
const server = new https.Server();
console.log(server.requestTimeout, server.headersTimeout, server.requestCert);
console.log(server.rejectUnauthorized, server.ALPNProtocols.toString().length);
