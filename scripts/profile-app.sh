#!/usr/bin/env bash
set -euo pipefail

# Profiles a copy of dist/Macarok.app that cannot touch the real library or preferences:
# its own bundle identifier (so its own UserDefaults domain and privacy grants), its own data
# directory, and no update checks. Build first with `scripts/build-app.sh release`.
#
#   scripts/profile-app.sh prepare           # only (re)create the copy
#   scripts/profile-app.sh launch            # start the copy; add a music folder in it once
#   scripts/profile-app.sh record [seconds]  # attach Time Profiler + os_signpost to the running copy
#
# Signposts to look at (subsystem labs.armateur.Macarok): Visualizer › Frame, Canvas, MilkDrop Frame,
# Frame Rate; Playback Health › Audio Buffers Lost; Playback HTTP.

project_root="$(cd "$(dirname "$0")/.." && pwd)"
profile_root="${MACAROK_PROFILE_ROOT:-$HOME/Library/Caches/Macarok-Profiling}"
app="$profile_root/Macarok Profiling.app"
data="$profile_root/Data"
bundle_id="com.armateurlabs.Macarok.profiling"

prepare() {
    local source_app="$project_root/dist/Macarok.app"
    [[ -d "$source_app" ]] || { echo "Missing $source_app: run scripts/build-app.sh release first." >&2; exit 1; }
    mkdir -p "$profile_root" "$data"
    rm -rf "${app:?}"
    cp -R "$source_app" "$app"
    local plist="$app/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $bundle_id" "$plist"
    /usr/libexec/PlistBuddy -c "Set :CFBundleName Macarok Profiling" "$plist" 2>/dev/null \
        || /usr/libexec/PlistBuddy -c "Add :CFBundleName string Macarok Profiling" "$plist"
    /usr/libexec/PlistBuddy -c "Set :SUEnableAutomaticChecks false" "$plist"
    /usr/libexec/PlistBuddy -c "Delete :SUFeedURL" "$plist" 2>/dev/null || true
    # Only the outer signature changes; nested frameworks keep theirs.
    codesign --force --sign - "$app"
}

case "${1:-launch}" in
    prepare)
        prepare
        echo "Prepared $app"
        ;;
    launch)
        prepare
        open -n "$app" --env "MACAROK_DATA_DIRECTORY=$data"
        echo "Started $app with data in $data"
        ;;
    record)
        seconds="${2:-30}"
        output="$profile_root/macarok-$(date +%Y%m%d-%H%M%S).trace"
        # By pid: the user's own Macarok may be running under the same process name.
        pid="$(pgrep -f "$app/Contents/MacOS/Macarok" | head -1 || true)"
        [[ -n "$pid" ]] || { echo "The profiling copy is not running: $0 launch" >&2; exit 1; }
        xcrun xctrace record --template 'Time Profiler' --instrument os_signpost \
            --attach "$pid" --time-limit "${seconds}s" --output "$output"
        echo "Trace saved to $output"
        ;;
    *)
        echo "Usage: $0 [prepare|launch|record [seconds]]" >&2
        exit 2
        ;;
esac
