.PHONY: project device ipa sim

project:
	cd App && xcodegen generate

device:
	./App/scripts/deploy-device.sh

ipa:
	./App/scripts/build-ipa.sh

sim: project
	xcodebuild \
		-project App/PaperVoice.xcodeproj \
		-scheme PaperVoice \
		-destination 'generic/platform=iOS Simulator' \
		-configuration Debug \
		CODE_SIGNING_ALLOWED=NO \
		build
