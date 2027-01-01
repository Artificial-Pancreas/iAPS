#!/bin/sh
# Xcode Cloud runs this script after it clones the repository and before it builds.
# It does the preparation that fastlane does for a GitHub build. Instructions: ci_scripts/README.md.
#
# Environment variables of the Xcode Cloud workflow, all optional:
#   IAPS_BRANCH      build this branch instead of the one the build was started from
#   IAPS_REPOSITORY  take IAPS_BRANCH from this GitHub repository (owner/name) instead of your fork
#   APP_IDENTIFIER   a bundle identifier other than ru.artpancreas.<team ID>.FreeAPS
#   BUILD_GROUP      text shown as the build's group in the app
set -e

# The whole script is one function, so the shell has read all of it before a branch switch replaces the file.
main() {
    cd "$CI_PRIMARY_REPOSITORY_PATH"

    if [ -z "$CI_TEAM_ID" ]; then
        echo "error: Xcode Cloud gave no CI_TEAM_ID, so iAPS cannot be signed."
        exit 1
    fi

    branch="$CI_BRANCH"
    if [ -n "$IAPS_BRANCH" ]; then
        branch="$IAPS_BRANCH"
        if [ -z "$IAPS_BRANCH_SWITCHED" ]; then
            switch_branch
        fi
    fi

    # The app shows the branch it was built from, read from git. Name it in case only a commit is checked out.
    if [ -n "$branch" ]; then
        git checkout -B "$branch"
    fi
    echo "Xcode Cloud: building ${branch:-a commit without a branch} at $(git rev-parse --short HEAD)"

    # Config.xcconfig includes this file and git ignores it, so the team ID is never committed.
    printf 'DEVELOPER_TEAM = %s\n' "$CI_TEAM_ID" > ConfigOverride.xcconfig
    if [ -n "$APP_IDENTIFIER" ]; then
        printf 'BUNDLE_IDENTIFIER = %s\n' "$APP_IDENTIFIER" >> ConfigOverride.xcconfig
    fi
    if [ -n "$BUILD_GROUP" ]; then
        printf 'COPYRIGHT_NOTICE = %s\n' "$BUILD_GROUP" >> ConfigOverride.xcconfig
    fi

    # the modules iAPS builds from (LoopKit, OmnipodKit, G7SensorKit, ...), at the commits this branch names
    git submodule sync --recursive
    git submodule update --init --recursive --force
}

# Replaces the checked-out code with IAPS_BRANCH, so one workflow can build any branch, including one that has no
# ci_scripts folder of its own. If the branch can't be fetched the build stops: it must not build other code silently.
switch_branch() {
    case "$IAPS_BRANCH" in
        *[!A-Za-z0-9._/-]* | -* | *..*)
            echo "error: IAPS_BRANCH '$IAPS_BRANCH' is not a branch name."
            exit 1
            ;;
    esac
    source=origin
    from="your fork"
    if [ -n "$IAPS_REPOSITORY" ]; then
        case "$IAPS_REPOSITORY" in
            *[!A-Za-z0-9._/-]* | -* | */*/* | /* | */ | *..*)
                echo "error: IAPS_REPOSITORY '$IAPS_REPOSITORY' must be owner/name, for example Artificial-Pancreas/iAPS."
                exit 1
                ;;
            */*) ;;
            *)
                echo "error: IAPS_REPOSITORY '$IAPS_REPOSITORY' must be owner/name, for example Artificial-Pancreas/iAPS."
                exit 1
                ;;
        esac
        source="https://github.com/$IAPS_REPOSITORY.git"
        from="$IAPS_REPOSITORY"
    fi
    if ! git fetch --no-recurse-submodules --depth 1 "$source" "refs/heads/$IAPS_BRANCH"; then
        echo "error: IAPS_BRANCH is '$IAPS_BRANCH', but $from has no branch of that name, or it could not be downloaded."
        echo "error: Check the name, add the branch to your fork, or set IAPS_REPOSITORY. Nothing was built."
        exit 1
    fi
    git checkout --force -B "$IAPS_BRANCH" FETCH_HEAD
    echo "Xcode Cloud: switched to branch $IAPS_BRANCH from $from"
    # The branch may have its own version of this script; continue with that one.
    export IAPS_BRANCH_SWITCHED=1
    if [ -f ci_scripts/ci_post_clone.sh ]; then
        exec sh ci_scripts/ci_post_clone.sh
    fi
}

main
