#!/bin/sh
# finish-build.sh [--record-base] - the last RUN line of a base image and of
# every image built on it, as root. One of the kit's build tools
# (/app/osp/README.md).
#
#   RUN /app/osp/finish-build.sh                # an image built on a base
#   RUN /app/osp/finish-build.sh --record-base  # the base's own last line
#
# It looks the image over and prints a WARNING for each problem it finds, and
# strips setuid and setgid bits (OSP_KEEP_SETUID=1 keeps them). It never fails
# the build. Read the warnings: they mean sessions that will not start.
#
#   - the base's own checks, /app/osp/finish.d/*.sh (app-jupyter: Jupyter's
#     versions and its Unix socket; app-novnc: Xvnc, websockify, the session
#     bus, Mesa);
#   - what the kit's session files need (/app/web/check-deps.sh);
#   - the hooks are valid bash (the folders in /app/osp/hook-dirs);
#   - with --record-base: writes /app/osp/manifest.sha256, the checksums of
#     the base's own files (its entrypoint, /app/web/, /app/osp/, its hooks);
#   - every file under /app can be read by the session's user;
#   - setuid and setgid bits stripped, unless the build sets
#     OSP_KEEP_SETUID=1 (RUN OSP_KEEP_SETUID=1 /app/osp/finish-build.sh).
set -u
# shellcheck disable=SC2034  # common.sh's osp_warn names the tool
osp_tool=finish-build.sh
# shellcheck source-path=SCRIPTDIR source=common.sh
. /app/osp/common.sh

record=
case ${1:-} in
    "") ;;
    --record-base) record=1 ;;
    -h|--help) sed -n '2,/^set -u/p' "$0" | sed -e '$d' -e 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "usage: finish-build.sh [--record-base]" >&2; exit 2 ;;
esac
manifest=$OSP_DIR/manifest.sha256

root=1
if [ "$(id -u)" != 0 ]; then
    root=
    osp_warn "not running as root (a USER line before it?): this step changes nothing in the image"
fi

echo "[finish] the base's checks ($OSP_DIR/finish.d)"
_n=0
for _s in "$OSP_DIR"/finish.d/*.sh; do
    [ -f "$_s" ] || continue
    _n=$((_n + 1))
    echo "[finish]    ${_s##*/}"
    bash "$_s" || osp_warn "the base's check ${_s##*/} found problems (above)"
done
[ "$_n" -gt 0 ] || echo "[finish]    none"

echo "[finish] what the kit's session files need (/app/web/check-deps.sh)"
if [ -f /app/web/check-deps.sh ]; then
    # check-deps.sh prints its own WARNING lines (and, before kit 1.2.0,
    # exits 1 instead).
    if ! _deps=$(sh /app/web/check-deps.sh 2>&1) || printf '%s\n' "$_deps" | grep -q WARNING; then
        printf '%s\n' "$_deps" >&2
        osp_warn "the image lacks what /app/web needs (above): sessions will fail at start-up"
    else
        printf '%s\n' "$_deps" | sed -n 's/^\[check-deps\] /[finish]    /p'
    fi
else
    osp_warn "no /app/web/check-deps.sh: the kit's session files are missing (COPY --from=kit /app/web/ /app/web/)"
fi

echo "[finish] hooks"
osp_read_hook_dirs
if [ -z "$OSP_HOOK_DIRS" ]; then
    if [ -n "$record" ]; then
        osp_warn "no hook folders declared ($OSP_DIR/hook-dirs): images built on this base can add no hooks"
    else
        echo "[finish]    no hook folders ($OSP_DIR/hook-dirs)"
    fi
fi
while read -r _folder _kind _dest; do
    [ "$_kind" = hooks ] || continue
    for _h in "$_dest"/*.sh; do
        [ -f "$_h" ] || continue
        if osp_has_crlf "$_h"; then
            osp_warn "$_dest/${_h##*/}: Windows line ends (CRLF): sessions will fail when the entrypoint sources it"
        elif bash -n "$_h"; then
            echo "[finish]    $_folder/${_h##*/}"
        else
            osp_warn "$_dest/${_h##*/} is not valid bash (above): sessions will fail when the entrypoint sources it"
        fi
    done
done <<EOF
$OSP_HOOK_DIRS
EOF

if [ -n "$record" ]; then
    echo "[finish] recording the base's own files ($manifest)"
    # The entrypoint, /app/web/, /app/osp/ and every hook folder, wherever
    # the base keeps it. Paths relative to /, as sha256sum -c reads them there.
    # Written first outside the folders it lists, so it never lists itself.
    if _new=$(mktemp /tmp/osp-manifest-XXXXXX) && (
        cd / || exit 1
        {
            [ -f app/entrypoint.sh ] && echo app/entrypoint.sh
            find app/web app/osp -type f ! -path app/osp/manifest.sha256 2>/dev/null
            printf '%s' "$OSP_HOOK_DIRS" | while read -r _folder _kind _dest; do
                [ -d "$_dest" ] && find "${_dest#/}" -type f
            done
        } | LC_ALL=C sort -u | tr '\n' '\0' | xargs -0 -r sha256sum > "$_new"
    ) && mv "$_new" "$manifest" && chmod 0644 "$manifest"; then
        echo "[finish]    $(grep -c . "$manifest") files"
    else
        rm -f "${_new:-}"
        osp_warn "could not write $manifest (above)"
    fi
fi

echo "[finish] files under /app readable by every user"
_closed=$(find /app -xdev \( -type f ! -perm -0004 \) -o \( -type d ! -perm -0005 \) 2>/dev/null | head -5)
if [ -n "$_closed" ]; then
    printf '%s\n' "$_closed" >&2
    osp_warn "files under /app that other users cannot read (above, at most five): sessions run as an ordinary user. Add RUN chmod -R a+rX /app before this line"
else
    echo "[finish]    yes"
fi

echo "[finish] setuid and setgid bits"
if [ "${OSP_KEEP_SETUID:-}" = 1 ]; then
    echo "[finish]    kept (OSP_KEEP_SETUID=1)"
elif [ -n "$root" ]; then
    find / -xdev -type f -perm /6000 -exec chmod a-s {} + 2>/dev/null || true
    echo "[finish]    stripped"
fi

if [ "$osp_warnings" = 0 ]; then
    echo "[finish] ok"
else
    echo "[finish] done, with $osp_warnings warning(s) (above)"
fi
exit 0
