module orchestrator

import vsupport

const key_prefix = 'budget'

const cost_suffix = 'cost_usd'

const tokens_suffix = 'tokens'

fn cost_key(task_id string) string {
	return '${key_prefix}:${task_id}:${cost_suffix}'
}

fn tokens_key(task_id string) string {
	return '${key_prefix}:${task_id}:${tokens_suffix}'
}

pub struct BudgetExceededError {
pub:
	message string
}

pub fn (e BudgetExceededError) msg() string {
	return e.message
}

pub fn (e BudgetExceededError) code() int {
	return 0
}

pub fn record_usage(task_id string, cost_usd f64, tokens int, ttl_seconds int) !(f64, int) {
	micro_dollars := int(f64(1000000) * cost_usd)
	total_micro := vsupport.redis_incrby(cost_key(task_id), i64(micro_dollars))!
	vsupport.redis_expire(cost_key(task_id), ttl_seconds)!
	total_tokens := vsupport.redis_incrby(tokens_key(task_id), i64(tokens))!
	vsupport.redis_expire(tokens_key(task_id), ttl_seconds)!
	return f64(total_micro) / 1000000.0, int(total_tokens)
}

pub fn get_usage(task_id string) !(f64, int) {
	raw_cost := vsupport.redis_get_opt(cost_key(task_id))!
	raw_tokens := vsupport.redis_get_opt(tokens_key(task_id))!
	mut total_cost := 0.0
	if raw_cost.len > 0 {
		total_cost = f64(vsupport.parse_i64(raw_cost[0]) or { 0 }) / 1000000.0
	}
	mut total_tokens := 0
	if raw_tokens.len > 0 {
		total_tokens = int(vsupport.parse_i64(raw_tokens[0]) or { 0 })
	}
	return total_cost, total_tokens
}

pub fn check_budget(task_id string, max_cost_usd f64, max_tokens int) ! {
	total_cost, total_tokens := get_usage(task_id)!
	if total_cost > max_cost_usd {
		return BudgetExceededError{
			message: 'Task ${task_id} exceeded cost budget: \$${total_cost:.4f} > \$${max_cost_usd:.4f}'
		}
	}
	if total_tokens > max_tokens {
		return BudgetExceededError{
			message: 'Task ${task_id} exceeded token budget: ${total_tokens} > ${max_tokens}'
		}
	}
}

pub fn clear_budget(task_id string) ! {
	vsupport.redis_delete([cost_key(task_id), tokens_key(task_id)])!
}
