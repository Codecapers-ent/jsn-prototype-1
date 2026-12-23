//
// Implements node:crypto's DiffieHellman and DiffieHellmanGroup classes and createDiffieHellman,
// createDiffieHellmanGroup and getDiffieHellman, as a translation of node's
// lib/internal/crypto/diffiehellman.js (DiffieHellman, DiffieHellmanGroup, dhGenerateKeys,
// dhComputeSecret, dhGetPrime, dhGetGenerator, dhGetPublicKey, dhGetPrivateKey, setPublicKey,
// setPrivateKey and encode) over a native translation of what its internalBinding('crypto')
// handles do: src/crypto/crypto_dh.cc (New, DiffieHellmanGroup, GenerateKeys, the getters,
// ComputeSecret, SetPublicKey, SetPrivateKey and Check), node's DHPointer in deps/ncrypto, and
// the OpenSSL 3.5 code those call (DH key generation in crypto/dh/dh_key.c, parameter
// generation in crypto/dh/dh_gen.c, the named groups of crypto/ffc/ffc_dh.c and the private key
// range of crypto/ffc/ffc_key_generate.c). The numbers are worked out by
// node-crypto-bignum.zig. docs/crypto.md explains it.
//
// A DiffieHellman object holds its handle under the module's kHandle symbol, as node's does, and
// the handle, an instance of the binding's DiffieHellman or DiffieHellmanGroup class, keeps the
// prime, generator and keys in a record the module's dhHandles WeakMap holds for it.
//
// Departure: node's getDiffieHellman also takes the groups 'modp1', 'modp2' and 'modp5', which
// node's documentation calls deprecated. CLAUDE.md leaves out deprecated features, so jsn gives
// them the ERR_CRYPTO_UNKNOWN_DH_GROUP error any unknown name gets. docs/scope.md lists them.
//

