# broker-sqs unit. check-fast: hermetic, no docker. verify: real linters in pinned containers.
# test: live round trip against ElasticMQ. None needs a cloud account.
SCRIPTS := ../scripts

.PHONY: gen check-fast verify test
gen:
	python3 -I $(SCRIPTS)/gen-sqs.py
check-fast:
	env -u SQS_ONLY bash $(SCRIPTS)/sqs-check.sh ..
verify: check-fast
	bash $(SCRIPTS)/sqs-verify.sh
test: check-fast
	bash $(SCRIPTS)/sqs-live.sh
