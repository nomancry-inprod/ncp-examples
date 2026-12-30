# nc_concurrent_api

Example concurrent request pipeline written in pure Nomancry (`.nc`) demonstrating:

- **Deadline budgets & child clamping** (`clamp_deadline_ms`, `remaining_ms` with `pre`/`post` contracts)
- **Cancellation propagation** (`CancelToken` parent-child hierarchy)
- **Backpressure admission control** (200 Admit, 503 ShedLoad with `Retry-After`, 504 Deadline Expired)
- **Graceful shutdown draining** (`pipeline_begin_drain` -> complete in-flight -> `pipeline_is_drained`)
- **`#[derive(Json)]` structured result serialization**

## Run

```bash
nc check examples/nc_concurrent_api/src/main.nc
nc test examples/nc_concurrent_api/src/main.nc
nc build examples/nc_concurrent_api/src/main.nc
```
