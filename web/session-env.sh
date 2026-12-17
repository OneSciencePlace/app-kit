# session-env.sh - the interactive-app session contract. SOURCE this from
# entrypoint.sh (". /app/web/session-env.sh"), do not exec it. POSIX sh, so
# both the sh entrypoints (Jupyter) and the bash ones (VNC desktops) can use it.
#
# Settable by the caller (`docker run -e`, `apptainer run --env`, or the
# launcher's APPTAINERENV_* environment):
#
#   OSP_APP_PORT        the gate's TCP port. Must be >= 1024: the container
#                       runs as the invoking user.
#   OSP_APP_BIND        the address that port is bound to. Default 127.0.0.1:
#                       the launcher's reverse SSH tunnel connects there.
#                       Local `docker run -p` needs 0.0.0.0 inside the container.
#   OSP_APP_TOKEN       the session's token, passed in the environment:
#                       APPTAINERENV_OSP_APP_TOKEN, or `docker run -e OSP_APP_TOKEN`
#                       with no `=value`. Generated here if unset, so a local
#                       `docker run` still works.
#   OSP_APP_TOKEN_NAME  the query parameter the token arrives in, so the entry
#                       URL is  https://<session-label>.<sat-id>.sat.<domain>/?<name>=<token>
#                       Default `token` (JupyterLab's own parameter name).
#                       nginx maps it to $arg_<name> / $cookie_<name>, so it is
#                       restricted to [A-Za-z0-9_].
#
# Set here, never by the caller:
#
#   OSP_APP_SOCK_DIR    a fresh 0700 directory under /tmp, unique to this
#                       session. Every socket, rendered config and pid file
#                       the session creates goes in here. Bulk scratch data goes under $TMPDIR instead (the job
#                       directory under the profile): /tmp is small there.
#
# Moved here when the image's /tmp defaults are still in effect (a value the
# job set itself is kept):
#
#   HOME                /tmp -> $OSP_APP_SOCK_DIR/home
#   XDG_CACHE_HOME      unset or /tmp/.cache -> $TMPDIR/<session dir name>/cache
#                       (removed when the session ends: web/supervise.sh)
#
# Defined here, for the entrypoint:
#
#   osp_secret_file NAME  writes a new random secret (64 hex characters) to
#                         $OSP_APP_SOCK_DIR/NAME, mode 0600, and prints the
#                         path. For an app's internal secrets: an app whose own
#                         login cannot be turned off gets one as its token, and
#                         the gate sends it (OSP_APP_UPSTREAM_TOKEN_FILE,
#                         web/token-gate.sh). Not printed.

# Files this session creates are readable by its user only. The entrypoint
# sets this too; it is repeated so that sourcing this file is enough on its own.
umask 077

: "${OSP_APP_PORT:=8080}"
: "${OSP_APP_TOKEN_NAME:=token}"
: "${OSP_APP_BIND:=127.0.0.1}"

case "$OSP_APP_PORT" in
    ''|*[!0-9]*) echo "[session] OSP_APP_PORT must be a number, got '$OSP_APP_PORT'" >&2; exit 1 ;;
esac
[ "$OSP_APP_PORT" -ge 1024 ] || { echo "[session] OSP_APP_PORT must be >= 1024 (unprivileged)" >&2; exit 1; }

# These three are substituted into the gate's nginx configuration, so each is
# limited to characters that fit there.
case "$OSP_APP_TOKEN_NAME" in
    ''|*[!A-Za-z0-9_]*) echo "[session] OSP_APP_TOKEN_NAME must match [A-Za-z0-9_]+, got '$OSP_APP_TOKEN_NAME'" >&2; exit 1 ;;
esac
case "$OSP_APP_BIND" in
    ''|*[!0-9A-Fa-f.:]*) echo "[session] OSP_APP_BIND must be an IP address, got '$OSP_APP_BIND'" >&2; exit 1 ;;
esac

_osp_token_generated=0
if [ -z "${OSP_APP_TOKEN:-}" ]; then
    # od + /dev/urandom rather than openssl: no extra package in the image.
    OSP_APP_TOKEN="$(od -An -tx1 -N32 /dev/urandom | tr -d ' \n')"
    _osp_token_generated=1
    echo "[session] OSP_APP_TOKEN was not set; generated one for this session." >&2
