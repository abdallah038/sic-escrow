.PHONY: deps test build fmt demo

# Installs the pinned dependencies (versions match foundry.lock). Needs git and network.
deps:
	forge install foundry-rs/forge-std@v1.11.0 OpenZeppelin/openzeppelin-contracts@v5.3.0

test:
	forge test

build:
	forge build

fmt:
	forge fmt

demo:
	./script/demo.sh
