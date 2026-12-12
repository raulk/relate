[package]
name = "relate"
edition = "v0.13.3"
version = "0.1.0"

[dependencies]
ael = { path = ".gen/ael" }
packs = { path = ".gen/packs" }

[ael]
ignore = ["clients/javascript/index.d.ts", "surfaces/relate-wasm/js/envelope.d.ts", "surfaces/relate-wasm/js/opfs.d.ts", "surfaces/relate-wasm/js/trap.d.ts", "testdata/**"]
