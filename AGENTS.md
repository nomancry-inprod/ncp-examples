# AGENTS.md - ncp-examples

## Purpose

Reference applications, starter kits, and integration examples for Nomancry (`nc v0.0.44`).

## Conventions

- Never commit `.nc/`, `.nc-cache/`, `target/`, or runtime database/log artifacts; they are ignored by the root `.gitignore`.
- Keep intentional negative-test files (`bad_*.nc`, `buggy_contract.nc`, `cycle_*.nc`) intact.
- The 12 example `nc.toml` manifests resolve sibling repos directly (`../../nomancry/packages/...` for core built-in packages and `../../ncp-packages/...` for ecosystem packages); clone `nomancry`, `ncp-packages`, and `ncp-examples` side by side.
- Never hardcode passwords in `docker-compose.yml` files; use `${VAR:?message}` expansion.
- Use `nc`, `nomancry-inprod`, and `.nc` naming consistently.
