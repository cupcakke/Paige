"""
AgentOS – Capability registry.

Provides stable, versioned capability definitions with JSON Schema-compatible
input/output specifications.  Schemas are NEVER dynamically redefined during
a task.
"""

from __future__ import annotations

from typing import Dict, Optional

# ── Capability class constants ────────────────────────────────────────────────
RESEARCH             = "research"
DOCUMENT_EXTRACTION  = "document_extraction"
BROWSER_AUTOMATION   = "browser_automation"
DATA_ANALYSIS        = "data_analysis"
CODE_GENERATION      = "code_generation"
CODE_EXECUTION       = "code_execution"
MULTIMODAL_ANALYSIS  = "multimodal_analysis"
VERIFICATION         = "verification"
SYNTHESIS            = "synthesis"

ALL_CAPABILITY_CLASSES = frozenset({
    RESEARCH,
    DOCUMENT_EXTRACTION,
    BROWSER_AUTOMATION,
    DATA_ANALYSIS,
    CODE_GENERATION,
    CODE_EXECUTION,
    MULTIMODAL_ANALYSIS,
    VERIFICATION,
    SYNTHESIS,
})

# ── Stable capability definitions ─────────────────────────────────────────────
# Each entry maps capability_class → {version, input_schema, output_schema,
#   risk_class, requires_approval, max_concurrent_global,
#   max_concurrent_per_tenant, max_concurrent_per_task}

