"""
AgentOS – Capability registry router.
"""

from __future__ import annotations

from typing import Any, Dict, List

from fastapi import APIRouter, Depends, HTTPException, status
from pydantic import BaseModel

from api.dependencies import get_current_user
from models.user import User
from services.capabilities.registry import (
    get_capability_definition,
    list_capability_definitions,
)

router = APIRouter(prefix="/capabilities", tags=["capabilities"])


class CapabilityInfo(BaseModel):
    name: str
    version: str
    display_name: str
    description: str
    risk_class: str
    requires_approval: bool
    input_schema: Dict[str, Any]
    output_schema: Dict[str, Any]
    max_concurrent_global: int | None
    max_concurrent_per_tenant: int | None


@router.get("/", response_model=List[CapabilityInfo])
async def list_capabilities(
    _: User = Depends(get_current_user),
) -> List[CapabilityInfo]:
    """List all registered capability definitions."""
    return [
        CapabilityInfo(**{
            **defn,
            "description": defn.get("description", ""),
            "max_concurrent_global": defn.get("max_concurrent_global"),
            "max_concurrent_per_tenant": defn.get("max_concurrent_per_tenant"),
        })
        for defn in list_capability_definitions().values()
    ]


@router.get("/{name}", response_model=CapabilityInfo)
async def get_capability(
    name: str,
    _: User = Depends(get_current_user),
) -> CapabilityInfo:
    """Get a single capability definition by name."""
    try:
        defn = get_capability_definition(name)
    except KeyError:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail=f"Capability {name!r} not found.",
        )
    return CapabilityInfo(**{
        **defn,
        "description": defn.get("description", ""),
        "max_concurrent_global": defn.get("max_concurrent_global"),
        "max_concurrent_per_tenant": defn.get("max_concurrent_per_tenant"),
    })
