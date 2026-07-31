"""
AgentOS – Browser automation worker.

Navigates websites in an isolated browser profile, reads rendered content,
and keeps a complete action log.

SAFETY RULES (enforced at runtime):
  - Stops and requests approval before form submission, purchase, login,
    or acceptance of legally binding terms.
  - All actions are logged with URL, timestamp, action type, selector,
    result, and screenshot key references.
"""

from __future__ import annotations

import json
import time
import uuid
from datetime import datetime, timezone
from typing import Any, Dict, List, Optional

from core.config import settings
from core.logging_config import get_logger
from core.storage import artifact_key, upload_bytes, upload_text
from schemas.worker import ResourceUsage, WorkerInput, WorkerResult
from services.workers.base import BaseWorker

logger = get_logger(__name__)

# Actions that require user approval before execution
_APPROVAL_REQUIRED_ACTIONS = frozenset(
    {"submit_form", "purchase", "login", "accept_terms", "send_message", "create_account"}
)


class BrowserAutomationWorker(BaseWorker):
    """Browser automation capability worker using Playwright."""

    capability_class = "browser_automation"

    async def _run(self, worker_input: WorkerInput) -> WorkerResult:
        url: str = worker_input.inputs.get("url", "")
        actions: List[Dict[str, Any]] = worker_input.inputs.get("actions", [])

        if not url:
            return WorkerResult(
                subtask_id=worker_input.subtask_id,
                status="failed",
                summary="No URL provided.",
                error_code="MISSING_INPUT",
                error_message="inputs.url is required.",
                confidence_estimate=0.0,
            )

        # Check for approval-required actions before proceeding
        risky_actions = [
            a["action_type"]
            for a in actions
            if a.get("action_type") in _APPROVAL_REQUIRED_ACTIONS
        ]
        if risky_actions:
            return WorkerResult(
                subtask_id=worker_input.subtask_id,
                status="failed",
                summary=f"Actions {risky_actions} require explicit user approval before execution.",
                error_code="APPROVAL_REQUIRED",
                error_message=(
                    f"The following actions require user approval: {risky_actions}. "
                    "Re-submit with explicit approval grant."
                ),
                confidence_estimate=0.0,
            )

        action_log: List[Dict[str, Any]] = []
        screenshot_keys: List[str] = []
        output_keys: List[str] = []
        page_content = ""
        final_url = url

        try:
            from playwright.async_api import async_playwright

            async with async_playwright() as p:
                browser = await p.chromium.launch(
                    headless=True,
                    args=[
                        "--no-sandbox",
                        "--disable-setuid-sandbox",
                        "--disable-dev-shm-usage",
                        "--disable-gpu",
                        "--single-process",
                    ],
                )
                context = await browser.new_context(
                    user_agent="AgentOS-Browser/1.0",
                    java_script_enabled=True,
                    accept_downloads=True,
                    ignore_https_errors=False,
                )
                page = await context.new_page()

                # Default navigation timeout
                page.set_default_navigation_timeout(
                    settings.BROWSER_MAX_NAVIGATION_TIMEOUT_MS
                )
                page.set_default_timeout(settings.BROWSER_MAX_NAVIGATION_TIMEOUT_MS)

                for action_spec in actions:
                    action_type: str = action_spec.get("action_type", "")
                    selector: Optional[str] = action_spec.get("selector")
                    value: Optional[str] = action_spec.get("value")

                    action_entry: Dict[str, Any] = {
                        "action_type": action_type,
                        "url": page.url,
                        "timestamp": datetime.now(tz=timezone.utc).isoformat(),
                        "selector": selector,
                        "value": value,
                        "result": None,
                        "error": None,
                    }

                    action_start = time.monotonic()
                    try:
                        if action_type == "navigate":
                            target_url = value or url
                            await page.goto(
                                target_url,
                                wait_until="domcontentloaded",
                                timeout=settings.BROWSER_MAX_NAVIGATION_TIMEOUT_MS,
                            )
                            final_url = page.url
                            action_entry["result"] = f"Navigated to {final_url}"

                        elif action_type == "read_content":
                            page_content = await page.content()
                            from bs4 import BeautifulSoup
                            soup = BeautifulSoup(page_content, "lxml")
                            for tag in soup(["script", "style", "nav"]):
                                tag.decompose()
                            page_content = soup.get_text(separator=" ", strip=True)[:10000]
                            action_entry["result"] = f"Read {len(page_content)} chars"

                        elif action_type == "extract_text":
                            if selector:
                                elem = await page.query_selector(selector)
                                text = await elem.inner_text() if elem else ""
                                action_entry["result"] = text[:2000]
                            else:
                                body = await page.inner_text("body")
                                action_entry["result"] = body[:2000]

                        elif action_type == "click":
                            if selector:
                                await page.click(selector)
                                action_entry["result"] = f"Clicked {selector!r}"

                        elif action_type == "scroll":
                            await page.evaluate("window.scrollBy(0, window.innerHeight)")
                            action_entry["result"] = "Scrolled one viewport"

                        elif action_type == "screenshot":
                            screenshot_bytes: bytes = await page.screenshot(
                                full_page=True, type="png"
                            )
                            ss_key = artifact_key(
                                str(worker_input.task_id),
                                f"browser_{worker_input.subtask_id}/screenshot_{len(screenshot_keys)}.png",
                            )
                            await upload_bytes(
                                bucket=settings.MINIO_ARTIFACTS_BUCKET,
                                key=ss_key,
                                data=screenshot_bytes,
                                content_type="image/png",
                            )
                            screenshot_keys.append(ss_key)
                            output_keys.append(ss_key)
                            action_entry["result"] = f"Screenshot saved: {ss_key}"

                        else:
                            action_entry["error"] = f"Unknown action type: {action_type!r}"

                    except Exception as exc:
                        action_entry["error"] = str(exc)
                        logger.warning(
                            "Browser action failed",
                            action_type=action_type,
                            error=str(exc),
                        )

                    action_entry["elapsed_ms"] = int((time.monotonic() - action_start) * 1000)
                    action_log.append(action_entry)

                self._record_tool_call(
                    tool_name="browser_automation",
                    input_summary=f"url={url[:80]} actions={len(actions)}",
                    output_summary=f"final_url={final_url[:80]} screenshots={len(screenshot_keys)}",
                    success=True,
                )

                await context.close()
                await browser.close()

        except ImportError:
            # Playwright not installed – return informative failure
            return WorkerResult(
                subtask_id=worker_input.subtask_id,
                status="failed",
                summary="Playwright is not installed in this environment.",
                error_code="PLAYWRIGHT_NOT_INSTALLED",
                error_message=(
                    "Install playwright: `pip install playwright && playwright install chromium`"
                ),
                confidence_estimate=0.0,
            )
        except Exception as exc:
            return WorkerResult(
                subtask_id=worker_input.subtask_id,
                status="failed",
                summary=f"Browser automation failed: {exc}",
                error_code="BROWSER_FAILED",
                error_message=str(exc),
                action_log=action_log,
                confidence_estimate=0.0,
            )

        # ── Upload action log ──────────────────────────────────────────────────
        log_key = artifact_key(
            str(worker_input.task_id),
            f"browser_{worker_input.subtask_id}/action_log.json",
        )
        await upload_text(
            bucket=settings.MINIO_ARTIFACTS_BUCKET,
            key=log_key,
            text=json.dumps(action_log, default=str, indent=2),
            content_type="application/json",
        )
        output_keys.append(log_key)

        errors = [a["error"] for a in action_log if a.get("error")]
        confidence = max(0.0, 1.0 - (len(errors) / max(len(action_log), 1)))

        return WorkerResult(
            subtask_id=worker_input.subtask_id,
            status="completed",
            summary=f"Browser automation complete. {len(action_log)} actions, {len(screenshot_keys)} screenshots.",
            output_keys=output_keys,
            output_data={
                "action_log": action_log,
                "final_url": final_url,
                "page_content": page_content[:2000],
                "screenshot_keys": screenshot_keys,
                "error_count": len(errors),
            },
            validation_notes=[
                f"Actions executed: {len(action_log)}",
                f"Errors: {len(errors)}",
                f"Screenshots: {len(screenshot_keys)}",
                f"Final URL: {final_url}",
            ],
            confidence_estimate=confidence,
        )