const std = @import("std");
const bignum = @import("node-crypto-bignum.zig");
const crypto = @import("node-crypto.zig");
const crypto_prime = @import("node-crypto-prime.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const operators = @import("../operators.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const symbol = @import("../symbol.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const attribute = property_table.attribute;
const Allocator = std.mem.Allocator;
const Managed = std.math.big.int.Managed;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const undefined_value = value_module.undefined_value;

//
// The generator node uses when none is given, DH_GENERATOR in diffiehellman.js.
//
pub const dh_generator = 2;

//
// OpenSSL's OPENSSL_DH_MAX_MODULUS_BITS: the largest prime, in bits, it generates keys or
// parameters for or computes a secret with.
//
pub const max_modulus_bits = 10000;

//
// OpenSSL's DH_MIN_MODULUS_BITS: the smallest prime, in bits, it generates keys or parameters
// for or computes a secret with.
//
pub const min_modulus_bits = 512;

//
// OpenSSL's OPENSSL_DH_CHECK_MAX_MODULUS_BITS: the largest prime, in bits, node's parameter
// check looks at; a larger one makes the check fail.
//
pub const check_max_modulus_bits = 32768;

//
// The bits node's DHPointer::CheckResult and OpenSSL's DH_check give for each problem with a
// prime and generator, which verifyError holds.
//
pub const CheckCode = struct {
    //
    // The prime is not prime.
    //
    pub const p_not_prime: u32 = 0x01;

    //
    // (p - 1) / 2 is not prime.
    //
    pub const p_not_safe_prime: u32 = 0x02;

    //
    // The generator is not 2 to p - 2, or does not generate the subgroup of order q.
    //
    pub const not_suitable_generator: u32 = 0x08;

    //
    // q is not prime.
    //
    pub const q_not_prime: u32 = 0x10;

    //
    // q is not below p, or does not divide p - 1.
    //
    pub const invalid_q: u32 = 0x20;

    //
    // The prime has fewer than 512 bits.
    //
    pub const modulus_too_small: u32 = 0x80;

    //
    // The prime has more than 10000 bits.
    //
    pub const modulus_too_large: u32 = 0x100;
};

//
// One of OpenSSL's named finite field groups, the dh_named_groups table of
// crypto/ffc/ffc_dh.c. OpenSSL recognizes a prime and generator that match one, which gives it a
// subgroup order and a private key length and spares it the parameter check. For the safe prime
// groups the subgroup order is (p - 1) / 2 and the generator 2.
//
pub const NamedGroup = struct {
    //
    // OpenSSL's name for the group.
    //
    name: []const u8,

    //
    // The prime, as hexadecimal digits.
    //
    prime: []const u8,

    //
    // The generator, as hexadecimal digits, or null for 2.
    //
    generator: ?[]const u8 = null,

    //
    // The subgroup order, as hexadecimal digits, or null for (p - 1) / 2.
    //
    order: ?[]const u8 = null,

    //
    // The private key length, in bits, OpenSSL gives the group, or 0 for none, when the private
    // key length is twice the security strength of the prime.
    //
    key_length: u32,
};

//
// One of the groups getDiffieHellman takes, the names node's DHPointer::FindGroup and
// GetOpenSSLDhGroupName know, with the OpenSSL group and the private key length node's
// GetDhGroupPrivateBits gives it.
//
pub const NodeGroup = struct {
    //
    // node's name for the group, matched without regard to case.
    //
    name: []const u8,

    //
    // The OpenSSL group whose prime it uses.
    //
    group: *const NamedGroup,

    //
    // The length, in bits, of the private keys generateKeys makes for the group.
    //
    private_bits: u32,
};

//
// The prime of OpenSSL's named group modp_1536, as hexadecimal digits.
//
const modp_1536_prime =
    "ffffffffffffffffc90fdaa22168c234c4c6628b80dc1cd129024e088a67cc74020bbea63b139b22514a08798e3404dd" ++
    "ef9519b3cd3a431b302b0a6df25f14374fe1356d6d51c245e485b576625e7ec6f44c42e9a637ed6b0bff5cb6f406b7ed" ++
    "ee386bfb5a899fa5ae9f24117c4b1fe649286651ece45b3dc2007cb8a163bf0598da48361c55d39a69163fa8fd24cf5f" ++
    "83655d23dca3ad961c62f356208552bb9ed529077096966d670c354e4abc9804f1746c08ca237327ffffffffffffffff";

//
// The prime of OpenSSL's named group modp_2048, as hexadecimal digits.
//
const modp_2048_prime =
    "ffffffffffffffffc90fdaa22168c234c4c6628b80dc1cd129024e088a67cc74020bbea63b139b22514a08798e3404dd" ++
    "ef9519b3cd3a431b302b0a6df25f14374fe1356d6d51c245e485b576625e7ec6f44c42e9a637ed6b0bff5cb6f406b7ed" ++
    "ee386bfb5a899fa5ae9f24117c4b1fe649286651ece45b3dc2007cb8a163bf0598da48361c55d39a69163fa8fd24cf5f" ++
    "83655d23dca3ad961c62f356208552bb9ed529077096966d670c354e4abc9804f1746c08ca18217c32905e462e36ce3b" ++
    "e39e772c180e86039b2783a2ec07a28fb5c55df06f4c52c9de2bcbf6955817183995497cea956ae515d2261898fa0510" ++
    "15728e5a8aacaa68ffffffffffffffff";

//
// The prime of OpenSSL's named group modp_3072, as hexadecimal digits.
//
const modp_3072_prime =
    "ffffffffffffffffc90fdaa22168c234c4c6628b80dc1cd129024e088a67cc74020bbea63b139b22514a08798e3404dd" ++
    "ef9519b3cd3a431b302b0a6df25f14374fe1356d6d51c245e485b576625e7ec6f44c42e9a637ed6b0bff5cb6f406b7ed" ++
    "ee386bfb5a899fa5ae9f24117c4b1fe649286651ece45b3dc2007cb8a163bf0598da48361c55d39a69163fa8fd24cf5f" ++
    "83655d23dca3ad961c62f356208552bb9ed529077096966d670c354e4abc9804f1746c08ca18217c32905e462e36ce3b" ++
    "e39e772c180e86039b2783a2ec07a28fb5c55df06f4c52c9de2bcbf6955817183995497cea956ae515d2261898fa0510" ++
    "15728e5a8aaac42dad33170d04507a33a85521abdf1cba64ecfb850458dbef0a8aea71575d060c7db3970f85a6e1e4c7" ++
    "abf5ae8cdb0933d71e8c94e04a25619dcee3d2261ad2ee6bf12ffa06d98a0864d87602733ec86a64521f2b18177b200c" ++
    "bbe117577a615d6c770988c0bad946e208e24fa074e5ab3143db5bfce0fd108e4b82d120a93ad2caffffffffffffffff";

//
// The prime of OpenSSL's named group modp_4096, as hexadecimal digits.
//
const modp_4096_prime =
    "ffffffffffffffffc90fdaa22168c234c4c6628b80dc1cd129024e088a67cc74020bbea63b139b22514a08798e3404dd" ++
    "ef9519b3cd3a431b302b0a6df25f14374fe1356d6d51c245e485b576625e7ec6f44c42e9a637ed6b0bff5cb6f406b7ed" ++
    "ee386bfb5a899fa5ae9f24117c4b1fe649286651ece45b3dc2007cb8a163bf0598da48361c55d39a69163fa8fd24cf5f" ++
    "83655d23dca3ad961c62f356208552bb9ed529077096966d670c354e4abc9804f1746c08ca18217c32905e462e36ce3b" ++
    "e39e772c180e86039b2783a2ec07a28fb5c55df06f4c52c9de2bcbf6955817183995497cea956ae515d2261898fa0510" ++
    "15728e5a8aaac42dad33170d04507a33a85521abdf1cba64ecfb850458dbef0a8aea71575d060c7db3970f85a6e1e4c7" ++
    "abf5ae8cdb0933d71e8c94e04a25619dcee3d2261ad2ee6bf12ffa06d98a0864d87602733ec86a64521f2b18177b200c" ++
    "bbe117577a615d6c770988c0bad946e208e24fa074e5ab3143db5bfce0fd108e4b82d120a92108011a723c12a787e6d7" ++
    "88719a10bdba5b2699c327186af4e23c1a946834b6150bda2583e9ca2ad44ce8dbbbc2db04de8ef92e8efc141fbecaa6" ++
    "287c59474e6bc05d99b2964fa090c3a2233ba186515be7ed1f612970cee2d7afb81bdd762170481cd0069127d5b05aa9" ++
    "93b4ea988d8fddc186ffb7dc90a6c08f4df435c934063199ffffffffffffffff";

//
// The prime of OpenSSL's named group modp_6144, as hexadecimal digits.
//
const modp_6144_prime =
    "ffffffffffffffffc90fdaa22168c234c4c6628b80dc1cd129024e088a67cc74020bbea63b139b22514a08798e3404dd" ++
    "ef9519b3cd3a431b302b0a6df25f14374fe1356d6d51c245e485b576625e7ec6f44c42e9a637ed6b0bff5cb6f406b7ed" ++
    "ee386bfb5a899fa5ae9f24117c4b1fe649286651ece45b3dc2007cb8a163bf0598da48361c55d39a69163fa8fd24cf5f" ++
    "83655d23dca3ad961c62f356208552bb9ed529077096966d670c354e4abc9804f1746c08ca18217c32905e462e36ce3b" ++
    "e39e772c180e86039b2783a2ec07a28fb5c55df06f4c52c9de2bcbf6955817183995497cea956ae515d2261898fa0510" ++
    "15728e5a8aaac42dad33170d04507a33a85521abdf1cba64ecfb850458dbef0a8aea71575d060c7db3970f85a6e1e4c7" ++
    "abf5ae8cdb0933d71e8c94e04a25619dcee3d2261ad2ee6bf12ffa06d98a0864d87602733ec86a64521f2b18177b200c" ++
    "bbe117577a615d6c770988c0bad946e208e24fa074e5ab3143db5bfce0fd108e4b82d120a92108011a723c12a787e6d7" ++
    "88719a10bdba5b2699c327186af4e23c1a946834b6150bda2583e9ca2ad44ce8dbbbc2db04de8ef92e8efc141fbecaa6" ++
    "287c59474e6bc05d99b2964fa090c3a2233ba186515be7ed1f612970cee2d7afb81bdd762170481cd0069127d5b05aa9" ++
    "93b4ea988d8fddc186ffb7dc90a6c08f4df435c93402849236c3fab4d27c7026c1d4dcb2602646dec9751e763dba37bd" ++
    "f8ff9406ad9e530ee5db382f413001aeb06a53ed9027d831179727b0865a8918da3edbebcf9b14ed44ce6cbaced4bb1b" ++
    "db7f1447e6cc254b332051512bd7af426fb8f401378cd2bf5983ca01c64b92ecf032ea15d1721d03f482d7ce6e74fef6" ++
    "d55e702f46980c82b5a84031900b1c9e59e7c97fbec7e8f323a97a7e36cc88be0f1d45b7ff585ac54bd407b22b4154aa" ++
    "cc8f6d7ebf48e1d814cc5ed20f8037e0a79715eef29be32806a1d58bb7c5da76f550aa3d8a1fbff0eb19ccb1a313d55c" ++
    "da56c9ec2ef29632387fe8d76e3c0468043e8f663f4860ee12bf2d5b0b7474d6e694f91e6dcc4024ffffffffffffffff";

//
// The prime of OpenSSL's named group modp_8192, as hexadecimal digits.
//
const modp_8192_prime =
    "ffffffffffffffffc90fdaa22168c234c4c6628b80dc1cd129024e088a67cc74020bbea63b139b22514a08798e3404dd" ++
    "ef9519b3cd3a431b302b0a6df25f14374fe1356d6d51c245e485b576625e7ec6f44c42e9a637ed6b0bff5cb6f406b7ed" ++
    "ee386bfb5a899fa5ae9f24117c4b1fe649286651ece45b3dc2007cb8a163bf0598da48361c55d39a69163fa8fd24cf5f" ++
    "83655d23dca3ad961c62f356208552bb9ed529077096966d670c354e4abc9804f1746c08ca18217c32905e462e36ce3b" ++
    "e39e772c180e86039b2783a2ec07a28fb5c55df06f4c52c9de2bcbf6955817183995497cea956ae515d2261898fa0510" ++
    "15728e5a8aaac42dad33170d04507a33a85521abdf1cba64ecfb850458dbef0a8aea71575d060c7db3970f85a6e1e4c7" ++
    "abf5ae8cdb0933d71e8c94e04a25619dcee3d2261ad2ee6bf12ffa06d98a0864d87602733ec86a64521f2b18177b200c" ++
    "bbe117577a615d6c770988c0bad946e208e24fa074e5ab3143db5bfce0fd108e4b82d120a92108011a723c12a787e6d7" ++
    "88719a10bdba5b2699c327186af4e23c1a946834b6150bda2583e9ca2ad44ce8dbbbc2db04de8ef92e8efc141fbecaa6" ++
    "287c59474e6bc05d99b2964fa090c3a2233ba186515be7ed1f612970cee2d7afb81bdd762170481cd0069127d5b05aa9" ++
    "93b4ea988d8fddc186ffb7dc90a6c08f4df435c93402849236c3fab4d27c7026c1d4dcb2602646dec9751e763dba37bd" ++
    "f8ff9406ad9e530ee5db382f413001aeb06a53ed9027d831179727b0865a8918da3edbebcf9b14ed44ce6cbaced4bb1b" ++
    "db7f1447e6cc254b332051512bd7af426fb8f401378cd2bf5983ca01c64b92ecf032ea15d1721d03f482d7ce6e74fef6" ++
    "d55e702f46980c82b5a84031900b1c9e59e7c97fbec7e8f323a97a7e36cc88be0f1d45b7ff585ac54bd407b22b4154aa" ++
    "cc8f6d7ebf48e1d814cc5ed20f8037e0a79715eef29be32806a1d58bb7c5da76f550aa3d8a1fbff0eb19ccb1a313d55c" ++
    "da56c9ec2ef29632387fe8d76e3c0468043e8f663f4860ee12bf2d5b0b7474d6e694f91e6dbe115974a3926f12fee5e4" ++
    "38777cb6a932df8cd8bec4d073b931ba3bc832b68d9dd300741fa7bf8afc47ed2576f6936ba424663aab639c5ae4f568" ++
    "3423b4742bf1c978238f16cbe39d652de3fdb8befc848ad922222e04a4037c0713eb57a81a23f0c73473fc646cea306b" ++
    "4bcbc8862f8385ddfa9d4b7fa2c087e879683303ed5bdd3a062b3cf5b3a278a66d2a13f83f44f82ddf310ee074ab6a36" ++
    "4597e899a0255dc164f31cc50846851df9ab48195ded7ea1b1d510bd7ee74d73faf36bc31ecfa268359046f4eb879f92" ++
    "4009438b481c6cd7889a002ed5ee382bc9190da6fc026e479558e4475677e9aa9e3050e2765694dfc81f56e880b96e71" ++
    "60c980dd98edd3dfffffffffffffffff";

//
// The prime of OpenSSL's named group ffdhe2048, as hexadecimal digits.
//
const ffdhe2048_prime =
    "ffffffffffffffffadf85458a2bb4a9aafdc5620273d3cf1d8b9c583ce2d3695a9e13641146433fbcc939dce249b3ef9" ++
    "7d2fe363630c75d8f681b202aec4617ad3df1ed5d5fd65612433f51f5f066ed0856365553ded1af3b557135e7f57c935" ++
    "984f0c70e0e68b77e2a689daf3efe8721df158a136ade73530acca4f483a797abc0ab182b324fb61d108a94bb2c8e3fb" ++
    "b96adab760d7f4681d4f42a3de394df4ae56ede76372bb190b07a7c8ee0a6d709e02fce1cdf7e2ecc03404cd28342f61" ++
    "9172fe9ce98583ff8e4f1232eef28183c3fe3b1b4c6fad733bb5fcbc2ec22005c58ef1837d1683b2c6f34a26c1b2effa" ++
    "886b423861285c97ffffffffffffffff";

//
// The prime of OpenSSL's named group ffdhe3072, as hexadecimal digits.
//
const ffdhe3072_prime =
    "ffffffffffffffffadf85458a2bb4a9aafdc5620273d3cf1d8b9c583ce2d3695a9e13641146433fbcc939dce249b3ef9" ++
    "7d2fe363630c75d8f681b202aec4617ad3df1ed5d5fd65612433f51f5f066ed0856365553ded1af3b557135e7f57c935" ++
    "984f0c70e0e68b77e2a689daf3efe8721df158a136ade73530acca4f483a797abc0ab182b324fb61d108a94bb2c8e3fb" ++
    "b96adab760d7f4681d4f42a3de394df4ae56ede76372bb190b07a7c8ee0a6d709e02fce1cdf7e2ecc03404cd28342f61" ++
    "9172fe9ce98583ff8e4f1232eef28183c3fe3b1b4c6fad733bb5fcbc2ec22005c58ef1837d1683b2c6f34a26c1b2effa" ++
    "886b4238611fcfdcde355b3b6519035bbc34f4def99c023861b46fc9d6e6c9077ad91d2691f7f7ee598cb0fac186d91c" ++
    "aefe130985139270b4130c93bc437944f4fd4452e2d74dd364f2e21e71f54bff5cae82ab9c9df69ee86d2bc522363a0d" ++
    "abc521979b0deada1dbf9a42d5c4484e0abcd06bfa53ddef3c1b20ee3fd59d7c25e41d2b66c62e37ffffffffffffffff";

//
// The prime of OpenSSL's named group ffdhe4096, as hexadecimal digits.
//
const ffdhe4096_prime =
    "ffffffffffffffffadf85458a2bb4a9aafdc5620273d3cf1d8b9c583ce2d3695a9e13641146433fbcc939dce249b3ef9" ++
    "7d2fe363630c75d8f681b202aec4617ad3df1ed5d5fd65612433f51f5f066ed0856365553ded1af3b557135e7f57c935" ++
    "984f0c70e0e68b77e2a689daf3efe8721df158a136ade73530acca4f483a797abc0ab182b324fb61d108a94bb2c8e3fb" ++
    "b96adab760d7f4681d4f42a3de394df4ae56ede76372bb190b07a7c8ee0a6d709e02fce1cdf7e2ecc03404cd28342f61" ++
    "9172fe9ce98583ff8e4f1232eef28183c3fe3b1b4c6fad733bb5fcbc2ec22005c58ef1837d1683b2c6f34a26c1b2effa" ++
    "886b4238611fcfdcde355b3b6519035bbc34f4def99c023861b46fc9d6e6c9077ad91d2691f7f7ee598cb0fac186d91c" ++
    "aefe130985139270b4130c93bc437944f4fd4452e2d74dd364f2e21e71f54bff5cae82ab9c9df69ee86d2bc522363a0d" ++
    "abc521979b0deada1dbf9a42d5c4484e0abcd06bfa53ddef3c1b20ee3fd59d7c25e41d2b669e1ef16e6f52c3164df4fb" ++
    "7930e9e4e58857b6ac7d5f42d69f6d187763cf1d5503400487f55ba57e31cc7a7135c886efb4318aed6a1e012d9e6832" ++
    "a907600a918130c46dc778f971ad0038092999a333cb8b7a1a1db93d7140003c2a4ecea9f98d0acc0a8291cdcec97dcf" ++
    "8ec9b55a7f88a46b4db5a851f44182e1c68a007e5e655f6affffffffffffffff";

//
// The prime of OpenSSL's named group ffdhe6144, as hexadecimal digits.
//
const ffdhe6144_prime =
    "ffffffffffffffffadf85458a2bb4a9aafdc5620273d3cf1d8b9c583ce2d3695a9e13641146433fbcc939dce249b3ef9" ++
    "7d2fe363630c75d8f681b202aec4617ad3df1ed5d5fd65612433f51f5f066ed0856365553ded1af3b557135e7f57c935" ++
    "984f0c70e0e68b77e2a689daf3efe8721df158a136ade73530acca4f483a797abc0ab182b324fb61d108a94bb2c8e3fb" ++
    "b96adab760d7f4681d4f42a3de394df4ae56ede76372bb190b07a7c8ee0a6d709e02fce1cdf7e2ecc03404cd28342f61" ++
    "9172fe9ce98583ff8e4f1232eef28183c3fe3b1b4c6fad733bb5fcbc2ec22005c58ef1837d1683b2c6f34a26c1b2effa" ++
    "886b4238611fcfdcde355b3b6519035bbc34f4def99c023861b46fc9d6e6c9077ad91d2691f7f7ee598cb0fac186d91c" ++
    "aefe130985139270b4130c93bc437944f4fd4452e2d74dd364f2e21e71f54bff5cae82ab9c9df69ee86d2bc522363a0d" ++
    "abc521979b0deada1dbf9a42d5c4484e0abcd06bfa53ddef3c1b20ee3fd59d7c25e41d2b669e1ef16e6f52c3164df4fb" ++
    "7930e9e4e58857b6ac7d5f42d69f6d187763cf1d5503400487f55ba57e31cc7a7135c886efb4318aed6a1e012d9e6832" ++
    "a907600a918130c46dc778f971ad0038092999a333cb8b7a1a1db93d7140003c2a4ecea9f98d0acc0a8291cdcec97dcf" ++
    "8ec9b55a7f88a46b4db5a851f44182e1c68a007e5e0dd9020bfd64b645036c7a4e677d2c38532a3a23ba4442caf53ea6" ++
    "3bb454329b7624c8917bdd64b1c0fd4cb38e8c334c701c3acdad0657fccfec719b1f5c3e4e46041f388147fb4cfdb477" ++
    "a52471f7a9a96910b855322edb6340d8a00ef092350511e30abec1fff9e3a26e7fb29f8c183023c3587e38da0077d9b4" ++
    "763e4e4b94b2bbc194c6651e77caf992eeaac0232a281bf6b3a739c1226116820ae8db5847a67cbef9c9091b462d538c" ++
    "d72b03746ae77f5e62292c311562a846505dc82db854338ae49f5235c95b91178ccf2dd5cacef403ec9d1810c6272b04" ++
    "5b3b71f9dc6b80d63fdd4a8e9adb1e6962a69526d43161c1a41d570d7938dad4a40e329cd0e40e65ffffffffffffffff";

//
// The prime of OpenSSL's named group ffdhe8192, as hexadecimal digits.
//
const ffdhe8192_prime =
    "ffffffffffffffffadf85458a2bb4a9aafdc5620273d3cf1d8b9c583ce2d3695a9e13641146433fbcc939dce249b3ef9" ++
    "7d2fe363630c75d8f681b202aec4617ad3df1ed5d5fd65612433f51f5f066ed0856365553ded1af3b557135e7f57c935" ++
    "984f0c70e0e68b77e2a689daf3efe8721df158a136ade73530acca4f483a797abc0ab182b324fb61d108a94bb2c8e3fb" ++
    "b96adab760d7f4681d4f42a3de394df4ae56ede76372bb190b07a7c8ee0a6d709e02fce1cdf7e2ecc03404cd28342f61" ++
    "9172fe9ce98583ff8e4f1232eef28183c3fe3b1b4c6fad733bb5fcbc2ec22005c58ef1837d1683b2c6f34a26c1b2effa" ++
    "886b4238611fcfdcde355b3b6519035bbc34f4def99c023861b46fc9d6e6c9077ad91d2691f7f7ee598cb0fac186d91c" ++
    "aefe130985139270b4130c93bc437944f4fd4452e2d74dd364f2e21e71f54bff5cae82ab9c9df69ee86d2bc522363a0d" ++
    "abc521979b0deada1dbf9a42d5c4484e0abcd06bfa53ddef3c1b20ee3fd59d7c25e41d2b669e1ef16e6f52c3164df4fb" ++
    "7930e9e4e58857b6ac7d5f42d69f6d187763cf1d5503400487f55ba57e31cc7a7135c886efb4318aed6a1e012d9e6832" ++
    "a907600a918130c46dc778f971ad0038092999a333cb8b7a1a1db93d7140003c2a4ecea9f98d0acc0a8291cdcec97dcf" ++
    "8ec9b55a7f88a46b4db5a851f44182e1c68a007e5e0dd9020bfd64b645036c7a4e677d2c38532a3a23ba4442caf53ea6" ++
    "3bb454329b7624c8917bdd64b1c0fd4cb38e8c334c701c3acdad0657fccfec719b1f5c3e4e46041f388147fb4cfdb477" ++
    "a52471f7a9a96910b855322edb6340d8a00ef092350511e30abec1fff9e3a26e7fb29f8c183023c3587e38da0077d9b4" ++
    "763e4e4b94b2bbc194c6651e77caf992eeaac0232a281bf6b3a739c1226116820ae8db5847a67cbef9c9091b462d538c" ++
    "d72b03746ae77f5e62292c311562a846505dc82db854338ae49f5235c95b91178ccf2dd5cacef403ec9d1810c6272b04" ++
    "5b3b71f9dc6b80d63fdd4a8e9adb1e6962a69526d43161c1a41d570d7938dad4a40e329ccff46aaa36ad004cf600c838" ++
    "1e425a31d951ae64fdb23fcec9509d43687feb69edd1cc5e0b8cc3bdf64b10ef86b63142a3ab8829555b2f747c932665" ++
    "cb2c0f1cc01bd70229388839d2af05e454504ac78b7582822846c0ba35c35f5c59160cc046fd8251541fc68c9c86b022" ++
    "bb7099876a460e7451a8a93109703fee1c217e6c3826e52c51aa691e0e423cfc99e9e31650c1217b624816cdad9a95f9" ++
    "d5b8019488d9c0a0a1fe3075a577e23183f81d4a3f2fa4571efc8ce0ba8a4fe8b6855dfe72b0a66eded2fbabfbe58a30" ++
    "fafabe1c5d71a87e2f741ef8c1fe86fea6bbfde530677f0d97d11d49f7a8443d0822e506a9f4614e011e2a94838ff88c" ++
    "d68c8bb7c5c6424cffffffffffffffff";

//
// The prime of OpenSSL's named group dh_1024_160, as hexadecimal digits.
//
const dh_1024_160_prime =
    "b10b8f96a080e01dde92de5eae5d54ec52c99fbcfb06a3c69a6a9dca52d23b616073e28675a23d189838ef1e2ee652c0" ++
    "13ecb4aea906112324975c3cd49b83bfaccbdd7d90c4bd7098488e9c219a73724effd6fae5644738faa31a4ff55bccc0" ++
    "a151af5f0dc8b4bd45bf37df365c1a65e68cfda76d4da708df1fb2bc2e4a4371";

//
// The generator of OpenSSL's named group dh_1024_160.
//
const dh_1024_160_generator =
    "a4d1cbd5c3fd34126765a442efb99905f8104dd258ac507fd6406cff14266d31266fea1e5c41564b777e690f5504f213" ++
    "160217b4b01b886a5e91547f9e2749f4d7fbd7d3b9a92ee1909d0d2263f80a76a6a24c087a091f531dbf0a0169b6a28a" ++
    "d662a4d18e73afa32d779d5918d08bc8858f4dcef97c2a24855e6eeb22b3b2e5";

//
// The subgroup order q of OpenSSL's named group dh_1024_160.
//
const dh_1024_160_order =
    "f518aa8781a8df278aba4e7d64b7cb9d49462353";

//
// The prime of OpenSSL's named group dh_2048_224, as hexadecimal digits.
//
const dh_2048_224_prime =
    "ad107e1e9123a9d0d660faa79559c51fa20d64e5683b9fd1b54b1597b61d0a75e6fa141df95a56dbaf9a3c407ba1df15" ++
    "eb3d688a309c180e1de6b85a1274a0a66d3f8152ad6ac2129037c9edefda4df8d91e8fef55b7394b7ad5b7d0b6c12207" ++
    "c9f98d11ed34dbf6c6ba0b2c8bbc27be6a00e0a0b9c49708b3bf8a317091883681286130bc8985db1602e714415d9330" ++
    "278273c7de31efdc7310f7121fd5a07415987d9adc0a486dcdf93acc44328387315d75e198c641a480cd86a1b9e587e8" ++
    "be60e69cc928b2b9c52172e413042e9b23f10b0e16e79763c9b53dcf4ba80a29e3fb73c16b8e75b97ef363e2ffa31f71" ++
    "cf9de5384e71b81c0ac4dffe0c10e64f";

//
// The generator of OpenSSL's named group dh_2048_224.
//
const dh_2048_224_generator =
    "ac4032ef4f2d9ae39df30b5c8ffdac506cdebe7b89998caf74866a08cfe4ffe3a6824a4e10b9a6f0dd921f01a70c4afa" ++
    "ab739d7700c29f52c57db17c620a8652be5e9001a8d66ad7c17669101999024af4d027275ac1348bb8a762d0521bc98a" ++
    "e247150422ea1ed409939d54da7460cdb5f6c6b250717cbef180eb34118e98d119529a45d6f834566e3025e316a330ef" ++
    "bb77a86f0c1ab15b051ae3d428c8f8acb70a8137150b8eeb10e183edd19963ddd9e263e4770589ef6aa21e7f5f2ff381" ++
    "b539cce3409d13cd566afbb48d6c019181e1bcfe94b30269edfe72fe9b6aa4bd7b5a0f1c71cfff4c19c418e1f6ec0179" ++
    "81bc087f2a7065b384b890d3191f2bfa";

//
// The subgroup order q of OpenSSL's named group dh_2048_224.
//
const dh_2048_224_order =
    "801c0d34c58d93fe997177101f80535a4738cebcbf389a99b36371eb";

//
// The prime of OpenSSL's named group dh_2048_256, as hexadecimal digits.
//
const dh_2048_256_prime =
    "87a8e61db4b6663cffbbd19c651959998ceef608660dd0f25d2ceed4435e3b00e00df8f1d61957d4faf7df4561b2aa30" ++
    "16c3d91134096faa3bf4296d830e9a7c209e0c6497517abd5a8a9d306bcf67ed91f9e6725b4758c022e0b1ef4275bf7b" ++
    "6c5bfc11d45f9088b941f54eb1e59bb8bc39a0bf12307f5c4fdb70c581b23f76b63acae1caa6b7902d52526735488a0e" ++
    "f13c6d9a51bfa4ab3ad8347796524d8ef6a167b5a41825d967e144e5140564251ccacb83e6b486f6b3ca3f7971506026" ++
    "c0b857f689962856ded4010abd0be621c3a3960a54e710c375f26375d7014103a4b54330c198af126116d2276e11715f" ++
    "693877fad7ef09cadb094ae91e1a1597";

//
// The generator of OpenSSL's named group dh_2048_256.
//
const dh_2048_256_generator =
    "3fb32c9b73134d0b2e77506660edbd484ca7b18f21ef205407f4793a1a0ba12510dbc15077be463fff4fed4aac0bb555" ++
    "be3a6c1b0c6b47b1bc3773bf7e8c6f62901228f8c28cbb18a55ae31341000a650196f931c77a57f2ddf463e5e9ec144b" ++
    "777de62aaab8a8628ac376d282d6ed3864e67982428ebc831d14348f6f2f9193b5045af2767164e1dfc967c1fb3f2e55" ++
    "a4bd1bffe83b9c80d052b985d182ea0adb2a3b7313d3fe14c8484b1e052588b9b7d2bbd2df016199ecd06e1557cd0915" ++
    "b3353bbb64e0ec377fd028370df92b52c7891428cdc67eb6184b523d1db246c32f63078490f00ef8d647d148d4795451" ++
    "5e2327cfef98c582664b4c0f6cc41659";

//
// The subgroup order q of OpenSSL's named group dh_2048_256.
//
const dh_2048_256_order =
    "8cf83642a709a097b447997640129da299b1a47d1eb3750ba308b0fe64f5fbd3";

//
// OpenSSL's named groups, in the order of its table.
//
pub const named_groups = [_]NamedGroup{
    .{ .name = "ffdhe2048", .prime = ffdhe2048_prime, .key_length = 225 },
    .{ .name = "ffdhe3072", .prime = ffdhe3072_prime, .key_length = 275 },
    .{ .name = "ffdhe4096", .prime = ffdhe4096_prime, .key_length = 325 },
    .{ .name = "ffdhe6144", .prime = ffdhe6144_prime, .key_length = 375 },
    .{ .name = "ffdhe8192", .prime = ffdhe8192_prime, .key_length = 400 },
    .{ .name = "modp_1536", .prime = modp_1536_prime, .key_length = 200 },
    .{ .name = "modp_2048", .prime = modp_2048_prime, .key_length = 225 },
    .{ .name = "modp_3072", .prime = modp_3072_prime, .key_length = 275 },
    .{ .name = "modp_4096", .prime = modp_4096_prime, .key_length = 325 },
    .{ .name = "modp_6144", .prime = modp_6144_prime, .key_length = 375 },
    .{ .name = "modp_8192", .prime = modp_8192_prime, .key_length = 400 },
    .{ .name = "dh_1024_160", .prime = dh_1024_160_prime, .generator = dh_1024_160_generator, .order = dh_1024_160_order, .key_length = 0 },
    .{ .name = "dh_2048_224", .prime = dh_2048_224_prime, .generator = dh_2048_224_generator, .order = dh_2048_224_order, .key_length = 0 },
    .{ .name = "dh_2048_256", .prime = dh_2048_256_prime, .generator = dh_2048_256_generator, .order = dh_2048_256_order, .key_length = 0 },
};

//
// The groups getDiffieHellman takes. node's 'modp1', 'modp2' and 'modp5' are left out, since
// node's documentation calls them deprecated.
//
pub const node_groups = [_]NodeGroup{
    .{ .name = "modp14", .group = &named_groups[6], .private_bits = 225 },
    .{ .name = "modp15", .group = &named_groups[7], .private_bits = 275 },
    .{ .name = "modp16", .group = &named_groups[8], .private_bits = 325 },
    .{ .name = "modp17", .group = &named_groups[9], .private_bits = 375 },
    .{ .name = "modp18", .group = &named_groups[10], .private_bits = 400 },
};

//
// Returns the group getDiffieHellman's `name` names, compared without regard to ASCII case as
// node's CaseInsensitiveNameEqual does, or null.
//
pub fn find_node_group(name: []const u8) ?*const NodeGroup {
    for (&node_groups) |*group| {
        if (std.ascii.eqlIgnoreCase(group.name, name)) {
            return group;
        }
    }
    return null;
}

//
// Returns the bytes of the hexadecimal digits `digits`, which the caller frees.
//
pub fn bytes_of_hex(gpa: Allocator, digits: []const u8) Allocator.Error![]u8 {
    assert(digits.len % 2 == 0);
    const made = try gpa.alloc(u8, digits.len / 2);
    _ = std.fmt.hexToBytes(made, digits) catch unreachable;
    return made;
}

//
// Returns `bytes` without its leading zero bytes, the bytes OpenSSL's BN_bn2bin gives for the
// number they spell: none for zero.
//
pub fn minimal(bytes: []const u8) []const u8 {
    var start: usize = 0;
    while (start < bytes.len and bytes[start] == 0) {
        start += 1;
    }
    return bytes[start..];
}

//
// Returns whether the numbers the big-endian `left` and `right` spell are equal.
//
pub fn same_number(left: []const u8, right: []const u8) bool {
    return std.mem.eql(u8, minimal(left), minimal(right));
}

//
// Returns the named group whose prime and generator are `prime` and `generator`, as OpenSSL's
// ossl_ffc_numbers_to_dh_named_group finds it when ossl_dh_cache_named_group runs on parameters
// with no subgroup order, or null.
//
pub fn named_group_of(gpa: Allocator, prime: []const u8, generator: []const u8) Allocator.Error!?*const NamedGroup {
    for (&named_groups) |*group| {
        const group_prime = try bytes_of_hex(gpa, group.prime);
        defer gpa.free(group_prime);
        if (!same_number(prime, group_prime)) {
            continue;
        }
        if (group.generator) |digits| {
            const group_generator = try bytes_of_hex(gpa, digits);
            defer gpa.free(group_generator);
            if (!same_number(generator, group_generator)) {
                continue;
            }
        } else if (!same_number(generator, &.{dh_generator})) {
            continue;
        }
        return group;
    }
    return null;
}

//
// Sets `order` to the subgroup order of `group`: its own, or (p - 1) / 2 for a safe prime group.
//
pub fn group_order(gpa: Allocator, group: *const NamedGroup, order: *Managed) Allocator.Error!void {
    if (group.order) |digits| {
        const bytes = try bytes_of_hex(gpa, digits);
        defer gpa.free(bytes);
        var made = try bignum.from_bytes(gpa, bytes);
        defer made.deinit();
        try order.copy(made.toConst());
        return;
    }
    const bytes = try bytes_of_hex(gpa, group.prime);
    defer gpa.free(bytes);
    var prime = try bignum.from_bytes(gpa, bytes);
    defer prime.deinit();
    try order.shiftRight(&prime, 1);
}

//
// The scale of OpenSSL's fixed-point security strength arithmetic, 2^18, and the constants
// rsa_lib.c scales by it.
//
const strength_scale: u64 = 1 << 18;

//
// The cube root of strength_scale, which icbrt64 scales its result by.
//
const strength_cbrt_scale: u64 = 1 << 12;

//
// strength_scale times the natural logarithm of 2.
//
const strength_log_2: u64 = 0x02c5c8;

//
// strength_scale times the base two logarithm of e.
//
const strength_log_e: u64 = 0x05c551;

//
// strength_scale times 1.923.
//
const strength_c1_923: u64 = 0x07b126;

//
// strength_scale times 4.690.
//
const strength_c4_690: u64 = 0x12c28f;

//
// OpenSSL's mul2: the product of two scaled numbers, scaled back.
//
fn strength_mul(left: u64, right: u64) u64 {
    return left *% right / strength_scale;
}

//
// OpenSSL's icbrt64: the cube root of a scaled number, by the shifting nth root method.
//
fn strength_cube_root(start: u64) u64 {
    var x = start;
    var root: u64 = 0;
    var shift: i32 = 63;
    while (shift >= 0) : (shift -= 3) {
        root <<= 1;
        const b = 3 *% root *% (root + 1) +% 1;
        const s: u6 = @intCast(shift);
        if ((x >> s) >= b) {
            x -%= b << s;
            root += 1;
        }
    }
    return root * strength_cbrt_scale;
}

//
// OpenSSL's ilog_e: the natural logarithm of a scaled number, scaled.
//
fn strength_log(start: u64) u64 {
    var v = start;
    var result: u64 = 0;
    while (v >= 2 * strength_scale) {
        v >>= 1;
        result += strength_scale;
    }
    var step: u64 = strength_scale / 2;
    while (step != 0) : (step /= 2) {
        v = strength_mul(v, v);
        if (v >= 2 * strength_scale) {
            v >>= 1;
            result += step;
        }
    }
    return (result * strength_scale) / strength_log_e;
}

//
// OpenSSL's ossl_ifc_ffc_compute_security_bits: the security strength, in bits, of a prime of
// `bits` bits, by the formula of NIST SP 800-56B appendix D with the standards' own values for
// the common sizes.
//
pub fn security_bits(bits: usize) u32 {
    switch (bits) {
        2048 => return 112,
        3072 => return 128,
        4096 => return 152,
        6144 => return 176,
        7680 => return 192,
        8192 => return 200,
        15360 => return 256,
        else => {},
    }
    if (bits >= 687737) {
        return 1200;
    }
    if (bits < 8) {
        return 0;
    }
    const cap: u32 = if (bits <= 7680) 192 else if (bits <= 15360) 256 else 1200;
    const x: u64 = @as(u64, bits) * strength_log_2;
    const lx = strength_log(x);
    const root = strength_cube_root(strength_mul(strength_mul(x, lx), lx));
    var y: u32 = @truncate((strength_mul(strength_c1_923, root) -% strength_c4_690) / strength_log_2);
    y = @as(u16, @truncate(y));
    y = (y + 4) & ~@as(u32, 7);
    return @min(y, cap);
}

//
// The state of one Diffie-Hellman handle: node's DHPointer. A handle made from a group by
// getDiffieHellman keeps its prime and generator itself, as DHPointer's p_ and g_ do with
// OpenSSL 3, and makes its own keys; any other works through an OpenSSL key, which may be a
// named group OpenSSL recognizes from the numbers. The numbers are kept as their minimal
// big-endian bytes, so zero is no bytes.
//
pub const Handle = struct {
    //
    // The prime.
    //
    prime: []u8,

    //
    // The generator.
    //
    generator: []u8,

    //
    // The public key, or null when it has none.
    //
    public_key: ?[]u8 = null,

    //
    // The private key, or null when it has none.
    //
    private_key: ?[]u8 = null,

    //
    // For a handle getDiffieHellman made, the length, in bits, of the private keys it makes
    // (GetDhGroupPrivateBits); 0 for one that works through an OpenSSL key.
    //
    group_private_bits: u32 = 0,

    //
    // For a handle that works through an OpenSSL key, the named group OpenSSL recognized from
    // its prime and generator, or null.
    //
    named: ?*const NamedGroup = null,

    //
    // Frees the numbers.
    //
    pub fn deinit(self: *Handle, gpa: Allocator) void {
        gpa.free(self.prime);
        gpa.free(self.generator);
        if (self.public_key) |held| gpa.free(held);
        if (self.private_key) |held| gpa.free(held);
        self.* = undefined;
    }

    //
    // Returns whether the handle was made from a group, so it keeps its own prime, generator
    // and keys, as DHPointer's p_ and g_ path does.
    //
    pub fn from_group(self: *const Handle) bool {
        return self.group_private_bits > 0;
    }
};

//
// The errors a handle's operations give, each of which node's binding turns into its own error.
//
pub const Failure = error{ Failed, OutOfMemory };

//
// Sets `result` to `base` to the power `exponent` modulo `modulus`, or fails as OpenSSL's
// Montgomery exponentiation, which node's DHPointer and OpenSSL's DH code use, fails for an even
// modulus.
//
pub fn mod_exp(gpa: Allocator, result: *Managed, base: *const Managed, exponent: *const Managed, modulus: *const Managed) Failure!void {
    if (modulus.eqlZero() or !bignum.test_bit(modulus, 0)) {
        return error.Failed;
    }
    try bignum.mod_pow(gpa, result, base, exponent, modulus);
}

//
// Returns the minimal big-endian bytes of `number`, which the caller frees.
//
pub fn bytes_of(gpa: Allocator, number: *const Managed) Allocator.Error![]u8 {
    if (number.eqlZero()) {
        return gpa.alloc(u8, 0);
    }
    return bignum.to_bytes(gpa, number);
}

//
// The result of node's DHPointer::checkPublicKey for a peer's public key.
//
pub const PublicKeyCheck = enum { none, too_small, too_large };

//
// node's DHPointer::checkPublicKey with OpenSSL 3: a key of 1 or less is too small and one of
// p - 1 or more too large. OpenSSL's public key check then runs only its partial check for these
// keys, which tests that same range, so nothing else fails.
//
pub fn check_public_key(gpa: Allocator, handle: *const Handle, key: []const u8) Allocator.Error!PublicKeyCheck {
    var peer = try bignum.from_bytes(gpa, key);
    defer peer.deinit();
    if (peer.toConst().orderAgainstScalar(1) != .gt) {
        return .too_small;
    }
    var prime = try bignum.from_bytes(gpa, handle.prime);
    defer prime.deinit();
    var limit = try Managed.init(gpa);
    defer limit.deinit();
    try limit.addScalar(&prime, -1);
    if (peer.order(limit) != .lt) {
        return .too_large;
    }
    return .none;
}

//
// Returns the secret the handle's private key and the peer's public `key` give, padded with
// zero bytes to the prime's length, which the caller frees, as node's DHPointer::computeSecret
// does. A handle made from a group computes it itself; any other derives it through its OpenSSL
// key, as ossl_dh_compute_key does, which fails for a prime outside 512 to 10000 bits and for a
// secret of 1 or less or p - 1. Both fail with no private key.
//
pub fn compute_secret(gpa: Allocator, handle: *const Handle, key: []const u8) Failure![]u8 {
    const private_bytes = handle.private_key orelse return error.Failed;
    var prime = try bignum.from_bytes(gpa, handle.prime);
    defer prime.deinit();
    const prime_bits = prime.bitCountAbs();
    if (!handle.from_group() and (prime_bits > max_modulus_bits or prime_bits < min_modulus_bits)) {
        return error.Failed;
    }
    var peer = try bignum.from_bytes(gpa, key);
    defer peer.deinit();
    var private_key = try bignum.from_bytes(gpa, private_bytes);
    defer private_key.deinit();
    var secret = try Managed.init(gpa);
    defer secret.deinit();
    try mod_exp(gpa, &secret, &peer, &private_key, &prime);
    if (!handle.from_group()) {
        var limit = try Managed.init(gpa);
        defer limit.deinit();
        try limit.addScalar(&prime, -1);
        if (secret.toConst().orderAgainstScalar(1) != .gt or secret.order(limit) == .eq) {
            return error.Failed;
        }
    }
    const size = (prime_bits + 7) / 8;
    const padded = try gpa.alloc(u8, size);
    errdefer gpa.free(padded);
    @memset(padded, 0);
    const bytes = try bytes_of(gpa, &secret);
    defer gpa.free(bytes);
    assert(bytes.len <= size);
    @memcpy(padded[size - bytes.len ..], bytes);
    return padded;
}

//
// OpenSSL's ossl_ffc_generate_private_key(N, s): a random key from 1 to below the smaller of 2^N
// and the subgroup order `order`, where N is `length` or, when it is 0, the group's key length or
// twice `strength`. It fails when N is below twice `strength` or above the order's bit length.
//
pub fn generate_ffc_private_key(
    gpa: Allocator,
    result: *Managed,
    order: *const Managed,
    length: u32,
    key_length: u32,
    strength: u32,
    fill: bignum.Fill,
) Failure!void {
    if (strength == 0) {
        return error.Failed;
    }
    var bits = length;
    if (bits == 0) {
        bits = if (key_length != 0) key_length else 2 * strength;
    }
    if (bits < 2 * strength or bits > order.bitCountAbs()) {
        return error.Failed;
    }
    var power = try Managed.initSet(gpa, 1);
    defer power.deinit();
    try power.shiftLeft(&power, bits);
    const bound: *const Managed = if (power.order(order.*) == .gt) order else &power;
    while (true) {
        try bignum.random_range(gpa, result, 0, &power, fill);
        try result.addScalar(result, 1);
        if (result.order(bound.*) == .lt) {
            return;
        }
    }
}

//
// Makes the handle's private key when it has none, as generateKeys does: for a handle made from a
// group, a random key of exactly its private key length (GenerateDhPrivateKey); for one that works
// through an OpenSSL key, the key OpenSSL's DH key generation (generate_key in dh_key.c) makes,
// which fails for a prime outside 512 to 10000 bits. For a named group that is a key from 1 to
// below 2^N, N its key length or twice the prime's security strength; for any other prime it is
// a random key of exactly bits(p) - 2 bits, with its lowest bit cleared when the generator is 2
// and p is 3 modulo 8 (or 1 modulo 8), where 2 is not a generator of the whole group.
//
pub fn make_private_key(gpa: Allocator, handle: *const Handle, fill: bignum.Fill) Failure![]u8 {
    var made = try Managed.init(gpa);
    defer made.deinit();
    if (handle.from_group()) {
        try bignum.random_bits(gpa, &made, handle.group_private_bits, false, fill);
        // random_bits sets the lowest bit for an odd candidate; BN_priv_rand with
        // BN_RAND_BOTTOM_ANY leaves it random, so it is drawn again here.
        var low: [1]u8 = undefined;
        fill(&low);
        if (low[0] & 1 == 0) {
            try made.addScalar(&made, -1);
        }
        return bytes_of(gpa, &made);
    }
    var prime = try bignum.from_bytes(gpa, handle.prime);
    defer prime.deinit();
    const prime_bits = prime.bitCountAbs();
    if (prime_bits > max_modulus_bits or prime_bits < min_modulus_bits) {
        return error.Failed;
    }
    if (handle.named) |group| {
        var order = try Managed.init(gpa);
        defer order.deinit();
        try group_order(gpa, group, &order);
        try generate_ffc_private_key(gpa, &made, &order, 0, group.key_length, security_bits(prime_bits), fill);
        return bytes_of(gpa, &made);
    }
    const length = prime_bits - 2;
    try bignum.random_bits(gpa, &made, length, false, fill);
    var low: [1]u8 = undefined;
    fill(&low);
    if (low[0] & 1 == 0) {
        try made.addScalar(&made, -1);
    }
    if (same_number(handle.generator, &.{dh_generator}) and !bignum.test_bit(&prime, 2)) {
        if (bignum.test_bit(&made, 0)) {
            try made.addScalar(&made, -1);
        }
    }
    return bytes_of(gpa, &made);
}

//
// node's DHPointer::generateKeys: makes a private key when the handle has none, then sets the
// public key to g to the power of the private key modulo p, and returns it, which the caller does
// not free. It fails as make_private_key and mod_exp do.
//
pub fn generate_keys(gpa: Allocator, handle: *Handle, fill: bignum.Fill) Failure![]const u8 {
    // A group handle keeps the private key it made even when the public key then fails, as
    // GenerateDhPrivateKey stores it in pvt_key_ first; OpenSSL's key generation keeps neither.
    var made_private: ?[]u8 = null;
    errdefer if (made_private) |held| gpa.free(held);
    if (handle.private_key == null) {
        const made = try make_private_key(gpa, handle, fill);
        if (handle.from_group()) {
            handle.private_key = made;
        } else {
            made_private = made;
        }
    }
    var prime = try bignum.from_bytes(gpa, handle.prime);
    defer prime.deinit();
    var generator = try bignum.from_bytes(gpa, handle.generator);
    defer generator.deinit();
    var private_key = try bignum.from_bytes(gpa, made_private orelse handle.private_key.?);
    defer private_key.deinit();
    var public_key = try Managed.init(gpa);
    defer public_key.deinit();
    try mod_exp(gpa, &public_key, &generator, &private_key, &prime);
    const made = try bytes_of(gpa, &public_key);
    if (made_private) |held| {
        handle.private_key = held;
        made_private = null;
    }
    if (handle.public_key) |held| gpa.free(held);
    handle.public_key = made;
    return made;
}

//
// node's CheckDhParams for a prime and generator with no subgroup order, which DHPointer::check
// runs when the handle is not a group: the problems OpenSSL's DH_check would report, as
// CheckCode bits, or null when the prime is too large to check.
//
pub fn check_parameters(gpa: Allocator, handle: *const Handle, fill: bignum.Fill) Allocator.Error!?u32 {
    var prime = try bignum.from_bytes(gpa, handle.prime);
    defer prime.deinit();
    var generator = try bignum.from_bytes(gpa, handle.generator);
    defer generator.deinit();
    const prime_bits = prime.bitCountAbs();
    if (prime_bits > check_max_modulus_bits) {
        return null;
    }
    var codes: u32 = 0;
    if (!bignum.test_bit(&prime, 0)) {
        codes |= CheckCode.p_not_prime;
    }
    if (generator.toConst().orderAgainstScalar(1) != .gt) {
        codes |= CheckCode.not_suitable_generator;
    }
    if (prime_bits < 512) {
        codes |= CheckCode.modulus_too_small;
    }
    if (prime_bits > max_modulus_bits) {
        codes |= CheckCode.modulus_too_large;
    }
    var limit = try Managed.init(gpa);
    defer limit.deinit();
    try limit.copy(prime.toConst());
    if (prime.eqlZero()) {
        // BN_sub_word of 1 from 0 gives -1, which every generator is at or above.
        try limit.set(-1);
    } else {
        try limit.addScalar(&limit, -1);
    }
    if (generator.order(limit) != .lt) {
        codes |= CheckCode.not_suitable_generator;
    }
    const prime_bytes = try bytes_of(gpa, &prime);
    defer gpa.free(prime_bytes);
    if (!try bignum.check_prime(gpa, prime_bytes, 0, fill)) {
        codes |= CheckCode.p_not_prime;
    } else {
        var half = try Managed.init(gpa);
        defer half.deinit();
        try half.shiftRight(&prime, 1);
        const half_bytes = try bytes_of(gpa, &half);
        defer gpa.free(half_bytes);
        if (!try bignum.check_prime(gpa, half_bytes, 0, fill)) {
            codes |= CheckCode.p_not_safe_prime;
        }
    }
    return codes;
}

//
// node's DHPointer::check: verifyError's value, the CheckCode bits for the handle's parameters,
// 0 for a group, a named group OpenSSL recognizes or no problem, or null when the check fails.
//
pub fn check(gpa: Allocator, handle: *const Handle, fill: bignum.Fill) Allocator.Error!?u32 {
    if (handle.from_group() or handle.named != null) {
        return 0;
    }
    return check_parameters(gpa, handle, fill);
}

// THE BINDING'S HANDLES

//
// Returns the Handle the record `record` keeps, with copies of its numbers the caller frees with
// Handle.deinit.
//
pub fn handle_of_record(rt: *Runtime, record: Value) Handle {
    var made: Handle = .{
        .prime = record_bytes(rt, record, "prime").?,
        .generator = record_bytes(rt, record, "generator").?,
        .public_key = record_bytes(rt, record, "publicKey"),
        .private_key = record_bytes(rt, record, "privateKey"),
        .group_private_bits = @intFromFloat(crypto.field_number(rt, record, "groupPrivateBits")),
    };
    const named = crypto.field_number(rt, record, "named");
    if (named >= 0) {
        made.named = &named_groups[@intFromFloat(named)];
    }
    return made;
}

//
// Returns a copy of the bytes the Buffer field `name` of `record` holds, which the caller frees,
// or null when the field is undefined.
//
pub fn record_bytes(rt: *Runtime, record: Value, name: []const u8) ?[]u8 {
    const held = crypto.field(rt, record, name);
    if (held == undefined_value) {
        return null;
    }
    var bytes = crypto.copy_view_bytes(rt, held).?;
    const gpa = runtime_state.system_allocator(rt);
    return bytes.toOwnedSlice(gpa) catch crypto.out_of_memory(rt);
}

//
// Writes the keys of `handle` back into `record`, as Buffers.
//
pub fn store_keys(rt: *Runtime, state: Value, record: Value, handle: *const Handle) Thrown!void {
    inline for (.{ .{ "publicKey", handle.public_key }, .{ "privateKey", handle.private_key } }) |pair| {
        if (pair[1]) |bytes| {
            crypto.set_field(rt, record, pair[0], try crypto.buffer_from_bytes(rt, state, bytes));
        } else {
            crypto.set_field(rt, record, pair[0], undefined_value);
        }
    }
}

//
// Makes the record the handle `target` keeps for `handle`, and the handle's own verifyError
// accessor, as the binding's instance template defines it: enumerable and not configurable.
//
pub fn attach_handle(rt: *Runtime, state: Value, target: Value, handle: *const Handle) Thrown!void {
    const record = crypto.make_record(rt);
    crypto.set_field(rt, record, "prime", try crypto.buffer_from_bytes(rt, state, handle.prime));
    crypto.set_field(rt, record, "generator", try crypto.buffer_from_bytes(rt, state, handle.generator));
    crypto.set_field_number(rt, record, "groupPrivateBits", @floatFromInt(handle.group_private_bits));
    var named: f64 = -1;
    if (handle.named) |group| {
        named = @floatFromInt((@intFromPtr(group) - @intFromPtr(&named_groups[0])) / @sizeOf(NamedGroup));
    }
    crypto.set_field_number(rt, record, "named", named);
    try store_keys(rt, state, record, handle);
    const handles = try node_shared.state_get(rt, state, "dhHandles");
    _ = try node_shared.call_weak_map(rt, handles, "set", &.{ target, record });
    const getter = try node_shared.state_get(rt, state, "dhVerifyErrorGetter");
    object.define_accessor_with_attributes(
        rt,
        target,
        define.key_of(rt, "verifyError"),
        getter,
        undefined_value,
        attribute.enumerable,
    );
}

//
// Returns the record of the handle `this` is, or throws the TypeError "Illegal invocation" V8
// throws when a method of the binding's template is called on another object.
//
pub fn handle_record_of(rt: *Runtime, state: Value, this: Value) Thrown!Value {
    if (value_module.is_object(this)) {
        const handles = try node_shared.state_get(rt, state, "dhHandles");
        const record = try node_shared.call_weak_map(rt, handles, "get", &.{this});
        if (record != undefined_value) {
            return record;
        }
    }
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, "Illegal invocation");
    return errors.throw_built(rt, .type_error, &message);
}

//
// Adds an OpenSSL Diffie-Hellman error to the module's copy of OpenSSL's error queue: its number
// in the message's hexadecimal form, its reason and node's code for it. OpenSSL keeps an error on
// its thread's queue until something takes or clears it, and node takes the oldest when it
// throws, so an error OpenSSL left from a failed parameter generation is what node reports at its
// next ThrowCryptoError, as `node -e` shows after createDiffieHellman(100).
//
pub fn push_dh_error(rt: *Runtime, state: Value, number: []const u8, reason: []const u8, code: []const u8) Thrown!void {
    const queue = try node_shared.state_get(rt, state, "opensslErrors");
    const entry = node_shared.make_array(rt);
    for ([_][]const u8{ number, reason, code }) |part| {
        _ = try node_shared.array_push(rt, entry, crypto.text(rt, part));
    }
    _ = try node_shared.array_push(rt, queue, entry);
}

//
// Empties the module's copy of OpenSSL's error queue, as the ClearErrorOnReturn of node's
// DHPointer::check, generateKeys, checkPublicKey and computeSecret does.
//
pub fn clear_errors(rt: *Runtime, state: Value) void {
    node_shared.state_set(rt, state, "opensslErrors", node_shared.make_array(rt));
}

//
// Appends the message OpenSSL's ERR_error_string_n gives for a Diffie-Hellman error entry.
//
fn append_dh_message(rt: *Runtime, message: *errors.MessageText, entry: Value) Thrown!void {
    const gpa = runtime_state.system_allocator(rt);
    var number: std.ArrayList(u8) = .empty;
    defer number.deinit(gpa);
    string.append_utf8(rt, &number, gpa, try node_shared.array_at(rt, entry, 0), false) catch crypto.out_of_memory(rt);
    var reason: std.ArrayList(u8) = .empty;
    defer reason.deinit(gpa);
    string.append_utf8(rt, &reason, gpa, try node_shared.array_at(rt, entry, 1), false) catch crypto.out_of_memory(rt);
    errors.append_text(rt, message, "error:");
    errors.append_text(rt, message, number.items);
    errors.append_text(rt, message, ":Diffie-Hellman routines::");
    errors.append_text(rt, message, reason.items);
}

//
// node's ThrowCryptoError for the queue: throws an Error for the oldest error, its message, then
// an opensslErrorStack of the messages of the others when there are any, then its library, reason
// and code properties, and empties the queue, as node's decoration takes the rest.
//
pub fn throw_crypto_error(rt: *Runtime, state: Value) Thrown {
    const queue = try node_shared.state_get(rt, state, "opensslErrors");
    const count = try node_shared.array_length(rt, queue);
    assert(count > 0);
    clear_errors(rt, state);
    const first = try node_shared.array_at(rt, queue, 0);
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    try append_dh_message(rt, &message, first);
    const made = try crypto.make_coded_error(rt, "Error", "", message.items);
    if (count > 1) {
        const stack = node_shared.make_array(rt);
        var index: u64 = 1;
        while (index < count) : (index += 1) {
            var other: errors.MessageText = .empty;
            defer other.deinit(runtime_state.system_allocator(rt));
            try append_dh_message(rt, &other, try node_shared.array_at(rt, queue, index));
            _ = try node_shared.array_push(rt, stack, string.string_from_wtf8(rt, other.items));
        }
        try crypto.set_property(rt, made, "opensslErrorStack", stack);
    }
    try crypto.set_property(rt, made, "library", crypto.text(rt, "Diffie-Hellman routines"));
    try crypto.set_property(rt, made, "reason", try node_shared.array_at(rt, first, 1));
    try crypto.set_property(rt, made, "code", try node_shared.array_at(rt, first, 2));
    return runtime_state.throw_value(rt, made);
}

//
// Throws OpenSSL's DH_R_BAD_GENERATOR error, which node puts on the queue and throws for a
// generator below 2.
//
pub fn throw_bad_generator(rt: *Runtime, state: Value) Thrown {
    try push_dh_error(rt, state, "02800065", "bad generator", "ERR_OSSL_DH_BAD_GENERATOR");
    return throw_crypto_error(rt, state);
}

//
// Throws node's ERR_INVALID_ARG_VALUE TypeError "Invalid DH parameters", which it throws when
// OpenSSL cannot make the parameters.
//
pub fn throw_invalid_parameters(rt: *Runtime) Thrown {
    return crypto.throw_coded_error(rt, "TypeError", "ERR_INVALID_ARG_VALUE", "Invalid DH parameters");
}

//
// Returns the bytes of the ArrayBuffer or view `value`, which the caller frees, or throws node's
// ERR_OUT_OF_RANGE for one larger than ArrayBufferOrViewContents::CheckSizeInt32 allows.
//
pub fn contents_of(rt: *Runtime, value: Value, what: []const u8) Thrown![]u8 {
    var bytes = crypto.copy_view_bytes(rt, value) orelse std.ArrayList(u8).empty;
    if (bytes.items.len > 0x7fff_ffff) {
        bytes.deinit(runtime_state.system_allocator(rt));
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, what);
        errors.append_text(rt, &message, " is too big");
        return crypto.throw_coded_error(rt, "RangeError", "ERR_OUT_OF_RANGE", message.items);
    }
    return bytes.toOwnedSlice(runtime_state.system_allocator(rt)) catch crypto.out_of_memory(rt);
}

