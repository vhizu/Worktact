#!/bin/bash
set -euo pipefail
mkdir -p out
common=(-project Worktact.xcodeproj -scheme Worktact -derivedDataPath "$PWD/out/Derived")
case "$1" in
generate)
  xcodebuild -version
  xcrun --sdk iphoneos --show-sdk-version
  curl -fsSL --retry 3 https://github.com/yonaskolb/XcodeGen/releases/download/2.49.1/xcodegen.zip -o out/tool.zip
  echo '85a9fc411a8d0c1679093b9cd56f6cc4d6b360758eb8a0819cc730e10730f63b  out/tool.zip' | shasum -a 256 -c -
  unzip -q out/tool.zip -d out/tools
  generator=$(find out/tools -type f -name xcodegen -print -quit)
  "$generator" generate
  xcodebuild "${common[@]}" -resolvePackageDependencies
  ;;
test)
  simulator=$(xcrun simctl list devices available -j | python3 -c '
import sys, json
devices = json.load(sys.stdin)["devices"]
for runtime in sorted(devices, reverse=True):
    phones = [p for p in devices[runtime] if p["name"].startswith("iPhone")]
    if "iOS-26-" in runtime and phones:
        phone = next((p for p in phones if p["name"]=="iPhone 16 Pro"),phones[0])
        print(phone["udid"])
        break
else: sys.exit("No iOS 26 iPhone simulator")')
  xcrun simctl boot "$simulator" || xcrun simctl bootstatus "$simulator" -b
  xcodebuild "${common[@]}" -configuration Debug -destination "platform=iOS Simulator,id=$simulator" \
    -parallel-testing-enabled NO -resultBundlePath out/Tests.xcresult -quiet build test
  ;;
evidence)
  xcrun xcresulttool get test-results summary --path out/Tests.xcresult | python3 -c '
import json,sys
result=json.load(sys.stdin)
for key in ["result","passedTests","failedTests","skippedTests"]:
    print(key,result.get(key))'
  xcrun xcresulttool export attachments --path out/Tests.xcresult --output-path out/attachments
  python3 scripts/evidence.py
  ;;
device)
  xcodebuild "${common[@]}" -configuration LocalIPA -destination 'generic/platform=iOS' \
    -quiet CURRENT_PROJECT_VERSION="$GITHUB_RUN_NUMBER" CODE_SIGNING_ALLOWED=NO build
  mkdir out/Payload
  cp -R out/Derived/Build/Products/LocalIPA-iphoneos/Worktact.app out/Payload/
  cd out
  python3 ../scripts/payload.py
  zip -q -X -r Worktact.ipa Payload
  shasum -a 256 Worktact.ipa | tee SHA256SUMS
  ;;
*) exit 2 ;;
esac
