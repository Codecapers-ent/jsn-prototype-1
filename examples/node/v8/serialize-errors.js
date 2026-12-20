// The errors node:v8's serialize and deserialize throw: values V8 cannot clone, detached and
// shared buffers, host objects with no writer, and data that is not valid or has an
// unsupported version.
import v8 from "node:v8";

const show = (run) => {
  try {
    console.log("ok", run());
  } catch (error) {
    console.log(error.name, error.message);
  }
};

show(() => v8.serialize(Symbol("x")));
show(() => v8.serialize(Promise.resolve()));
show(() => v8.serialize(new WeakMap()));
show(() => v8.serialize(new Proxy({}, {})));
show(() => v8.serialize((function () { return arguments; })(1)));
show(() => v8.serialize({ nested: [new WeakSet()] }));
show(() => new v8.Serializer().writeValue(new SharedArrayBuffer(1)));
const detached = new ArrayBuffer(2);
structuredClone(detached, { transfer: [detached] });
show(() => new v8.Serializer().writeValue(detached));
class Plain extends v8.Serializer {}
const plain = new Plain();
plain._setTreatArrayBufferViewsAsHostObjects(true);
show(() => plain.writeValue(new Uint8Array(1)));
class Custom extends v8.Serializer {
  _getDataCloneError(message) {
    return new RangeError(`custom: ${message}`);
  }
}
show(() => new Custom().writeValue(new WeakRef({})));

for (const hex of ["", "4902", "ff0a4902", "ff10", "ff0f6f", "ff0f5c01", "ff0f7501", "ff0f7001", "ff0f5222012800", "ff0f522201788003", "ff0f6f2201614902220161490300"]) {
  show(() => v8.deserialize(Buffer.from(hex, "hex")));
}
class Returns extends v8.Deserializer {
  _readHostObject() {
    return 1;
  }
}
show(() => {
  const reader = new Returns(Buffer.from("ff0f5c01", "hex"));
  reader.readHeader();
  return reader.readValue();
});
show(() => v8.deserialize(Buffer.from("ff0f5c0e01", "hex")));
