#!/bin/sh
set -eu

source_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
applications="$HOME/Applications"
destination="$applications/Codexless Menu.app"
status_directory="$HOME/.config/codexless/menu"
mkdir -p "$applications"
stage=$(mktemp -d "$applications/.codexless-menu.XXXXXX")
bundle="$stage/Codexless Menu.app"
previous="$stage/previous.app"
placed=false
opened=false

cleanup() {
  if [ "$opened" = false ] && [ -d "$previous" ]; then
    if { [ "$placed" = true ] && ! mv "$destination" "$stage/failed.app"; } ||
      [ -e "$destination" ] || ! mv "$previous" "$destination"; then
      printf '%s\n' "Previous Codexless Menu app saved at $previous." >&2
      return
    fi
    open "$destination" || printf '%s\n' "Previous Codexless Menu app restored at $destination." >&2
  fi
  rm -rf "$stage"
}

trap cleanup EXIT
mkdir -p "$bundle/Contents/MacOS"
cp "$source_dir/Info.plist" "$bundle/Contents/Info.plist"
xcrun swiftc -O -swift-version 6 -target "$(uname -m)-apple-macos13.0" \
  "$source_dir/main.swift" "$source_dir/StatusClient.swift" "$source_dir/CodexlessServices.swift" \
  -o "$bundle/Contents/MacOS/CodexlessMenu"
codesign --force --sign - "$bundle"

if [ -L "$status_directory" ]; then
  printf '%s\n' "The Codexless menu status directory must not be a symbolic link." >&2
  exit 1
fi
mkdir -p -m 700 "$status_directory"
chmod 700 "$status_directory"

if [ -e "$destination" ] || [ -L "$destination" ]; then
  if [ -L "$destination" ] || [ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$destination/Contents/Info.plist")" != "io.github.liyana31811.codexless.menu" ]; then
    printf '%s\n' "An unrelated app already exists at $destination." >&2
    exit 1
  fi
  if menu_pids=$(pgrep -x CodexlessMenu); then
    for menu_pid in $menu_pids; do
      if [ "$(ps -ww -p "$menu_pid" -o comm=)" = "$destination/Contents/MacOS/CodexlessMenu" ]; then
        kill -TERM "$menu_pid"
        for attempt in 1 2 3 4 5 6 7 8 9 10; do
          if ! kill -0 "$menu_pid" 2>/dev/null; then break; fi
          sleep 0.1
        done
        if kill -0 "$menu_pid" 2>/dev/null; then
          printf '%s\n' "Codexless Menu did not quit. The installed app is still at $destination." >&2
          exit 1
        fi
      fi
    done
  fi
  mv "$destination" "$previous"
fi
mv "$bundle" "$destination"
placed=true
open "$destination"
opened=true
