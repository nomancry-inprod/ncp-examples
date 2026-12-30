# Nomancry C99 Runtime Interop Kit

Minimal starter showing an Nomancry `.nc` application paired with the unified
54-header C99 runtime SDK (`runtime/nc_stack.h`, version
`nc-stack-1.1.0`), including `nc_reactor_net.h` under the network
subsystem.

## Contents

- `nc.toml`, strict least-privilege policy (`allow = ["IO", "Env"]`, no `FFI` or network calls needed for the schema/contract example).
- `src/main.nc`, `#[derive(Json)]` mirror of `nc_stack_capabilities_json()`, `#[no_heap]` contract-checked SDK module counts (`54` full / `43` with `NC_STACK_NO_NETWORK`), power-of-two ring buffer checks matching `nc_rnet_ring_t`, and built-in unit tests.

## Quickstart

From the repository root (after building the `nc` CLI):

```sh
# 1. Verify the Nomancry app
nc check examples/nc_c_interop_kit/src/main.nc
nc test examples/nc_c_interop_kit/src/main.nc
nc build examples/nc_c_interop_kit/src/main.nc

# 2. Verify the 54-header C99 SDK co-inclusion alongside the app (zero -lm)
cc -std=c99 -O2 -Wall -Wextra -Werror -Iruntime tests/test_wave10_stack_coinclusion.c -o /tmp/test_w10_coinclusion
/tmp/test_w10_coinclusion

# 3. Optional: opt out of the network subsystem (11 headers -> 43 total)
cc -std=c99 -O2 -Wall -Wextra -Werror -DNC_STACK_NO_NETWORK -Iruntime tests/test_nc_stack_sdk.c -o /tmp/test_sdk_nonet
```

## Notes

- All 54 headers in `runtime/nc_stack.h` are strict ISO C99, header-only, `static inline`, zero external dependencies, and require no `-lm`.
- Codegen-only PQC wrapper headers (`nc_hybrid_sig*.h`, `nc_mldsa.h`, `nc_mlkem.h`, `nc_xwing*.h`) remain intentionally excluded from `nc_stack.h`.
