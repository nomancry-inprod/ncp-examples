# AGENTS.md - ncp-examples

## Purpose

Reference applications, starter kits, and integration examples for Nomancry (`nc v4.4.0`).

## Conventions

- Never commit `.nc/`, `.nc-cache/`, `target/`, or runtime database/log artifacts; they are ignored by the root `.gitignore`.
- Keep intentional negative-test files (`bad_*.nc`, `buggy_contract.nc`, `cycle_*.nc`) intact.
- Several `nc.toml` files still reference `../../packages/...` from the original monorepo layout (15 core built-in modules live in `nomancry/packages/`, and the remaining ecosystem packages live in `nomancry-inprod/ncp-packages`). Document any path assumptions rather than silently deleting dependencies.
- Never hardcode passwords in `docker-compose.yml` files; use `${VAR:?message}` expansion.
- Use `nc`, `nomancry-inprod`, and `.nc` naming consistently.
