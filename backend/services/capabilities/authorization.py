"""
AgentOS – Capability authorization layer.

Determines which capabilities are permitted for a given execution state,
task type, tenant policy, and risk level.  Every capability request is
validated before execution.
"""

from __future__ import annotations

from typing import List, Optional

from core.logging_config import get_logger
from services.capabilities.registry import (
    ALL_CAPABILITY_CLASSES,
    capability_requires_approval,
    get_capability_definition,
    get_risk_class,
)

logger = get_logger(__name__)

# Risk levels ranked lowest to highest
_RISK_RANK = {"low": 0, "medium": 1, "high": 2, "critical": 3}

# Task statuses during which capabilities may be invoked
_EXECUTABLE_STATUSES = frozenset(
    {"RUNNING", "REPAIRING", "VALIDATING"}
)


class AuthorizationError(PermissionError):
    """Raised when a capability invocation is not authorized."""

    def __init__(self, reason: str, capability_class: str) -> None:
        super().__init__(
            f"Capability {capability_class!r} not authorized: {reason}"
        )
        self.capability_class = capability_class
        self.reason = reason


def authorize_capability(
    capability_class: str,
    task_status: str,
    task_category: Optional[str] = None,
    risk_level: Optional[str] = None,
    tenant_policy: Optional[dict] = None,
    is_repair: bool = False,
) -> None:
    """
    Raise AuthorizationError if the capability invocation is not permitted.

    Checks (in order):
      1. capability_class is registered
      2. task is in an executable state
      3. task risk level does not exceed capability risk class
      4. tenant policy does not disallow this capability
      5. capability is not individually restricted by tenant policy
    """
    # 1. Registration check
    if capability_class not in ALL_CAPABILITY_CLASSES:
        raise AuthorizationError(
            f"Unknown capability class: {capability_class!r}", capability_class
        )

    # 2. Task state check
    if task_status not in _EXECUTABLE_STATUSES:
        raise AuthorizationError(
            f"Capabilities may not be invoked when task is in status {task_status!r}",
            capability_class,
        )

    cap_defn = get_capability_definition(capability_class)
    cap_risk = cap_defn.get("risk_class", "low")

    # 3. Risk level check
    task_risk_rank = _RISK_RANK.get(risk_level or "low", 0)
    cap_risk_rank = _RISK_RANK.get(cap_risk, 0)
    # A low-risk task should not be able to invoke a critical-risk capability
    if cap_risk_rank > task_risk_rank + 1:
        raise AuthorizationError(
            f"Capability risk class {cap_risk!r} exceeds task risk level "
            f"{risk_level!r} by more than one tier",
            capability_class,
        )

    # 4. Tenant policy check
    if tenant_policy:
        denied_caps: List[str] = tenant_policy.get("denied_capabilities", [])
        if capability_class in denied_caps:
            raise AuthorizationError(
                "Denied by workspace policy",
                capability_class,
            )
        allowed_caps: Optional[List[str]] = tenant_policy.get("allowed_capabilities")
        if allowed_caps is not None and capability_class not in allowed_caps:
            raise AuthorizationError(
                "Not in workspace allowlist",
                capability_class,
            )

        max_policy_risk = tenant_policy.get("max_risk_level", "critical")
        if _RISK_RANK.get(cap_risk, 0) > _RISK_RANK.get(max_policy_risk, 3):
            raise AuthorizationError(
                f"Capability risk class {cap_risk!r} exceeds workspace max "
                f"risk level {max_policy_risk!r}",
                capability_class,
            )

    logger.debug(
        "Capability authorized",
        capability_class=capability_class,
        task_status=task_status,
        risk_level=risk_level,
        is_repair=is_repair,
    )


def validate_network_destination(
    capability_class: str,
    destination: str,
    tenant_policy: Optional[dict] = None,
) -> None:
    """
    Raise AuthorizationError if a network destination is not on the allowlist.

    The allowlist is the intersection of the capability's allowlist and
    the tenant's network allowlist.
    """
    cap_defn = get_capability_definition(capability_class)
    cap_allowed = cap_defn.get("allowed_network_destinations", [])

    # "*" means the capability itself has no network restrictions
    if "*" not in cap_allowed and destination not in cap_allowed:
        raise AuthorizationError(
            f"Network destination {destination!r} not in capability allowlist",
            capability_class,
        )

    if tenant_policy:
        tenant_allowed = tenant_policy.get("allowed_network_destinations")
        if tenant_allowed is not None:
            if "*" not in tenant_allowed and destination not in tenant_allowed:
                raise AuthorizationError(
                    f"Network destination {destination!r} not in workspace policy allowlist",
                    capability_class,
                )


def validate_filesystem_path(
    capability_class: str,
    path: str,
    tenant_policy: Optional[dict] = None,
) -> None:
    """
    Raise AuthorizationError if a filesystem path is not in an allowed prefix.
    """
    cap_defn = get_capability_definition(capability_class)
    cap_allowed_paths: List[str] = cap_defn.get("allowed_filesystem_paths", [])

    if not any(path.startswith(prefix) for prefix in cap_allowed_paths):
        raise AuthorizationError(
            f"Filesystem path {path!r} not in capability allowlist: {cap_allowed_paths}",
            capability_class,
        )

    if tenant_policy:
        tenant_paths = tenant_policy.get("allowed_filesystem_paths")
        if tenant_paths is not None:
            if not any(path.startswith(prefix) for prefix in tenant_paths):
                raise AuthorizationError(
                    f"Filesystem path {path!r} not in workspace policy allowlist",
                    capability_class,
                )
