CLT_FRAMEWORKS := /Library/Developer/CommandLineTools/Library/Developer/Frameworks
CLT_USR_LIB := /Library/Developer/CommandLineTools/Library/Developer/usr/lib
CACHE_ENV := CLANG_MODULE_CACHE_PATH=$(CURDIR)/.build/cache/clang SWIFTPM_MODULECACHE_OVERRIDE=$(CURDIR)/.build/cache/swiftpm

.PHONY: build test app dmg run clean

build:
	@mkdir -p .build/cache
	$(CACHE_ENV) swift build --disable-sandbox

test:
	@mkdir -p .build/cache
	$(CACHE_ENV) DYLD_LIBRARY_PATH=$(CLT_USR_LIB) swift test --disable-sandbox \
		--enable-swift-testing --disable-xctest \
		-Xswiftc -F -Xswiftc $(CLT_FRAMEWORKS) \
		-Xlinker -F -Xlinker $(CLT_FRAMEWORKS) \
		-Xlinker -rpath -Xlinker $(CLT_FRAMEWORKS) \
		-Xlinker -rpath -Xlinker $(CLT_USR_LIB)

app:
	@chmod +x scripts/build-app.sh
	./scripts/build-app.sh

dmg: app
	@chmod +x scripts/build-dmg.sh
	./scripts/build-dmg.sh

run: app
	open dist/EarpodsVoice.app

clean:
	rm -rf .build dist
