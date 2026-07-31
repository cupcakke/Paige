"""
AgentOS – DAG utilities for task execution plans.

Provides topological sort, cycle detection, independent-subtask discovery,
and critical-path calculation for a set of SubtaskSpec nodes.
"""

from __future__ import annotations

import uuid
from collections import defaultdict, deque
from typing import Dict, List, Optional, Set, Tuple

from schemas.plan import SubtaskSpec


class CycleError(ValueError):
    """Raised when the subtask dependency graph contains a cycle."""

    def __init__(self, cycle: List[str]) -> None:
        super().__init__(f"Dependency cycle detected: {' → '.join(cycle)}")
        self.cycle = cycle


def topological_sort(subtasks: List[SubtaskSpec]) -> List[SubtaskSpec]:
    """
    Return a topologically sorted list of subtasks (Kahn's algorithm).

    Raises CycleError when a dependency cycle is detected.
    """
    if not subtasks:
        return []

    id_to_spec: Dict[uuid.UUID, SubtaskSpec] = {s.id: s for s in subtasks}
    in_degree: Dict[uuid.UUID, int] = {s.id: 0 for s in subtasks}
    adjacency: Dict[uuid.UUID, List[uuid.UUID]] = defaultdict(list)

    for spec in subtasks:
        for dep_id in (spec.dependency_ids or []):
            if dep_id not in id_to_spec:
                raise ValueError(
                    f"Subtask {spec.id!r} references unknown dependency {dep_id!r}"
                )
            adjacency[dep_id].append(spec.id)
            in_degree[spec.id] += 1

    queue: deque[uuid.UUID] = deque(
        sid for sid, deg in in_degree.items() if deg == 0
    )
    sorted_ids: List[uuid.UUID] = []

    while queue:
        current = queue.popleft()
        sorted_ids.append(current)
        for successor in adjacency[current]:
            in_degree[successor] -= 1
            if in_degree[successor] == 0:
                queue.append(successor)

    if len(sorted_ids) != len(subtasks):
        # Find the cycle for a useful error message
        remaining = {sid for sid, deg in in_degree.items() if deg > 0}
        cycle = _find_cycle(remaining, adjacency)
        raise CycleError(cycle)

    # Annotate execution_order
    result: List[SubtaskSpec] = []
    for order, sid in enumerate(sorted_ids):
        spec = id_to_spec[sid]
        result.append(spec.model_copy(update={"execution_order": order}))

    return result


def find_parallel_groups(
    subtasks: List[SubtaskSpec],
) -> List[List[SubtaskSpec]]:
    """
    Group subtasks that can run concurrently.

    Returns a list of groups where each group contains subtasks that share the
    same topological level (all their dependencies belong to earlier groups).
    """
    if not subtasks:
        return []

    id_to_spec: Dict[uuid.UUID, SubtaskSpec] = {s.id: s for s in subtasks}
    level: Dict[uuid.UUID, int] = {}

    for spec in subtasks:
        if not spec.dependency_ids:
            level[spec.id] = 0
        else:
            max_dep_level = max(
                level.get(dep_id, 0) for dep_id in spec.dependency_ids
            )
            level[spec.id] = max_dep_level + 1

    groups_map: Dict[int, List[SubtaskSpec]] = defaultdict(list)
    for spec in subtasks:
        groups_map[level[spec.id]].append(spec)

    return [groups_map[lvl] for lvl in sorted(groups_map.keys())]


def critical_path_length(subtasks: List[SubtaskSpec]) -> int:
    """
    Return the length of the critical path (number of subtasks on the longest
    sequential chain) in the dependency DAG.
    """
    if not subtasks:
        return 0

    id_to_spec: Dict[uuid.UUID, SubtaskSpec] = {s.id: s for s in subtasks}
    depth: Dict[uuid.UUID, int] = {}

    def _depth(sid: uuid.UUID) -> int:
        if sid in depth:
            return depth[sid]
        spec = id_to_spec[sid]
        if not spec.dependency_ids:
            depth[sid] = 1
        else:
            depth[sid] = 1 + max(_depth(dep) for dep in spec.dependency_ids)
        return depth[sid]

    return max(_depth(s.id) for s in subtasks)


def validate_budget_constraints(
    subtasks: List[SubtaskSpec],
    task_max_cost_usd: float,
    task_max_latency_seconds: int,
) -> Tuple[float, int]:
    """
    Compute estimated total cost and latency for the plan and raise ValueError
    if they exceed the task budget.

    Returns (total_estimated_cost, estimated_critical_path_latency).
    """
    total_cost = sum(s.max_cost_budget_usd for s in subtasks)
    # Critical-path latency = sum of max_time_budget_seconds along the longest chain
    id_to_spec = {s.id: s for s in subtasks}

    def _latency(sid: uuid.UUID) -> int:
        spec = id_to_spec[sid]
        if not spec.dependency_ids:
            return spec.max_time_budget_seconds
        return spec.max_time_budget_seconds + max(
            _latency(dep) for dep in spec.dependency_ids
        )

    critical_latency = max(_latency(s.id) for s in subtasks) if subtasks else 0

    if total_cost > task_max_cost_usd:
        raise ValueError(
            f"Plan estimated cost ${total_cost:.2f} exceeds task budget ${task_max_cost_usd:.2f}"
        )
    if critical_latency > task_max_latency_seconds:
        raise ValueError(
            f"Plan critical-path latency {critical_latency}s exceeds task budget {task_max_latency_seconds}s"
        )

    return total_cost, critical_latency


def _find_cycle(
    nodes: Set[uuid.UUID],
    adjacency: Dict[uuid.UUID, List[uuid.UUID]],
) -> List[str]:
    """Attempt to find and return one cycle in the dependency graph."""
    visited: Set[uuid.UUID] = set()
    stack: List[uuid.UUID] = []

    def dfs(node: uuid.UUID) -> bool:
        visited.add(node)
        stack.append(node)
        for neighbour in adjacency.get(node, []):
            if neighbour in nodes:
                if neighbour not in visited:
                    if dfs(neighbour):
                        return True
                elif neighbour in stack:
                    # Found cycle – trim stack to the cycle
                    start = stack.index(neighbour)
                    stack.append(neighbour)
                    return True
        if stack and stack[-1] == node:
            stack.pop()
        return False

    for node in list(nodes):
        if node not in visited:
            stack.clear()
            if dfs(node):
                break

    return [str(s) for s in stack]
