---
name: Deployment Python runtime
description: Production entry points must use the same Python ABI as installed native packages.
---

Pin the production run command to the project's configured Python runtime when native wheels are installed in a version-specific workspace environment.

**Why:** Running a different system Python can import the workspace packages but fail on native extensions such as `pydantic_core`, causing an immediate zero-exit startup failure and healthcheck refusal.

**How to apply:** Keep a root production bootstrap that honors `PORT` and binds `0.0.0.0`, then run it with the matching project interpreter rather than an ambiguous `python3`.