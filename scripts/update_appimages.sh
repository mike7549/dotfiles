#!/bin/bash
set -uo pipefail

CONFIG_FILE="${XDG_CONFIG_HOME:-$HOME/.config}/update_appimages.json"
DATA_DIR="${XDG_DATA_HOME:-$HOME/.local/share}"

usage() {
    cat >&2 <<USAGE
Usage: $(basename "$0") <command>

  config   add one or more AppImages (release page, storage path, desktop entry)
  update   download new releases of all configured AppImages

Config file: $CONFIG_FILE
Set GITHUB_TOKEN to raise GitHub's limit of 60 API requests per hour.
USAGE
    exit 1
}

error() { echo "Error: $*" >&2; }

api() {
    local auth=()
    [ -n "${GITHUB_TOKEN:-}" ] && auth=(-H "Authorization: Bearer $GITHUB_TOKEN")
    curl -fsSL --connect-timeout 15 "${auth[@]}" \
        -H "Accept: application/vnd.github+json" "https://api.github.com/repos/$1"
}

# Prints the tag and the AppImages of the newest release that fit this CPU.
# "pattern" is the file name with its version replaced by *, so that the same
# variant can be found again in later releases.
get_release() {
    local json
    # releases/latest ignores pre-releases, so fall back to the newest of any kind
    json=$(api "$1/releases/latest" 2>/dev/null) ||
        json=$(api "$1/releases?per_page=1") || {
            [ "$(curl -s https://api.github.com/rate_limit | jq -r .rate.remaining 2>/dev/null)" != 0 ] ||
                error "GitHub's hourly request limit is reached, try again later or set GITHUB_TOKEN"
            return 1
        }

    jq -ce --arg arch "$(uname -m)" '
        def foreign: if $arch == "x86_64" then "aarch64|arm|i[36]86|ia32|riscv|ppc"
                     elif $arch == "aarch64" then "x86|x64|amd64|i[36]86|ia32|armv7|armhf|riscv|ppc"
                     else "^$" end;
        (if type == "array" then .[0] else . end) | select(. != null)
        | (.tag_name | sub("^[vV]"; "")) as $version
        # The app name is the release title without version, e.g. "Nightjar 8.2.0"
        | {tag: .tag_name, title: ((.name // "")
            | gsub("\\b(v(ersion)?[ .]?)?[0-9]+([.-][0-9A-Za-z]+)*\\b|\\b(release|version|latest|stable|continuous|nightly|build)\\b"; ""; "i")
            | gsub("[^\\p{L}\\p{N}]+$|^[^\\p{L}\\p{N}]+"; "") | gsub("\\s+"; " ")), assets: [
            .assets[]
            | select(.name | test("\\.appimage$"; "i"))
            | select(.name | test(foreign; "i") | not)
            | {id, name, digest, url: .browser_download_url,
               pattern: (.name
                | gsub("[0-9]+(\\.[0-9]+)+(-[0-9]+(?![0-9A-Za-z]))?(-?(alpha|beta|rc|pre)[.-]?[0-9]*)?"; "*")
                | if ($version | test("^[0-9].{2}")) then split($version) | join("*") else . end)}
          ]}' <<<"$json"
}

save_config() {
    # Usage: save_config <jq filter> [jq args...]
    local filter=$1 tmp
    shift
    tmp=$(mktemp "$CONFIG_FILE.XXXXXX") || return 1
    if jq "$@" "$filter" "$CONFIG_FILE" >"$tmp"; then
        # cat instead of mv, so a symlinked config file stays a symlink
        cat "$tmp" >"$CONFIG_FILE"
        rm -f "$tmp"
    else
        rm -f "$tmp"
        return 1
    fi
}

# File name of the desktop entry and icon, independent of path and version
desktop_id() { # <repo> <pattern>
    sed -E 's/\.appimage$//I; s/[-_.]?[vV]?\*//g; s/[^A-Za-z0-9_-]+/-/g' <<<"appimage-$1-$2"
}

default_name() { # <repo> <pattern> <title> <is variant>
    local name=${3:-${1#*/}} suffix=""
    if [ "$4" = true ]; then
        # samrewritten-gtk.AppImage -> "SamRewritten (gtk)"
        suffix=$(sed -E 's/\.appimage$//I; s/[-_.]?[vV]?\*//g' <<<"$2")
        local repo_name=${1#*/}
        [[ ${suffix,,} == "${repo_name,,}"* ]] && suffix=${suffix:${#repo_name}}
        suffix=$(sed -E 's/^[-_. ]+//' <<<"$suffix")
    fi
    echo "$name${suffix:+ ($suffix)}"
}

write_desktop_entry() { # <id> <name> <path>
    local id=$1 name=$2 path=$3 apps="$DATA_DIR/applications" icons="$DATA_DIR/icons/appimages"
    local tmp root embedded="" icon_name="" icon="" candidate mime ext exec_path args="" meta="" wmclass=""

    tmp=$(mktemp -d) || return 1
    root="$tmp/squashfs-root"
    (cd "$tmp" && timeout 120 "$path" --appimage-extract) >/dev/null 2>&1 </dev/null
    root=$(realpath -m -- "$root")

    for candidate in "$root"/*.desktop; do
        [ -f "$candidate" ] && embedded=$candidate && break
    done
    if [ -n "$embedded" ]; then
        # Keep the app's own settings (categories, comment, URL types, ...) but not
        # what is replaced below, nor extra actions that would call a missing command
        meta=$(tr -d '\r' <"$embedded" | sed -E '/^StartupWMClass/s/[; \t]+$//' | awk '
            /^\[/ { main = ($0 == "[Desktop Entry]"); next }
            main && /^[A-Za-z]/ && !/^(Type|Version|Name|Exec|TryExec|Path|Icon|Actions|DBusActivatable|Hidden|NoDisplay)(\[[^]]*\])?[ \t]*=/')
        icon_name=$(sed -nE 's/^Icon[ \t]*=[ \t]*//p' "$embedded" | head -n1 | tr -d '\r')
        args=$(sed -nE 's/^Exec[ \t]*=//p' "$embedded" | head -n1 | grep -oE -- '--no-sandbox|%[fFuU]' | tr '\n' ' ')
        # Lets the task bar match windows to this entry
        grep -q '^StartupWMClass' <<<"$meta" || wmclass=$(basename "$embedded" .desktop)
    fi

    for candidate in "$root/$icon_name.svg" "$root/$icon_name.png" "$root/$icon_name" "$root/.DirIcon"; do
        # Ignore links that lead out of the AppImage
        candidate=$(realpath -e -- "$candidate" 2>/dev/null) || continue
        [[ -f $candidate && $candidate == "$root"/* ]] || continue
        mime=$(file -b --mime-type -- "$candidate")
        case "$mime" in
            image/svg*) ext=svg ;;
            image/png) ext=png ;;
            image/x-xpixmap | image/x-xpmi) ext=xpm ;;
            *) continue ;;
        esac
        mkdir -p "$icons" && rm -f "$icons/$id".{svg,png,xpm} &&
            install -m 644 -- "$candidate" "$icons/$id.$ext" && icon="$icons/$id.$ext"
        break
    done
    rm -rf "$tmp"
    [ -n "$icon" ] || echo "  no icon found in the AppImage, using a generic one"

    # Quote the path as the desktop entry specification asks for
    exec_path=$(sed -E 's/["`$\\]/\\&/g; s/\\/\\\\/g; s/%/%%/g' <<<"$path")
    mkdir -p "$apps" && {
        echo "[Desktop Entry]"
        echo "Type=Application"
        echo "Name=$name"
        echo "Exec=\"$exec_path\"${args:+ ${args% }}"
        echo "Icon=${icon:-application-x-executable}"
        [ -z "$meta" ] || printf '%s\n' "$meta"
        [ -z "$wmclass" ] || echo "StartupWMClass=$wmclass"
        echo "X-AppImage-Path=$path"
    } >"$apps/$id.desktop" || return 1
    update-desktop-database -q "$apps" 2>/dev/null
    echo "  desktop entry: $name"
}

add_appimage() {
    local url repo release count choice choices=(1) pattern path target name old
    local answer answer_name desktop title id variant=false

    read -rep "GitHub release page: " url || return 1
    if [[ ! $url =~ ^(https?://)?(www\.)?github\.com/([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)([/?#].*)?$ ]]; then
        error "not a GitHub URL, expected https://github.com/<owner>/<repo>/releases"
        return 1
    fi
    repo="${BASH_REMATCH[3]}/${BASH_REMATCH[4]%.git}"

    release=$(get_release "$repo") || { error "could not read releases of $repo"; return 1; }
    count=$(jq '.assets | length' <<<"$release")
    title=$(jq -r .title <<<"$release")
    [ "$count" -gt 1 ] && variant=true
    if [ "$count" -eq 0 ]; then
        error "the newest release of $repo has no AppImage for $(uname -m)"
        return 1
    elif [ "$count" -gt 1 ]; then
        echo "Several AppImages found:"
        jq -r '.assets | to_entries[] | "  \(.key + 1)) \(.value.name)"' <<<"$release"
        read -rp "Which ones? (e.g. 1 or 1 3): " -a choices || return 1
        [ "${#choices[@]}" -gt 0 ] || { error "nothing chosen"; return 1; }
        for choice in "${choices[@]}"; do
            if [[ ! $choice =~ ^[1-9][0-9]{0,3}$ ]] || [ "$choice" -gt "$count" ]; then
                error "invalid choice: $choice"
                return 1
            fi
        done
    fi

    read -rep "Store in (folder or full .AppImage path): " path || return 1
    [ -n "$path" ] || { error "no path given"; return 1; }
    [[ $path == "~" || $path == "~/"* ]] && path="$HOME${path:1}"
    path=$(realpath -m -- "$path")
    # Anything that isn't an .AppImage file name is a folder
    if [[ ${path,,} == *.appimage && ! -d $path ]]; then
        if [ "${#choices[@]}" -gt 1 ]; then
            error "several AppImages need a folder, not a file name"
            return 1
        fi
        target=$path
    else
        target=""
    fi

    read -rp "Create a desktop entry? [y/N]: " answer || answer=""

    for choice in "${choices[@]}"; do
        pattern=$(jq -r --argjson i "$((choice - 1))" '.assets[$i].pattern' <<<"$release")
        if [ -n "$target" ]; then
            name=$target
        elif [ "$count" -gt 1 ]; then
            # Name variants after their release file (without version) to keep them apart
            name="$path/$(sed -E 's/[-_.]?[vV]?\*//g' <<<"$pattern")"
        else
            name="$path/${repo#*/}.AppImage"
        fi
        id=$(desktop_id "$repo" "$pattern")
        desktop=""
        if [[ $answer =~ ^[Yy] ]]; then
            desktop=$(default_name "$repo" "$pattern" "$title" "$variant")
            read -rep "Name in the app menu [$desktop]: " answer_name || answer_name=""
            desktop=${answer_name:-$desktop}
        else
            rm -f "$DATA_DIR/applications/$id.desktop" "$DATA_DIR/icons/appimages/$id".{svg,png,xpm}
        fi

        # Adding the same AppImage again moves its entry instead of duplicating it
        old=$(jq -r --arg repo "$repo" --arg path "$name" --arg pattern "$pattern" \
            '.[] | select(.repo == $repo and .pattern == $pattern and .path != $path) | .path' "$CONFIG_FILE")
        save_config '
            (map(select(.repo == $repo and .pattern == $pattern))[0] // {} | {tag, asset_id} | map_values(values)) as $installed
            | map(select(.path != $path and (.repo != $repo or .pattern != $pattern)))
            + [{repo: $repo, path: $path, pattern: $pattern, variant: $variant}
               + (if $desktop != "" then {desktop: $desktop} else {} end) + $installed]' \
            --arg repo "$repo" --arg path "$name" --arg pattern "$pattern" \
            --argjson variant "$variant" --arg desktop "$desktop" || return 1
        echo "Added $repo -> $name"
        [ -z "$old" ] || printf 'No longer updated, delete it if unneeded: %s\n' "$old"
    done
}

cmd_config() {
    local answer
    mkdir -p "$(dirname "$CONFIG_FILE")" || exit 1
    [ -s "$CONFIG_FILE" ] || echo "[]" >"$CONFIG_FILE"

    while true; do
        add_appimage
        read -rp "Add another AppImage? [y/N]: " answer || break
        [[ $answer =~ ^[Yy] ]] || break
    done
    echo "Run '$(basename "$0") update' to download and create desktop entries."
}

update_appimage() {
    local entry=$1 label repo path pattern old_id old_tag release asset tag id digest tmp desktop desktop_id
    repo=$(jq -r .repo <<<"$entry")
    path=$(jq -r .path <<<"$entry")
    label="$(basename "$path") ($repo)"
    pattern=$(jq -r .pattern <<<"$entry")
    desktop=$(jq -r '.desktop // ""' <<<"$entry")
    desktop_id=$(desktop_id "$repo" "$pattern")
    old_id=$(jq -r '.asset_id // ""' <<<"$entry")
    old_tag=$(jq -r '.tag // "not installed"' <<<"$entry")

    release=$(get_release "$repo") || { error "$label: could not read releases"; return 1; }
    # If the file was renamed, a lone AppImage is still the right one, unless
    # it was picked from several variants
    asset=$(jq -ce --arg pattern "$pattern" --argjson variant "$(jq '.variant // false' <<<"$entry")" '
        [.assets[] | select(.pattern == $pattern)] as $match
        | if ($match | length) == 1 then $match[0]
          elif ($variant | not) and (.assets | length) == 1 then .assets[0]
          else empty end' <<<"$release") || {
        error "$label: no clear match for '$pattern' in the newest release, run config again"
        return 1
    }
    tag=$(jq -r .tag <<<"$release")
    id=$(jq -r .id <<<"$asset")

    # Compare the file's id, not the tag: rolling releases keep the same tag
    if [ "$id" = "$old_id" ] && [ -f "$path" ]; then
        echo "$label: up to date ($tag)"
        if [ -n "$desktop" ] && ! {
            grep -qxF "Name=$desktop" "$DATA_DIR/applications/$desktop_id.desktop" &&
                grep -qxF "X-AppImage-Path=$path" "$DATA_DIR/applications/$desktop_id.desktop"
        } 2>/dev/null; then
            write_desktop_entry "$desktop_id" "$desktop" "$path" || return 1
        fi
        return 0
    fi

    echo "$label: $old_tag -> $tag"
    mkdir -p "$(dirname "$path")" && tmp=$(mktemp "$path.XXXXXX") || return 1
    if ! curl -fL --connect-timeout 15 --progress-bar -o "$tmp" "$(jq -r .url <<<"$asset")"; then
        rm -f "$tmp"
        error "$label: download failed"
        return 1
    fi
    digest=$(jq -r '.digest // ""' <<<"$asset")
    if [[ $digest == sha256:* ]] &&
        ! sha256sum --check --status <<<"${digest#sha256:}  $tmp"; then
        rm -f "$tmp"
        error "$label: checksum mismatch, keeping the old version"
        return 1
    fi
    # Replacing by rename is safe even while the old version is running
    if ! { chmod 755 "$tmp" && mv -f "$tmp" "$path"; }; then
        rm -f "$tmp"
        error "$label: could not write $path"
        return 1
    fi

    save_config 'map(if .path == $path then . + {tag: $tag, asset_id: $id} else . end)' \
        --arg path "$path" --arg tag "$tag" --argjson id "$id" || return 1
    [ -z "$desktop" ] || write_desktop_entry "$desktop_id" "$desktop" "$path"
}

cmd_update() {
    local entries entry list failed=0
    [ -s "$CONFIG_FILE" ] || { error "nothing configured, run '$(basename "$0") config' first"; exit 1; }
    list=$(jq -c '.[]' "$CONFIG_FILE") || { error "invalid config file $CONFIG_FILE"; exit 1; }
    [ -n "$list" ] || { echo "Nothing configured."; exit 0; }

    mapfile -t entries <<<"$list"
    for entry in "${entries[@]}"; do
        update_appimage "$entry" || failed=1
    done
    exit "$failed"
}

for cmd in curl jq file; do
    command -v "$cmd" >/dev/null 2>&1 || { error "$cmd is required"; exit 1; }
done

case "${1:-}" in
    config) cmd_config ;;
    update) cmd_update ;;
    *) usage ;;
esac