fi
# URL-safe characters only: nginx compares the raw (undecoded) query string,
# so anything that needs percent-encoding could never match anyway.
case "$OSP_APP_TOKEN" in
    *[!A-Za-z0-9._~-]*) echo "[session] OSP_APP_TOKEN must match [A-Za-z0-9._~-]+" >&2; exit 1 ;;
esac
# ...and at most 200 characters (the gate's configuration and cookie are sized
# for that).
[ "${#OSP_APP_TOKEN}" -le 200 ] || { echo "[session] OSP_APP_TOKEN is longer than 200 characters" >&2; exit 1; }

# The session directory: created fresh under /tmp by mktemp (mode 0700), not
# taken from the environment. Bulk data goes under $TMPDIR instead.
OSP_APP_SOCK_DIR="$(mktemp -d /tmp/osp-app-XXXXXXXX)" || {
    echo "[session] cannot create a session directory under /tmp" >&2
    exit 1
}
chmod 0700 "$OSP_APP_SOCK_DIR"

# HOME and XDG_CACHE_HOME. Images point them at fixed paths in /tmp
# (ENV HOME=/tmp, XDG_CACHE_HOME=/tmp/.cache) so that something is writable
# under a read-only .sif. Under the run profile /tmp is the session's own and
# Apptainer sets the real HOME anyway, so there they do no harm. On a
# node-shared /tmp (a run without the profile) they belong to whichever user
# came first, and every later user's writes there fail. Where those defaults
# are still in effect, the session gets its own: the home in the session
# directory (small: settings and dotfiles), the cache under $TMPDIR, which has
# room to grow (a cache holds nothing secret). With TMPDIR unset or /tmp, the
# cache path is $OSP_APP_SOCK_DIR/cache. A value the job set itself is kept.
if [ "${HOME:-/tmp}" = /tmp ]; then
    HOME="$OSP_APP_SOCK_DIR/home"
    mkdir -p "$HOME"
fi
# The cache folder chosen here is new for every session, so nothing would ever
# use it again: the supervisor's cleanup removes it, and the session's folder
# under $TMPDIR if nothing else is left in it (_osp_kit_cache, not exported). A
# cache in a persistent home would otherwise pile up, one folder per session.
_osp_kit_cache=""
if [ -z "${XDG_CACHE_HOME:-}" ] || [ "$XDG_CACHE_HOME" = /tmp/.cache ]; then
    XDG_CACHE_HOME="${TMPDIR:-/tmp}/${OSP_APP_SOCK_DIR##*/}/cache"
    if mkdir -p "$XDG_CACHE_HOME" 2>/dev/null; then
        _osp_kit_cache="$XDG_CACHE_HOME"
    else
        XDG_CACHE_HOME="$OSP_APP_SOCK_DIR/cache"
    fi
fi

# `whoami`, `ls -l` and anything else calling getpwuid() needs a passwd entry,
# and `docker run --user <uid>` hands the container a uid the image has never
# heard of. Apptainer generates the entry for you; Docker does not. /etc/passwd
# is group-writable in this image, so `--user "$(id -u):0"` lets us add one.
if ! id -un >/dev/null 2>&1; then
    if [ -w /etc/passwd ]; then
        printf '%s:x:%s:%s:OSP app user:%s:/bin/sh\n' \
            "${OSP_APP_USER:-ospuser}" "$(id -u)" "$(id -g)" "${HOME:-/tmp}" >> /etc/passwd
        if [ -w /etc/group ] && ! id -gn >/dev/null 2>&1; then
            printf '%s:x:%s:\n' "${OSP_APP_USER:-ospuser}" "$(id -g)" >> /etc/group
        fi
        echo "[session] added a passwd entry for uid $(id -u) as ${OSP_APP_USER:-ospuser}"
    else
        echo "[session] uid $(id -u) has no passwd entry; whoami will fail (harmless)." >&2
        echo "[session] see the README if you want a username under docker run." >&2
    fi
fi

export OSP_APP_PORT OSP_APP_BIND OSP_APP_TOKEN OSP_APP_TOKEN_NAME OSP_APP_SOCK_DIR
export HOME XDG_CACHE_HOME