//
// The add and rem dh_builtin_genparams in OpenSSL's dh_gen.c gives BN_generate_prime_ex2 for a
// generator: a safe prime p of 23 modulo 24 for 2, 59 modulo 60 for 5 and 11 modulo 12 for any
// other.
//
pub fn generator_add_rem(generator: i32) struct { u8, u8 } {
    return switch (generator) {
        2 => .{ 24, 23 },
        5 => .{ 60, 59 },
        else => .{ 12, 11 },
    };
}

//
// The binding's DiffieHellman constructor, New in crypto_dh.cc: from a prime length and a
// generator, OpenSSL's parameter generation (dh_builtin_genparams), a safe prime of that length;
// from a prime and a generator given as numbers, those. node checks each argument in this order.
//
pub fn binding_dh_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = crypto.state_of(call);
    const gpa = runtime_state.system_allocator(rt);
    if (call.arguments.len != 2) {
        return crypto.throw_coded_error(rt, "TypeError", "ERR_MISSING_ARGS", "Constructor must have two arguments");
    }
    const target = try make_handle_object(rt, call);
    const first = argument(call, 0);
    const second = argument(call, 1);
    if (is_int32(first)) {
        const bits: i32 = @intFromFloat(value_module.to_number_unchecked(first));
        if (bits < 2) {
            try push_dh_error(rt, state, "0280007E", "modulus too small", "ERR_OSSL_DH_MODULUS_TOO_SMALL");
            return throw_crypto_error(rt, state);
        }
        if (!is_int32(second)) {
            return crypto.throw_coded_error(rt, "TypeError", "ERR_INVALID_ARG_TYPE", "Second argument must be an int32");
        }
        const generator: i32 = @intFromFloat(value_module.to_number_unchecked(second));
        if (generator < 2) {
            return throw_bad_generator(rt, state);
        }
        // OpenSSL's parameter generation (dh_builtin_genparams) leaves its error on the queue,
        // and node throws its own error without taking it.
        if (bits > max_modulus_bits) {
            try push_dh_error(rt, state, "02800067", "modulus too large", "ERR_OSSL_DH_MODULUS_TOO_LARGE");
            return throw_invalid_parameters(rt);
        }
        if (bits < min_modulus_bits) {
            try push_dh_error(rt, state, "0280007E", "modulus too small", "ERR_OSSL_DH_MODULUS_TOO_SMALL");
            return throw_invalid_parameters(rt);
        }
        const add_rem = generator_add_rem(generator);
        crypto.random_source_runtime = rt;
        defer crypto.random_source_runtime = null;
        const prime = bignum.generate_prime(gpa, @intCast(bits), true, &.{add_rem[0]}, &.{add_rem[1]}, crypto_prime.fill_from_runtime) catch |failure| switch (failure) {
            error.OutOfMemory => crypto.out_of_memory(rt),
            else => return throw_invalid_parameters(rt),
        };
        var generator_bytes: [4]u8 = undefined;
        std.mem.writeInt(u32, &generator_bytes, @intCast(generator), .big);
        var handle: Handle = .{
            .prime = prime,
            .generator = gpa.dupe(u8, minimal(&generator_bytes)) catch crypto.out_of_memory(rt),
        };
        defer handle.deinit(gpa);
        try attach_handle(rt, state, target, &handle);
        return target;
    }
    const prime_bytes = try contents_of(rt, first, "prime");
    defer gpa.free(prime_bytes);
    var generator_bytes: []u8 = undefined;
    if (is_int32(second)) {
        const generator: i32 = @intFromFloat(value_module.to_number_unchecked(second));
        if (generator < 2) {
            return throw_bad_generator(rt, state);
        }
        var word: [4]u8 = undefined;
        std.mem.writeInt(u32, &word, @intCast(generator), .big);
        generator_bytes = gpa.dupe(u8, minimal(&word)) catch crypto.out_of_memory(rt);
    } else {
        const given = try contents_of(rt, second, "generator");
        defer gpa.free(given);
        generator_bytes = gpa.dupe(u8, minimal(given)) catch crypto.out_of_memory(rt);
        // BignumPointer::getWord has a value when the generator fits in a word.
        if (generator_bytes.len <= 8) {
            var word: u64 = 0;
            for (generator_bytes) |byte| word = (word << 8) | byte;
            if (word < 2) {
                gpa.free(generator_bytes);
                return throw_bad_generator(rt, state);
            }
        }
    }
    var handle: Handle = .{
        .prime = gpa.dupe(u8, minimal(prime_bytes)) catch crypto.out_of_memory(rt),
        .generator = generator_bytes,
    };
    defer handle.deinit(gpa);
    // With OpenSSL 3 a generator at or above a prime of 512 bits or more is refused.
    {
        var prime = bignum.from_bytes(gpa, handle.prime) catch crypto.out_of_memory(rt);
        defer prime.deinit();
        var generator = bignum.from_bytes(gpa, handle.generator) catch crypto.out_of_memory(rt);
        defer generator.deinit();
        if (prime.bitCountAbs() >= 512 and generator.order(prime) != .lt) {
            return throw_bad_generator(rt, state);
        }
    }
    handle.named = named_group_of(gpa, handle.prime, handle.generator) catch crypto.out_of_memory(rt);
    try attach_handle(rt, state, target, &handle);
    return target;
}

