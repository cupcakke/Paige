module main

import os
import backend.api
import backend.core as _
import backend.models as _
import backend.schemas as _
import backend.services as _
import backend.services.providers as _
import backend.services.intake as _
import backend.services.classifier as _
import backend.services.planner as _
import backend.services.capabilities as _
import backend.services.orchestrator as _
import backend.services.validation as _
import backend.services.aggregator as _
import backend.services.reviewer as _
import backend.services.memory as _
import backend.services.workers as _
import backend.api.routers as _
import backend.tests as _

fn main() {
	port := os.getenv('PORT')
	if port != '' {
		os.setenv('APP_PORT', port, true)
	}
	api.run_server()
}
