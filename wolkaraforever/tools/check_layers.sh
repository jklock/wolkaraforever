#!/bin/bash
# The gate for the layer split: the platform stays upstream's, our patches apply,
# and the WolkaraForever project does not reach into another module's internals.
#
# Run from anywhere; it works on the repository root.
set -u
cd "$(dirname "$0")/../.." || exit 2
root=$PWD

fail=0
report() { printf '%s %s\n' "$1" "$2"; }
ok()     { report "PASS" "$1"; }
bad()    { report "FAIL" "$1"; fail=1; }
notice() { report "TODO" "$1"; }

# 1. platform/ is exactly the pinned upstream tree.
pinned=$(wolkaraforever/tools/tolkara_pin.sh) || pinned=""
if [ -z "$pinned" ]; then
    bad "committed platform provenance is invalid (see Tolkara pin diagnostic above)"
else
    ok "platform/ is byte-identical to committed Tolkara pin (${pinned:0:7}, $(git rev-parse "$pinned^{tree}"))"
fi

# 2. Nothing in platform/ mentions WolkaraForever: the platform stays brand-free.
brand=$(git grep -l -I -e WolkaraForever -e wolkaraforever -- platform 2>/dev/null | head -5)
if [ -z "$brand" ]; then
    ok "no WolkaraForever strings under platform/"
else
    bad "WolkaraForever strings under platform/ (must live in the layer):"
    printf '     %s\n' $brand
fi

