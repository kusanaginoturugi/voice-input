.PHONY: test lint

test: lint
	bats tests

lint:
	shellcheck voice-input voice-inputctl voice-input-judge voice-input-asr deploy lite/voice-input
