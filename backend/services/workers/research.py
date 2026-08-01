from __future__ import annotations

import asyncio
import hashlib
import ipaddress
import json
import math
import socket
import time
from datetime import datetime, timezone
from typing import Any
from urllib.parse import parse_qs, unquote, urljoin, urlparse

import httpx
from bs4 import BeautifulSoup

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

Return a JSON object with exactly this structure:
{
  "summary": "...",
  "key_findings": ["...", "..."],
  "discrepancies": ["..."],
  "confidence": 0.0,
  "limitations": ["..."]
}

The confidence value must be a finite number between 0.0 and 1.0."""

_SEARCH_URL = "https://html.duckduckgo.com/html/"
_USER_AGENT = "AgentOS-Research/1.0"
_MAX_QUERY_COUNT = 3
_MAX_SOURCE_COUNT = 20
_MAX_SEARCH_RESPONSE_BYTES = 2_000_000
_MAX_PAGE_RESPONSE_BYTES = 5_000_000
_MAX_EXTRACTED_TEXT_LENGTH = 8_000
_MAX_SYNTHESIS_TEXT_LENGTH = 3_000
_MAX_REDIRECTS = 5
_ALLOWED_SCHEMES = frozenset({"http", "https"})
_ALLOWED_CONTENT_TYPES = frozenset(
    {
        "application/xhtml+xml",
        "text/html",
        "text/plain",
    }
)


class ResearchWorker(BaseWorker):
    capability_class = "research"

    async def _run(self, worker_input: WorkerInput) -> WorkerResult:
        query = self._normalise_query(
            worker_input.inputs.get("query", worker_input.objective)
        )
        max_sources = self._parse_max_sources(
            worker_input.inputs.get("max_sources", 5)
        )
        require_cross_verification = self._parse_boolean(
            worker_input.inputs.get("require_cross_verification", False)
        )

        queries_content, query_tokens = await self._llm_call(
            system_prompt=(
                "You are a search-query generator. Given a research objective, "
                "produce three diverse and specific web search queries. Return only "
                'a JSON object with this structure: {"queries": ["...", "...", "..."]}.'
            ),
            user_prompt=f"Research objective: {query}",
            response_format={"type": "json_object"},
        )

        queries = self._parse_queries(queries_content, query)

        sources: list[dict[str, Any]] = []
        seen_hashes: set[str] = set()
        seen_urls: set[str] = set()

        async with httpx.AsyncClient(
            timeout=httpx.Timeout(
                connect=10.0,
                read=30.0,
                write=10.0,
                pool=10.0,
            ),
            follow_redirects=False,
            headers={
                "User-Agent": _USER_AGENT,
                "Accept-Language": "en-US,en;q=0.9",
            },
            limits=httpx.Limits(
                max_connections=8,
                max_keepalive_connections=4,
                keepalive_expiry=20.0,
            ),
        ) as client:
            for search_query in queries:
                if len(sources) >= max_sources:
                    break

                remaining = max_sources - len(sources)
                retrieved = await self._search_and_fetch(
                    client=client,
                    query=search_query,
                    max_results=remaining,
                )

                for source in retrieved:
                    source_url = self._canonicalise_url(
                        self._safe_string(source.get("url"))
                    )
                    extracted_text = self._normalise_text(
                        self._safe_string(source.get("extracted_text"))
                    )

                    if not source_url or not extracted_text:
                        continue

                    if source_url in seen_urls:
                        continue

                    content_hash = hashlib.sha256(
                        extracted_text.encode("utf-8")
                    ).hexdigest()

                    if content_hash in seen_hashes:
                        continue

                    seen_urls.add(source_url)
                    seen_hashes.add(content_hash)
                    source["url"] = source_url
                    source["extracted_text"] = extracted_text
                    source["content_hash"] = content_hash
                    sources.append(source)

                    if len(sources) >= max_sources:
                        break

        if not sources:
            return WorkerResult(
                subtask_id=worker_input.subtask_id,
                status="failed",
                summary="No web sources could be retrieved for the given query.",
                error_code="NO_SOURCES_FOUND",
                error_message=f"Query: {query!r}",
                confidence_estimate=0.0,
                resource_usage=ResourceUsage(
                    tokens_total=self._normalise_token_count(query_tokens)
                ),
            )

        sources_text = json.dumps(
            [
                {
                    "url": source["url"],
                    "title": self._safe_string(source.get("title")),
                    "text": self._safe_string(
                        source.get("extracted_text")
                    )[:_MAX_SYNTHESIS_TEXT_LENGTH],
                }
                for source in sources
            ],
            ensure_ascii=False,
            indent=2,
        )

        synthesis_content, synthesis_tokens = await self._llm_call(
            system_prompt=_RESEARCH_SYSTEM_PROMPT,
            user_prompt=(
                f"Research objective: {query}\n\n"
                f"Retrieved sources:\n{sources_text}"
            ),
            response_format={"type": "json_object"},
        )

        synthesis = self._parse_synthesis(synthesis_content)
        total_confidence = self._clamp_confidence(
            synthesis.get("confidence"),
            default=0.5,
        )

        unique_publishers = {
            self._safe_string(source.get("publisher")).lower()
            for source in sources
            if self._safe_string(source.get("publisher"))
        }

        if require_cross_verification and len(unique_publishers) < 2:
            total_confidence = self._clamp_confidence(
                total_confidence * 0.7,
                default=0.0,
            )
            limitations = synthesis["limitations"]
            limitation = (
                "Cross-verification was required, but fewer than two independent "
                "publishers were retrieved."
            )
            if limitation not in limitations:
                limitations.append(limitation)

        output_payload = {
            "sources": sources,
            "synthesis": synthesis,
            "queries_used": queries,
            "source_count": len(sources),
        }
        output_json = json.dumps(
            output_payload,
            ensure_ascii=False,
            default=str,
            indent=2,
        )
        output_key = artifact_key(
            str(worker_input.task_id),
            f"research_{worker_input.subtask_id}.json",
        )

        await upload_text(
            bucket=settings.MINIO_ARTIFACTS_BUCKET,
            key=output_key,
            text=output_json,
            content_type="application/json",
        )

        self._record_tool_call(
            tool_name="upload_artifact",
            input_summary=f"key={output_key}",
            output_summary=(
                f"size={len(output_json.encode('utf-8'))} bytes"
            ),
            success=True,
        )

        evidence_references = [
            EvidenceReference(
                source_url=self._safe_string(source.get("url")),
                excerpt=self._safe_string(
                    source.get("extracted_text")
                )[:300],
                retrieval_timestamp=self._parse_timestamp(
                    source.get("retrieval_timestamp")
                ),
                content_hash=self._safe_string(
                    source.get("content_hash")
                ),
                confidence=self._clamp_confidence(
                    source.get("confidence"),
                    default=0.7,
                ),
                publisher_name=self._safe_string(
                    source.get("publisher")
                )
                or None,
            )
            for source in sources
        ]

        return WorkerResult(
            subtask_id=worker_input.subtask_id,
            status="completed",
            summary=synthesis["summary"][:500],
            output_keys=[output_key],
            output_data={
                "summary": synthesis["summary"],
                "key_findings": synthesis["key_findings"],
                "discrepancies": synthesis["discrepancies"],
                "limitations": synthesis["limitations"],
                "source_count": len(sources),
            },
            evidence_references=evidence_references,
            validation_notes=[
                f"Sources retrieved: {len(sources)}",
                f"Independent publishers: {len(unique_publishers)}",
                f"Queries used: {json.dumps(queries, ensure_ascii=False)}",
                f"Cross-verification required: {require_cross_verification}",
            ],
            confidence_estimate=total_confidence,
            resource_usage=ResourceUsage(
                tokens_total=(
                    self._normalise_token_count(query_tokens)
                    + self._normalise_token_count(synthesis_tokens)
                )
            ),
        )

    async def _search_and_fetch(
        self,
        client: httpx.AsyncClient,
        query: str,
        max_results: int,
    ) -> list[dict[str, Any]]:
        if max_results <= 0:
            return []

        search_start = time.monotonic()

        try:
            status_code, _, response_body, final_url = await self._request_bytes(
                client=client,
                url=_SEARCH_URL,
                params={"q": query},
                accept="text/html,application/xhtml+xml",
                max_bytes=_MAX_SEARCH_RESPONSE_BYTES,
                timeout=15.0,
                validate_initial_url=False,
            )
            elapsed_ms = int((time.monotonic() - search_start) * 1000)

            self._record_tool_call(
                tool_name="web_search",
                input_summary=f"query={query!r}",
                output_summary=(
                    f"status={status_code}, bytes={len(response_body)}, "
                    f"url={final_url[:120]}"
                ),
                elapsed_ms=elapsed_ms,
                success=status_code == 200,
            )

            if status_code != 200:
                return []

            search_html = self._decode_body(response_body)
            search_soup = BeautifulSoup(search_html, "html.parser")
            result_links = search_soup.select("a.result__a")
            urls: list[str] = []
            seen_urls: set[str] = set()

            for link in result_links:
                href = self._safe_string(link.get("href"))
                resolved_url = self._resolve_search_result_url(
                    href=href,
                    base_url=final_url,
                )

                if not resolved_url:
                    continue

                canonical_url = self._canonicalise_url(resolved_url)

                if not canonical_url or canonical_url in seen_urls:
                    continue

                seen_urls.add(canonical_url)
                urls.append(canonical_url)

                if len(urls) >= max_results:
                    break

        except Exception as exc:
            self._record_tool_call(
                tool_name="web_search",
                input_summary=f"query={query!r}",
                output_summary="request failed",
                elapsed_ms=int((time.monotonic() - search_start) * 1000),
                success=False,
                error=str(exc),
            )
            logger.warning(
                "Web search failed for query %r: %s",
                query,
                exc,
            )
            return []

        sources: list[dict[str, Any]] = []

        for url in urls:
            page_start = time.monotonic()

            try:
                status_code, headers, page_body, final_url = (
                    await self._request_bytes(
                        client=client,
                        url=url,
                        params=None,
                        accept=(
                            "text/html,application/xhtml+xml,"
                            "text/plain;q=0.9"
                        ),
                        max_bytes=_MAX_PAGE_RESPONSE_BYTES,
                        timeout=20.0,
                        validate_initial_url=True,
                    )
                )
                elapsed_ms = int((time.monotonic() - page_start) * 1000)

                if status_code != 200:
                    self._record_tool_call(
                        tool_name="fetch_url",
                        input_summary=f"url={url[:120]}",
                        output_summary=f"status={status_code}",
                        elapsed_ms=elapsed_ms,
                        success=False,
                    )
                    continue

                content_type = self._content_type(headers)

                if content_type not in _ALLOWED_CONTENT_TYPES:
                    self._record_tool_call(
                        tool_name="fetch_url",
                        input_summary=f"url={url[:120]}",
                        output_summary=(
                            f"unsupported_content_type={content_type or 'unknown'}"
                        ),
                        elapsed_ms=elapsed_ms,
                        success=False,
                    )
                    continue

                page_text = self._decode_body(page_body)

                if content_type == "text/plain":
                    title = ""
                    body_text = self._normalise_text(page_text)
                else:
                    page_soup = BeautifulSoup(page_text, "html.parser")

                    for tag in page_soup(
                        [
                            "script",
                            "style",
                            "noscript",
                            "template",
                            "svg",
                            "canvas",
                            "nav",
                            "header",
                            "footer",
                            "aside",
                            "form",
                        ]
                    ):
                        tag.decompose()

                    title_tag = page_soup.find("title")
                    title = (
                        self._normalise_text(title_tag.get_text(" ", strip=True))
                        if title_tag
                        else ""
                    )
                    body_text = self._normalise_text(
                        page_soup.get_text(separator=" ", strip=True)
                    )

                body_text = body_text[:_MAX_EXTRACTED_TEXT_LENGTH]

                if len(body_text) < 50:
                    self._record_tool_call(
                        tool_name="fetch_url",
                        input_summary=f"url={url[:120]}",
                        output_summary=(
                            f"insufficient_text_chars={len(body_text)}"
                        ),
                        elapsed_ms=elapsed_ms,
                        success=False,
                    )
                    continue

                publisher = self._publisher_from_url(final_url)
                retrieval_timestamp = datetime.now(
                    tz=timezone.utc
                ).isoformat()

                self._record_tool_call(
                    tool_name="fetch_url",
                    input_summary=f"url={url[:120]}",
                    output_summary=(
                        f"status={status_code}, chars={len(body_text)}, "
                        f"final_url={final_url[:120]}"
                    ),
                    elapsed_ms=elapsed_ms,
                    success=True,
                )

                sources.append(
                    {
                        "url": final_url,
                        "title": title,
                        "extracted_text": body_text,
                        "retrieval_timestamp": retrieval_timestamp,
                        "confidence": 0.75,
                        "publisher": publisher,
                    }
                )

            except Exception as exc:
                self._record_tool_call(
                    tool_name="fetch_url",
                    input_summary=f"url={url[:120]}",
                    output_summary="request failed",
                    elapsed_ms=int((time.monotonic() - page_start) * 1000),
                    success=False,
                    error=str(exc),
                )
                logger.warning(
                    "URL fetch failed for %s: %s",
                    url,
                    exc,
                )

        return sources

    async def _request_bytes(
        self,
        client: httpx.AsyncClient,
        url: str,
        params: dict[str, str] | None,
        accept: str,
        max_bytes: int,
        timeout: float,
        validate_initial_url: bool,
    ) -> tuple[int, httpx.Headers, bytes, str]:
        current_url = url
        current_params = params

        for redirect_count in range(_MAX_REDIRECTS + 1):
            if validate_initial_url or redirect_count > 0:
                await self._validate_public_url(current_url)

            async with client.stream(
                "GET",
                current_url,
                params=current_params,
                headers={"Accept": accept},
                timeout=timeout,
            ) as response:
                current_params = None

                if response.status_code in {
                    301,
                    302,
                    303,
                    307,
                    308,
                }:
                    location = response.headers.get("location")

                    if not location:
                        return (
                            response.status_code,
                            response.headers,
                            b"",
                            str(response.url),
                        )

                    if redirect_count >= _MAX_REDIRECTS:
                        raise ValueError("Maximum redirect count exceeded")

                    current_url = urljoin(str(response.url), location)
                    continue

                content_length = response.headers.get("content-length")

                if content_length:
                    try:
                        declared_length = int(content_length)
                    except ValueError:
                        declared_length = 0

                    if declared_length > max_bytes:
                        raise ValueError(
                            "Response body exceeds the permitted size"
                        )

                chunks: list[bytes] = []
                total_size = 0

                async for chunk in response.aiter_bytes():
                    total_size += len(chunk)

                    if total_size > max_bytes:
                        raise ValueError(
                            "Response body exceeds the permitted size"
                        )

                    chunks.append(chunk)

                return (
                    response.status_code,
                    response.headers,
                    b"".join(chunks),
                    str(response.url),
                )

        raise ValueError("Maximum redirect count exceeded")

    async def _validate_public_url(self, url: str) -> None:
        parsed = urlparse(url)

        if parsed.scheme.lower() not in _ALLOWED_SCHEMES:
            raise ValueError("Unsupported URL scheme")

        if parsed.username is not None or parsed.password is not None:
            raise ValueError("URLs containing credentials are not permitted")

        hostname = parsed.hostname

        if not hostname:
            raise ValueError("URL hostname is missing")

        normalised_hostname = hostname.rstrip(".").lower()

        if normalised_hostname in {"localhost", "localhost.localdomain"}:
            raise ValueError("Localhost URLs are not permitted")

        try:
            port = parsed.port
        except ValueError as exc:
            raise ValueError("Invalid URL port") from exc

        if port is not None and port not in {80, 443}:
            raise ValueError("Non-standard URL ports are not permitted")

        try:
            direct_ip = ipaddress.ip_address(normalised_hostname)
        except ValueError:
            direct_ip = None

        if direct_ip is not None:
            if not direct_ip.is_global:
                raise ValueError("Non-public IP addresses are not permitted")
            return

        resolution_port = port or (443 if parsed.scheme.lower() == "https" else 80)

        try:
            address_info = await asyncio.to_thread(
                socket.getaddrinfo,
                normalised_hostname,
                resolution_port,
                type=socket.SOCK_STREAM,
            )
        except socket.gaierror as exc:
            raise ValueError("URL hostname could not be resolved") from exc

        if not address_info:
            raise ValueError("URL hostname could not be resolved")

        resolved_addresses: set[str] = set()

        for entry in address_info:
            socket_address = entry[4]

            if not socket_address:
                continue

            resolved_addresses.add(str(socket_address[0]))

        if not resolved_addresses:
            raise ValueError("URL hostname did not resolve to an address")

        for address in resolved_addresses:
            try:
                resolved_ip = ipaddress.ip_address(address)
            except ValueError as exc:
                raise ValueError("Hostname resolved to an invalid address") from exc

            if not resolved_ip.is_global:
                raise ValueError(
                    "Hostname resolved to a non-public IP address"
                )

    def _parse_queries(self, content: Any, fallback_query: str) -> list[str]:
        parsed = self._parse_json_value(content)
        raw_queries: Any = None

        if isinstance(parsed, dict):
            raw_queries = parsed.get("queries")
        elif isinstance(parsed, list):
            raw_queries = parsed

        if not isinstance(raw_queries, list):
            raw_queries = []

        queries: list[str] = []
        seen_queries: set[str] = set()

        for item in raw_queries:
            query = self._normalise_query(item)

            if not query:
                continue

            query_key = query.casefold()

            if query_key in seen_queries:
                continue

            seen_queries.add(query_key)
            queries.append(query)

            if len(queries) >= _MAX_QUERY_COUNT:
                break

        if not queries:
            return [fallback_query]

        return queries

    def _parse_synthesis(self, content: Any) -> dict[str, Any]:
        parsed = self._parse_json_value(content)

        if not isinstance(parsed, dict):
            raw_summary = self._safe_string(content).strip()
            return {
                "summary": raw_summary,
                "key_findings": [],
                "discrepancies": [],
                "confidence": 0.5,
                "limitations": [
                    "The synthesis response was not valid JSON; the raw response was retained."
                ],
            }

        summary = self._safe_string(parsed.get("summary")).strip()
        key_findings = self._normalise_string_list(
            parsed.get("key_findings")
        )
        discrepancies = self._normalise_string_list(
            parsed.get("discrepancies")
        )
        limitations = self._normalise_string_list(
            parsed.get("limitations")
        )
        confidence = self._clamp_confidence(
            parsed.get("confidence"),
            default=0.5,
        )

        if not summary:
            summary = "No summary was returned by the synthesis model."
            limitations.append(
                "The synthesis model returned an empty summary."
            )

        return {
            "summary": summary,
            "key_findings": key_findings,
            "discrepancies": discrepancies,
            "confidence": confidence,
            "limitations": limitations,
        }

    def _parse_json_value(self, content: Any) -> Any:
        if not isinstance(content, str):
            return content

        text = content.strip()

        if text.startswith("```"):
            lines = text.splitlines()

            if lines:
                lines = lines[1:]

            if lines and lines[-1].strip() == "```":
                lines = lines[:-1]

            text = "\n".join(lines).strip()

        try:
            return json.loads(text)
        except (json.JSONDecodeError, TypeError, ValueError):
            return None

    def _resolve_search_result_url(
        self,
        href: str,
        base_url: str,
    ) -> str:
        if not href:
            return ""

        resolved = urljoin(base_url, href)
        parsed = urlparse(resolved)
        hostname = (parsed.hostname or "").lower()

        if hostname.endswith("duckduckgo.com"):
            query_parameters = parse_qs(parsed.query)
            encoded_target = query_parameters.get("uddg")

            if encoded_target:
                target = unquote(encoded_target[0])
                target_parsed = urlparse(target)

                if target_parsed.scheme.lower() in _ALLOWED_SCHEMES:
                    return target

        if parsed.scheme.lower() in _ALLOWED_SCHEMES:
            return resolved

        return ""

    def _canonicalise_url(self, url: str) -> str:
        if not url:
            return ""

        parsed = urlparse(url)
        scheme = parsed.scheme.lower()
        hostname = (parsed.hostname or "").lower().rstrip(".")

        if scheme not in _ALLOWED_SCHEMES or not hostname:
            return ""

        try:
            port = parsed.port
        except ValueError:
            return ""

        if ":" in hostname and not hostname.startswith("["):
            formatted_hostname = f"[{hostname}]"
        else:
            formatted_hostname = hostname

        if port is None or (
            scheme == "http" and port == 80
        ) or (
            scheme == "https" and port == 443
        ):
            network_location = formatted_hostname
        else:
            network_location = f"{formatted_hostname}:{port}"

        path = parsed.path or "/"

        return parsed._replace(
            scheme=scheme,
            netloc=network_location,
            path=path,
            fragment="",
        ).geturl()

    def _content_type(self, headers: httpx.Headers) -> str:
        value = headers.get("content-type", "")
        return value.split(";", 1)[0].strip().lower()

    def _decode_body(self, body: bytes) -> str:
        if not body:
            return ""

        try:
            return body.decode("utf-8")
        except UnicodeDecodeError:
            return body.decode("utf-8", errors="replace")

    def _publisher_from_url(self, url: str) -> str:
        hostname = (urlparse(url).hostname or "").lower().rstrip(".")

        if hostname.startswith("www."):
            hostname = hostname[4:]

        return hostname

    def _normalise_text(self, value: str) -> str:
        return " ".join(value.split())

    def _normalise_query(self, value: Any) -> str:
        query = self._normalise_text(self._safe_string(value))
        return query[:500]

    def _normalise_string_list(self, value: Any) -> list[str]:
        if not isinstance(value, list):
            return []

        result: list[str] = []

        for item in value:
            text = self._normalise_text(self._safe_string(item))

            if text:
                result.append(text)

        return result

    def _parse_max_sources(self, value: Any) -> int:
        try:
            parsed = int(value)
        except (TypeError, ValueError, OverflowError):
            parsed = 5

        return max(1, min(_MAX_SOURCE_COUNT, parsed))

    def _parse_boolean(self, value: Any) -> bool:
        if isinstance(value, bool):
            return value

        if isinstance(value, (int, float)):
            return value != 0

        if isinstance(value, str):
            normalised = value.strip().lower()

            if normalised in {"true", "1", "yes", "y", "on"}:
                return True

            if normalised in {"false", "0", "no", "n", "off", ""}:
                return False

        return False

    def _clamp_confidence(
        self,
        value: Any,
        default: float,
    ) -> float:
        try:
            confidence = float(value)
        except (TypeError, ValueError, OverflowError):
            confidence = default

        if not math.isfinite(confidence):
            confidence = default

        return min(1.0, max(0.0, confidence))

    def _normalise_token_count(self, value: Any) -> int:
        try:
            token_count = int(value)
        except (TypeError, ValueError, OverflowError):
            return 0

        return max(0, token_count)

    def _parse_timestamp(self, value: Any) -> datetime:
        if isinstance(value, datetime):
            timestamp = value
        else:
            text = self._safe_string(value).strip()

            if not text:
                return datetime.now(tz=timezone.utc)

            if text.endswith("Z"):
                text = f"{text[:-1]}+00:00"

            try:
                timestamp = datetime.fromisoformat(text)
            except ValueError:
                return datetime.now(tz=timezone.utc)

        if timestamp.tzinfo is None:
            timestamp = timestamp.replace(tzinfo=timezone.utc)

        return timestamp.astimezone(timezone.utc)

    def _safe_string(self, value: Any) -> str:
        if value is None:
            return ""

        if isinstance(value, str):
            return value

        return str(value)