//
// Returns whether `value` is a number V8's IsInt32 accepts: a whole number in the int32 range,
// -0 included.
//
pub fn is_int32(value: Value) bool {
    if (!value_module.is_number(value)) {
        return false;
    }
    const number = value_module.to_number_unchecked(value);
    return number == @trunc(number) and number >= -2147483648 and number <= 2147483647;
}

//
// Makes the object a `new` call of a binding constructor gives, from new.target's prototype.
//
pub fn make_handle_object(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "DiffieHellman");
    const fallback = runtime_state.intrinsic(rt, .object_prototype);
    const prototype = try node_shared.prototype_from_new_target(rt, call, fallback);
    return object.create_object(rt, prototype);
}

//
// The binding's DiffieHellmanGroup constructor: the handle of the group `name` names, or node's
// errors for a name that is not a string or no group.
//
pub fn binding_dh_group_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = crypto.state_of(call);
    const gpa = runtime_state.system_allocator(rt);
    const target = try make_handle_object(rt, call);
    const name = argument(call, 0);
    if (!value_module.is_string(name)) {
        return crypto.throw_coded_error(rt, "TypeError", "ERR_INVALID_ARG_TYPE", "Group name must be a string");
    }
    var name_bytes: std.ArrayList(u8) = .empty;
    defer name_bytes.deinit(gpa);
    string.append_utf8(rt, &name_bytes, gpa, name, true) catch crypto.out_of_memory(rt);
    const group = find_node_group(name_bytes.items) orelse {
        return crypto.throw_coded_error(rt, "Error", "ERR_CRYPTO_UNKNOWN_DH_GROUP", "Unknown DH group");
    };
    var handle: Handle = .{
        .prime = bytes_of_hex(gpa, group.group.prime) catch crypto.out_of_memory(rt),
        .generator = gpa.dupe(u8, &.{dh_generator}) catch crypto.out_of_memory(rt),
        .group_private_bits = group.private_bits,
    };
    defer handle.deinit(gpa);
    try attach_handle(rt, state, target, &handle);
    return target;
}

