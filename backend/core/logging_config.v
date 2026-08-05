module core

import vsupport

pub fn configure_logging(log_level string, json_logs bool) {
	vsupport.configure_logging(log_level, json_logs)
}

pub fn get_logger(name string) &vsupport.Logger {
	return vsupport.get_logger(name)
}

pub fn set_correlation_id(cid string) {
	vsupport.set_correlation_id(cid)
}

pub fn clear_correlation_id() {
	vsupport.clear_correlation_id()
}
