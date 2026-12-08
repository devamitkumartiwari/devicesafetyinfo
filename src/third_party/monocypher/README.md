Monocypher 4.0.2 (https://monocypher.org), trimmed to what secure env uses. Dual-licensed BSD-2-Clause / CC0-1.0; see LICENCE.md.
Unused functions were removed (Argon2, one-shot AEAD lock/unlock, XChaCha20, EdDSA signing, Elligator,
SHA-512 HMAC/HKDF, Ed25519 signing); every kept function is byte-for-byte upstream code.
Used by the encrypted env config (src/dsi_env.c): ChaCha20-Poly1305 (RFC 8439), BLAKE2b, X25519 and
(optional/monocypher-ed25519.c, copied here) Ed25519 signature checks for signed refresh bundles.