//
// The handle's verifyError getter, Check in crypto_dh.cc: the CheckCode bits for the handle's
// parameters, or node's ERR_CRYPTO_OPERATION_FAILED when the check fails.
//
pub fn handle_verify_error_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = crypto.state_of(call);
    const record = try handle_record_of(rt, state, call.this);
    const gpa = runtime_state.system_allocator(rt);
    var handle = handle_of_record(rt, record);
    defer handle.deinit(gpa);
    crypto.random_source_runtime = rt;
    defer crypto.random_source_runtime = null;
    const codes = check(gpa, &handle, crypto_prime.fill_from_runtime) catch crypto.out_of_memory(rt);
    clear_errors(rt, state);
    if (codes) |bits| {
        return value_module.from_number(@floatFromInt(bits));
    }
    return crypto.throw_coded_error(rt, "Error", "ERR_CRYPTO_OPERATION_FAILED", "Checking DH parameters failed");
}

//
// The handle's generateKeys, GenerateKeys in crypto_dh.cc: the public key as a Buffer, or node's
// ERR_CRYPTO_OPERATION_FAILED "Key generation failed".
//
pub fn handle_generate_keys_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = crypto.state_of(call);
    const record = try handle_record_of(rt, state, call.this);
    const gpa = runtime_state.system_allocator(rt);
    var handle = handle_of_record(rt, record);
    defer handle.deinit(gpa);
    crypto.random_source_runtime = rt;
    defer crypto.random_source_runtime = null;
    clear_errors(rt, state);
    const made = generate_keys(gpa, &handle, crypto_prime.fill_from_runtime) catch |failure| {
        if (failure == error.OutOfMemory) crypto.out_of_memory(rt);
        try store_keys(rt, state, record, &handle);
        return crypto.throw_coded_error(rt, "Error", "ERR_CRYPTO_OPERATION_FAILED", "Key generation failed");
    };
    try store_keys(rt, state, record, &handle);
    return crypto.buffer_from_bytes(rt, state, made);
}