# The session's end and the link back to the portal, for the time-left box
# the gate adds to the app's pages (web/session-ui.js). Written once, at the
# start, to $OSP_APP_SOCK_DIR/session.json, which the gate serves as
# /_osp/session.json. Each value is optional; one that does not pass
# its check is left out with a warning, and the session starts anyway.
#
#   end      OSP_SESSION_ENDS_AT (Unix seconds) if the caller set it, else now
#            plus _tapisMaxMinutes, which Tapis passes to every job and also
#            sets as the scheduler's time limit. The container starts a few
#            seconds after the job does, so this end is a few seconds late,
#            never early.
#   return   OSP_SESSION_RETURN_URL, set by the portal at launch or by the
#            app: the portal page the "Session ended" panel links to. A
#            literal {uuid} in it becomes _tapisJobUUID, for the portal's page
#            of a job by its Tapis UUID.
_osp_ends=""
if [ -n "${OSP_SESSION_ENDS_AT:-}" ]; then
    case "$OSP_SESSION_ENDS_AT" in
        *[!0-9]*) echo "[session] OSP_SESSION_ENDS_AT must be Unix seconds, got '$OSP_SESSION_ENDS_AT'; no end time shown" >&2 ;;
        *) _osp_ends=$(( 10#$OSP_SESSION_ENDS_AT )) ;;
    esac
elif [ -n "${_tapisMaxMinutes:-}" ]; then
    case "$_tapisMaxMinutes" in
        *[!0-9]*) echo "[session] _tapisMaxMinutes is not a number; no end time shown" >&2 ;;
        *) _osp_ends=$(( $(date +%s) + 10#$_tapisMaxMinutes * 60 )) ;;
    esac
fi
_osp_return=""
if [ -n "${OSP_SESSION_RETURN_URL:-}" ]; then
    _osp_return=$OSP_SESSION_RETURN_URL
    case "$_osp_return" in
        *'{uuid}'*)
            case "${_tapisJobUUID:-}" in
                ''|*[!A-Za-z0-9-]*) _osp_return="" ;;
                *) _osp_return="${_osp_return%%\{uuid\}*}$_tapisJobUUID${_osp_return#*\{uuid\}}" ;;
            esac ;;
    esac
    # Plain URL characters only (no quotes, spaces, '?', '#', '%', '=' or
    # '&'), so the value goes into JSON and a link as it is.
    case "$_osp_return" in
        https://?*|http://?*) ;;
        *) _osp_return="" ;;
    esac
    case "$_osp_return" in
        *[!A-Za-z0-9.:/_~-]*) _osp_return="" ;;
    esac
    [ "${#_osp_return}" -le 300 ] || _osp_return=""
    [ -n "$_osp_return" ] || echo "[session] OSP_SESSION_RETURN_URL must be an http(s) URL of [A-Za-z0-9.:/_~-] (a {uuid} needs _tapisJobUUID); no link back" >&2
fi
# Every value is digits or the URL characters above, so none needs escaping.
printf '{"schema":1,"ends_at":%s,"return_url":%s}\n' \
    "${_osp_ends:-null}" \
    "$( [ -n "$_osp_return" ] && printf '"%s"' "$_osp_return" || printf null )" \
    > "$OSP_APP_SOCK_DIR/session.json"
if [ -n "$_osp_ends" ]; then
    echo "[session] ends at   : $(date -u -d "@$_osp_ends" '+%Y-%m-%d %H:%M:%S UTC' 2>/dev/null || echo "$_osp_ends")"
fi
unset _osp_ends _osp_return

# osp_secret_file NAME: a new random secret in the session directory (see the
# header). The same source as a generated session token.
osp_secret_file() {
    case "${1:-}" in
        ''|*[!A-Za-z0-9._-]*|.*) echo "[session] osp_secret_file: bad name '${1:-}'" >&2; return 1 ;;
    esac
    ( umask 077; od -An -tx1 -N32 /dev/urandom | tr -d ' \n' > "$OSP_APP_SOCK_DIR/$1" ) || return 1
    printf '%s\n' "$OSP_APP_SOCK_DIR/$1"
}

# The port, for the job script. The token is printed only when it was
# generated here (a local run); when the launcher supplied it, the launcher
# already has it.
echo "[session] port      : ${OSP_APP_BIND}:${OSP_APP_PORT}"
if [ "$_osp_token_generated" = 1 ]; then
    echo "[session] entry path: /?${OSP_APP_TOKEN_NAME}=${OSP_APP_TOKEN}"
else
    echo "[session] entry path: /?${OSP_APP_TOKEN_NAME}=<token supplied by the launcher>"
fi
unset _osp_token_generated
