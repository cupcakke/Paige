module tests

import vsupport
import backend.schemas
import backend.services.planner

fn make_spec(label string, deps []vsupport.Uuid, extra map[string]string) schemas.SubtaskSpec {
	return schemas.SubtaskSpec{
		id: vsupport.uuid_v4()
		label: label
		objective: 'Objective for ${label}'
		dependency_ids: deps
		capability_class: 'research'
	}
}

fn test_topological_sort_empty() {
	result := planner.topological_sort([]schemas.SubtaskSpec{}) or { assert false; return }
	assert result.len == 0
}

fn test_topological_sort_single_node() {
	spec := make_spec('A', [], map[string]string{})
	result := planner.topological_sort([spec]) or { assert false; return }
	assert result.len == 1
	assert result[0].label == 'A'
	assert result[0].execution_order == 0
}

fn test_topological_sort_linear_chain() {
	a := make_spec('A', [], map[string]string{})
	b := make_spec('B', [a.id], map[string]string{})
	c := make_spec('C', [b.id], map[string]string{})
	result := planner.topological_sort([c, b, a]) or { assert false; return }
	mut labels := []string{}
	for r in result {
		labels << r.label
	}
	assert arr_index(labels, 'A') < arr_index(labels, 'B')
	assert arr_index(labels, 'B') < arr_index(labels, 'C')
}

fn test_topological_sort_parallel_tasks() {
	a := make_spec('A', [], map[string]string{})
	b := make_spec('B', [], map[string]string{})
	c := make_spec('C', [a.id, b.id], map[string]string{})
	result := planner.topological_sort([c, b, a]) or { assert false; return }
	mut labels := []string{}
	for r in result {
		labels << r.label
	}
	assert arr_index(labels, 'A') < arr_index(labels, 'C')
	assert arr_index(labels, 'B') < arr_index(labels, 'C')
}

fn test_topological_sort_cycle_raises() {
	a := make_spec('A', [], map[string]string{})
	b := make_spec('B', [a.id], map[string]string{})
	a_with_cycle := schemas.SubtaskSpec{
		id: a.id
		label: 'A'
		objective: 'A'
		dependency_ids: [b.id]
		capability_class: 'research'
	}
	planner.topological_sort([a_with_cycle, b]) or {
		assert err.msg().contains('cycle')
		return
	}
	assert false
}

fn test_topological_sort_unknown_dependency_raises() {
	ghost := vsupport.uuid_v4()
	a := make_spec('A', [ghost], map[string]string{})
	planner.topological_sort([a]) or {
		assert err.msg().contains('unknown dependency')
		return
	}
	assert false
}

fn test_parallel_groups_independent() {
	specs := [make_spec('A', [], map[string]string{}), make_spec('B', [], map[string]string{}), make_spec('C', [], map[string]string{})]
	groups := planner.find_parallel_groups(specs)
	assert groups.len == 1
	assert groups[0].len == 3
}

fn test_parallel_groups_chain() {
	a := make_spec('A', [], map[string]string{})
	b := make_spec('B', [a.id], map[string]string{})
	c := make_spec('C', [b.id], map[string]string{})
	groups := planner.find_parallel_groups([a, b, c])
	assert groups.len == 3
}

fn test_parallel_groups_diamond() {
	a := make_spec('A', [], map[string]string{})
	b := make_spec('B', [a.id], map[string]string{})
	c := make_spec('C', [a.id], map[string]string{})
	d := make_spec('D', [b.id, c.id], map[string]string{})
	groups := planner.find_parallel_groups([a, b, c, d])
	assert groups.len == 3
	assert groups[1].len == 2
}

fn test_critical_path_single() {
	spec := make_spec('A', [], map[string]string{})
	assert planner.critical_path_length([spec]) == 1
}

fn test_critical_path_chain() {
	a := make_spec('A', [], map[string]string{})
	b := make_spec('B', [a.id], map[string]string{})
	c := make_spec('C', [b.id], map[string]string{})
	assert planner.critical_path_length([a, b, c]) == 3
}

fn test_critical_path_diamond() {
	a := make_spec('A', [], map[string]string{})
	b := make_spec('B', [a.id], map[string]string{})
	c := make_spec('C', [a.id], map[string]string{})
	d := make_spec('D', [b.id, c.id], map[string]string{})
	assert planner.critical_path_length([a, b, c, d]) == 3
}

fn test_budget_constraints() {
	a := make_spec('A', [], map[string]string{})
	b := make_spec('B', [a.id], map[string]string{})
	_, _ := planner.validate_budget_constraints([a, b], 100.0, 1000) or { assert false; return }
	assert true
}


fn arr_index(arr []string, v string) int {
	for i in 0 .. arr.len {
		if arr[i] == v {
			return i
		}
	}
	return -1
}
