---
name: Native glass preview
description: Preview behavior of the native glass-renderer fallback in the AgentOS frontend.
---

The AgentOS frontend includes a native glass-renderer compatibility layer. In the ordinary browser preview, its fallback intentionally removes the glass backgrounds and leaves the dark theme visible, so automated screenshots can look nearly black even when the DOM and controls are rendered correctly.

**Why:** The project supports a native host in addition to the browser preview, and the fallback CSS prioritizes native compositing behavior over browser screenshot contrast.

**How to apply:** Treat a dark preview screenshot as a visual verification limitation first. Verify workflow logs, HTTP responses, DOM state, and browser errors before changing the theme or removing the renderer fallback.