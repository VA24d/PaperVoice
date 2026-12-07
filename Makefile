.PHONY: project device ipa mac sim icon auto-deploy-install auto-deploy-uninstall auto-deploy-now

project:
	cd App && xcodegen generate

device:
	./App/scripts/deploy-device.sh

ipa:
	./App/scripts/build-ipa.sh

# Build the Mac app and install it to /Applications (Apple Silicon, ad-hoc signed).
mac:
	./App/scripts/build-mac.sh --install

sim: project
	xcodebuild \
		-project App/PaperVoice.xcodeproj \
		-scheme PaperVoice \
		-destination 'generic/platform=iOS Simulator' \
		-configuration Debug \
		CODE_SIGNING_ALLOWED=NO \
		build

icon:
	python3 App/scripts/render-icon.py

# Rebuild and reinstall on your iPhone over Wi-Fi every few days (free Apple ID apps expire after 7).
auto-deploy-install:
	./App/scripts/auto-deploy.sh --install

auto-deploy-uninstall:
	./App/scripts/auto-deploy.sh --uninstall

auto-deploy-now:
	./App/scripts/auto-deploy.sh --force
