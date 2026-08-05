module schemas

import vsupport
import json2

pub struct ClassificationResult {
pub:
	task_category         string
	confidence_score      f64
	risk_level            string
	required_capabilities []string
	estimated_cost_usd    f64
	estimated_latency_seconds int
	execution_tier        string
	reasoning             ?string
	requires_approval     bool
	approval_reasons      []string
}

pub const classification_categories = ['direct_response', 'information_retrieval', 'document_analysis', 'structured_data_processing', 'software_generation', 'web_interaction', 'code_execution', 'multimodal_analysis', 'composite_workflow']

pub const classification_tiers = ['instant', 'simple', 'multi_step', 'supervised']

pub const classification_risk_levels = ['low', 'medium', 'high', 'critical']

pub fn classification_from_json(m map[string]json2.Any) !ClassificationResult {
	task_category := vsupport.jstr(m, 'task_category')
	vsupport.validate_one_of(task_category, classification_categories, 'task_category')!
	confidence_score := vsupport.jf64(m, 'confidence_score')
	vsupport.validate_float_range(confidence_score, 0.0, 1.0, 'confidence_score')!
	risk_level := vsupport.jstr(m, 'risk_level')
	vsupport.validate_one_of(risk_level, classification_risk_levels, 'risk_level')!
	required := vsupport.jarr(m, 'required_capabilities')
	mut required_capabilities := []string{}
	for v in required {
		match v {
			string { required_capabilities << v }
			else {}
		}
	}
	estimated_cost_usd := vsupport.jf64(m, 'estimated_cost_usd')
	if estimated_cost_usd < 0.0 {
		return vsupport.validation_error('estimated_cost_usd must be at least 0')
	}
	estimated_latency_seconds := vsupport.jint(m, 'estimated_latency_seconds')
	if estimated_latency_seconds < 0 {
		return vsupport.validation_error('estimated_latency_seconds must be at least 0')
	}
	execution_tier := vsupport.jstr(m, 'execution_tier')
	vsupport.validate_one_of(execution_tier, classification_tiers, 'execution_tier')!
	mut reasoning := ?string(none)
	reasoning_raw := vsupport.jstr(m, 'reasoning')
	if reasoning_raw != '' {
		reasoning = reasoning_raw
	}
	requires_approval := vsupport.jbool(m, 'requires_approval')
	approval_raw := vsupport.jarr(m, 'approval_reasons')
	mut approval_reasons := []string{}
	for v in approval_raw {
		match v {
			string { approval_reasons << v }
			else {}
		}
	}
	return ClassificationResult{
		task_category: task_category
		confidence_score: confidence_score
		risk_level: risk_level
		required_capabilities: required_capabilities
		estimated_cost_usd: estimated_cost_usd
		estimated_latency_seconds: estimated_latency_seconds
		execution_tier: execution_tier
		reasoning: reasoning
		requires_approval: requires_approval
		approval_reasons: approval_reasons
	}
}

pub fn classification_to_json(c &ClassificationResult) map[string]json2.Any {
	mut out := vsupport.jmap()
	out['task_category'] = json2.Any(c.task_category)
	out['confidence_score'] = json2.Any(c.confidence_score)
	out['risk_level'] = json2.Any(c.risk_level)
	out['required_capabilities'] = json2.Any(vsupport.strings_to_any(c.required_capabilities))
	out['estimated_cost_usd'] = json2.Any(c.estimated_cost_usd)
	out['estimated_latency_seconds'] = json2.Any(c.estimated_latency_seconds)
	out['execution_tier'] = json2.Any(c.execution_tier)
	if v := c.reasoning {
		out['reasoning'] = json2.Any(v)
	}
	out['requires_approval'] = json2.Any(c.requires_approval)
	out['approval_reasons'] = json2.Any(vsupport.strings_to_any(c.approval_reasons))
	return out
}

pub fn (c &ClassificationResult) needs_plan() bool {
	return c.execution_tier == 'multi_step' || c.execution_tier == 'supervised'
}

pub fn (c &ClassificationResult) is_direct_response() bool {
	return c.execution_tier == 'instant'
}
