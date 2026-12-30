# Nomancry WASM Edge Worker Example

Minimal Cloudflare Workers / WinterCG edge compute handler compiled from Nomancry (`edge_handler.nc`) to WebAssembly 1.0.

## Build & Local Self-Test

```bash
nc build edge_handler.nc --target wasm32-wasi -o edge_handler.wasm
node worker.mjs --self-test ./edge_handler.wasm
```

## Deploy with Wrangler

```bash
wrangler deploy
```
