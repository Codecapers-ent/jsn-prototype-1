// node:dgram's surface: the module's keys, the Socket class and its prototype's
// methods with node's names and lengths, and a socket's own properties.
import dgram from 'node:dgram';
import EventEmitter from 'node:events';

console.log(Object.keys(dgram).join(','));
console.log(typeof dgram.createSocket, dgram.createSocket.name, dgram.createSocket.length);
console.log(typeof dgram.Socket, dgram.Socket.name, dgram.Socket.length);
console.log(Object.getPrototypeOf(dgram.Socket) === EventEmitter);
console.log(Object.getPrototypeOf(dgram.Socket.prototype) === EventEmitter.prototype);
const prototype = dgram.Socket.prototype;
// sendto, node's undocumented wrapper of send kept for its legacy dgram module, is left
// out of jsn as a legacy feature, so it is not printed.
for (const key of Reflect.ownKeys(prototype)) {
  if (key === 'sendto') {
    continue;
  }
  const value = prototype[key];
  if (typeof value === 'function') {
    const descriptor = Object.getOwnPropertyDescriptor(prototype, key);
    console.log(String(key), value.length, JSON.stringify(value.name), descriptor.enumerable, 'prototype' in value);
  }
}
const socket = dgram.createSocket('udp4');
console.log(socket instanceof dgram.Socket, socket instanceof EventEmitter);
console.log(Object.keys(socket).join(','));
console.log(socket.type, JSON.stringify(Object.getOwnPropertyDescriptor(socket, 'type')));
const six = new dgram.Socket({ type: 'udp6' });
console.log(six.type, six.listenerCount('message'));
const listening = dgram.createSocket('udp4', () => {});
console.log(listening.listenerCount('message'));
console.log(typeof socket[Symbol.asyncDispose]);
socket.close();
six.close();
listening.close();
