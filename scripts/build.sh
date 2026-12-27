#!/bin/bash
set -euo pipefail
mkdir -p out
suite=${WORKTACT_SUITE:-all}
case "$suite" in Tests|Compact|all) ;; *) exit 2 ;; esac
common=(-project Worktact.xcodeproj -scheme Worktact -derivedDataPath "$PWD/out/Derived")
case "$1" in
generate)
  node scripts/swift-names.mjs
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
  python3 -I -B scripts/test-summary-check.py
  python3 -I -B scripts/evidence-check.py
  architecture=$(uname -m)
  runtime=$(xcrun simctl list runtimes available -j | python3 -c '
import sys, json
choices = [r["identifier"] for r in json.load(sys.stdin)["runtimes"]
           if "iOS-26-" in r["identifier"] and r["isAvailable"]]
if not choices: sys.exit("No iOS 26 runtime")
print(max(choices))')
  echo "Testing $runtime, suite $suite"
  device=com.apple.CoreSimulator.SimDeviceType.iPhone-16-Pro
  compactDevice=com.apple.CoreSimulator.SimDeviceType.iPhone-SE-3rd-generation
  if [ "$suite" = Compact ]; then device="$compactDevice"; fi
  simulator=$(xcrun simctl create "Worktact-$suite" "$device" "$runtime")
  xcrun simctl boot "$simulator"
  echo "Building the simulator application and all test targets"
  xcodebuild "${common[@]}" -configuration Debug -destination "platform=iOS Simulator,id=$simulator,arch=$architecture" \
    -quiet build-for-testing
  xcrun simctl bootstatus "$simulator" >/dev/null
  # Only the UI bundle opts into parallel classes. Xcode clones this
  # destination, preserving one complete result bundle per device size.
  workers=(-parallel-testing-worker-count 2)
  outcome=0
  if [ "$suite" != Compact ]; then
    for attempt in 1 2; do
      xcrun simctl ui "$simulator" appearance light
      buildStatus=0
      reportStatus=0
      xcodebuild "${common[@]}" -configuration Debug -destination "platform=iOS Simulator,id=$simulator,arch=$architecture" \
        "${workers[@]}" -resultBundlePath out/Tests.xcresult test-without-building 2>&1 \
        | python3 -I -B scripts/test-progress.py || buildStatus=$?
      python3 scripts/test-summary.py out/Tests.xcresult || reportStatus=$?
      python3 -I -B scripts/stop-simulator.py "$simulator"
      if [ "$attempt" = 1 ] && [ "$reportStatus" = 75 ] && [ "$buildStatus" != 0 ]; then
        echo "Fresh Pro simulator after accessibility startup failure, rerunning every unit and UI test"
        mv out/Tests.xcresult out/ProInitializationFailure.xcresult
        simulator=$(xcrun simctl create Worktact-Pro-Retry "$device" "$runtime")
        xcrun simctl bootstatus "$simulator" -b >/dev/null
        continue
      fi
      if [ "$buildStatus" != 0 ]; then outcome=$buildStatus; fi
      if [ "$reportStatus" != 0 ]; then outcome=$reportStatus; fi
      break
    done
    if [ "$suite" = Tests ]; then exit "$outcome"; fi
    compact=$(xcrun simctl create Worktact-Compact "$compactDevice" "$runtime")
    xcrun simctl bootstatus "$compact" -b >/dev/null
  else
    compact="$simulator"
  fi
  for attempt in 1 2; do
    xcrun simctl ui "$compact" appearance dark
    xcrun simctl ui "$compact" content_size accessibility-large
    buildStatus=0
    reportStatus=0
    xcodebuild "${common[@]}" -configuration Debug -destination "platform=iOS Simulator,id=$compact,arch=$architecture" \
      "${workers[@]}" -resultBundlePath out/Compact.xcresult \
      -only-testing:WorktactUITests test-without-building 2>&1 \
      | python3 -I -B scripts/test-progress.py || buildStatus=$?
    python3 scripts/test-summary.py out/Compact.xcresult || reportStatus=$?
    python3 -I -B scripts/stop-simulator.py "$compact"
    if [ "$attempt" = 1 ] && [ "$reportStatus" = 75 ] && [ "$buildStatus" != 0 ]; then
      echo "One fresh simulator after accessibility startup failure, running the entire Compact suite"
      mv out/Compact.xcresult out/InitializationFailure.xcresult
      compact=$(xcrun simctl create Worktact-Compact-Retry "$compactDevice" "$runtime")
      xcrun simctl bootstatus "$compact" -b >/dev/null
      continue
    fi
    if [ "$buildStatus" != 0 ]; then outcome=$buildStatus; fi
    if [ "$reportStatus" != 0 ]; then outcome=$reportStatus; fi
    break
  done
  exit "$outcome"
  ;;
evidence)
  outcome=0
  for name in Tests Compact; do
    if [ "$suite" != all ] && [ "$suite" != "$name" ]; then continue; fi
    if [ -f "out/$name.xcresult/Info.plist" ]; then
      xcrun xcresulttool export attachments --path "out/$name.xcresult" --output-path "out/$name-attachments"
      python3 scripts/evidence.py "$name" || outcome=$?
      python3 scripts/check-titles.py "out/evidence/$name-welcome.png" "out/evidence/$name-english.png" || outcome=$?
    else
      echo "Missing $name simulator evidence"
      outcome=1
    fi
  done
  exit "$outcome"
  ;;
device)
  node scripts/tracking-schema-test.mjs
  node scripts/module-schema-test.mjs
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
