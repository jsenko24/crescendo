#!/bin/sh
set -e
cd "$(dirname "$0")"
mkdir -p build
clang -fobjc-arc -Wno-deprecated-declarations -o build/steps-test tests/steps.m \
  -framework AppKit -framework ApplicationServices -framework CoreAudio -framework IOKit -framework QuartzCore -framework ServiceManagement
build/steps-test
