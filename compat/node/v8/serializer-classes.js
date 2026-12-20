// Behaviour: v8.Serializer and v8.Deserializer
//
// Writes a header, a value and raw numbers, then reads them back, with a subclass's own host
// objects.
//

import v8 from "node:v8"

class Out extends v8.Serializer { _writeHostObject(object) { this.writeUint32(object.length) } }
class In extends v8.Deserializer { _readHostObject() { return { length: this.readUint32() } } }
const out = new Out()
out._setTreatArrayBufferViewsAsHostObjects(true)
out.writeHeader()
out.writeValue([new Uint8Array(5), "x"])
out.writeUint64(1, 2)
const written = out.releaseBuffer()
console.log(written.toString("hex"))
const reader = new In(written)
console.log(reader.readHeader(), reader.getWireFormatVersion(), reader.readValue(), reader.readUint64())