_REGISTRY: Dict[str, dict] = {
    RESEARCH: {
        "name": RESEARCH,
        "version": "1.0.0",
        "display_name": "Web Research",
        "description": (
            "Search the web, retrieve and extract content from URLs, "
            "deduplicate sources, and produce cross-verified factual summaries."
        ),
        "risk_class": "medium",
        "requires_approval": False,
        "max_concurrent_global": 16,
        "max_concurrent_per_tenant": 4,
        "max_concurrent_per_task": 2,
        "allowed_network_destinations": ["*"],
        "input_schema": {
            "type": "object",
            "required": ["query"],
            "properties": {
                "query": {"type": "string", "description": "Search query"},
                "max_sources": {
                    "type": "integer",
                    "minimum": 1,
                    "maximum": 20,
                    "default": 5,
                },
                "require_cross_verification": {"type": "boolean", "default": False},
            },
        },
        "output_schema": {
            "type": "object",
            "required": ["sources", "summary"],
            "properties": {
                "sources": {
                    "type": "array",
                    "items": {
                        "type": "object",
                        "required": ["url", "title", "content_hash"],
                        "properties": {
                            "url": {"type": "string"},
                            "title": {"type": "string"},
                            "extracted_text": {"type": "string"},
                            "content_hash": {"type": "string"},
                            "retrieval_timestamp": {"type": "string"},
                            "confidence": {"type": "number"},
                        },
                    },
                },
                "summary": {"type": "string"},
                "claims": {"type": "array", "items": {"type": "object"}},
            },
        },
    },
    DOCUMENT_EXTRACTION: {
        "name": DOCUMENT_EXTRACTION,
        "version": "1.0.0",
        "display_name": "Document Extraction",
        "description": "Extract text, structure, tables, and metadata from uploaded documents.",
        "risk_class": "low",
        "requires_approval": False,
        "max_concurrent_global": 16,
        "max_concurrent_per_tenant": 8,
        "max_concurrent_per_task": 4,
        "allowed_filesystem_paths": ["/tmp/agentos"],
        "input_schema": {
            "type": "object",
            "required": ["storage_key"],
            "properties": {
                "storage_key": {"type": "string"},
                "content_type": {"type": "string"},
                "extract_tables": {"type": "boolean", "default": True},
                "extract_images": {"type": "boolean", "default": False},
            },
        },
        "output_schema": {
            "type": "object",
            "required": ["text"],
            "properties": {
                "text": {"type": "string"},
                "page_count": {"type": "integer"},
                "tables": {"type": "array"},
                "metadata": {"type": "object"},
            },
        },
    },
    BROWSER_AUTOMATION: {
        "name": BROWSER_AUTOMATION,
        "version": "1.0.0",
        "display_name": "Browser Automation",
        "description": (
            "Navigate websites, read rendered content, click, scroll, capture screenshots. "
            "Requires approval for form submission, purchases, or logins."
        ),
        "risk_class": "high",
        "requires_approval": False,  # approval required per-action at runtime
        "max_concurrent_global": 4,
        "max_concurrent_per_tenant": 2,
        "max_concurrent_per_task": 1,
        "allowed_network_destinations": ["*"],
        "input_schema": {
            "type": "object",
            "required": ["url", "actions"],
            "properties": {
                "url": {"type": "string"},
                "actions": {
                    "type": "array",
                    "items": {
                        "type": "object",
                        "required": ["action_type"],
                        "properties": {
                            "action_type": {
                                "type": "string",
                                "enum": [
                                    "navigate",
                                    "read_content",
                                    "click",
                                    "scroll",
                                    "screenshot",
                                    "extract_text",
                                    "download",
                                ],
                            },
                            "selector": {"type": "string"},
                            "value": {"type": "string"},
                        },
                    },
                },
            },
        },
        "output_schema": {
            "type": "object",
            "required": ["action_log"],
            "properties": {
                "action_log": {"type": "array"},
                "final_url": {"type": "string"},
                "page_content": {"type": "string"},
                "screenshot_keys": {"type": "array"},
                "downloaded_file_keys": {"type": "array"},
            },
        },
    },
    DATA_ANALYSIS: {
        "name": DATA_ANALYSIS,
        "version": "1.0.0",
        "display_name": "Data Analysis",
        "description": (
            "Load structured data formats, infer schemas, run analysis, "
            "produce CSV/XLSX/HTML/chart deliverables."
        ),
        "risk_class": "low",
        "requires_approval": False,
        "max_concurrent_global": 8,
        "max_concurrent_per_tenant": 4,
        "max_concurrent_per_task": 2,
        "allowed_filesystem_paths": ["/tmp/agentos"],
        "input_schema": {
            "type": "object",
            "required": ["storage_key", "analysis_objective"],
            "properties": {
                "storage_key": {"type": "string"},
                "content_type": {"type": "string"},
                "analysis_objective": {"type": "string"},
                "output_formats": {
                    "type": "array",
                    "items": {"type": "string", "enum": ["csv", "xlsx", "html", "chart", "markdown"]},
                },
            },
        },
        "output_schema": {
            "type": "object",
            "required": ["summary"],
            "properties": {
                "summary": {"type": "string"},
                "output_keys": {"type": "array"},
                "schema_inferred": {"type": "object"},
                "row_count": {"type": "integer"},
                "issues": {"type": "array"},
            },
        },
    },
    CODE_GENERATION: {
        "name": CODE_GENERATION,
        "version": "1.0.0",
        "display_name": "Code Generation",
        "description": (
            "Convert a software-oriented subtask into complete source files, "
            "tests, and build artifacts."
        ),
        "risk_class": "medium",
        "requires_approval": True,
        "max_concurrent_global": 8,
        "max_concurrent_per_tenant": 2,
        "max_concurrent_per_task": 1,
        "allowed_filesystem_paths": ["/tmp/agentos"],
        "input_schema": {
            "type": "object",
            "required": ["specification"],
            "properties": {
                "specification": {"type": "string"},
                "language": {"type": "string"},
                "framework": {"type": "string"},
                "acceptance_criteria": {"type": "array"},
            },
        },
        "output_schema": {
            "type": "object",
            "required": ["files"],
            "properties": {
                "files": {"type": "array"},
                "test_results": {"type": "object"},
                "build_log": {"type": "string"},
                "lint_report": {"type": "string"},
            },
        },
    },
    CODE_EXECUTION: {
        "name": CODE_EXECUTION,
        "version": "1.0.0",
        "display_name": "Secure Code Execution",
        "description": (
            "Run code in an ephemeral isolated sandbox with resource limits. "
            "Captures stdout/stderr, exit code, and generated artifacts."
        ),
        "risk_class": "high",
        "requires_approval": False,
        "max_concurrent_global": 4,
        "max_concurrent_per_tenant": 2,
        "max_concurrent_per_task": 1,
        "allowed_filesystem_paths": ["/tmp/agentos"],
        "input_schema": {
            "type": "object",
            "required": ["code", "language"],
            "properties": {
                "code": {"type": "string"},
                "language": {"type": "string", "enum": ["python", "javascript", "bash", "r"]},
                "input_files": {"type": "array"},
                "timeout_seconds": {"type": "integer", "maximum": 300},
                "memory_limit_mb": {"type": "integer", "maximum": 512},
            },
        },
        "output_schema": {
            "type": "object",
            "required": ["exit_code", "stdout"],
            "properties": {
                "exit_code": {"type": "integer"},
                "stdout": {"type": "string"},
                "stderr": {"type": "string"},
                "elapsed_seconds": {"type": "number"},
                "output_file_keys": {"type": "array"},
                "completion_manifest": {"type": "object"},
            },
        },
    },
    MULTIMODAL_ANALYSIS: {
        "name": MULTIMODAL_ANALYSIS,
        "version": "1.0.0",
        "display_name": "Multimodal Analysis",
        "description": (
            "Analyse images and videos, extract observable attributes, "
            "perform OCR, detect objects and temporal events."
        ),
        "risk_class": "medium",
        "requires_approval": False,
        "max_concurrent_global": 4,
        "max_concurrent_per_tenant": 2,
        "max_concurrent_per_task": 1,
        "input_schema": {
            "type": "object",
            "required": ["storage_key", "content_type"],
            "properties": {
                "storage_key": {"type": "string"},
                "content_type": {"type": "string"},
                "analysis_objective": {"type": "string"},
                "frame_sample_rate": {"type": "integer"},
            },
        },
        "output_schema": {
            "type": "object",
            "required": ["observations"],
            "properties": {
                "observations": {"type": "array"},
                "ocr_results": {"type": "array"},
                "temporal_events": {"type": "array"},
                "object_references": {"type": "array"},
                "confidence": {"type": "number"},
            },
        },
    },
    VERIFICATION: {
        "name": VERIFICATION,
        "version": "1.0.0",
        "display_name": "Result Verification",
        "description": (
            "Validate the output of a predecessor subtask against its "
            "acceptance criteria and produce a structured validation report."
        ),
        "risk_class": "low",
        "requires_approval": False,
        "max_concurrent_global": 16,
        "max_concurrent_per_tenant": 8,
        "max_concurrent_per_task": 4,
        "input_schema": {
            "type": "object",
            "required": ["subtask_id", "result_key", "acceptance_criteria"],
            "properties": {
                "subtask_id": {"type": "string"},
                "result_key": {"type": "string"},
                "acceptance_criteria": {"type": "array"},
                "confidence_threshold": {"type": "number"},
            },
        },
        "output_schema": {
            "type": "object",
            "required": ["passed", "checks"],
            "properties": {
                "passed": {"type": "boolean"},
                "checks": {"type": "array"},
                "repair_recommendation": {"type": "string"},
                "confidence": {"type": "number"},
            },
        },
    },
    SYNTHESIS: {
        "name": SYNTHESIS,
        "version": "1.0.0",
        "display_name": "Result Synthesis",
        "description": (
            "Aggregate validated outputs from all predecessor subtasks into "
            "a final coherent deliverable with inline citations."
        ),
        "risk_class": "low",
        "requires_approval": False,
        "max_concurrent_global": 8,
        "max_concurrent_per_tenant": 4,
        "max_concurrent_per_task": 1,
        "input_schema": {
            "type": "object",
            "required": ["subtask_results", "output_formats"],
            "properties": {
                "subtask_results": {"type": "array"},
                "output_formats": {"type": "array"},
                "task_objective": {"type": "string"},
            },
        },
        "output_schema": {
            "type": "object",
            "required": ["artifacts", "manifest"],
            "properties": {
                "artifacts": {"type": "array"},
                "manifest": {"type": "object"},
                "summary": {"type": "string"},
                "citations": {"type": "array"},
            },
        },
    },
}


def get_capability_definition(capability_class: str) -> dict:
    """Return the stable capability definition for the given class."""
    defn = _REGISTRY.get(capability_class)
    if defn is None:
        raise KeyError(
            f"Unknown capability class: {capability_class!r}. "
            f"Valid classes: {sorted(ALL_CAPABILITY_CLASSES)}"
        )
    return defn


def list_capability_definitions() -> Dict[str, dict]:
    """Return all registered capability definitions."""
    return dict(_REGISTRY)


def get_input_schema(capability_class: str) -> dict:
    """Return the JSON Schema for capability inputs."""
    return get_capability_definition(capability_class)["input_schema"]


def get_output_schema(capability_class: str) -> dict:
    """Return the JSON Schema for capability outputs."""
    return get_capability_definition(capability_class)["output_schema"]


def capability_requires_approval(capability_class: str) -> bool:
    """Return True if this capability type always requires user approval."""
    return bool(
        get_capability_definition(capability_class).get("requires_approval", False)
    )


def get_risk_class(capability_class: str) -> str:
    """Return the risk classification for a capability type."""
    return get_capability_definition(capability_class).get("risk_class", "low")
