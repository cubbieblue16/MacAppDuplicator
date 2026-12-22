# Checks shared by make-appcast.sh and publish-release.sh. Source this file; it only defines functions.
# Callers run under `set -euo pipefail`, set REPO and define refuse <message>.

# Prints the SUPublicEDKey in App/project.yml at a tag, or nothing when that tag has none.
# Fails when git fails or the line is there but its value cannot be read.
project_key_at() {
    local tag="$1" listed text lines value
    listed="$(git -C "$REPO" ls-tree --name-only "$tag" -- App/project.yml)" || return 1
    [ -n "$listed" ] || return 0
    text="$(git -C "$REPO" show "$tag:App/project.yml")" || return 1
    lines="$(printf '%s\n' "$text" | grep -E '^[[:space:]]*SUPublicEDKey:')" || return 0
    value="$(printf '%s\n' "$lines" | sed -E -e 's/^[[:space:]]*SUPublicEDKey:[[:space:]]*//' \
        -e 's/[[:space:]]+#.*$//' -e 's/[[:space:]]*$//' -e 's/^"(.*)"$/\1/' -e "s/^'(.*)'\$/\\1/")"
    printf '%s\n' "$value" | grep -Eqx '[A-Za-z0-9+/]+=*' || return 1
    [ "$(printf '%s\n' "$value" | wc -l | tr -d ' ')" = "1" ] || return 1
    printf '%s\n' "$value"
}

# check_signing_key <app's key> <this release's tag> <published or previous feed, or ""> <rotate 0|1> <strict 0|1>
# A changed key leaves installed copies unable to check the update, so it is refused without --rotate-key.
# The app's key is compared with App/project.yml at (a) the newest other v* tag that has a key and
# (b) the newest release listed in the feed that has one. No tag with a key: this is the first Sparkle release.
# strict=1 also refuses when the feed lists a release whose tag is not in this repository.
check_signing_key() {
    local new_key="$1" own_tag="$2" feed="$3" rotate="$4" strict="$5"
    local tags tag key listed="" newest="" published=""
    tags="$(git -C "$REPO" tag --list 'v*' --sort=-v:refname)" || refuse "git tag --list failed"
    if [ -n "$feed" ]; then
        listed="$(grep -oE "url=\"$DOWNLOADS/[^/\"]+/" "$feed" | sed -E 's#.*/download/([^/]+)/$#\1#' | sort -u)" ||
            listed=""
    fi
    if [ "$strict" = "1" ] && [ -n "$listed" ]; then
        while IFS= read -r tag; do
            printf '%s\n' "$tags" | grep -qxF -- "$tag" ||
                refuse "the published feed lists release $tag, but there is no tag $tag here; run git fetch --tags"
        done <<< "$listed"
    fi
    while IFS= read -r tag; do
        [ -n "$tag" ] && [ "$tag" != "$own_tag" ] || continue
        key="$(project_key_at "$tag")" || refuse "could not read SUPublicEDKey from App/project.yml at $tag"
        [ -n "$key" ] || continue
        if [ -z "$newest" ]; then
            newest="$tag"
            compare_key "$new_key" "$key" "$tag" "$rotate"
        fi
        if [ -z "$published" ] && [ -n "$listed" ] && printf '%s\n' "$listed" | grep -qxF -- "$tag"; then
            published="$tag"
            [ "$published" = "$newest" ] || compare_key "$new_key" "$key" "$tag" "$rotate"
        fi
    done <<< "$tags"
    [ -n "$newest" ] || echo "signing key: no earlier v* tag has a key; this is the first release with one"
}

compare_key() {
    local new_key="$1" old_key="$2" tag="$3" rotate="$4"
    if [ "$new_key" = "$old_key" ]; then
        echo "signing key: the same as at $tag"
    elif [ "$rotate" = "1" ]; then
        echo "signing key: differs from the one at $tag; accepted because of --rotate-key"
    else
        refuse "the app's signing key (SUPublicEDKey) differs from the one in App/project.yml at $tag. Installed copies check updates against the key they already have, so they could stop updating. Restore that key, delete tag $tag if it was never published, or rerun with --rotate-key if you mean to change the key"
    fi
}

# releases_with_feed [<jq condition>]: the tag of every release that meets it (default: not a draft) and has an
# appcast.xml asset, newest first. Fails when gh fails.
releases_with_feed() {
    gh api repos/cubbieblue16/MacAppDuplicator/releases --paginate \
        --jq ".[] | select(${1:-.draft | not}) | select(any(.assets[]; .name == \"appcast.xml\")) | .tag_name"
}