//
// Returns one of the handle's numbers, as node's DataPointerToBuffer gives it, or throws node's
// ERR_CRYPTO_INVALID_STATE with `missing` when the number is absent or zero, which
// BignumPointer::Encode gives no data for.
//
pub fn handle_number(rt: *Runtime, call: *const NativeCall, name: []const u8, missing: []const u8) Thrown!Value {
    const state = crypto.state_of(call);
    const record = try handle_record_of(rt, state, call.this);
    const held = crypto.field(rt, record, name);
    if (held != undefined_value) {
        var bytes = crypto.copy_view_bytes(rt, held).?;
        defer bytes.deinit(runtime_state.system_allocator(rt));
        if (minimal(bytes.items).len > 0) {
            return crypto.buffer_from_bytes(rt, state, minimal(bytes.items));
        }
    }
    return crypto.throw_coded_error(rt, "Error", "ERR_CRYPTO_INVALID_STATE", missing);
}

//
// The handle's getPrime.
//
pub fn handle_get_prime_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return handle_number(rt, call, "prime", "p is null");
}

//
// The handle's getGenerator.
//
pub fn handle_get_generator_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return handle_number(rt, call, "generator", "g is null");
}

//
// The handle's getPublicKey.
//
pub fn handle_get_public_key_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return handle_number(rt, call, "publicKey", "No public key - did you forget to generate one?");
}

