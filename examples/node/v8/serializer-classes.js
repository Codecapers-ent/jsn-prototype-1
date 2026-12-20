// node:v8's Serializer and Deserializer classes: their methods, a subclass that writes and
// reads its own host objects, transferred ArrayBuffers, the raw reads and writes, and the
// errors node throws.
import v8 from "node:v8";

for (const C of [v8.Serializer, v8.Deserializer, v8.DefaultSerializer, v8.DefaultDeserializer]) {
  console.log(C.name, C.length, Object.getOwnPropertyNames(C), Object.getOwnPropertyDescriptor(C, "prototype").writable);
  console.log(" ", Reflect.ownKeys(C.prototype).map((key) => {
    const descriptor = Object.getOwnPropertyDescriptor(C.prototype, key);
    return `${String(key)}/${descriptor.value.length}/${descriptor.enumerable}`;
  }).join(" "));
}

try {
  v8.Serializer();
} catch (error) {
  console.log(error.name, error.code, error.message);
}
try {
  new v8.Deserializer(1);
} catch (error) {
  console.log(error.name, error.code, error.message);
}

const serializer = new v8.Serializer();
console.log(serializer.writeHeader(), serializer.writeValue({ list: [1, 2] }), serializer.writeUint32(300));
serializer.writeUint64(1, 2);
serializer.writeDouble(1.5);
serializer.writeRawBytes(new Uint16Array([0x102]));
const written = serializer.releaseBuffer();
console.log(written.toString("hex"), serializer.releaseBuffer().length);

const deserializer = new v8.Deserializer(written);
console.log(Object.keys(deserializer), deserializer.getWireFormatVersion(), deserializer.readHeader(), deserializer.getWireFormatVersion());
console.log(deserializer.readValue(), deserializer.readUint32(), deserializer.readUint64(), deserializer.readDouble(), deserializer.readRawBytes(2));
for (const read of ["readUint32", "readUint64", "readDouble"]) {
  try {
    deserializer[read]();
  } catch (error) {
    console.log(error.name, error.message);
  }
}
try {
  deserializer.readRawBytes(1);
} catch (error) {
  console.log(error.name, error.message);
}

class PointSerializer extends v8.Serializer {
  _writeHostObject(object) {
    this.writeUint32(object.x);
    this.writeUint32(object.y);
  }
}
class PointDeserializer extends v8.Deserializer {
  _readHostObject() {
    return { x: this.readUint32(), y: this.readUint32(), host: true };
  }
}
const points = new PointSerializer();
points._setTreatArrayBufferViewsAsHostObjects(true);
points.writeHeader();
points.writeValue([{ x: 1, y: 2 }, new Uint8Array([7, 8])].map((value, index) => (index === 1 ? Object.assign(value, { x: 3, y: 4 }) : value)));
const pointBytes = points.releaseBuffer();
console.log(pointBytes.toString("hex"));
const pointReader = new PointDeserializer(pointBytes);
pointReader.readHeader();
console.log(pointReader.readValue());

const transferred = new ArrayBuffer(4);
const transfer = new v8.Serializer();
transfer.transferArrayBuffer(7, transferred);
transfer.writeHeader();
transfer.writeValue({ buffer: transferred, view: new Uint8Array(transferred, 1, 2) });
const transferBytes = transfer.releaseBuffer();
console.log(transferBytes.toString("hex"));
const receiving = new v8.Deserializer(transferBytes);
const target = new ArrayBuffer(4);
receiving.transferArrayBuffer(7, target);
receiving.readHeader();
const received = receiving.readValue();
console.log(received.buffer === target, received.view.buffer === target, received.view.byteOffset, received.view.length);
try {
  transfer.transferArrayBuffer(1, new Uint8Array(1));
} catch (error) {
  console.log(error.name, error.code, error.message);
}
try {
  receiving.transferArrayBuffer(1, {});
} catch (error) {
  console.log(error.name, error.code, error.message);
}
try {
  transfer.writeRawBytes([1]);
} catch (error) {
  console.log(error.name, error.code, error.message);
}
