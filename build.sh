#!/bin/sh
set -e
cd "$(dirname "$0")"
clang -O2 -Wall -Wextra -Wno-unused-parameter -fobjc-arc -mmacosx-version-min=12.0 \
  -framework Cocoa -framework PDFKit -framework WebKit AskWindow.m -o SioyekAsk
