// node:internal/globals/dom-exception: the DOMException global, as node gives it: an Error whose
// name, message and code are read through getters, with the legacy code of each name and the
// constants that name those codes. The runtime runs this module before the program's entry
// module when the program names DOMException, as docs/node-modules.md explains.

// The legacy code of each name that has one; any other name has the code 0.
const codes = {
  IndexSizeError: 1,
  HierarchyRequestError: 3,
  WrongDocumentError: 4,
  InvalidCharacterError: 5,
  NoModificationAllowedError: 7,
  NotFoundError: 8,
  NotSupportedError: 9,
  InvalidStateError: 11,
  SyntaxError: 12,
  InvalidModificationError: 13,
  NamespaceError: 14,
  InvalidAccessError: 15,
  TypeMismatchError: 17,
  SecurityError: 18,
  NetworkError: 19,
  AbortError: 20,
  URLMismatchError: 21,
  QuotaExceededError: 22,
  TimeoutError: 23,
  InvalidNodeTypeError: 24,
  DataCloneError: 25,
};

// The constants on DOMException and its prototype, each naming a legacy code.
const constants = [
  "INDEX_SIZE_ERR", "DOMSTRING_SIZE_ERR", "HIERARCHY_REQUEST_ERR", "WRONG_DOCUMENT_ERR",
  "INVALID_CHARACTER_ERR", "NO_DATA_ALLOWED_ERR", "NO_MODIFICATION_ALLOWED_ERR", "NOT_FOUND_ERR",
  "NOT_SUPPORTED_ERR", "INUSE_ATTRIBUTE_ERR", "INVALID_STATE_ERR", "SYNTAX_ERR",
  "INVALID_MODIFICATION_ERR", "NAMESPACE_ERR", "INVALID_ACCESS_ERR", "VALIDATION_ERR",
  "TYPE_MISMATCH_ERR", "SECURITY_ERR", "NETWORK_ERR", "ABORT_ERR", "URL_MISMATCH_ERR",
  "QUOTA_EXCEEDED_ERR", "TIMEOUT_ERR", "INVALID_NODE_TYPE_ERR", "DATA_CLONE_ERR",
];

// The name and message of each DOMException, kept away from the object so that only the
// getters read them.
const internals = new WeakMap();

function internalsOf(object, what) {
  const fields = internals.get(object);
  if (fields === undefined) {
    const error = new TypeError(`Value of "this" must be of DOMException`);
    error.code = "ERR_INVALID_THIS";
    throw error;
  }
  return fields[what];
}

export class DOMException extends Error {
  constructor(message = "", options = "Error") {
    super();
    let name = "Error";
    if (options !== null && typeof options === "object") {
      if ("cause" in options) {
        Object.defineProperty(this, "cause", {
          value: options.cause,
          writable: true,
          enumerable: false,
          configurable: true,
        });
      }
      if ("name" in options) {
        name = `${options.name}`;
      }
    } else if (options !== undefined) {
      name = `${options}`;
    }
    internals.set(this, { name, message: `${message}` });
    // The stack node gives starts with the name and the message, which the getters give.
    if (typeof this.stack === "string") {
      const newline = this.stack.indexOf("\n");
      const frames = newline === -1 ? "" : this.stack.slice(newline);
      Object.defineProperty(this, "stack", {
        value: `${name}: ${message}${frames}`,
        writable: true,
        enumerable: false,
        configurable: true,
      });
    }
  }

  get name() {
    return internalsOf(this, "name");
  }

  get message() {
    return internalsOf(this, "message");
  }

  get code() {
    return codes[internalsOf(this, "name")] ?? 0;
  }
}

Object.defineProperty(DOMException.prototype, Symbol.toStringTag, {
  value: "DOMException",
  configurable: true,
});
for (const property of ["name", "message", "code"]) {
  const descriptor = Object.getOwnPropertyDescriptor(DOMException.prototype, property);
  descriptor.enumerable = true;
  Object.defineProperty(DOMException.prototype, property, descriptor);
}
constants.forEach((constant, index) => {
  const descriptor = { value: index + 1, enumerable: true };
  Object.defineProperty(DOMException, constant, descriptor);
  Object.defineProperty(DOMException.prototype, constant, descriptor);
});

Object.defineProperty(globalThis, "DOMException", {
  value: DOMException,
  writable: true,
  enumerable: false,
  configurable: true,
});
