"""
AgentOS – Research worker.

Searches the web, retrieves content, deduplicates sources, cross-verifies
factual claims, and produces an evidence-backed summary.
"""

from __future__ import annotations

import hashlib
import json
import time
import uuid
from datetime import datetime, timezone
from typing import Any, Dict, List, Optional
from urllib.parse import urlparse

import httpx

from core.config import settings
from core.logging_config import get_logger
from core.storage import artifact_key, upload_text
from schemas.worker import EvidenceReference, ResourceUsage, WorkerInput, WorkerResult
from services.workers.base import BaseWorker

logger = get_logger(__name__)

_RESEARCH_SYSTEM_PROMPT = """You are a rigorous research assistant.

Your task is to synthesise information from the provided web sources into an accurate,
well-structured summary. Follow these rules:

1. Every factual claim must be supported by at least one provided source.
2. Do not invent facts not present in the sources.
3. When sources conflict, report both perspectives and note the discrepancy.
4. Label derived values, assumptions, and confidence levels explicitly.
5. For each key claim, include the source URL in [brackets].

Return a JSON object with:
{
  "summary": "...",
  "key_findings": ["...", "..."],
  "discrepancies": ["..."],
  "confidence": 0.0–1.0,
  "limitations": ["..."]
}"""


class ResearchWorker(BaseWorker):
    """Web research capability worker."""

    capability_class = "research"

    async def _run(self, worker_input: WorkerInput) -> WorkerResult:
        query: str = worker_input.inputs.get("query", worker_input.objective)
        max_sources: int = int(worker_input.inputs.get("max_sources", 5))
        require_cross_verification: bool = bool(
            worker_input.inputs.get("require_cross_verification", False)
        )

        # ── Step 1: Generate search queries ──────────────────────────────────
        queries_content, q_tokens = await self._llm_call(
            system_prompt=(
                "You are a search-query generator. Given a research objective, "
                "produce 3 diverse, specific search queries. Return a JSON array of strings."
            ),
            user_prompt=f"Research objective: {query}",
            response_format={"type": "json_object"},
        )
        try:
            queries_data = json.loads(queries_content)
            if isinstance(queries_data, dict):
                queries = queries_data.get("queries", [query])
            elif isinstance(queries_data, list):
                queries = queries_data
            else:
                queries = [query]
        except (json.JSONDecodeError, KeyError):
            queries = [query]

        queries = queries[:3]

        # ── Step 2: Fetch sources ─────────────────────────────────────────────
        sources: List[Dict[str, Any]] = []
        seen_hashes: set[str] = set()

        async with httpx.AsyncClient(
            timeout=httpx.Timeout(connect=10.0, read=30.0, write=10.0, pool=5.0),
            follow_redirects=True,
            headers={"User-Agent": "AgentOS-Research/1.0"},
            limits=httpx.Limits(max_connections=8),
        ) as client:
            for q in queries:
                if len(sources) >= max_sources:
                    break
                retrieved = await self._search_and_fetch(client, q, max_sources - len(sources))
                for src in retrieved:
                    content_hash = hashlib.sha256(
                        src.get("extracted_text", "").encode()
                    ).hexdigest()
                    if content_hash in seen_hashes:
                        continue  # deduplicate by content hash
                    seen_hashes.add(content_hash)
                    src["content_hash"] = content_hash
                    sources.append(src)

        if not sources:
            return WorkerResult(
                subtask_id=worker_input.subtask_id,
                status="failed",
                summary="No web sources could be retrieved for the given query.",
                error_code="NO_SOURCES_FOUND",
                error_message=f"Query: {query!r}",
                confidence_estimate=0.0,
            )

        # ── Step 3: Synthesise ────────────────────────────────────────────────
        sources_text = json.dumps(
            [
                {
                    "url": s["url"],
                    "title": s.get("title", ""),
                    "text": (s.get("extracted_text", "") or "")[:3000],
                }
                for s in sources
            ],
            indent=2,
        )

        synthesis_content, syn_tokens = await self._llm_call(
            system_prompt=_RESEARCH_SYSTEM_PROMPT,
            user_prompt=(
                f"Research objective: {query}\n\n"
                f"Retrieved sources:\n{sources_text}"
            ),
            response_format={"type": "json_object"},
        )

        try:
            synthesis = json.loads(synthesis_content)
        except json.JSONDecodeError:
            synthesis = {
                "summary": synthesis_content,
                "key_findings": [],
                "discrepancies": [],
                "confidence": 0.5,
                "limitations": ["JSON parsing failed; raw text summary provided."],
            }

        total_confidence = float(synthesis.get("confidence", 0.5))

        # Cross-verification penalty
        if require_cross_verification and len(sources) < 2:
            total_confidence *= 0.7
            synthesis.setdefault("limitations", []).append(
                "Cross-verification required but only one source found."
            )

        # ── Step 4: Store research output as artifact ─────────────────────────
        output_payload = {
            "sources": sources,
            "synthesis": synthesis,
            "queries_used": queries,
            "source_count": len(sources),
        }
        output_key = artifact_key(
            str(worker_input.task_id),
            f"research_{worker_input.subtask_id}.json",
        )
        await upload_text(
            bucket=settings.MINIO_ARTIFACTS_BUCKET,
            key=output_key,
            text=json.dumps(output_payload, default=str, indent=2),
            content_type="application/json",
        )
        self._record_tool_call(
            tool_name="upload_artifact",
            input_summary=f"key={output_key}",
            output_summary=f"size={len(json.dumps(output_payload))} bytes",
            success=True,
        )

        # ── Build evidence references ─────────────────────────────────────────
        evidence_refs = [
            EvidenceReference(
                source_url=s.get("url"),
                excerpt=(s.get("extracted_text") or "")[:300],
                retrieval_timestamp=datetime.fromisoformat(
                    s.get("retrieval_timestamp", datetime.now(tz=timezone.utc).isoformat())
                ),
                content_hash=s.get("content_hash"),
                confidence=s.get("confidence", 0.7),
                publisher_name=s.get("publisher"),
            )
            for s in sources
        ]

        return WorkerResult(
            subtask_id=worker_input.subtask_id,
            status="completed",
            summary=synthesis.get("summary", "")[:500],
            output_keys=[output_key],
            output_data={
                "summary": synthesis.get("summary", ""),
                "key_findings": synthesis.get("key_findings", []),
                "discrepancies": synthesis.get("discrepancies", []),
                "limitations": synthesis.get("limitations", []),
                "source_count": len(sources),
            },
            evidence_references=evidence_refs,
            validation_notes=[
                f"Sources retrieved: {len(sources)}",
                f"Queries used: {queries}",
                f"Cross-verification required: {require_cross_verification}",
            ],
            confidence_estimate=min(1.0, max(0.0, total_confidence)),
            resource_usage=ResourceUsage(
                tokens_total=q_tokens + syn_tokens,
            ),
        )

    async def _search_and_fetch(
        self,
        client: httpx.AsyncClient,
        query: str,
        max_results: int,
    ) -> List[Dict[str, Any]]:
        """
        Use DuckDuckGo Instant Answer API for initial results, then fetch
        each page for full content.
        """
        sources: List[Dict[str, Any]] = []
        retrieval_ts = datetime.now(tz=timezone.utc).isoformat()

        start_fetch = time.monotonic()
        try:
            # DuckDuckGo HTML search (no API key required)
            resp = await client.get(
                "https://html.duckduckgo.com/html/",
                params={"q": query},
                headers={"Accept": "text/html"},
                timeout=15.0,
            )
            self._record_tool_call(
                tool_name="web_search",
                input_summary=f"query={query!r}",
                output_summary=f"status={resp.status_code}",
                elapsed_ms=int((time.monotonic() - start_fetch) * 1000),
                success=resp.status_code == 200,
            )

            if resp.status_code != 200:
                return sources

            from bs4 import BeautifulSoup

            soup = BeautifulSoup(resp.text, "lxml")
            result_links = soup.select("a.result__a")
            urls: List[str] = []
            for link in result_links:
                href = link.get("href", "")
                if href and href.startswith("http"):
                    parsed = urlparse(href)
                    if parsed.scheme in ("http", "https"):
                        urls.append(href)
                if len(urls) >= max_results:
                    break

        except Exception as exc:
            self._record_tool_call(
                tool_name="web_search",
                input_summary=f"query={query!r}",
                success=False,
                error=str(exc),
            )
            return sources

        # Fetch each result page for full content
        for url in urls[:max_results]:
            try:
                page_start = time.monotonic()
                page_resp = await client.get(url, timeout=20.0)
                elapsed_ms = int((time.monotonic() - page_start) * 1000)

                if page_resp.status_code != 200:
                    continue

                from bs4 import BeautifulSoup

                page_soup = BeautifulSoup(page_resp.text, "lxml")
                # Remove scripts, styles, nav elements
                for tag in page_soup(["script", "style", "nav", "header", "footer", "aside"]):
                    tag.decompose()

                title_tag = page_soup.find("title")
                title = title_tag.get_text(strip=True) if title_tag else ""
                body_text = page_soup.get_text(separator=" ", strip=True)[:8000]

                self._record_tool_call(
                    tool_name="fetch_url",
                    input_summary=f"url={url[:80]}",
                    output_summary=f"chars={len(body_text)}",
                    elapsed_ms=elapsed_ms,
                    success=True,
                )

                sources.append(
                    {
                        "url": url,
                        "title": title,
                        "extracted_text": body_text,
                        "retrieval_timestamp": retrieval_ts,
                        "confidence": 0.75,
                    }
                )

            except Exception as exc:
                self._record_tool_call(
                    tool_name="fetch_url",
                    input_summary=f"url={url[:80]}",
                    success=False,
                    error=str(exc),
                )

        return sources
