# ontrop -- Janet-native self-evolving agent
JANET ?= .build/janet-1.43.1/build/janet

.PHONY: all build test demo run clean install image-embedded

all: build

assets:
	python3 tools/embed.py

build:
	@sh tools/build.sh

test:
	$(JANET) tests/run.janet

# The embedded image packs only its own reachable sources, so the shared asset
# file is regenerated for that target first and restored afterwards.
image-embedded:
	ONTROP_TARGET=embedded python3 tools/embed.py
	$(JANET) tools/make-embedded-image.janet
	python3 tools/embed.py

demo:
	$(JANET) examples/effects-demo.janet
	$(JANET) examples/time-travel.janet
	$(JANET) examples/self-evolve.janet

run:
	$(JANET) src/main.janet --provider echo

install: build
	install -m 755 build/ontrop /usr/local/bin/ontrop

clean:
	rm -rf build
