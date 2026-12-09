# Decide which Google recovery build to use. Source it after scripts/pins.sh (it needs $ROOT and the TESTED_* pins).
#
#   RECOVERY_BUILD=tested|latest|<build number>     (default: tested, TESTED_BUILD in scripts/pins.sh)
#
# Sets:
#   RECOVERY_BUILD    the build number
#   RECOVERY_ID       Google's name for it, when the catalog knows it (for example 16693588_CL3B.260622.276.R5)
#   RECOVERY_URL      https://dl.google.com/device/recovery/ruby-user/<build>/recovery.zip
#   RECOVERY_ZIP_MD5  the ZIP's MD5 from Google's catalog, when the catalog lists this build (else empty)
#   RECOVERY_ZIP_SHA, RECOVERY_RAW_SHA   the pinned hashes; set only when the build is the tested one (else empty)
#
# "latest" asks Google's catalog. If the catalog cannot be read, the tested build is used and a warning says so.
_want="${RECOVERY_BUILD:-tested}"
[ "$_want" = tested ] && _want="$TESTED_BUILD"
case "$_want" in latest) ;; ''|*[!0-9]*) echo "RECOVERY_BUILD must be 'tested', 'latest' or a build number, not '$_want'"; exit 1 ;; esac
LATEST_BUILD=""; LATEST_ID=""; LATEST_ZIP_MD5=""
if _cat="$(python3 "$ROOT/scripts/recovery_catalog.py" ruby 2>/dev/null)" && [ -n "$_cat" ]; then
	eval "$_cat"      # LATEST_BUILD, LATEST_ID, LATEST_URL, LATEST_ZIP_MD5, LATEST_DATE
fi
if [ "$_want" = latest ]; then
	if [ -n "$LATEST_BUILD" ]; then
		_want="$LATEST_BUILD"
	else
		echo "warning: cannot read Google's recovery catalog; using the last tested build, $TESTED_BUILD" >&2
		_want="$TESTED_BUILD"
	fi
fi
RECOVERY_BUILD="$_want"
RECOVERY_URL="https://dl.google.com/device/recovery/ruby-user/$RECOVERY_BUILD/recovery.zip"
RECOVERY_ID="$RECOVERY_BUILD"; RECOVERY_ZIP_MD5=""
if [ "$RECOVERY_BUILD" = "$LATEST_BUILD" ]; then RECOVERY_ID="$LATEST_ID"; RECOVERY_ZIP_MD5="$LATEST_ZIP_MD5"; fi
RECOVERY_ZIP_SHA=""; RECOVERY_RAW_SHA=""
if [ "$RECOVERY_BUILD" = "$TESTED_BUILD" ]; then RECOVERY_ZIP_SHA="$TESTED_ZIP_SHA"; RECOVERY_RAW_SHA="$TESTED_RAW_SHA"; fi
unset _want _cat
