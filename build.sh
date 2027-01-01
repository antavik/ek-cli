#!/bin/bash

set -e

echo "Building ek-cli..."

swift build -c release

BINARY_PATH=".build/release/ek-cli"

# EventKit access requires the entitlements.
echo "Signing binary with entitlements..."
codesign --force --sign - --entitlements ek-cli.entitlements "$BINARY_PATH"

echo ""
echo "Build complete!"
echo "Binary location: $BINARY_PATH"
echo ""
echo "To install system-wide, run:"
echo "  sudo cp $BINARY_PATH /usr/local/bin/ek-cli"
echo ""
echo "First run will prompt for Calendar and Reminders access."
echo ""
echo "To use ek-cli from an MCP client such as Claude Desktop, install it first, then run:"
echo "  ek-cli mcp install"
