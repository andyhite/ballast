# Sourced by Ballast's macOS shell scripts. Keep piped output free of escape codes.
ui_step=${0##*/}
ui_reset= ui_bold= ui_dim= ui_blue= ui_green= ui_yellow= ui_red=
if [ -t 1 ] && [ -t 2 ] && [ "${TERM:-}" != dumb ] && [ -z "${NO_COLOR:-}" ]; then
  ui_esc=$(printf '\033')
  ui_reset=$ui_esc'[0m' ui_bold=$ui_esc'[1m' ui_dim=$ui_esc'[2m'
  ui_blue=$ui_esc'[1;36m' ui_green=$ui_esc'[1;32m' ui_yellow=$ui_esc'[1;33m' ui_red=$ui_esc'[1;31m'
fi

step() {
  ui_step=$*
  printf '\n%s›%s %s%s%s\n' "$ui_blue" "$ui_reset" "$ui_bold" "$ui_step" "$ui_reset" >&2
}
ok() { printf '%s✓%s %s\n' "$ui_green" "$ui_reset" "$*"; }
detail() { printf '  %s%11s%s %s\n' "$ui_dim" "$1" "$ui_reset" "$2"; }
warn() { printf '%sWARNING%s  %s\n' "$ui_yellow" "$ui_reset" "$*" >&2; }
error() { printf '%sERROR%s  %s: %s\n' "$ui_red" "$ui_reset" "${0##*/}" "$*" >&2; }
fail() { error "$@"; exit 1; }

# Include the stage, never the command line (it may contain signing credentials).
trap 'error "Stopped at $ui_step (exit $?)."' ERR

# Keep native diagnostics live, but omit progress ticks and routine signing noise.
run() (
  set -o pipefail
  "$@" 2>&1 | awk -v red="$ui_red" -v yellow="$ui_yellow" -v reset="$ui_reset" '
    {
      # diskutil redraws percentage ticks with carriage returns, not newlines.
      gsub(/\r?\[[0-9]+% completed\][ \r]*/, "")
      line = tolower($0)
    }
    /^✔ Test run with / { print "  " $0; fflush(); next }
    /^[◇✔] (Test |Suite )/ { next }
    line ~ /(^|[ :])(fatal|fatal error|error):/ || /^✘/ { print red "ERROR" reset "  " $0; fflush(); next }
    line ~ /(^|[ :])warning:/ { print yellow "WARNING" reset "  " $0; fflush(); next }
    /: replacing existing signature$/ || /^\[Using on-disk description\]$/ { next }
    index($0, "/build/release.") && /\.dmg created$/ { next }
    /^\[([0-9]+[^0-9]*\/[^0-9]*[0-9]+|Planning .*)\]/ { next }
    /^\/dev\/disk[0-9]+/ || /^Disk .* ejected$/ || /^Processing: / { next }
    /^Test Suite .* (started|passed) at / || /Executed 0 tests, with 0 failures/ { next }
    /^↳ (Testing Library Version|Target Platform):/ { next }
    NF { print "  " $0; fflush() }
  ' >&2 || {
    status=$?
    error "$1 failed during $ui_step (exit $status)."
    exit "$status"
  }
)
