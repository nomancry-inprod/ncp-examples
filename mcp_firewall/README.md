# Zero-Trust MCP Firewall / Tool Proxy (`examples/mcp_firewall`)

A reference Zero-Trust proxy sitting between an AI Agent and the host machine, built with **Nomancry v2.7.0** primitives:

- **Compile-time `untrusted[T]` isolation** (`E223_UNTRUSTED_SINK`): raw WebSocket payloads cannot reach `proc_run` without passing `validate_mcp_request` + explicit `trust(...)`.
- **Compile-time `secret[T]` protection** (`E216_SECRET_LEAK` / `E220_MISSING_DECLASSIFY`): HardwareKey-unsealed tokens are wrapped in `secret[str]` and compared via constant-time `ct_eq`.
- **RFC 6455 WebSocket frames & streaming stdout**: `ws_decode_frame` / `ws_encode_text_frame` + `stdout_write` / `stdout_flush`.
- **Native HardwareKey**: `hwkey_seal` / `hwkey_unseal` (Windows DPAPI, POSIX AEAD fallback) gated by `uses [Crypto.HardwareKey]`.
- **Capability budgets**: `autonomy_budget_check` + `nc.toml` `[policy]` (`allow_cmds`, `deny = ["FS.Write", "Net.Http", "Net.Https", "Net.Listen", "FFI"]`) and `[ai] max_steps = 16`.
- **Runtime defense-in-depth**: strict RFC 8259 JSON parsing (`json_is_valid`), tool allowlist, shell-metacharacter blocking, prompt-injection filtering, and stdout secret redaction.

## Verify

```bash
# Build v2.7.0 compiler first if needed
cargo build --release

# 1. Static check & policy audit
./target/release/nc check --manifest examples/mcp_firewall/nc.toml
./target/release/nc audit examples/mcp_firewall/src/firewall.nc
./target/release/nc audit examples/mcp_firewall/src/main.nc

# 2. Run unit tests (WS decode, injection block, redaction, budget, HardwareKey)
./target/release/nc test examples/mcp_firewall/src/firewall.nc

# 3. Run the proxy demo (streams 4 RFC 6455 WebSocket response frames)
./target/release/nc run --manifest examples/mcp_firewall/nc.toml

# 4. Verify compile-time blocks (both MUST fail to compile)
./target/release/nc check examples/mcp_firewall/bad_untrusted_shell.nc
./target/release/nc check examples/mcp_firewall/bad_secret_leak.nc
```
