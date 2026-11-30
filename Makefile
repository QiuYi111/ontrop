# jagent -- Janet-native self-evolving agent
JANET ?= janet
JPM   ?= jpm

.PHONY: all build test demo run clean install fmt

all: build

assets:
	$(JANET) tools/embed.janet

build: assets
	@touch src/main.janet   # jpm caches on the entry mtime; force re-embed
	$(JPM) build

test:
	$(JANET) tests/run.janet

demo:
	$(JANET) examples/effects-demo.janet
	$(JANET) examples/time-travel.janet
	$(JANET) examples/self-evolve.janet

run:
	$(JANET) src/main.janet --provider echo

install: build
	install -m 755 build/jagent /usr/local/bin/jagent

clean:
	rm -rf build
