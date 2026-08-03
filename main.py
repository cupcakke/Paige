"""Production entry point for the AgentOS FastAPI service.

The publishing runtime starts the command configured in ``.replit`` from the
repository root.  Keep this small bootstrap module at that location and let
Uvicorn serve the actual application from ``backend/api/main.py``.
"""

from __future__ import annotations

import os
import sys


ROOT = os.path.dirname(os.path.abspath(__file__))
BACKEND_DIR = os.path.join(ROOT, "backend")
if BACKEND_DIR not in sys.path:
    sys.path.insert(0, BACKEND_DIR)

import uvicorn


if __name__ == "__main__":
    uvicorn.run(
        "api.main:app",
        host="0.0.0.0",
        port=int(os.environ.get("PORT", "5000")),
        proxy_headers=True,
        forwarded_allow_ips="*",
    )
