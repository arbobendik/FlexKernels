#!/bin/bash
# One consumer commit per FlexKernels commit since its VERSION that changes its kernels
# Usage: ci/deploy.sh <consumer-dir> <cuda|cuda-restir|wgsl|glsl>:<vendored-path>...
set -euo pipefail
consumer=$1
shift
tree=$(mktemp -d)
git worktree add -q --detach "$tree"
mkdir -p .deps
ln -s "$PWD/.deps" "$tree/.deps"
git -C "$consumer" config user.name "$(git log -1 --format=%cn)"
git -C "$consumer" config user.email "$(git log -1 --format=%ce)"
# Only commits to the sources and the Makefile can change the kernels
commits=$(git rev-list --reverse "$(cat "$consumer/${1#*:}/VERSION")..HEAD" -- src Makefile)
for sha in $commits; do
    git -C "$tree" checkout -q "$sha"
    # A commit that does not build alone is skipped: its changes come with the next commit that builds. The last
    # must build (the build job built it), or the deploy fails
    if ! make -C "$tree" -s clean all; then
        [ "$sha" != "${commits##*[[:space:]]}" ] || exit 1
        echo "::warning::$sha does not build alone; skipped, its changes deploy with the next commit that builds"
        continue
    fi
    versions=()
    for target in "$@"; do
        # Targets a commit does not generate keep what is vendored
        [ -d "$tree/build/${target%%:*}" ] || continue
        vendored=${target#*:}
        git -C "$consumer" rm -rq --ignore-unmatch "$vendored"
        mkdir -p "$consumer/$vendored"
        cp "$tree/build/${target%%:*}"/* "$consumer/$vendored"
        echo "$sha" > "$consumer/$vendored/VERSION"
        git -C "$consumer" add "$vendored"
        versions+=(":!$vendored/VERSION")
    done
    if git -C "$consumer" diff --cached --quiet -- . "${versions[@]}"; then
        git -C "$consumer" reset -q --hard
        continue
    fi
    # A commit the consumer cannot build alone is skipped as above; the last must still build
    if ! case ${1%%:*} in
        cuda*) make -C "$consumer" ;;
        wgsl*) (cd "$consumer" && bash ./build-script) ;;
    esac; then
        [ "$sha" != "${commits##*[[:space:]]}" ] || exit 1
        echo "::warning::$sha does not build the consumer alone; skipped, its changes deploy with the next commit that builds"
        git -C "$consumer" reset -q --hard
        continue
    fi
    GIT_COMMITTER_DATE=$(git log -1 --format=%cI "$sha") git -C "$consumer" commit -q -m "$(git log -1 --format=%B "$sha")" \
        --author="$(git log -1 --format='%an <%ae>' "$sha")" --date="$(git log -1 --format=%aI "$sha")"
done
git worktree remove --force "$tree"
# The vendor commits go to a branch of the consumer and a pull request for review, never to its main
git -C "$consumer" diff --quiet origin/main HEAD -- . && exit 0  # Nothing vendored
branch=deploy/$(git rev-parse --short=9 HEAD)
git -C "$consumer" push -f origin "HEAD:refs/heads/$branch"
# A token of the consumer's (GH_TOKEN) opens the pull request; without it the branch waits for one
[ -z "${GH_TOKEN:-}" ] || (cd "$consumer" && gh pr create --base main --head "$branch" \
    --title "chore(flexkernels): vendor FlexKernels ${branch#deploy/}" \
    --body "Vendored by FlexKernels CI; review before merge." \
    || echo "a pull request for $branch exists")
