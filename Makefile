.PHONY: test test-api

test: test-api

test-api:
	python -m pytest tests/api -q