# 3. Every patch applies to a fresh copy of the platform.
patches=$(ls wolkaraforever/patches/*.patch 2>/dev/null)
if [ -z "$patches" ]; then
    notice "no patches yet (wolkaraforever/patches/): the layer split has not started"
else
    scratch=$(mktemp -d) || exit 2
    trap 'rm -rf "$scratch"' EXIT
    git archive HEAD:platform | tar -x -C "$scratch" || bad "cannot export platform/ for the patch check"
    applied=0
    for patch in $patches; do
        # The scratch tree is outside the repository, so paths resolve against it.
        if git -C "$scratch" apply --check "$root/$patch" 2>/dev/null; then
            if git -C "$scratch" apply "$root/$patch" 2>/dev/null &&
               git -C "$scratch" apply --check --reverse "$root/$patch" 2>/dev/null; then
                applied=$((applied + 1))
            else
                bad "$(basename "$patch") applied but changed nothing: does apply silently skip it?"
            fi
        else
            bad "$(basename "$patch") does not apply to platform/ as pinned"
        fi
    done
    [ "$applied" -eq 0 ] || ok "$applied patch(es) apply cleanly"
fi

# 4. The layer reaches the build exactly once, and only through the overlay: every
#    layer file is mapped (or deliberately not), every mapped source exists and is
#    tracked, and nothing in the layer can be silently left out of the build.
map=wolkaraforever/overlay.map
if [ ! -f "$map" ]; then
    bad "no wolkaraforever/overlay.map: the layer would not reach the build at all"
else
    orphans=$(while read -r f; do
                  # A mention anywhere counts, including the map's "not overlaid yet"
                  # line: a file that reaches the build no other way must be named there.
                  grep -q "$f" "$map" || echo "$f"
              done < <(git ls-files 'wolkaraforever/*' | grep -v -e '^wolkaraforever/patches/' -e '^wolkaraforever/tools/' \
                                              -e '^wolkaraforever/overlay.map') | head -5)
    if [ -n "$orphans" ]; then
        bad "layer files that the overlay does not carry (regenerate wolkaraforever/tools/overlay_map.sh):"
        printf '     %s\n' $orphans
    else
        ok "every layer file is carried by the overlay"
    fi
    gone=$(awk '!/^#/ && NF==3 {print $1}' "$map" | while read -r src; do
               [ -e "$src" ] || echo "$src"
           done | head -5)
    if [ -n "$gone" ]; then
        bad "the overlay names layer files that are not there:"
        printf '     %s\n' $gone
    else
        ok "every overlayed file exists in the layer"
    fi
    # The map is generated, so it must equal what the generator produces now. Without
    # this, a map edited by hand passes the orphan check while a whole module's entries
    # quietly stop existing - which is exactly what happened to Controller, Voice and
    # Input before this check was added.
    generated=$(mktemp)
    if wolkaraforever/tools/overlay_map.sh "$generated" > /dev/null 2>&1 && [ -s "$generated" ] &&
       diff -q "$map" "$generated" > /dev/null 2>&1; then
        ok "wolkaraforever/overlay.map is what wolkaraforever/tools/overlay_map.sh generates"
    else
        bad "wolkaraforever/overlay.map is stale: regenerate it with wolkaraforever/tools/overlay_map.sh"
        diff "$map" "$generated" 2>/dev/null | head -12 | sed 's/^/     /'
    fi
    rm -f "$generated"
    # prepare.sh has the final say: it refuses a 'replace' without a platform file and
    # an 'add' that collides with a path upstream now has. Running it here proves the
    # overlay still matches the pin without touching the map. Its output is kept, not
    # discarded: on 2026-10-16 this check failed once and passed on the next run with
    # nothing to show for it, and a gate that cannot say why it refused is no gate.
    prepared=$(mktemp)
    if bash wolkaraforever/tools/prepare.sh > "$prepared" 2>&1; then
        ok "prepare.sh accepts the overlay against the pinned platform"
    else
        bad "prepare.sh refused the overlay: it no longer matches the pinned platform"
        tail -12 "$prepared" | sed 's/^/     /'
    fi
    rm -f "$prepared"
fi

# 5. Every replacement must really be ours. A file we never changed must not take a
#    platform path: overlaying it would silently drop whatever upstream has done to
#    theirs since the split. This is the mistake this check exists to prevent.
base=$pinned
if [ -z "$base" ]; then
    bad "no valid committed pin: the replacement check cannot run"
else
    unchanged=""
    while read -r src dst intent; do
        [ "$intent" = replace ] || continue
        if git cat-file -e "$base:$dst" 2>/dev/null && cmp -s "$src" <(git show "$base:$dst"); then
            unchanged="$unchanged $dst"
        fi
    done < <(awk '!/^#/ && NF==3' "$map")
    if [ -n "$unchanged" ]; then
        bad "these replacements are identical to the pre-split base, so we never changed them - take upstream's instead:"
        printf '     %s\n' $unchanged
    else
        ok "every replacement is a change of ours"
    fi
fi

# 6. The layer's modules stay independent: WoW must not reach into Touch, or the other
#    way round. Shared needs go through Bridge.
reach=$(grep -REl '#(import|include) +[<"](Touch|Fonts|TouchGamepad|TouchHaptics)' wolkaraforever/WoW 2>/dev/null | head -3)
[ -z "$reach" ] || bad "wolkaraforever/WoW reaches into wolkaraforever/Touch: use wolkaraforever/Bridge"
[ -n "$reach" ] || ok "no cross-module reach-in from WoW into Touch"
reach=$(grep -REl '#(import|include) +[<"](CASC|Client|Updater|Addon|Manifest|Installation|UpdateLock|WoW)' wolkaraforever/Touch 2>/dev/null | head -3)
[ -z "$reach" ] || bad "wolkaraforever/Touch reaches into wolkaraforever/WoW: use wolkaraforever/Bridge"
[ -n "$reach" ] || ok "no cross-module reach-in from Touch into WoW"

# 7. The root does not duplicate the platform any more. Documents, profiles and the
#    layer itself are ours; anything else outside platform/ must have nothing to do
#    with the platform's paths.
dupes=$(git ls-files | grep -v -e '^platform/' -e '^wolkaraforever/' -e '^docs/' -e '^profiles/' -e '^\.github/' \
                          | grep '/' | while read -r f; do
            [ -e "platform/$f" ] && echo "$f"
        done | head -5)
if [ -n "$dupes" ]; then
    bad "the root still carries platform paths:"
    printf '     %s\n' $dupes
else
    ok "the root carries no platform path"
fi

# A new layer file that has not been added to git never reaches the prepared tree: the overlay map is
# generated from git's tracked files, so the file is not in the map, and the build then fails with a
# missing header rather than with the real problem. This happened while the audio session coordinator
# was added, and the check above could not catch it because the map and the check ignored the same
# file. The review outcome's Phase 4 asks for the tooling to fail on its own mistakes.
untracked=$(git ls-files --others --exclude-standard wolkaraforever | head -5)
if [ -z "$untracked" ]; then
    ok "every layer file is tracked, so the overlay map sees all of them"
else
    bad "untracked files under wolkaraforever/ will not reach the build (git add them first):"
    printf '     %s\n' $untracked
fi

# One owner of the audio session. The review outcome's Phase 1: everything else asks the coordinator.
# A second caller of these is how the session ended up somewhere nobody asked for - dictation taking
# it for recording while the CoreAudio adapter forced playback underneath.
# `setMode:` is deliberately not in this first scan: the layer has its own -setMode: for the voice
# mode, which has nothing to do with the audio session, and a gate that cries wolf gets turned off.
# It is checked below, where the only code scanned is the platform's, and a setMode there is one.
#
# Shell/SelfTest.m is the single exemption, and it is named rather than pattern-matched. Its
# --selftest=mic takes the session by hand on purpose: the coordinator has been in the path of every
# measurement made during this fault, and a test that asks the coordinator for the session cannot tell
# whether the coordinator is the reason the microphone arrives silent. The test is unreachable from the
# UI and runs only when the app is launched with --selftest=mic, so it cannot become a second owner in
# the app's own operation.
mutators=$(git grep -l -e 'setCategory:' -e 'setActive:' -e 'setPreferredInput:' -- wolkaraforever 2>/dev/null | grep -E '\.(m|h)$' | grep -v "AudioSessionCoordinator" | grep -v "/tests/" | grep -v "Shell/SelfTest.m" | head -5)
if [ -z "$mutators" ]; then
    ok "the audio session has one owner"
else
    bad "only Voice/AudioSessionCoordinator may mutate the audio session:"
    printf '     %s\n' $mutators
fi

# The scan above only sees wolkaraforever/*.m and *.h, and the session's second owner was in the CoreAudio
# patch: a unified diff, so a grep for source files walked straight past it and "the audio session has
# one owner" passed while the adapter still forced the category. The patch's added lines and the file
# prepare.sh generates from them are both checked now - the review outcome's Phase 1 asks for the gate
# to look at what is built, not only at the layer's sources.
patchMutators=$(grep -hE "^\+.*(setCategory:|setActive:|setMode:|setPreferredInput:)" wolkaraforever/patches/*.patch 2>/dev/null | head -3)
# Every prepared platform file that has ever taken the session, not only the first one found. The
# second owner was AudioToolbox, and a gate that watches one file passes for as long as the leak is in
# the other - which is exactly how it was missed.
preparedMutators=$(for prepared in build/platform/translation/CoreAudio/Hardware.m \
                                build/platform/translation/AudioToolbox/Output.m; do
    [ -f "$prepared" ] || continue
    grep -hE "setCategory:|setActive:|setMode:|setPreferredInput:" "$prepared" 2>/dev/null | head -3
done)
if [ -z "$patchMutators" ] && [ -z "$preparedMutators" ]; then
    ok "no patch and no prepared platform file mutates the audio session"
else
    bad "the audio session has more than one owner (patch or prepared tree):"
    printf '     %s\n' $patchMutators $preparedMutators
fi

# 8. This project supports WoW Forever and nothing else. No other game may be named in
#    anything the repository owns: the layer, the root documents, the profiles, the tools
#    and the tests. The list is deliberately word-matched, so "switcher" is not a Witcher
#    and "HOTAS" is not HotA. platform/ is upstream's pinned mirror, checked byte for byte
#    by check 1, and is the only place another game can still appear until that mirror is
#    forked; everything we write, ship or read is covered here.
otherGames='cyberpunk|hota|h3hota|heroes|homm|megabonk|witcher|diablo|starcraft|overwatch|hearthstone|skyrim|fallout|minecraft|elden|baldur|quake|doom'
# This script is the one exemption: it has to spell the names to forbid them.
# The generated platform catalog necessarily lists immutable upstream paths, including profiles
# this product never reads or ships. It is an inventory of the exempt vendor mirror, not product
# content, so it follows the platform exemption rather than creating a false gate failure.
named=$(git ls-files | grep -v -e '^platform/' -e '^docs/agent/catalog/platform.md$' -e '^wolkaraforever/tools/check_layers.sh$' | while IFS= read -r file; do
            [ -f "$file" ] && grep -I -i -q -w -E "$otherGames" "$file" 2>/dev/null && echo "$file"
        done | head -5)
if [ -z "$named" ]; then
    ok "no game other than WoW Forever is named outside platform/ (upstream's mirror)"
else
    bad "this repository is WoW Forever only; these files name another game:"
    printf '     %s\n' $named
fi

# 9. The app's own language. Both tables must carry the same keys with the same conversions, and
#    every key the source asks for must exist in both. This is the check no compiler makes: a
#    label whose German string was never written still builds, still runs, and shows English.
#    The script is also runnable on its own by anyone changing a string; see
#    docs/agent/LOCALIZATION_AND_ACCESSIBILITY.md.
if [ -f wolkaraforever/tools/check_localization.py ]; then
    strings=$(mktemp)
    if python3 wolkaraforever/tools/check_localization.py > "$strings" 2>&1; then
        ok "$(grep '^check_localization:' "$strings" | tail -1)"
    else
        bad "the app's string tables are not in agreement:"
        grep '^FAIL' "$strings" | head -5 | sed 's/^/     /'
    fi
    rm -f "$strings"
else
    bad "no wolkaraforever/tools/check_localization.py: nothing checks the app's string tables"
fi

# 10. The developer-service enrollment is one-time device state in the app's device-only
#     Keychain, and nothing in the layer or the app may forget, clear or replace it. A
#     `--forget-authorization-enrollment` path was added and run on 2026-12-21 and wiped a
#     live iPad's enrollment; this gate is what makes adding it again fail before it can
#     be built, run or installed. The vendor StorageProbe fixture and its synthtic
#     identifier are the only places that call PairingKeychain.forget, and they live
#     outside the app targets this scan covers.
# This script is the one exemption: it has to spell the argument to forbid it.
forgetArgs=$(git grep -l 'forget-authorization-enrollment' -- wolkaraforever 2>/dev/null \
    | grep -v '\.md$' | grep -v '^wolkaraforever/tools/check_layers.sh$' | head -5)
forgetCalls=$(grep -RIn --include='*.swift' --include='*.m' --include='*.h' -e '\.forget(deviceIdentifier' \
    -e 'removeObject(forKey: markerKey' -e 'removeObject(forKey: *@"\?TKEnrolledDeviceIdentifier' \
    -e 'removeObjectForKey:@"TKEnrolledDeviceIdentifier"' \
    build/platform/authorization build/platform/launcher 2>/dev/null | head -5)
if [ -z "$forgetArgs" ] && [ -z "$forgetCalls" ]; then
    ok "nothing in the layer or the app can forget the developer-service enrollment"
else
    bad "the developer-service enrollment is one-time device state and must never be forgotten or cleared:"
    printf '     %s\n' $forgetArgs $forgetCalls
fi

# 11. Releases are source tags and release notes only: no workflow may attach an IPA (or any
#     other build artifact) to a release. Users who want the External JIT .ipa package their
#     own from source. A manual "Experimental IPA" workflow that uploaded
#     wolkaraforever-unsigned.ipa to a release existed until 2026-12-22 and was removed.
releaseIpa=$(git grep -l -E 'gh release (create|upload|edit|upload-asset)|softprops/action-gh-release|upload-release-asset|releases/download' -- .github/workflows 2>/dev/null | head -5)
if [ -z "$releaseIpa" ]; then
    ok "no workflow attaches an IPA to a release"
else
    bad "releases are source only; no workflow may attach an IPA (or any other artifact) to a release:"
    printf '     %s\n' $releaseIpa
fi

if [ "$fail" -eq 0 ]; then
    echo "check_layers: OK"
else
    echo "check_layers: FAILED"
fi
exit "$fail"
