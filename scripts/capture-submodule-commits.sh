#!/bin/sh
# Prints the commit of every git submodule (the device drivers, LoopKit, ...) this build is made from,
# as branch.txt lines, for the "get branch name and commit ID" build phase to append:
#
#   SUBMODULES = CGMBLEKit:88712d41,DanaKit:0163377d,OmnipodKit:24825754,...
#   SUBMODULES_MODIFIED = OmnipodKit          (only when a submodule is not at the commit HEAD pins)
#
# The commit is the one checked out in the submodule, which is what gets compiled; the pinned commit
# (git ls-tree) is used only when `git submodule status` gives nothing. Prints nothing at all when git
# or the repository is unavailable (source archive) and always exits 0: it must never break a build.
# git's stderr is discarded because Xcode reads "error:" lines in script output as build errors.

command -v git >/dev/null 2>&1 || exit 0
git rev-parse --is-inside-work-tree >/dev/null 2>&1 || exit 0

# `git submodule status` lines: <flag><sha> <path> [(<describe>)]. Flag " " = at the pinned commit,
# "+" = checked out at another commit, "-" = not initialised (sha is then the pinned one), "U" = conflict.
status=$(git submodule status 2>/dev/null)

submodules=$(echo "$status" | awk '
    NF >= 2 {
        flag = substr($1, 1, 1); sha = $1
        if (flag == "+" || flag == "-" || flag == "U") sha = substr($1, 2)
        if (length(sha) < 8) next
        out = out sep $2 ":" substr(sha, 1, 8); sep = ","
    }
    END { if (out != "") print out }')

modified=$(echo "$status" | awk '
    NF >= 2 {
        flag = substr($1, 1, 1)
        if (flag == "+" || flag == "U") { out = out sep $2; sep = "," }
    }
    END { if (out != "") print out }')

if [ -z "$submodules" ]; then
    # Fallback: the commits HEAD pins ("160000 commit <sha><TAB><path>").
    submodules=$(git ls-tree -r HEAD 2>/dev/null | awk '
        $2 == "commit" && NF >= 4 && length($3) >= 8 {
            out = out sep $4 ":" substr($3, 1, 8); sep = ","
        }
        END { if (out != "") print out }')
fi

[ -n "$submodules" ] && echo "SUBMODULES = ${submodules}"
[ -n "$modified" ] && echo "SUBMODULES_MODIFIED = ${modified}"
exit 0
