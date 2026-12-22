#!/bin/zsh
# Builds the bench from the app's own files (OpenSkips with its fetchers opened up).
set -e
here=${0:A:h}
app=$here/../../App/Core
gen=$here/.build/gen
mkdir -p $gen
cp $app/SkipDetector.swift $app/Mp4Audio.swift $app/KodikStream.swift $app/JSON.swift $app/Models.swift $gen/
sed 's/private func /func /; s/private static func /static func /' $app/OpenSkips.swift > $gen/OpenSkips.swift
xcrun swiftc -O -swift-version 5 -parse-as-library -module-name SkipBench \
  $gen/*.swift $here/Sources/*.swift -o $here/.build/skipbench
echo "built $here/.build/skipbench"
