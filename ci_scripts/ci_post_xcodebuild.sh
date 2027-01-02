#!/bin/sh
# Xcode Cloud runs this script after xcodebuild. After an archive it sends the build's symbol tables to
# open-iaps.app, as the GitHub build does, so that crash reports from this build show function names.
#
# What is sent, per binary: its UUID and name, the branch and commit, the version and build number, and the list of
# function names with their addresses (the output of nm). No user data, no source code.
# The site only keeps tables for commits of the iAPS repository's main and dev branches.
#
# This script never fails the build.
#
# Environment variable of the Xcode Cloud workflow, optional:
#   UPLOAD_SYMBOLS   set to false to send nothing

upload_symbols() {
    if [ "$UPLOAD_SYMBOLS" = "false" ]; then
        echo "Symbols: UPLOAD_SYMBOLS is false, nothing sent."
        return 0
    fi
    if [ "$CI_XCODEBUILD_ACTION" != "archive" ] || [ "${CI_XCODEBUILD_EXIT_CODE:-0}" != "0" ]; then
        return 0
    fi
    if [ -z "$CI_ARCHIVE_PATH" ] || [ ! -d "$CI_ARCHIVE_PATH/dSYMs" ]; then
        echo "Symbols: no dSYMs folder in the archive, nothing sent."
        return 0
    fi

    cd "$CI_PRIMARY_REPOSITORY_PATH" || return 0
    sha=$(git rev-parse --short=7 HEAD 2>/dev/null) || sha=""
    # ci_post_clone.sh named the branch, so this is also right when IAPS_BRANCH replaced the code.
    branch=$(git rev-parse --abbrev-ref HEAD 2>/dev/null) || branch=""
    if [ -z "$branch" ] || [ "$branch" = "HEAD" ]; then
        branch="$CI_BRANCH"
    fi
    if [ -z "$sha" ]; then
        echo "Symbols: the commit is unknown, nothing sent."
        return 0
    fi

    # The version as the app reports it, from the app's own dSYM.
    plist="$CI_ARCHIVE_PATH/dSYMs/FreeAPS.app.dSYM/Contents/Info.plist"
    version=""
    if [ -f "$plist" ] && [ -x /usr/libexec/PlistBuddy ]; then
        version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist" 2>/dev/null) || version=""
    fi
    if [ -z "$version" ]; then
        version=$(sed -n 's/^APP_VERSION *= *//p' Config.xcconfig 2>/dev/null | tr -d '[:space:]')
    fi
    # The build number is Xcode Cloud's: it gives the app that number when it exports it. The dSYM still
    # holds the number from the project file (1), so it is not read from there. Never a made-up number.
    build="$CI_BUILD_NUMBER"
    echo "Symbols: version ${version:-unknown} build ${build:-unknown}, $branch $sha"

    tmp=$(mktemp -d) || return 0
    find "$CI_ARCHIVE_PATH/dSYMs" -type f -path '*.dSYM/Contents/Resources/DWARF/*' > "$tmp/list"
    sent=0
    while IFS= read -r path; do
        bin=$(basename "$path")
        uuid=$(dwarfdump --uuid "$path" 2>/dev/null | awk '/arm64/ {print $2; exit}')
        if [ -z "$uuid" ]; then
            continue
        fi
        if ! nm -n --defined-only -arch arm64 "$path" 2>/dev/null | xcrun swift-demangle | gzip -6 > "$tmp/table.gz"; then
            echo "Symbols: $bin could not be read, skipped."
            continue
        fi
        code=$(curl -sS -o "$tmp/response" -w '%{http_code}' --max-time 120 -X POST \
            https://submit.open-iaps.app/api/v1/upload/symbols \
            -H "X-Binary-UUID: $uuid" -H "X-Binary-Name: $bin" \
            -H "X-Branch: $branch $sha" -H "X-App-Version: $version" -H "X-Build-Number: $build" \
            -H 'Content-Encoding: gzip' --data-binary @"$tmp/table.gz") || code="failed"
        echo "Symbols: $bin $uuid -> $code"
        # The server's reason for a rejection, so that it can be read in this log.
        case "$code" in
            2*) sent=$((sent + 1)) ;;
            *) cat "$tmp/response" 2>/dev/null; echo ;;
        esac
    done < "$tmp/list"
    rm -rf "$tmp"
    echo "Symbols: sent $sent table(s) for $branch $sha"
}

upload_symbols || true
exit 0