//
// The handle's getPrivateKey.
//
pub fn handle_get_private_key_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return handle_number(rt, call, "privateKey", "No private key - did you forget to generate one?");
}

//
// The handle's computeSecret, ComputeSecret in crypto_dh.cc: checks the peer's public key, with
// node's errors for one that is too small or too large, then returns the secret as a Buffer, or
// node's ERR_CRYPTO_OPERATION_FAILED.
//
pub fn handle_compute_secret_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = crypto.state_of(call);
    const record = try handle_record_of(rt, state, call.this);
    const gpa = runtime_state.system_allocator(rt);
    const key = try contents_of(rt, argument(call, 0), "secret");
    defer gpa.free(key);
    var handle = handle_of_record(rt, record);
    defer handle.deinit(gpa);
    const checked = check_public_key(gpa, &handle, key) catch crypto.out_of_memory(rt);
    clear_errors(rt, state);
    switch (checked) {
        .too_small => return crypto.throw_coded_error(rt, "RangeError", "ERR_CRYPTO_INVALID_KEYLEN", "Supplied key is too small"),
        .too_large => return crypto.throw_coded_error(rt, "RangeError", "ERR_CRYPTO_INVALID_KEYLEN", "Supplied key is too large"),
        .none => {},
    }
    const secret = compute_secret(gpa, &handle, key) catch |failure| {
        if (failure == error.OutOfMemory) crypto.out_of_memory(rt);
        return crypto.throw_coded_error(rt, "Error", "ERR_CRYPTO_OPERATION_FAILED", "Failed to compute shared secret");
    };
    defer gpa.free(secret);
    return crypto.buffer_from_bytes(rt, state, secret);
}

//
// The handle's setPublicKey and setPrivateKey: store the key the ArrayBuffer or view holds.
//
pub fn handle_set_key(rt: *Runtime, call: *const NativeCall, name: []const u8) Thrown!Value {
    const state = crypto.state_of(call);
    const record = try handle_record_of(rt, state, call.this);
    const gpa = runtime_state.system_allocator(rt);
    const key = try contents_of(rt, argument(call, 0), "buf");
    defer gpa.free(key);
    crypto.set_field(rt, record, name, try crypto.buffer_from_bytes(rt, state, minimal(key)));
    return undefined_value;
}

//
// The handle's setPublicKey.
//
pub fn handle_set_public_key_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return handle_set_key(rt, call, "publicKey");
}

//
// The handle's setPrivateKey.
//
pub fn handle_set_private_key_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return handle_set_key(rt, call, "privateKey");
}

// THE JAVASCRIPT CLASSES

//
// node's toBuf(val, encoding): a string as Buffer.from(val, encoding), with 'buffer' read as
// utf8, and any other value as it is.
//
pub fn to_buf(rt: *Runtime, state: Value, value: Value, encoding: Value) Thrown!Value {
    if (!value_module.is_string(value)) {
        return value;
    }
    var given = encoding;
    if (value_module.is_string(encoding) and string.equals_latin1(rt, encoding, "buffer")) {
        given = crypto.text(rt, "utf8");
    }
    const buffer = try crypto.buffer_constructor(rt, state);
    return crypto.call_method(rt, buffer, "from", &.{ value, given });
}

//
// node's getArrayBufferOrView(buffer, name, encoding): an ArrayBuffer or view as it is, a string
// through toBuf, or ERR_INVALID_ARG_TYPE naming the argument.
//
pub fn array_buffer_or_view(rt: *Runtime, state: Value, value: Value, name: []const u8, encoding: Value) Thrown!Value {
    if (value_module.is_object(value) and object_is_any_array_buffer(value)) {
        return value;
    }
    if (value_module.is_string(value)) {
        return to_buf(rt, state, value, encoding);
    }
    if (!crypto_prime.is_buffer_source(value)) {
        const expected = node_shared.make_array(rt);
        for ([_][]const u8{ "string", "ArrayBuffer", "Buffer", "TypedArray", "DataView" }) |type_name| {
            _ = try node_shared.array_push(rt, expected, crypto.text(rt, type_name));
        }
        return crypto.throw_invalid_arg_type(rt, state, name, expected, value);
    }
    return value;
}

//
// Returns whether the object `value` is an ArrayBuffer or SharedArrayBuffer, as node's
// isAnyArrayBuffer is.
//
pub fn object_is_any_array_buffer(value: Value) bool {
    const object_layout = @import("../object-layout.zig");
    return object_layout.class_of(value) == .array_buffer;
}

//
// node's encode(buffer, encoding): the Buffer, or its toString in `encoding` when the encoding is
// truthy and not 'buffer'.
//
pub fn encode(rt: *Runtime, buffer: Value, encoding: Value) Thrown!Value {
    const conversions = @import("../conversions.zig");
    if (!conversions.to_boolean(encoding)) {
        return buffer;
    }
    if (value_module.is_string(encoding) and string.equals_latin1(rt, encoding, "buffer")) {
        return buffer;
    }
    return call_on(rt, buffer, "toString", &.{encoding});
}

//
// Calls the method `name` of `value`, which may be a primitive, such as the empty string
// ECDH.convertKey's binding gives for an empty key: value.name(...arguments), with V8's TypeError
// when the method is not a function.
//
pub fn call_on(rt: *Runtime, value: Value, comptime name: []const u8, arguments: []const Value) Thrown!Value {
    const conversions = @import("../conversions.zig");
    if (value == undefined_value or value == value_module.null_value) {
        return errors.throw_property_of_nullish(rt, value, define.key_of(rt, name), "read");
    }
    const target = try conversions.to_object(rt, value);
    const method = try object.get(rt, target, define.key_of(rt, name), value);
    if (!object.is_callable(method)) {
        return errors.throw_type_error(rt, "this." ++ name ++ " is not a function");
    }
    return function.call(rt, method, value, arguments);
}

//
// Returns this[kHandle], the handle a DiffieHellman or DiffieHellmanGroup object holds, throwing
// V8's TypeError when `this` is undefined or null.
//
pub fn handle_of(rt: *Runtime, state: Value, this: Value) Thrown!Value {
    const conversions = @import("../conversions.zig");
    const key = try node_shared.state_get(rt, state, "kHandle");
    if (this == undefined_value or this == value_module.null_value) {
        return errors.throw_property_of_nullish(rt, this, key, "read");
    }
    const target = try conversions.to_object(rt, this);
    return object.get(rt, target, key, this);
}

//
// Calls the handle method `name` of this[kHandle] with `arguments`, as the JavaScript's
// this[kHandle].name(...) does, with V8's TypeErrors for a handle that is undefined or null and
// for a method that is not a function, which V8 words from the call's source text.
//
pub fn call_handle(rt: *Runtime, state: Value, this: Value, comptime name: []const u8, arguments: []const Value) Thrown!Value {
    const conversions = @import("../conversions.zig");
    const handle = try handle_of(rt, state, this);
    if (handle == undefined_value or handle == value_module.null_value) {
        return errors.throw_property_of_nullish(rt, handle, define.key_of(rt, name), "read");
    }
    const target = try conversions.to_object(rt, handle);
    const method = try object.get(rt, target, define.key_of(rt, name), handle);
    if (!object.is_callable(method)) {
        return errors.throw_type_error(rt, "this[kHandle]." ++ name ++ " is not a function");
    }
    return function.call(rt, method, handle, arguments);
}

//
// Defines verifyError on a DiffieHellman or DiffieHellmanGroup object from its handle's, as the
// JavaScript's ObjectDefineProperty does: enumerable, not writable and not configurable.
//
pub fn define_verify_error(rt: *Runtime, state: Value, target: Value) Thrown!void {
    const handle = try handle_of(rt, state, target);
    const verify_error = try crypto.property(rt, handle, "verifyError");
    const descriptor = object.create_plain_object(rt);
    try crypto.set_property(rt, descriptor, "enumerable", value_module.true_value);
    try crypto.set_property(rt, descriptor, "value", verify_error);
    try crypto.set_property(rt, descriptor, "writable", value_module.false_value);
    const object_constructor = runtime_state.intrinsic(rt, .object_constructor);
    _ = try crypto.call_method(rt, object_constructor, "defineProperty", &.{ target, crypto.text(rt, "verifyError"), descriptor });
}

