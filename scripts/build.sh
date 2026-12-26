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
  architecture=$(uname -m)
  runtime=$(xcrun simctl list runtimes available -j | python3 -c '
import sys, json
choices = [r["identifier"] for r in json.load(sys.stdin)["runtimes"]
           if "iOS-26-" in r["identifier"] and r["isAvailable"]]
if not choices: sys.exit("No iOS 26 runtime")
print(max(choices))')
  echo "Testing $runtime, iPhone 16 Pro and iPhone SE (3rd generation)"
  simulator=$(xcrun simctl create Worktact-Pro com.apple.CoreSimulator.SimDeviceType.iPhone-16-Pro "$runtime")
  xcrun simctl boot "$simulator"
  echo "Building the simulator application and all test targets"
  xcodebuild "${common[@]}" -configuration Debug -destination "platform=iOS Simulator,id=$simulator,arch=$architecture" \
    -quiet build-for-testing
  echo "Waiting for the Pro simulator"
  xcrun simctl bootstatus "$simulator" >/dev/null
  xcrun simctl ui "$simulator" appearance light
  xcodebuild "${common[@]}" -configuration Debug -destination "platform=iOS Simulator,id=$simulator,arch=$architecture" \
    -parallel-testing-enabled NO -resultBundlePath out/Tests.xcresult -quiet test-without-building
  xcrun simctl shutdown "$simulator"
  compact=$(xcrun simctl create Worktact-Compact com.apple.CoreSimulator.SimDeviceType.iPhone-SE-3rd-generation "$runtime")
  echo "Waiting for the compact simulator"
  xcrun simctl bootstatus "$compact" -b >/dev/null
  xcrun simctl ui "$compact" appearance dark
  xcrun simctl ui "$compact" content_size accessibility-large
  xcodebuild "${common[@]}" -configuration Debug -destination "platform=iOS Simulator,id=$compact,arch=$architecture" \
    -parallel-testing-enabled NO -resultBundlePath out/Compact.xcresult \
    -only-testing:WorktactUITests -quiet test-without-building
  ;;
evidence)
  xcrun xcresulttool get test-results summary --path out/Tests.xcresult | python3 -c '
import json,sys
result=json.load(sys.stdin)
for key in ["result","passedTests","failedTests","skippedTests"]:
    print(key,result.get(key))
import re
for failure in result.get("testFailures",[]):
    case=failure.get("testName","")
    if re.fullmatch(r"[A-Za-z0-9._()/ ]{1,120}",case): print("Test failure",case)
    for location in re.findall(r"[A-Za-z]+Tests[.]swift:[0-9]+",failure.get("failureText","")):
        print("Assertion location",location)'
  for name in Tests Compact; do
    if [ -f "out/$name.xcresult/Info.plist" ]; then
      xcrun xcresulttool export attachments --path "out/$name.xcresult" --output-path "out/$name-attachments"
      python3 scripts/evidence.py "$name"
    fi
  done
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
