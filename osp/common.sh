# common.sh - sourced by install.sh and finish-build.sh (POSIX sh): the
# warning counter and the reading of /app/osp/hook-dirs. Not for images'
# own use; its contents may change in any kit release.

OSP_DIR=/app/osp
osp_warnings=0
: "${osp_tool:=osp}"   # the tool's name, set by the script that sources this

# osp_warn TEXT: a WARNING line on stderr, counted for the summary.
osp_warn() {
    printf '%s: WARNING: %s\n' "$osp_tool" "$*" >&2
    osp_warnings=$((osp_warnings + 1))
}

# osp_read_hook_dirs: set OSP_HOOK_DIRS to the valid lines of
# /app/osp/hook-dirs, one per line as "<folder> <kind> <directory>", with a
# warning for each line that is not valid. Empty when the base declares none.
# The file's lines: <folder> <kind> [<directory in the image>], '#' starts a
# comment; <folder> is <name>.d, <kind> is hooks or files, <directory>
# defaults to /app/osp/<folder>.
osp_read_hook_dirs() {
    OSP_HOOK_DIRS=
    [ -f "$OSP_DIR/hook-dirs" ] || return 0
    _hd_n=0
    while IFS= read -r _hd_line || [ -n "$_hd_line" ]; do
        _hd_n=$((_hd_n + 1))
        _hd_line=${_hd_line%%#*}
        # shellcheck disable=SC2086  # split the line into its words
        set -- $_hd_line
        [ $# -gt 0 ] || continue
        _hd_folder=$1 _hd_kind=${2:-} _hd_dest=${3:-$OSP_DIR/$1}
        case $_hd_folder in
            *[!a-z0-9_-]*.d|.d|*/*) _hd_bad="'$_hd_folder' is not a folder name ending in .d" ;;
            *.d) _hd_bad= ;;
            *) _hd_bad="'$_hd_folder' is not a folder name ending in .d" ;;
        esac
        case $_hd_kind in
            hooks|files) ;;
            *) _hd_bad="${_hd_bad:+$_hd_bad; }the kind '$_hd_kind' is neither hooks nor files" ;;
        esac
        case $_hd_dest in
            /*) ;;
            *) _hd_bad="${_hd_bad:+$_hd_bad; }'$_hd_dest' is not an absolute path" ;;
        esac
        [ $# -le 3 ] || _hd_bad="${_hd_bad:+$_hd_bad; }more than three words"
        if [ -n "$_hd_bad" ]; then
            osp_warn "$OSP_DIR/hook-dirs, line $_hd_n: $_hd_bad; the line is ignored"
            continue
        fi
        OSP_HOOK_DIRS="$OSP_HOOK_DIRS$_hd_folder $_hd_kind $_hd_dest
"
    done < "$OSP_DIR/hook-dirs"
}

# osp_has_crlf FILE: does FILE have Windows line ends?
osp_has_crlf() {
    grep -q "$(printf '\r')" "$1" 2>/dev/null
}
