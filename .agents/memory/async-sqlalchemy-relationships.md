---
name: Async SQLAlchemy relationship loading
description: AsyncSession relationship access must avoid implicit lazy IO.
---

Use eager loading for ORM relationships that are accessed from async request handlers or services; implicit lazy loading can raise `MissingGreenlet` because it attempts IO outside SQLAlchemy's greenlet context.

**Why:** Async SQLAlchemy cannot safely perform relationship IO on ordinary attribute access after the query has returned.

**How to apply:** Prefer `selectinload`/`joinedload` on the query, or configure the relationship with an eager loader when the relationship is routinely needed.