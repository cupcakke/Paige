"""
Tests for the DAG graph utilities used by the planner.
"""

from __future__ import annotations

import uuid
from typing import List

import pytest

from schemas.plan import SubtaskSpec
from services.planner.graph import (
    CycleError,
    critical_path_length,
    find_parallel_groups,
    topological_sort,
)


def make_spec(label: str, deps: List[uuid.UUID] = None, **kwargs) -> SubtaskSpec:
    return SubtaskSpec(
        id=uuid.uuid4(),
        label=label,
        objective=f"Objective for {label}",
        dependency_ids=deps or [],
        capability_class="research",
        **kwargs,
    )


class TestTopologicalSort:
    def test_empty_list(self):
        assert topological_sort([]) == []

    def test_single_node(self):
        spec = make_spec("A")
        result = topological_sort([spec])
        assert len(result) == 1
        assert result[0].label == "A"
        assert result[0].execution_order == 0

    def test_linear_chain(self):
        a = make_spec("A")
        b = make_spec("B", deps=[a.id])
        c = make_spec("C", deps=[b.id])
        result = topological_sort([c, b, a])
        labels = [r.label for r in result]
        assert labels.index("A") < labels.index("B") < labels.index("C")

    def test_parallel_tasks(self):
        a = make_spec("A")
        b = make_spec("B")
        c = make_spec("C", deps=[a.id, b.id])
        result = topological_sort([c, b, a])
        labels = [r.label for r in result]
        assert labels.index("A") < labels.index("C")
        assert labels.index("B") < labels.index("C")

    def test_cycle_raises_cycle_error(self):
        a = make_spec("A")
        b = make_spec("B", deps=[a.id])
        # Manually create a cycle by referencing b in a's deps
        a_with_cycle = SubtaskSpec(
            id=a.id,
            label="A",
            objective="A",
            dependency_ids=[b.id],
            capability_class="research",
        )
        with pytest.raises(CycleError):
            topological_sort([a_with_cycle, b])

    def test_execution_order_assigned(self):
        a = make_spec("A")
        b = make_spec("B", deps=[a.id])
        c = make_spec("C", deps=[b.id])
        result = topological_sort([a, b, c])
        orders = [r.execution_order for r in result]
        assert orders == sorted(orders)

    def test_unknown_dependency_raises(self):
        ghost_id = uuid.uuid4()
        a = make_spec("A", deps=[ghost_id])
        with pytest.raises(ValueError, match="unknown dependency"):
            topological_sort([a])


class TestParallelGroups:
    def test_independent_tasks_single_group(self):
        specs = [make_spec("A"), make_spec("B"), make_spec("C")]
        groups = find_parallel_groups(specs)
        assert len(groups) == 1
        assert len(groups[0]) == 3

    def test_chain_produces_multiple_groups(self):
        a = make_spec("A")
        b = make_spec("B", deps=[a.id])
        c = make_spec("C", deps=[b.id])
        groups = find_parallel_groups([a, b, c])
        assert len(groups) == 3

    def test_diamond_shape(self):
        a = make_spec("A")
        b = make_spec("B", deps=[a.id])
        c = make_spec("C", deps=[a.id])
        d = make_spec("D", deps=[b.id, c.id])
        groups = find_parallel_groups([a, b, c, d])
        # A is level 0, B and C at level 1, D at level 2
        assert len(groups) == 3
        assert len(groups[1]) == 2  # B and C are parallel


class TestCriticalPath:
    def test_single_node(self):
        spec = make_spec("A")
        assert critical_path_length([spec]) == 1

    def test_linear_chain(self):
        a = make_spec("A")
        b = make_spec("B", deps=[a.id])
        c = make_spec("C", deps=[b.id])
        assert critical_path_length([a, b, c]) == 3

    def test_diamond_critical_path(self):
        a = make_spec("A")
        b = make_spec("B", deps=[a.id])
        c = make_spec("C", deps=[a.id])
        d = make_spec("D", deps=[b.id, c.id])
        assert critical_path_length([a, b, c, d]) == 3
