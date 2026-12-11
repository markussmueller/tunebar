#!/bin/bash
set -euo pipefail
project_dir="$(cd "$(dirname "$0")" && pwd)"
# Optional local settings, never committed: build.env next to this script.
#   TUNEBAR_APP_NAME   the installed app's name (default: TuneBar)
#   TUNEBAR_BUNDLE_ID  its bundle identifier (default: the one in Resources/Info.plist)
# macOS ties the Music permission to the identifier, so keep the one you started with.
[[ -f "$project_dir/build.env" ]] && source "$project_dir/build.env"
app_name="${TUNEBAR_APP_NAME:-TuneBar}"
output_dir="$project_dir/dist"; mkdir -p "$output_dir"
developer_dir="$(/usr/bin/xcode-select -p)"
compiler="$developer_dir/Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc"
sdk="$developer_dir/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk"
if [[ ! -x "$compiler" ]]; then
  compiler="$developer_dir/usr/bin/swiftc"
  sdk="$developer_dir/SDKs/MacOSX.sdk"
fi
cache_dir="${TMPDIR:-/tmp}/tunebar-swift-cache"
# Build away from File Provider folders, which can reattach FinderInfo during
# signing. The distributable ZIP preserves the clean signed bundle.
build_dir="$(mktemp -d /private/tmp/tunebar-build.XXXXXX)"
trap 'rm -rf "$build_dir"' EXIT
app="$build_dir/$app_name.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$cache_dir"
"$compiler" -swift-version 6 -default-isolation MainActor \
  -enable-upcoming-feature NonisolatedNonsendingByDefault \
  -sdk "$sdk" -target "$(uname -m)-apple-macosx26.0" -O \
  -module-cache-path "$cache_dir" -parse-as-library \
  "$project_dir/Sources/Models.swift" "$project_dir/Sources/MusicBridge.swift" \
  "$project_dir/Sources/MusicCatalog.swift" "$project_dir/Sources/AppleMusicCatalog.swift" \
  "$project_dir/Sources/AppleMusicCheck.swift" \
  "$project_dir/Sources/TuneBarModel.swift" "$project_dir/Sources/Artwork.swift" \
  "$project_dir/Sources/TuneBarMenu.swift" "$project_dir/Sources/OptionsPage.swift" \
  "$project_dir/Sources/CompletionToast.swift" "$project_dir/Sources/TuneBarApp.swift" \
  -o "$app/Contents/MacOS/TuneBar"
cp "$project_dir/Resources/Info.plist" "$app/Contents/Info.plist"
cp "$project_dir/Resources/MusicBridge.js" "$app/Contents/Resources/MusicBridge.js"
if [[ -n "${TUNEBAR_BUNDLE_ID:-}" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $TUNEBAR_BUNDLE_ID" "$app/Contents/Info.plist"
fi
bundle_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")"
entitlements="$project_dir/Resources/TuneBar.entitlements"
# Optional: TUNEBAR_PROVISIONING_PROFILE=<file> embeds a provisioning profile and
# signs with its application identifier and team. Without it the build needs no
# profile. macOS refuses to start an app whose profile does not fit, so a profile
# for another app, another Mac or a past date stops the build here.
profile="${TUNEBAR_PROVISIONING_PROFILE:-}"
if [[ -n "$profile" ]]; then
  profile_plist="$build_dir/profile.plist"
  /usr/bin/security cms -D -i "$profile" -o "$profile_plist"
  profile_value() { /usr/libexec/PlistBuddy -c "Print :$1" "$profile_plist" 2>/dev/null || true; }
  refuse() { printf 'Provisioning profile: %s\n' "$1" >&2; exit 1; }
  team="$(profile_value Entitlements:com.apple.developer.team-identifier)"
  app_id="$(profile_value Entitlements:com.apple.application-identifier)"
  [[ -n "$team" && "$app_id" == "$team.$bundle_id" ]] || refuse "it is for “${app_id}”, not for $bundle_id."
  expires="$(/usr/bin/plutil -extract ExpirationDate raw "$profile_plist")"
  [[ "$expires" > "$(/bin/date -u +%Y-%m-%dT%H:%M:%SZ)" ]] || refuse "it expired on $expires."
  if [[ "$(profile_value ProvisionsAllDevices)" != "true" && -n "$(profile_value ProvisionedDevices)" ]]; then
    this_mac="$(/usr/sbin/system_profiler SPHardwareDataType | /usr/bin/awk -F': ' '/Provisioning UDID/ { print $2 }')"
    [[ -n "$this_mac" && "$(profile_value ProvisionedDevices)" == *"$this_mac"* ]] || refuse "it does not include this Mac."
  fi
  cp "$profile" "$app/Contents/embedded.provisionprofile"
  entitlements="$build_dir/TuneBar.entitlements"
  cp "$project_dir/Resources/TuneBar.entitlements" "$entitlements"
  /usr/libexec/PlistBuddy -c "Add :com.apple.application-identifier string $app_id" \
    -c "Add :com.apple.developer.team-identifier string $team" "$entitlements"
fi
# Finder/File Provider can attach metadata to fresh bundles in Documents.
# Strip metadata from this generated product before signing it.
/usr/bin/xattr -cr "$app"
# A certificate identity keeps the designated requirement stable across builds,
# so macOS keeps TuneBar's Music permission. Ad hoc signing (cdhash) loses it on
# every rebuild; it remains the fallback when no identity is available.
sign_identity="${TUNEBAR_SIGN_IDENTITY:-$(/usr/bin/security find-identity -v -p codesigning \
  | /usr/bin/awk '/"Apple Development: / { print $2; exit }')}"
if [[ -n "$profile" ]]; then
  # The certificate that signs has to be one of the profile's.
  listed=""
  for ((i = 0; ; i++)); do
    certificate="$(/usr/bin/plutil -extract "DeveloperCertificates.$i" raw "$profile_plist" 2>/dev/null)" || break
    listed+=" $(printf '%s' "$certificate" | /usr/bin/base64 -D | /usr/bin/shasum | /usr/bin/awk '{ print toupper($1) }')"
  done
  [[ -n "$sign_identity" && "$listed " == *" $sign_identity "* ]] || refuse "it does not include the signing certificate."
fi
/usr/bin/codesign --force --sign "${sign_identity:--}" --options runtime \
  --entitlements "$entitlements" "$app"
/usr/bin/codesign --verify --strict "$app"
/usr/bin/plutil -lint "$app/Contents/Info.plist"
/usr/bin/ditto -c -k --keepParent --norsrc "$app" "$output_dir/TuneBar.zip"
printf 'Built %s\n' "$output_dir/TuneBar.zip"
if [[ "${1:-}" == "--install" ]]; then
  destination="$HOME/Applications/$app_name.app"
  if [[ -e "$destination" ]]; then
    existing_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$destination/Contents/Info.plist")"
    [[ "$existing_id" == "$bundle_id" ]] || { printf 'Refusing to replace another app.\n' >&2; exit 1; }
  fi
  mkdir -p "$HOME/Applications"
  # ditto merges: a profile from an earlier build must not stay behind.
  rm -f "$destination/Contents/embedded.provisionprofile"
  /usr/bin/ditto --norsrc "$app" "$destination"
  /usr/bin/codesign --verify --strict "$destination"
  printf 'Installed %s\n' "$destination"
fi
