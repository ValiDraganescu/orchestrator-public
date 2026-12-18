APP_NAME := Orchestrator
TEST_APP_NAME := OrchestratorTest
LAB_NAME := OrchestratorLab
DESIGNLAB_NAME := DesignLab
CONFIG := release
BUILD_DIR := .build
APP_BUNDLE := $(BUILD_DIR)/$(APP_NAME).app
TEST_APP_BUNDLE := $(BUILD_DIR)/$(TEST_APP_NAME).app
LAB_BUNDLE := $(BUILD_DIR)/$(LAB_NAME).app
# Nested code: signed before the bundle around it.
WALLPAPER_HELPER := $(APP_BUNDLE)/Contents/Helpers/FlowWallpaper.app
# ffmpeg, ffprobe and uv (scripts/build-helpers.sh; docs/architecture/bundled-tooling.md).
HELPER_TOOLS := ffmpeg ffprobe uv
HELPERS_BIN := $(APP_BUNDLE)/Contents/Helpers/bin
LAB_ICON := $(BUILD_DIR)/$(LAB_NAME).icns
DESIGNLAB_BUNDLE := $(BUILD_DIR)/$(DESIGNLAB_NAME).app

# The installed (daily-driver) location. This is the ONLY Orchestrator you
# run: `make install` builds, copies here, re-signs in place, and reopens.
# It lives outside the git tree and is never `rm -rf`'d while a TCC grant is
# live, so Accessibility / Screen-Recording grants (bound to the stable
# "Orchestrator Dev" designated requirement) survive every reinstall.
INSTALL_DIR := /Applications
INSTALLED_APP := $(INSTALL_DIR)/$(APP_NAME).app
INSTALLED_LAB := $(INSTALL_DIR)/$(LAB_NAME).app

.PHONY: libtailscale helpers release dist run lint gate test-fast build app install relaunch reopen test-app test-relaunch lab lab-reopen lab-seed clean extension dictation-bench \
        designlab designlab-app designlab-relaunch codesign-setup treemap-proto