//
// node's DiffieHellman(sizeOrKey, keyEncoding, generator, genEncoding), which makes a new object
// when `this` is not a DiffieHellman, as its `if (!(this instanceof DiffieHellman))` does.
//
pub fn diffie_hellman_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = crypto.state_of(call);
    const constructor = try node_shared.state_get(rt, state, "DiffieHellman");
    const made = try node_shared.begin_construct(rt, call);
    const this = if (made != undefined_value) made else call.this;
    if (!try operators.instance_of(rt, this, constructor)) {
        const forwarded = [_]Value{ argument(call, 0), argument(call, 1), argument(call, 2), argument(call, 3) };
        return function.construct(rt, constructor, &forwarded, constructor);
    }
    var size_or_key = argument(call, 0);
    var key_encoding = argument(call, 1);
    var generator = argument(call, 2);
    var gen_encoding = argument(call, 3);
    if (!value_module.is_number(size_or_key) and !value_module.is_string(size_or_key) and
        !crypto_prime.is_buffer_source(size_or_key))
    {
        return crypto.throw_invalid_arg_type(rt, state, "sizeOrKey", try buffer_source_types(rt), size_or_key);
    }
    // Sizes below 0 are accepted here and refused by OpenSSL, as node's comment says.
    if (value_module.is_number(size_or_key)) {
        const size = try crypto_prime.validate_int32(rt, state, size_or_key, "sizeOrKey", -2147483648);
        size_or_key = value_module.from_number(size + 0);
    }
    const conversions = @import("../conversions.zig");
    if (conversions.to_boolean(key_encoding)) {
        const buffer = try crypto.buffer_constructor(rt, state);
        const known = try crypto.call_method(rt, buffer, "isEncoding", &.{key_encoding});
        const is_buffer = value_module.is_string(key_encoding) and string.equals_latin1(rt, key_encoding, "buffer");
        if (!conversions.to_boolean(known) and !is_buffer) {
            gen_encoding = generator;
            generator = key_encoding;
            key_encoding = value_module.false_value;
        }
    }
    if (!value_module.is_number(size_or_key)) {
        size_or_key = try to_buf(rt, state, size_or_key, key_encoding);
    }
    if (!conversions.to_boolean(generator)) {
        generator = value_module.from_number(dh_generator);
    } else if (value_module.is_number(generator)) {
        _ = try crypto_prime.validate_int32(rt, state, generator, "generator", -2147483648);
    } else if (value_module.is_string(generator)) {
        generator = try to_buf(rt, state, generator, gen_encoding);
    } else if (!crypto_prime.is_buffer_source(generator)) {
        return crypto.throw_invalid_arg_type(rt, state, "generator", try buffer_source_types(rt), generator);
    }
    const binding = try node_shared.state_get(rt, state, "bindingDiffieHellman");
    const handle = try function.construct(rt, binding, &.{ size_or_key, generator }, binding);
    const key = try node_shared.state_get(rt, state, "kHandle");
    try object.set_property(rt, this, key, handle);
    try define_verify_error(rt, state, this);
    return node_shared.finish_construct(made, undefined_value);
}

//
// The list of types node names in ERR_INVALID_ARG_TYPE for DiffieHellman's sizeOrKey and
// generator.
//
pub fn buffer_source_types(rt: *Runtime) Thrown!Value {
    const list = node_shared.make_array(rt);
    for ([_][]const u8{ "number", "string", "ArrayBuffer", "Buffer", "TypedArray", "DataView" }) |name| {
        _ = try node_shared.array_push(rt, list, crypto.text(rt, name));
    }
    return list;
}

//
// node's DiffieHellmanGroup(name), which makes a new object when `this` is not a
// DiffieHellmanGroup.
//
pub fn diffie_hellman_group_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = crypto.state_of(call);
    const constructor = try node_shared.state_get(rt, state, "DiffieHellmanGroup");
    const made = try node_shared.begin_construct(rt, call);
    const this = if (made != undefined_value) made else call.this;
    if (!try operators.instance_of(rt, this, constructor)) {
        return function.construct(rt, constructor, &.{argument(call, 0)}, constructor);
    }
    const binding = try node_shared.state_get(rt, state, "bindingDiffieHellmanGroup");
    const handle = try function.construct(rt, binding, &.{argument(call, 0)}, binding);
    const key = try node_shared.state_get(rt, state, "kHandle");
    try object.set_property(rt, this, key, handle);
    try define_verify_error(rt, state, this);
    return node_shared.finish_construct(made, undefined_value);
}

//
// node's dhGenerateKeys(encoding).
//
pub fn dh_generate_keys_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = crypto.state_of(call);
    const keys = try call_handle(rt, state, call.this, "generateKeys", &.{});
    return encode(rt, keys, argument(call, 0));
}

//
// node's dhComputeSecret(key, inEnc, outEnc), which ECDH.prototype.computeSecret is too: an ECDH
// handle's computeSecret returns a string for a public key that is no point of its curve, which
// throws ERR_CRYPTO_ECDH_INVALID_PUBLIC_KEY.
//
pub fn dh_compute_secret_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = crypto.state_of(call);
    const key = try array_buffer_or_view(rt, state, argument(call, 0), "key", argument(call, 1));
    const secret = try call_handle(rt, state, call.this, "computeSecret", &.{key});
    if (value_module.is_string(secret)) {
        return crypto.throw_coded_error(rt, "Error", "ERR_CRYPTO_ECDH_INVALID_PUBLIC_KEY", "Public key is not valid for specified curve");
    }
    return encode(rt, secret, argument(call, 2));
}

//
// node's dhGetPrime, dhGetGenerator, dhGetPublicKey and dhGetPrivateKey: the handle's number in
// `encoding`.
//
pub fn dh_get(rt: *Runtime, call: *const NativeCall, comptime name: []const u8) Thrown!Value {
    const state = crypto.state_of(call);
    const number = try call_handle(rt, state, call.this, name, &.{});
    return encode(rt, number, argument(call, 0));
}

//
// node's dhGetPrime(encoding).
//
pub fn dh_get_prime_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return dh_get(rt, call, "getPrime");
}

//
// node's dhGetGenerator(encoding).
//
pub fn dh_get_generator_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return dh_get(rt, call, "getGenerator");
}

//
// node's dhGetPublicKey(encoding).
//
pub fn dh_get_public_key_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return dh_get(rt, call, "getPublicKey");
}

//
// node's dhGetPrivateKey(encoding).
//
pub fn dh_get_private_key_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return dh_get(rt, call, "getPrivateKey");
}

//
// node's DiffieHellman.prototype.setPublicKey(key, encoding) and setPrivateKey: store the key on
// the handle and return this.
//
pub fn dh_set(rt: *Runtime, call: *const NativeCall, comptime name: []const u8) Thrown!Value {
    const state = crypto.state_of(call);
    const key = try array_buffer_or_view(rt, state, argument(call, 0), "key", argument(call, 1));
    _ = try call_handle(rt, state, call.this, name, &.{key});
    return call.this;
}

//
// node's DiffieHellman.prototype.setPublicKey(key, encoding).
//
pub fn dh_set_public_key_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return dh_set(rt, call, "setPublicKey");
}

//
// node's DiffieHellman.prototype.setPrivateKey(key, encoding).
//
pub fn dh_set_private_key_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return dh_set(rt, call, "setPrivateKey");
}

//
// node's createDiffieHellman(sizeOrKey, keyEncoding, generator, genEncoding) in crypto.js.
//
pub fn create_diffie_hellman_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = crypto.state_of(call);
    const constructor = try node_shared.state_get(rt, state, "DiffieHellman");
    const forwarded = [_]Value{ argument(call, 0), argument(call, 1), argument(call, 2), argument(call, 3) };
    return function.construct(rt, constructor, &forwarded, constructor);
}

//
// node's createDiffieHellmanGroup(name) in crypto.js, which getDiffieHellman is too.
//
pub fn create_diffie_hellman_group_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = crypto.state_of(call);
    const constructor = try node_shared.state_get(rt, state, "DiffieHellmanGroup");
    return function.construct(rt, constructor, &.{argument(call, 0)}, constructor);
}

//
// Defines a method assigned to a prototype as the JavaScript's `Class.prototype.name = fn` does:
// writable, enumerable and configurable, under the function's own name `function_name`.
//
pub fn assign_method(
    rt: *Runtime,
    prototype: Value,
    name: []const u8,
    function_name: []const u8,
    comptime body: define.NativeBody,
    length: u32,
    state: Value,
) Value {
    const made = define.create_function(rt, body, define.key_of(rt, function_name), length);
    define.slots_of(made)[0] = state;
    object.define_property_with_attributes(rt, prototype, define.key_of(rt, name), made, attribute.default_data);
    return made;
}

//
// Makes the binding's DiffieHellman and DiffieHellmanGroup handle classes, the module's kHandle
// symbol and the JavaScript DiffieHellman and DiffieHellmanGroup functions with their prototype
// methods, keeping each in `state`.
//
pub fn install(rt: *Runtime, state: Value) Thrown!void {
    node_shared.state_set(rt, state, "kHandle", symbol.create_symbol(rt, crypto.text(rt, "kHandle")));
    node_shared.state_set(rt, state, "dhHandles", try node_shared.make_weak_map(rt));
    clear_errors(rt, state);
    const getter = define.create_function(rt, handle_verify_error_body, define.key_of(rt, "verifyError"), 0);
    define.slots_of(getter)[0] = state;
    node_shared.state_set(rt, state, "dhVerifyErrorGetter", getter);
    inline for (.{
        .{ "bindingDiffieHellman", "DiffieHellman", binding_dh_body },
        .{ "bindingDiffieHellmanGroup", "DiffieHellmanGroup", binding_dh_group_body },
    }) |entry| {
        const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
        const prototype = object.create_object(rt, object_prototype);
        const constructor = node_shared.create_class(rt, entry[2], entry[1], 0, prototype, 0, state);
        inline for (.{
            .{ "generateKeys", handle_generate_keys_body },
            .{ "computeSecret", handle_compute_secret_body },
            .{ "getPrime", handle_get_prime_body },
            .{ "getGenerator", handle_get_generator_body },
            .{ "getPublicKey", handle_get_public_key_body },
            .{ "getPrivateKey", handle_get_private_key_body },
            .{ "setPublicKey", handle_set_public_key_body },
            .{ "setPrivateKey", handle_set_private_key_body },
        }) |method| {
            _ = node_shared.define_method_on(rt, prototype, method[0], method[1], 0, state, true);
        }
        node_shared.state_set(rt, state, entry[0], constructor);
    }
    const diffie_hellman = node_shared.make_plain_function(rt, diffie_hellman_body, "DiffieHellman", 4, state);
    const group = node_shared.make_plain_function(rt, diffie_hellman_group_body, "DiffieHellmanGroup", 1, state);
    node_shared.state_set(rt, state, "DiffieHellman", diffie_hellman);
    node_shared.state_set(rt, state, "DiffieHellmanGroup", group);
    const dh_prototype = try crypto.property(rt, diffie_hellman, "prototype");
    const group_prototype = try crypto.property(rt, group, "prototype");
    // DiffieHellmanGroup.prototype.x = DiffieHellman.prototype.x = fn, one function for both.
    inline for (.{
        .{ "generateKeys", "dhGenerateKeys", dh_generate_keys_body, 1 },
        .{ "computeSecret", "dhComputeSecret", dh_compute_secret_body, 3 },
        .{ "getPrime", "dhGetPrime", dh_get_prime_body, 1 },
        .{ "getGenerator", "dhGetGenerator", dh_get_generator_body, 1 },
        .{ "getPublicKey", "dhGetPublicKey", dh_get_public_key_body, 1 },
        .{ "getPrivateKey", "dhGetPrivateKey", dh_get_private_key_body, 1 },
    }) |method| {
        const made = assign_method(rt, dh_prototype, method[0], method[1], method[2], method[3], state);
        object.define_property_with_attributes(rt, group_prototype, define.key_of(rt, method[0]), made, attribute.default_data);
    }
    _ = assign_method(rt, dh_prototype, "setPublicKey", "setPublicKey", dh_set_public_key_body, 2, state);
    _ = assign_method(rt, dh_prototype, "setPrivateKey", "setPrivateKey", dh_set_private_key_body, 2, state);
}

test {
    _ = @import("node-crypto-dh.test.zig");
}
