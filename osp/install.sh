#!/bin/sh
# install.sh <dir> - install an image's own packages and hooks on top of its
# base image, at build time, as root. One of the kit's build tools
# (/app/osp/README.md): a base image copies them from the kit, and every
# image built on that base uses them:
#
#   FROM <the base>:<version>@sha256:<digest>
#   COPY . /tmp/osp/
#   RUN /app/osp/install.sh /tmp/osp
#   # the image's own build steps, if any
#   RUN /app/osp/finish-build.sh          # always the last RUN line
#
# In order:
#   1. <dir>/apt.txt: system packages, by the names of the base's
#      distribution (Debian or Ubuntu), one or more per line; '#' starts a
#      comment. A package's configuration file that the base already holds is
#      kept (dpkg's --force-confold): a base's settings for a package its
#      images may install (app-novnc's for PCManFM) are deliberate;
#   2. the hook folders the base declares in /app/osp/hook-dirs (session.d;
#      for a desktop also desktop.d and menu.d): each file in <dir>/<folder>/
#      is checked and copied to the base's directory for it;
#   3. the base's own steps, /app/osp/install.d/*.sh, each run with <dir>
#      (app-jupyter: requirements.txt; app-novnc: start.txt).
# Each part is optional: a folder without apt.txt or hooks installs nothing.
#
# It never fails the build on its own account: it prints a WARNING instead. The
# build fails only when apt-get, or a step of the base, cannot install what
# was asked for.
set -u
# shellcheck disable=SC2034  # common.sh's osp_warn names the tool
osp_tool=install.sh
# shellcheck source-path=SCRIPTDIR source=common.sh
. /app/osp/common.sh

dir=${1:?usage: install.sh <folder holding apt.txt and the hook folders>}
[ -d "$dir" ] || { echo "install.sh: no folder $dir" >&2; exit 1; }
dir=${dir%/}

[ "$(id -u)" = 0 ] || osp_warn "not running as root (a USER line before it?): installing will probably fail"

# --- 1. system packages ------------------------------------------------------
if [ -f "$dir/apt.txt" ]; then
    # shellcheck disable=SC2020  # each of the three becomes a line end
    pkgs=$(sed -e 's/#.*//' "$dir/apt.txt" | tr -s ' \t\r' '\n\n\n' | sed '/^$/d')
    if [ -n "$pkgs" ]; then
        # shellcheck disable=SC1091  # the image's, not ours
        os=$(. /etc/os-release 2>/dev/null && printf '%s' "${PRETTY_NAME:-}")
        if ! command -v apt-get >/dev/null 2>&1; then
            echo "install.sh: apt.txt lists packages, but this image has no apt-get: its base (${os:-unknown}) is not Debian or Ubuntu" >&2
            exit 1
        fi
        for p in $pkgs; do
            case $p in
                [!a-z0-9]*|*[!a-z0-9.+:=~/-]*)
                    osp_warn "apt.txt: '$p' is not a package name (lowercase letters, digits, '.', '+', '-'); passed to apt-get as written" ;;
            esac
        done
        # shellcheck disable=SC2086  # the names on one line
        echo "[install] apt.txt:" $pkgs
        if ! apt-get update; then
            echo "install.sh: apt-get update failed (above)" >&2
            exit 1
        fi
        # shellcheck disable=SC2086  # one word per package
        if ! DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
                -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold $pkgs; then
            echo "install.sh: apt-get could not install apt.txt's packages (above). Check each name for this image's release${os:+, $os} (packages.ubuntu.com, packages.debian.org)." >&2
            exit 1
        fi
        rm -rf /var/lib/apt/lists/*
    fi
fi

# --- 2. hook folders ---------------------------------------------------------
osp_read_hook_dirs
declared=$(printf '%s' "$OSP_HOOK_DIRS" | sed 's/ .*//' | tr '\n' ' ')

# Folders named like hook folders that the base does not have.
for d in "$dir"/*.d; do
    [ -d "$d" ] || continue
    case " $declared" in
        *" ${d##*/} "*) ;;
        *)  if [ -n "$declared" ]; then
                osp_warn "${d##*/}/: not a hook folder of this image's base (it has: ${declared% }): not installed"
            else
                osp_warn "${d##*/}/: this image's base declares no hook folders (/app/osp/hook-dirs): not installed"
            fi ;;
    esac
done

while read -r folder kind dest; do
    [ -n "$folder" ] || continue
    [ -d "$dir/$folder" ] || continue
    for f in "$dir/$folder"/*; do
        [ -e "$f" ] || continue
        n=${f##*/}
        if [ -d "$f" ]; then
            osp_warn "$folder/$n: a folder; $folder holds files only: not installed"
            continue
        fi
        case $n in
            README|README.*)
                echo "[install] $folder/$n: not installed (a README)"
                continue ;;
        esac
        if [ "$kind" = hooks ]; then
            case $n in
                *.sh) ;;
                *)  osp_warn "$folder/$n: not installed: only files ending in .sh are hooks"
                    continue ;;
            esac
            case $n in
                [0-9][0-9]-*.sh)
                    case ${n#[0-9][0-9]-} in
                        *[!A-Za-z0-9._-]*) osp_warn "$folder/$n: name it NN-name.sh, with letters, digits, '.', '_' and '-' only" ;;
                    esac ;;
                *) osp_warn "$folder/$n: name it NN-name.sh (NN, two digits, sets the order: the base's README says which numbers are yours)" ;;
            esac
            if osp_has_crlf "$f"; then
                osp_warn "$folder/$n: Windows line ends (CRLF): bash fails on them, and sessions will not start; save it with Unix line ends (LF)"
            elif ! bash -n "$f"; then
                osp_warn "$folder/$n: not valid bash (above): sessions will fail when the entrypoint sources it"
            fi
        else
            case $n in
                [0-9][0-9]-*)
                    case ${n#[0-9][0-9]-} in
                        *[!A-Za-z0-9._-]*) osp_warn "$folder/$n: name it NN-name, with letters, digits, '.', '_' and '-' only" ;;
                    esac ;;
                *) osp_warn "$folder/$n: name it NN-name (NN, two digits, sets the order)" ;;
            esac
            if osp_has_crlf "$f"; then
                osp_warn "$folder/$n: Windows line ends (CRLF); save it with Unix line ends (LF)"
            fi
        fi
        if [ -e "$dest/$n" ]; then
            if [ -f "$OSP_DIR/manifest.sha256" ] && grep -qF "  ${dest#/}/$n" "$OSP_DIR/manifest.sha256"; then
                osp_warn "$folder/$n replaces the base's $dest/$n: what it did is now up to yours (the base's README says what it is for)"
            else
                osp_warn "$folder/$n replaces $dest/$n, installed before"
            fi
        fi
        mkdir -p "$dest" && install -m 0644 "$f" "$dest/$n" || exit 1
        echo "[install] $folder/$n -> $dest/"
    done
done <<EOF
$OSP_HOOK_DIRS
EOF

# --- 3. the base's own steps -------------------------------------------------
for s in "$OSP_DIR"/install.d/*.sh; do
    [ -f "$s" ] || continue
    echo "[install] the base's step ${s##*/}"
    if ! bash "$s" "$dir"; then
        echo "install.sh: the base's step ${s##*/} failed (above)" >&2
        exit 1
    fi
done

if [ "$osp_warnings" = 0 ]; then
    echo "[install] done"
else
    echo "[install] done, with $osp_warnings warning(s) (above)"
fi