# Stable code-signing identity for the dev loop. Must carry a TEAM ID:
# keychain partition lists (the post-Sierra check layered on top of item
# ACLs) identify apps by `teamid:<ID>` — an identity without one (like the
# old self-signed "Orchestrator Dev") falls back to per-build cdhash, so
# every `make install` re-prompted for the login-keychain password despite
# the stable designated requirement. See
# docs/adr/0004-stable-dev-codesigning-identity.md (incl. the 2026-08-24
# addendum). "Orchestrator Dev" remains the no-Apple-account fallback.
# The identity is this machine's own "Apple Development: <name> (<id>)"
# certificate, found in the keychain. With several, name the one to use in
# local.mk (git-ignored): DEV_IDENTITY := Apple Development: … (…)
-include local.mk
ifndef DEV_IDENTITY
DEV_IDENTITY := $(shell security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Apple Development: [^"]*\)".*/\1/p' | sort -u | head -1)
endif
FALLBACK_IDENTITY := Orchestrator Dev
# Sign by SHA-1, not name: a second certificate with the same name (Xcode
# mints one on renewal) makes `codesign --sign '<name>'` fail as ambiguous.
# Picks the valid one that expires last; the DR matches the CN either way.
DEV_IDENTITY_HASH = $(shell scripts/signing-identity.sh '$(DEV_IDENTITY)')
FALLBACK_IDENTITY_HASH = $(shell scripts/signing-identity.sh '$(FALLBACK_IDENTITY)')

run: lint libtailscale
	swift run --manifest-cache none Orchestrator

# Score the dictation cleanup pipeline — deterministic stages AND the
# opt-in Apple on-device model pass — against the real-utterance fixture
# in Tests/OrchestratorCoreTests/Fixtures/dictation-bench.json. Prints a
# scorecard; fails when the guarded model pass is under DICTATION_BENCH_MIN
# (default 0.9). Edit the fixture to add a case that misbehaved live.
dictation-bench:
	DICTATION_BENCH=1 swift test --manifest-cache none --filter 'DictationCleanupTests|DictationBenchmarkTests'

# One-time per machine: create the stable dev code-signing identity.
# Idempotent — a no-op if it already exists.
codesign-setup:
	@scripts/codesign-setup.sh

lint:
	@scripts/lint.sh

# The gate before a merge, in one command: lint, the debug build with the
# test bundle, then the FULL test suite on parallel xctest processes
# (scripts/test-fast.py: the same tests as `swift test`, about 25 s instead
# of 9 minutes). Prints the three success lines and the total time.
# `make gate WORKERS=8` for fewer processes at once.
gate:
	@WORKERS=$(WORKERS) scripts/gate.sh

# Only the fast test run (build first): `make test-fast FILTER=DocsMigrate`.
test-fast:
	@scripts/test-fast.py $(if $(WORKERS),--workers $(WORKERS)) $(if $(FILTER),--filter '$(FILTER)')

# Tailscale's C library for the phone link's away-from-home route
# (scripts/build-libtailscale.sh; a no-op once built at the pinned commit).
libtailscale:
	@scripts/build-libtailscale.sh

# ffmpeg, ffprobe and uv for Contents/Helpers/bin (scripts/build-helpers.sh;
# a no-op once built at the pinned versions).
helpers:
	@scripts/build-helpers.sh

build: lint libtailscale
	swift build --manifest-cache none -c $(CONFIG)

# Timed: every step prints `::orc::timing <step> <s>` and lands in
# .build/build-timings.log (scripts/step-time.sh). Under `install` the steps
# count toward that run (STEP_TIME_NESTED).
app: lint libtailscale helpers
	@[ -n "$$STEP_TIME_NESTED" ] || scripts/step-time.sh start app
	swift build --manifest-cache none -c $(CONFIG) $(SWIFT_BUILD_FLAGS)
	@scripts/step-time.sh swift-build
	rm -rf $(APP_BUNDLE)
	mkdir -p $(APP_BUNDLE)/Contents/MacOS
	mkdir -p $(APP_BUNDLE)/Contents/Resources
	cp Resources/Info.plist $(APP_BUNDLE)/Contents/Info.plist
	cp Resources/Orchestrator.icns $(APP_BUNDLE)/Contents/Resources/Orchestrator.icns
	cp Sources/OrchestratorCore/Resources/jobs-done.mp3 $(APP_BUNDLE)/Contents/Resources/jobs-done.mp3
	cp Sources/OrchestratorCore/Resources/work-work.mp3 $(APP_BUNDLE)/Contents/Resources/work-work.mp3
	cp -R Sources/OrchestratorCore/Resources/localhost-subdomains $(APP_BUNDLE)/Contents/Resources/localhost-subdomains
	chmod +x $(APP_BUNDLE)/Contents/Resources/localhost-subdomains/setup-local-https.sh
	cp -R Sources/OrchestratorSyntax/Resources/syntax-queries $(APP_BUNDLE)/Contents/Resources/syntax-queries
	cp -R Sources/OrchestratorWeather/Resources/Paintings $(APP_BUNDLE)/Contents/Resources/Paintings
	cp -R Resources/Welcome $(APP_BUNDLE)/Contents/Resources/Welcome
	@# SwiftPM's resource bundles of our own modules: without a copy in the app,
	@# Bundle.module falls back to this build folder and traps on any other Mac
	@# (Bundle.coreResources / .docsResources read these).
	cp -R $(BUILD_DIR)/$(CONFIG)/Orchestrator_OrchestratorCore.bundle $(APP_BUNDLE)/Contents/Resources/Orchestrator_OrchestratorCore.bundle
	cp -R $(BUILD_DIR)/$(CONFIG)/Orchestrator_OrchestratorProjectDocs.bundle $(APP_BUNDLE)/Contents/Resources/Orchestrator_OrchestratorProjectDocs.bundle
	cp -R $(BUILD_DIR)/$(CONFIG)/Orchestrator_OrchestratorVideo.bundle $(APP_BUNDLE)/Contents/Resources/Orchestrator_OrchestratorVideo.bundle
	@# Third-party licences that must travel with what we ship: the helpers' (scripts/build-helpers.sh) and the
	@# video transitions ported from gl-transitions (scripts/build-video-kernels.sh).
	rm -rf $(APP_BUNDLE)/Contents/Resources/Licenses && mkdir -p $(APP_BUNDLE)/Contents/Resources/Licenses
	cp Vendor/helpers/licenses/* $(APP_BUNDLE)/Contents/Resources/Licenses/
	cp scripts/video-transitions/LICENSE-gl-transitions $(APP_BUNDLE)/Contents/Resources/Licenses/gl-transitions-LICENSE
	cp $(BUILD_DIR)/$(CONFIG)/$(APP_NAME) $(APP_BUNDLE)/Contents/MacOS/$(APP_NAME)
	cp $(BUILD_DIR)/$(CONFIG)/orc $(APP_BUNDLE)/Contents/MacOS/orc
	@# The live wallpaper: a helper app of its own inside the bundle (the
	@# Wallpaper tab starts it; Sources/FlowWallpaper/CLAUDE.md). Its pictures
	@# and meshes sit in its own Resources, where its Bundle.main finds them.
	mkdir -p $(WALLPAPER_HELPER)/Contents/MacOS $(WALLPAPER_HELPER)/Contents/Resources
	cp $(BUILD_DIR)/$(CONFIG)/FlowWallpaper $(WALLPAPER_HELPER)/Contents/MacOS/FlowWallpaper
	cp Resources/FlowWallpaper-Info.plist $(WALLPAPER_HELPER)/Contents/Info.plist
	cp Sources/FlowWallpaper/Assets/*.jpg Sources/FlowWallpaper/Assets/*.mesh Sources/FlowWallpaper/Assets/*.stipes $(WALLPAPER_HELPER)/Contents/Resources/
	@# The command-line helpers, each signed before the bundle is.
	mkdir -p $(HELPERS_BIN)
	cp $(addprefix Vendor/helpers/bin/,$(HELPER_TOOLS)) $(HELPERS_BIN)/
	@scripts/step-time.sh bundle
	@echo '::orc::step name=Sign pct=80'
	@if [ -n '$(DEV_IDENTITY_HASH)' ]; then \
		echo "codesign: signing with stable identity '$(DEV_IDENTITY)' ($(DEV_IDENTITY_HASH))"; \
		codesign --force --sign '$(DEV_IDENTITY_HASH)' --timestamp=none $(addprefix $(HELPERS_BIN)/,$(HELPER_TOOLS)) && codesign --force --sign '$(DEV_IDENTITY_HASH)' --timestamp=none $(WALLPAPER_HELPER) && codesign --force --sign '$(DEV_IDENTITY_HASH)' --timestamp=none $(APP_BUNDLE); \
	elif [ -n '$(FALLBACK_IDENTITY_HASH)' ]; then \
		echo "codesign: '$(DEV_IDENTITY)' not found — falling back to '$(FALLBACK_IDENTITY)'"; \
		echo "          (no team ID: the login keychain will re-prompt after each rebuild)."; \
		codesign --force --sign '$(FALLBACK_IDENTITY_HASH)' --timestamp=none $(addprefix $(HELPERS_BIN)/,$(HELPER_TOOLS)) && codesign --force --sign '$(FALLBACK_IDENTITY_HASH)' --timestamp=none $(WALLPAPER_HELPER) && codesign --force --sign '$(FALLBACK_IDENTITY_HASH)' --timestamp=none $(APP_BUNDLE); \
	else \
		echo "codesign: no stable identity found — ad-hoc signing (keychain will re-prompt on each rebuild)."; \
		echo "          run 'make codesign-setup' once to fix this."; \
		codesign --force --sign - --timestamp=none $(addprefix $(HELPERS_BIN)/,$(HELPER_TOOLS)) && codesign --force --sign - --timestamp=none $(WALLPAPER_HELPER) && codesign --force --sign - --timestamp=none $(APP_BUNDLE); \
	fi
	@scripts/step-time.sh sign
	@[ -n "$$STEP_TIME_NESTED" ] || scripts/step-time.sh end
	@echo "Built $(APP_BUNDLE) — open with: open $(APP_BUNDLE)"

# Build FIRST, then kill + reopen — the running app stays alive for the whole
# (multi-minute) build and is only gone for the ~2s of the relaunch itself.
# The `::orc::step` lines are release-progress markers parsed from the log.
relaunch:
	@echo '::orc::step name=Build pct=0'
	$(MAKE) app
	@echo '::orc::step name=Relaunch pct=95'
	-pkill -f '$(APP_BUNDLE)/Contents/MacOS/$(APP_NAME)'
	open $(APP_BUNDLE)
	@echo '::orc::step name=Done pct=100'

# Build a release bundle and install it to /Applications as the daily-driver
# app, then reopen it. This is the ONLY Orchestrator you run.
#
# Why this and not `relaunch`: the dev `relaunch` runs the app from
# `.build/Orchestrator.app`, a gitignored build dir that gets `rm -rf`'d on
# every rebuild — a fresh inode + signature each time. The keychain ACL that
# guards Secrets is bound to the app's code identity, so a churning bundle
# makes "Always Allow" never stick and re-prompts for the login password.
# `/Applications/Orchestrator.app` is stable: we replace it via an atomic `mv`
# (never delete it out from under a live grant) and the designated requirement
# comes from the stable Apple Development identity — whose team ID also keeps
# the keychain partition list satisfied across rebuilds (the self-signed
# fallback can't do that; see ADR 0004 addendum).
#
# The bundle is built in `.build` by the existing `app` recipe, then swapped
# into place: stage at `<app>.app.new`, `mv` the old aside, `mv` the new in,
# remove the old. Signing already happened in `app`; DR is path-independent
# (identifier + cert leaf), so the installed copy satisfies the same DR.
#
# Order matters: the build, the staging copy and the re-sign all happen while
# the running app is still alive; only then is it killed, swapped and reopened
# (~2s of downtime instead of the whole build). The `::orc::step` lines are
# release-progress markers parsed from the log.
install:
	@scripts/step-time.sh start install
	@echo '::orc::step name=Build pct=0'
	STEP_TIME_NESTED=1 $(MAKE) app
	@echo '::orc::step name=Install pct=85'
	@echo "install: staging $(INSTALLED_APP)"
	rm -rf "$(INSTALLED_APP).new" "$(INSTALLED_APP).old"
	cp -R "$(APP_BUNDLE)" "$(INSTALLED_APP).new"
	@scripts/step-time.sh stage
	@# Re-sign the staged copy so the on-disk signature is consistent after
	@# the copy (cp preserves it, but re-sealing guards against xattr drift).
	@if [ -n '$(DEV_IDENTITY_HASH)' ]; then \
		codesign --force --sign '$(DEV_IDENTITY_HASH)' --timestamp=none "$(INSTALLED_APP).new"; \
	elif [ -n '$(FALLBACK_IDENTITY_HASH)' ]; then \
		echo "install: '$(DEV_IDENTITY)' not found — falling back to '$(FALLBACK_IDENTITY)' (keychain will re-prompt per rebuild)."; \
		codesign --force --sign '$(FALLBACK_IDENTITY_HASH)' --timestamp=none "$(INSTALLED_APP).new"; \
	elif [ -n '$(ALLOW_ADHOC)' ]; then \
		echo "install: no stable identity found — ad-hoc signing because ALLOW_ADHOC is set (keychain and TCC will re-prompt)."; \
		codesign --force --sign - --timestamp=none "$(INSTALLED_APP).new"; \
	else \
		echo "install: no signing identity found (scripts/signing-identity.sh printed nothing)."; \
		echo "         An ad-hoc install re-prompts for the keychain password and every TCC grant, so it stops here."; \
		echo "         Check 'security find-identity -v -p codesigning', run 'make codesign-setup', or pass ALLOW_ADHOC=1."; \
		rm -rf "$(INSTALLED_APP).new"; \
		exit 1; \
	fi
	@scripts/step-time.sh re-sign
	@echo '::orc::step name=Relaunch pct=95'
	-pkill -f '$(INSTALLED_APP)/Contents/MacOS/$(APP_NAME)'
	-pkill -f '$(APP_BUNDLE)/Contents/MacOS/$(APP_NAME)'
	@# Atomic-as-possible swap: move existing aside, move new in, drop old.
	@if [ -d "$(INSTALLED_APP)" ]; then mv "$(INSTALLED_APP)" "$(INSTALLED_APP).old"; fi
	mv "$(INSTALLED_APP).new" "$(INSTALLED_APP)"
	rm -rf "$(INSTALLED_APP).old"
	@scripts/step-time.sh swap
	codesign --verify --deep --strict "$(INSTALLED_APP)" && echo "install: signature OK"
	@scripts/step-time.sh verify
	open "$(INSTALLED_APP)"
	@scripts/step-time.sh open
	@scripts/step-time.sh end
	@echo "Installed $(INSTALLED_APP) — this is your daily-driver app."
	@echo '::orc::step name=Done pct=100'

# Relaunch the `.build` bundle WITHOUT rebuilding or re-signing — kills the
# running app and reopens the existing signed bundle. Dev convenience for when
# you just want a fresh process without paying for a rebuild.
reopen:
	-pkill -f '$(APP_BUNDLE)/Contents/MacOS/$(APP_NAME)'
	@test -d $(APP_BUNDLE) || { echo "No bundle at $(APP_BUNDLE) — run 'make app' first."; exit 1; }
	open $(APP_BUNDLE)

# Sibling bundle for QA — same binary, distinct CFBundleIdentifier /
# CFBundleName so `AppSupportNamespace` lands all persistence under
# `~/Library/Application Support/OrchestratorTest/` instead of the live
# `Orchestrator/` tree. Lets you run Orchestrator under test without
# poisoning the user's state.json, sockets, or logs.
test-app: build
	rm -rf $(TEST_APP_BUNDLE)
	mkdir -p $(TEST_APP_BUNDLE)/Contents/MacOS
	mkdir -p $(TEST_APP_BUNDLE)/Contents/Resources
	cp Resources/OrchestratorTest-Info.plist $(TEST_APP_BUNDLE)/Contents/Info.plist
	cp Resources/Orchestrator.icns $(TEST_APP_BUNDLE)/Contents/Resources/Orchestrator.icns
	cp Sources/OrchestratorCore/Resources/jobs-done.mp3 $(TEST_APP_BUNDLE)/Contents/Resources/jobs-done.mp3
	cp Sources/OrchestratorCore/Resources/work-work.mp3 $(TEST_APP_BUNDLE)/Contents/Resources/work-work.mp3
	cp -R Sources/OrchestratorCore/Resources/localhost-subdomains $(TEST_APP_BUNDLE)/Contents/Resources/localhost-subdomains
	chmod +x $(TEST_APP_BUNDLE)/Contents/Resources/localhost-subdomains/setup-local-https.sh
	cp -R Sources/OrchestratorSyntax/Resources/syntax-queries $(TEST_APP_BUNDLE)/Contents/Resources/syntax-queries
	cp -R Sources/OrchestratorWeather/Resources/Paintings $(TEST_APP_BUNDLE)/Contents/Resources/Paintings
	cp $(BUILD_DIR)/$(CONFIG)/$(APP_NAME) $(TEST_APP_BUNDLE)/Contents/MacOS/$(TEST_APP_NAME)
	cp $(BUILD_DIR)/$(CONFIG)/orc $(TEST_APP_BUNDLE)/Contents/MacOS/orc
	codesign --force --sign - --timestamp=none $(TEST_APP_BUNDLE)
	@echo "Built $(TEST_APP_BUNDLE) — runs under the OrchestratorTest namespace, isolated from live state.json / sockets / logs."

test-relaunch:
	-pkill -f '$(TEST_APP_BUNDLE)/Contents/MacOS/$(TEST_APP_NAME)'
	$(MAKE) test-app
	open $(TEST_APP_BUNDLE)

# Orchestrator Lab: a second, parallel Orchestrator built from this tree for
# trying changes on your real projects without touching the daily driver.
# Same binary as `app`, re-bundled as `OrchestratorLab` (bundle id
# com.orchestrator.OrchestratorLab), so `AppSupportNamespace` puts state,
# sockets, logs and databases under `Application Support/OrchestratorLab/`
# and `AppFlavor.isLab` switches off what a second copy would fight the
# daily driver over (docs/architecture/lab.md). Installed to
# /Applications/OrchestratorLab.app and signed like `install` so TCC grants
# stick across rebuilds. Never kills or touches /Applications/Orchestrator.app.
#   make lab        build, install, (re)open the Lab
#   make lab-seed   copy the daily driver's projects into the Lab (Lab quit)
#   make lab-reopen relaunch the installed Lab without rebuilding
$(LAB_ICON): Resources/Orchestrator.icns scripts/lab-icon.swift
	swift scripts/lab-icon.swift Resources/Orchestrator.icns $(LAB_ICON)

# How `lab` and `lab-reopen` open the Lab: behind (`open -g`), so keyboard
# focus stays in whatever app the user is working in. Agents run these
# targets all day; a plain `open` took the user's focus on every run.
# `make lab LAB_FRONT=1` brings the Lab forward instead.
# `-F` (fresh): no macOS window restoration. A Lab that was killed (every
# `lab` / `lab-reopen` does) otherwise came back with no window at all until ⌘N;
# the Lab's own state is in state.json, so nothing is lost.
LAB_OPEN ?= $(if $(LAB_FRONT),open -F,open -g -F)
# `open` right after the pkill still finds the dying Lab and fails with
# error -600: wait (up to 10s) until the old process is gone.
LAB_WAIT_QUIT = n=0; while pgrep -f '$(INSTALLED_LAB)/Contents/MacOS/$(LAB_NAME)' >/dev/null && [ $$n -lt 50 ]; do sleep 0.2; n=$$((n+1)); done

lab: $(LAB_ICON)
	STEP_TIME_NESTED=1 $(MAKE) app
	rm -rf $(LAB_BUNDLE)
	cp -R $(APP_BUNDLE) $(LAB_BUNDLE)
	mv $(LAB_BUNDLE)/Contents/MacOS/$(APP_NAME) $(LAB_BUNDLE)/Contents/MacOS/$(LAB_NAME)
	cp $(LAB_ICON) $(LAB_BUNDLE)/Contents/Resources/$(LAB_NAME).icns
	plutil -replace CFBundleExecutable -string $(LAB_NAME) $(LAB_BUNDLE)/Contents/Info.plist
	plutil -replace CFBundleIdentifier -string com.orchestrator.$(LAB_NAME) $(LAB_BUNDLE)/Contents/Info.plist
	plutil -replace CFBundleName -string $(LAB_NAME) $(LAB_BUNDLE)/Contents/Info.plist
	plutil -replace CFBundleDisplayName -string 'Orchestrator Lab' $(LAB_BUNDLE)/Contents/Info.plist
	plutil -replace CFBundleIconFile -string $(LAB_NAME) $(LAB_BUNDLE)/Contents/Info.plist
	@if [ -n '$(DEV_IDENTITY_HASH)' ]; then \
		codesign --force --sign '$(DEV_IDENTITY_HASH)' --timestamp=none $(LAB_BUNDLE); \
	elif [ -n '$(FALLBACK_IDENTITY_HASH)' ]; then \
		codesign --force --sign '$(FALLBACK_IDENTITY_HASH)' --timestamp=none $(LAB_BUNDLE); \
	else \
		echo "lab: no stable identity found, ad-hoc signing (keychain and TCC will re-prompt)."; \
		codesign --force --sign - --timestamp=none $(LAB_BUNDLE); \
	fi
	rm -rf "$(INSTALLED_LAB).new" "$(INSTALLED_LAB).old"
	cp -R $(LAB_BUNDLE) "$(INSTALLED_LAB).new"
	-pkill -f '$(INSTALLED_LAB)/Contents/MacOS/$(LAB_NAME)'
	@if [ -d "$(INSTALLED_LAB)" ]; then mv "$(INSTALLED_LAB)" "$(INSTALLED_LAB).old"; fi
	mv "$(INSTALLED_LAB).new" "$(INSTALLED_LAB)"
	rm -rf "$(INSTALLED_LAB).old"
	codesign --verify --deep --strict "$(INSTALLED_LAB)" && echo "lab: signature OK"
	@[ -f "$$HOME/Library/Application Support/$(LAB_NAME)/state.json" ] || LAB_EXE='$(INSTALLED_LAB)/Contents/MacOS/$(LAB_NAME)' scripts/lab-seed.sh
	@$(LAB_WAIT_QUIT)
	scripts/lab-open.sh $(LAB_OPEN) "$(INSTALLED_LAB)" || { sleep 1; scripts/lab-open.sh $(LAB_OPEN) "$(INSTALLED_LAB)"; }
	@echo "Installed $(INSTALLED_LAB) — runs beside Orchestrator under Application Support/$(LAB_NAME). Opened with '$(LAB_OPEN)' (LAB_FRONT=1 brings it forward)."

lab-reopen:
	-pkill -f '$(INSTALLED_LAB)/Contents/MacOS/$(LAB_NAME)'
	@test -d "$(INSTALLED_LAB)" || { echo "No Lab at $(INSTALLED_LAB) — run 'make lab' first."; exit 1; }
	@$(LAB_WAIT_QUIT)
	scripts/lab-open.sh $(LAB_OPEN) "$(INSTALLED_LAB)" || { sleep 1; scripts/lab-open.sh $(LAB_OPEN) "$(INSTALLED_LAB)"; }

lab-seed:
	@LAB_EXE='$(INSTALLED_LAB)/Contents/MacOS/$(LAB_NAME)' scripts/lab-seed.sh

# Drop this app's TCC grants (Accessibility, Microphone, Reminders, …) so
# macOS re-prompts and stores a fresh row against the CURRENT signature —
# the fix when a toggle shows ON in System Settings but the app still gets
# the permission dialog (stale designated-requirement grant; ADR 0004).
# Usage: make tcc-reset            (all services)
#        make tcc-reset TCC=Accessibility
TCC ?= All
tcc-reset:
	tccutil reset $(TCC) com.orchestrator.Orchestrator

# The app other people can install: Developer ID, hardened runtime, zipped,
# notarized when the notary profile exists (scripts/dist.sh).
dist:
	@scripts/dist.sh

# Publishes this commit: its source to the public repository and the
# notarized app as a GitHub release there (scripts/release.sh).
# make release NOTES=notes.md   |   make release DRY_RUN=1
release:
	@DRY_RUN="$(DRY_RUN)" NOTES="$(NOTES)" scripts/release.sh

clean:
	rm -rf $(BUILD_DIR)

# Build the browser extension. The script lives in `extension/build.sh`
# (owned by the extension agent) and produces a packed bundle the user
# can load into Chrome/Firefox. Deliberately NOT a prerequisite of `app`
# — the .app keeps building even when the extension scripts/tooling
# aren't installed yet.
extension:
	@if [ -x extension/build.sh ]; then \
		extension/build.sh; \
	elif [ -f extension/build.sh ]; then \
		sh extension/build.sh; \
	else \
		echo "extension/build.sh not found — extension agent has not landed it yet"; \
		exit 1; \
	fi

# DesignLab — separate executable for iterating on the design system
# without touching the Orchestrator app or its state. Builds + runs
# independently; relaunching it does NOT touch any running Orchestrator
# instance (different process name, different bundle path).
designlab:
	swift run --manifest-cache none $(DESIGNLAB_NAME)

designlab-app:
	swift build --manifest-cache none -c $(CONFIG) --product $(DESIGNLAB_NAME)
	rm -rf $(DESIGNLAB_BUNDLE)
	mkdir -p $(DESIGNLAB_BUNDLE)/Contents/MacOS
	mkdir -p $(DESIGNLAB_BUNDLE)/Contents/Resources
	cp Resources/DesignLab-Info.plist $(DESIGNLAB_BUNDLE)/Contents/Info.plist
	cp $(BUILD_DIR)/$(CONFIG)/$(DESIGNLAB_NAME) $(DESIGNLAB_BUNDLE)/Contents/MacOS/$(DESIGNLAB_NAME)
	codesign --force --sign - --timestamp=none $(DESIGNLAB_BUNDLE)
	@echo "Built $(DESIGNLAB_BUNDLE) — open with: open $(DESIGNLAB_BUNDLE)"

designlab-relaunch:
	-pkill -f '$(DESIGNLAB_BUNDLE)/Contents/MacOS/$(DESIGNLAB_NAME)'
	$(MAKE) designlab-app
	open $(DESIGNLAB_BUNDLE)

# PROTOTYPE (wayfinder T5): native treemap rendering variants. Standalone package,
# not part of the app. ROOT= any checkout; defaults to this repo.
ROOT ?= $(CURDIR)
treemap-proto:
	swift run --package-path prototypes/treemap-prototype TreemapPrototype "$(ROOT)"
