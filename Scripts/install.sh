#!/bin/bash
set -euo pipefail
umask 077

fail() { printf 'SimWatch: %s\n' "$*" >&2; exit 1; }
command -v gh >/dev/null || fail 'Install GitHub CLI (gh) and authenticate with gh auth login.'
root=$(git -C "$(dirname "$0")/.." rev-parse --show-toplevel)
sha=$(git -C "$root" rev-parse --verify HEAD)
destination=${1:-/Applications}
[[ "$destination" = /* && -d "$destination" && -w "$destination" ]] || fail 'The installation directory must be an existing writable absolute path. No sudo is used.'
target="$destination/SimWatch.app"
[[ ! -L "$target" && ( ! -e "$target" || -d "$target" ) ]] || fail 'Refusing to replace a symlink or a non-directory installation.'
work=$(mktemp -d "${TMPDIR:-/tmp}/simwatch-download.XXXXXX")
stage=''
locked=false
installed=false
success=false
cleanup() {
    result=$?
    trap - EXIT
    if [[ "$success" != true && -n "$stage" ]]; then
        if [[ "$installed" = true && -e "$target" ]]; then
            mv "$target" "$stage/failed.app" || { printf 'SimWatch: recovery files retained at %s\n' "$stage" >&2; exit 1; }
        fi
        if [[ -d "$stage/previous.app" ]]; then
            mv "$stage/previous.app" "$target" || { printf 'SimWatch: previous installation retained at %s/previous.app\n' "$stage" >&2; exit 1; }
        fi
    fi
    [[ -z "$stage" ]] || rm -rf "$stage"
    rm -rf "$work"
    [[ "$locked" != true ]] || rmdir "$destination/.simwatch-install.lock"
    exit "$result"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
api() { gh api --hostname github.com "$@"; }
repo='repos/YarikMix/simwatch'
repository=$(api "$repo" --jq '[.full_name, .id, .fork] | @tsv')
IFS=$'\t' read -r full_name repository_id fork <<< "$repository"
[[ "$full_name" = 'YarikMix/simwatch' && "$fork" = false && "$repository_id" =~ ^[0-9]+$ ]] || fail 'The GitHub repository is not the trusted upstream.'
workflow=$(api "$repo/actions/workflows/test.yml" --jq '[.id, .path, .state] | @tsv')
IFS=$'\t' read -r workflow_id workflow_path workflow_state <<< "$workflow"
[[ "$workflow_id" =~ ^[0-9]+$ && "$workflow_path" = '.github/workflows/test.yml' && "$workflow_state" = active ]] || fail 'The trusted macOS workflow is unavailable.'
run_id=$(api "$repo/actions/workflows/$workflow_id/runs?head_sha=$sha&event=push&status=success&per_page=100" --jq "[.workflow_runs[] | select(.head_sha == \"$sha\" and .event == \"push\" and .status == \"completed\" and .conclusion == \"success\" and .workflow_id == $workflow_id and .path == \".github/workflows/test.yml\" and .repository.id == $repository_id and .head_repository.id == $repository_id)][0].id // empty")
[[ "$run_id" =~ ^[0-9]+$ ]] || fail "No successful upstream push CI for checkout HEAD $sha. Wait for macOS CI; PR artifacts are not installable."
trusted=$(api "$repo/actions/runs/$run_id" --jq ".head_sha == \"$sha\" and .event == \"push\" and .conclusion == \"success\" and .status == \"completed\" and .workflow_id == $workflow_id and .path == \".github/workflows/test.yml\" and .repository.id == $repository_id and .head_repository.id == $repository_id")
[[ "$trusted" = true ]] || fail 'CI source verification failed.'
artifact_name="SimWatch-macOS-arm64-$sha"
artifact=$(api "$repo/actions/runs/$run_id/artifacts?per_page=100" --jq "[.artifacts[] | select(.name == \"$artifact_name\" and .expired == false and .workflow_run.id == $run_id and .workflow_run.repository_id == $repository_id and .workflow_run.head_repository_id == $repository_id and .workflow_run.head_sha == \"$sha\")] | if length == 1 then .[0] | [.id, .digest] | @tsv else empty end")
IFS=$'\t' read -r artifact_id digest <<< "$artifact"
[[ "$artifact_id" =~ ^[0-9]+$ && "$digest" =~ ^sha256:[0-9a-f]{64}$ ]] || fail 'A unique, unexpired arm64 artifact with a SHA-256 digest is required.'
api "$repo/actions/artifacts/$artifact_id/zip" > "$work/artifact.zip"
actual=$(/usr/bin/shasum -a 256 "$work/artifact.zip")
[[ "${actual%% *}" = "${digest#sha256:}" ]] || fail 'Artifact SHA-256 mismatch; the previous installation was not changed.'
[[ "$(/usr/bin/unzip -Z1 "$work/artifact.zip")" = 'SimWatch-macOS-arm64.zip' ]] || fail 'Unexpected artifact archive contents.'
/usr/bin/ditto -x -k "$work/artifact.zip" "$work/package"
/usr/bin/unzip -Z1 "$work/package/SimWatch-macOS-arm64.zip" > "$work/entries"
while IFS= read -r entry; do
    [[ "$entry" = SimWatch.app/* && "$entry" != *'/../'* && "$entry" != *'/./'* ]] || fail 'Unsafe application archive path.'
done < "$work/entries"
/usr/bin/ditto -x -k "$work/package/SimWatch-macOS-arm64.zip" "$work/unpacked"
app="$work/unpacked/SimWatch.app"
plist="$app/Contents/Info.plist"
[[ "$(/usr/bin/plutil -extract CFBundleIdentifier raw -o - "$plist")" = io.github.yarikmix.simwatch ]] || fail 'Unexpected application bundle ID.'
[[ "$(/usr/bin/plutil -extract CFBundleExecutable raw -o - "$plist")" = SimWatch ]] || fail 'Unexpected application executable.'
[[ "$(/usr/bin/plutil -extract CFBundlePackageType raw -o - "$plist")" = APPL ]] || fail 'The artifact is not an application bundle.'
[[ "$(/usr/bin/plutil -extract SimWatchCommit raw -o - "$plist")" = "$sha" ]] || fail 'Application commit does not match checkout HEAD.'
[[ -x "$app/Contents/MacOS/SimWatch" && ! -L "$app/Contents/MacOS/SimWatch" ]] || fail 'The application executable is missing or its permissions were lost.'
/usr/bin/lipo -verify_arch arm64 "$app/Contents/MacOS/SimWatch"
resources="$app/Contents/Resources/SimWatch_SimWatch.bundle"
for language in en ru; do
    [[ -f "$resources/$language.lproj/Localizable.strings" ]] || fail "Missing $language localization."
done
/usr/bin/codesign --force --deep --sign - --timestamp=none "$app"
/usr/bin/codesign --verify --deep --strict "$app"
mkdir "$destination/.simwatch-install.lock" || fail 'Another installation may be in progress. The existing application was not changed.'
locked=true
# Повторная проверка под блокировкой не позволяет заменить неожиданную ссылку.
[[ ! -L "$target" && ( ! -e "$target" || -d "$target" ) ]] || fail 'The installation target changed while downloading.'
stage=$(mktemp -d "$destination/.simwatch-install.XXXXXX")
/usr/bin/ditto "$app" "$stage/SimWatch.app"
/usr/bin/codesign --verify --deep --strict "$stage/SimWatch.app"
if [[ -e "$target" ]]; then mv "$target" "$stage/previous.app"; fi
mv "$stage/SimWatch.app" "$target"
installed=true
/usr/bin/codesign --verify --deep --strict "$target"
success=true
printf 'Installed SimWatch from upstream push CI %s, commit %s\n' "$run_id" "$sha"
