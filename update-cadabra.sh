#!/bin/bash
# update-cadabra.sh
# Updates the git-excluded runtime engines inside Cadabra.app (the native-chat V2,
# rebranded from V2/AIChat.app):
#   1. llama.cpp  - llama-server + its dylibs, from a GitHub release (the GGUF engine)
#   2. mlx-agent  - archived from source with xcodebuild, Release (the ACP agent + MLX engine)
#   3. pdfutil    - built from source with ./build.sh (the PDF MCP server)
#   4. replay     - built from source with xcodebuild (the local files/shell MCP server)
#   5. time-mcp   - built from source with make (the date and time MCP server)
#   6. packages   - the Python MCP server, pip-installed into Contents/Library/Packages
#   7. gguf-info  - built from Tools/gguf-info in this repository with swift build (Cadabra's
#                   GGUF header reader)
# Each of the four built tools comes from a sibling checkout when there is one (built as it
# is), and otherwise from the source of its newest version tag on GitHub.
# then codesigns the bundle and verifies the engines actually launch.
#
# Stage 6 absorbs what update-mcp-servers.py did as a separate manual step. Folding it in
# means one codesign pass instead of two (that script signed, then this one signed again)
# and it means the Python server cannot silently rot: generate_mcp_configs.py now PROBES
# every server at launch and drops any that fails to answer, so a stale or missing
# Packages dir no longer shows up as a broken server - it shows up as no server at all.
#
# Relationship to ./update-llama-cpp.sh: that script serves the V1 app (and Enoch), which
# renders its UI from llama.cpp's WebUI and therefore has to download and sed-patch
# bundle.js/bundle.css/index.html on every update. Cadabra has NO Contents/Resources/WebUI -
# the chat UI is native (ActionUI Chat element over ACP) - so ALL of that machinery is dead
# weight here and is deliberately absent rather than skipped by a flag. Cadabra also embeds
# mlx-agent, which V1 does not, so the two scripts do not converge.
#
# arm64 only: Cadabra runs only on Macs with Apple silicon (mlx-agent is Metal/MLX, and
# agent-vm's macOS guests need Apple silicon), so every engine is built and deployed for arm64
# alone, and the script refuses to run elsewhere.
#
# The bundle is Cadabra.app next to this script - NOT auto-globbed: the repo root also
# holds the V1 AIChat.app, which this script must never touch.

set -uo pipefail

# Applies to every invocation of the bundle's embedded interpreter in this script - the
# pip --version probe, pip install itself, and the post-codesign import checks.
#
# The app itself does NOT need this and must not set it: the OMC applet runtime exports
# PYTHONPYCACHEPREFIX (Abracode's setPythonPycachePrefixIfEmbedded), which redirects
# bytecode for the embedded interpreter out of the bundle entirely. Scripts INSIDE
# Contents/Resources/Scripts therefore run with caching already handled.
#
# Maintenance scripts like this one run outside that environment, so they get no such
# redirect and would write .pyc straight into Contents/Library. Before signing that
# silently bloats the sealed payload (40 stdlib cache directories, just from running
# `pip --version`); after signing it invalidates the seal and `codesign --verify` reports
# "a sealed resource is missing or invalid". pip's --no-compile does not help: that
# governs the packages being installed, not the interpreter's own stdlib caching.
export PYTHONDONTWRITEBYTECODE=1

RED=$(printf '\033[91m'); GREEN=$(printf '\033[92m')
YELLOW=$(printf '\033[93m'); RESET=$(printf '\033[0m')

VERSION="auto"
# The only architecture Cadabra ships. Still spelled out where builds take one: bare, pdfutil's
# build.sh would build a universal binary and llama.cpp publishes one archive per architecture.
ARCH="arm64"
SIGNING_IDENTITY="-"
AGENT_REPO="${AGENT_REPO:-}"
PDFUTIL_REPO="${PDFUTIL_REPO:-}"
REPLAY_REPO="${REPLAY_REPO:-}"
TIME_REPO="${TIME_REPO:-}"
DO_LLAMA="yes"
DO_AGENT="yes"
DO_PDFUTIL="yes"
DO_REPLAY="yes"
DO_TIME="yes"
DO_PACKAGES="yes"
DO_GGUF_INFO="yes"
# mlx-agent's SPM dependencies: "check" builds against the committed Package.resolved and says
# loudly when newer versions are out; "update" re-resolves to the newest allowed versions and
# builds with them, leaving the change to review and commit; "pinned" builds against the
# committed pins without looking (offline).
AGENT_PACKAGES="check"
AGENT_PACKAGES_NOTE=""
AGENT_CHECK_OUT=""   # the check's output, a mktemp file; global so cleanup can remove it
DO_BUILD="yes"
DO_CODESIGN="yes"
# "default" becomes yes or no after argument parsing: a clean install unless this run does
# not install packages at all (--skip-build, --skip-packages). An explicit --clean-packages
# or --no-clean-packages sets it outright.
CLEAN_PACKAGES="default"

# The Python MCP servers (one today, the search server). Two lists because the name pip installs is not the name that
# gets imported, and they must stay index-aligned.
#
# MCP_MODULES holds the module generate_mcp_configs.py actually LAUNCHES with
# `python3 -m`, which is not always the top-level package - the search server is started
# as duckduckgo_mcp_server.server. Verifying the package instead would be near-worthless:
# its __init__.py is 22 bytes of __version__ and imports nothing, so a broken dependency
# tree would pass. Importing the launched module pulls the real dependency graph in, and
# is safe to do because that module guards its entry point with `if __name__ ==
# "__main__"`, so nothing starts serving.
#
# Kept in sync with generate_mcp_configs.py - adding one here without teaching that
# script about it installs dead weight, and the reverse leaves a configured server with
# nothing to import.
MCP_PACKAGES=("duckduckgo-mcp-server")
MCP_MODULES=("duckduckgo_mcp_server.server")
[ "${#MCP_PACKAGES[@]}" -eq "${#MCP_MODULES[@]}" ] \
    || { echo "MCP_PACKAGES and MCP_MODULES must be index-aligned" >&2; exit 1; }
# bash 3.2 (which is what /bin/bash is on macOS) treats "${empty[@]}" as an unbound
# variable under `set -u`. The list is meant to be edited, so refuse it explicitly
# instead of dying with a confusing error three functions later.
[ "${#MCP_PACKAGES[@]}" -gt 0 ] \
    || { echo "MCP_PACKAGES is empty; use --skip-packages instead" >&2; exit 1; }

# Set by prepare(), the build paths by each tool's stage
ASSET_NAME=""; DOWNLOAD_URL=""; WORK_DIR=""; TARBALL=""; EXTRACT_DIR=""
AGENT_BUILD_DIR=""
AGENT_ARCHIVE=""
AGENT_BUNDLES_DIR=""
AGENT_RESOLVED=""
PDFUTIL_BUILD_BIN=""
REPLAY_BUILD_BIN=""
TIME_BUILD_DIR=""
TIME_BUILD_BIN=""
# Where the four tools' repositories are, and for a tool with no local checkout the version
# tag whose source is built instead (set by prepare) and the folder it is unpacked in.
GITHUB_BASE="https://github.com/abra-code"
AGENT_TAG=""; PDFUTIL_TAG=""; REPLAY_TAG=""; TIME_TAG=""
SOURCES_WORK_DIR=""
FETCHED_DIR=""
LLAMA_STATUS="skipped"; AGENT_STATUS="skipped"; PDFUTIL_STATUS="skipped"
REPLAY_STATUS="skipped"; TIME_STATUS="skipped"; PACKAGES_STATUS="skipped"
GGUF_INFO_STATUS="skipped"

SCRIPT_DIR="$(cd "$(/usr/bin/dirname "$0")" >/dev/null 2>&1 && pwd)"

fail() { echo "${RED}$*${RESET}" >&2; cleanup; exit 1; }

# latest_version_tag <repository>  ->  the newest version tag of that repository on GitHub, or
# nothing. A version tag is two or three numbers with or without a leading v (v2.2.2, 0.3.0,
# 0.3), compared as numbers (0.10.2 is newer than 0.9.11). Asked through git, which needs no
# API quota and no token, and never asks for a name on the terminal should a repository stop
# being public.
latest_version_tag() {
    GIT_TERMINAL_PROMPT=0 /usr/bin/git ls-remote --tags --refs "$GITHUB_BASE/$1" 2>/dev/null \
        | /usr/bin/sed -n -E 's|^[0-9a-f]+[[:space:]]+refs/tags/(v?[0-9]+(\.[0-9]+){1,2})$|\1|p' \
        | /usr/bin/awk '{ t = $0; sub(/^v/, "", t); n = split(t, part, "."); printf "%d.%d.%d %s\n", part[1], part[2], (n > 2 ? part[3] : 0), $0 }' \
        | /usr/bin/sort -t. -k1,1n -k2,2n -k3,3n \
        | /usr/bin/tail -1 | /usr/bin/cut -d' ' -f2
}

# tag_for_missing_repo <repository> <its --skip option>  ->  the tag to build for a tool with no
# local checkout. Called from prepare, before any stage runs, so no network or no tag stops the
# run before the long stages rather than in the middle of them.
tag_for_missing_repo() {
    echo "  No $1 checkout; resolving its newest version on GitHub..." >&2
    local _tag="$(latest_version_tag "$1")"
    [ -n "$_tag" ] \
        || fail "Could not find a version tag of $1 at $GITHUB_BASE/$1 - no network, or no tag there. Clone it beside this repository, or re-run with $2."
    printf '%s\n' "$_tag"
}

# fetch_tagged_source <repository> <tag> <a file or folder its source must have>  ->  sets
# FETCHED_DIR to the tag's source, downloaded from GitHub and unpacked in this run's temporary
# folder (removed by cleanup). GitHub's archive of a tag unpacks into <repository>-<tag
# without the v>. The tag comes from latest_version_tag, so it is digits, dots and a v.
fetch_tagged_source() {
    if [ -z "$SOURCES_WORK_DIR" ]; then
        SOURCES_WORK_DIR="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/update-cadabra-src.XXXXXX")" || fail "mktemp failed"
    fi
    local _url="$GITHUB_BASE/$1/archive/refs/tags/$2.tar.gz"
    local _tarball="$SOURCES_WORK_DIR/$1-$2.tar.gz"
    echo "  Downloading $_url"
    /usr/bin/curl -L --fail --show-error --silent -o "$_tarball" "$_url" \
        || fail "Could not download $1 $2 from $_url"
    /usr/bin/tar -xzf "$_tarball" -C "$SOURCES_WORK_DIR" \
        || fail "Could not unpack $_tarball"
    FETCHED_DIR="$SOURCES_WORK_DIR/$1-${2#v}"
    [ -e "$FETCHED_DIR/$3" ] \
        || fail "The $1 $2 archive did not unpack into $(/usr/bin/basename "$FETCHED_DIR") with $3 in it."
}

# check_tagged_version <program name> <tag> <built program>  ->  a tagged source must build the
# version its tag names: a tag put on the wrong commit would otherwise ship under the right name.
# Run from the program's own folder, as it is run in the bundle.
check_tagged_version() {
    local _built="$( cd "$(/usr/bin/dirname "$3")" && "./$(/usr/bin/basename "$3")" --version 2>/dev/null | /usr/bin/head -1 )"
    [ "$_built" = "$1 ${2#v}" ] \
        || fail "The source tagged $2 built \"${_built:-<no output>}\", not $1 ${2#v}."
}

# keep_bundled <program name> <its path in the bundle>  ->  --skip-build for a tool with no local
# checkout: there is no build product to reuse (a tag's source is built in a temporary folder),
# so the program already in the bundle stays.
keep_bundled() {
    [ -x "$2" ] || fail "No $1 at $2 (drop --skip-build to download and build it)."
    echo "  --skip-build: keeping the $1 already in the bundle"
    echo
}

# plan_line <do> <repo> <tag>  ->  what prepare's summary says a tool is built from.
plan_line() {
    if [ "$1" != "yes" ]; then
        printf '%s\n' "<skipped>"
    elif [ -n "$2" ]; then
        printf '%s\n' "$2$([ "$DO_BUILD" = no ] && echo " (no rebuild)")"
    elif [ "$DO_BUILD" = "yes" ]; then
        printf '%s\n' "$3 from GitHub"
    else
        printf '%s\n' "the one already in the bundle (no download, no rebuild)"
    fi
}

# PIDs of processes running the agent-vm an earlier build left in this bundle: box supervisors
# (agent-vm box serve, which outlive Cadabra on purpose), image builds and exec clients.
# Matched on the executable file itself (lsof -d txt: the processes that run it as their
# program), never by name, so any other agent-vm is not counted. Not by command line either:
# agent-vm starts every box supervisor with a bare "agent-vm" as argv[0], so ps shows no path
# for exactly the processes this has to find.
# lsof exits 1 both when nothing matches and when it fails, so it first has to see this
# script's own process; if it cannot, this returns 1 and the caller refuses rather than assume
# that nothing is running.
agentvm_running_pids() {
    local _self="$(/usr/sbin/lsof -a -p $$ -d txt -F p 2>/dev/null)"
    [ -n "$_self" ] || return 1
    local _pids="$(/usr/sbin/lsof -t -a -d txt -- "$AGENTVM_BIN" 2>/dev/null)"
    local _pid
    for _pid in $_pids; do
        printf '%s ' "$_pid"
    done
}

# Pinned to Cadabra.app: the repo root also holds the V1 AIChat.app, so a *.app glob
# would grab the wrong bundle.
APP_BUNDLE="$SCRIPT_DIR/Cadabra.app"
[ -d "$APP_BUNDLE" ] || { echo "${RED}No Cadabra.app found in $SCRIPT_DIR${RESET}"; exit 1; }

INSTALL_DIR="$APP_BUNDLE/Contents/Support/Llama.cpp"
MLX_DIR="$APP_BUNDLE/Contents/Support/MLX"
PDFUTIL_BIN="$APP_BUNDLE/Contents/Support/pdfutil"
REPLAY_BIN="$APP_BUNDLE/Contents/Support/replay"
TIME_BIN="$APP_BUNDLE/Contents/Support/time-mcp"
GGUF_INFO_BIN="$APP_BUNDLE/Contents/Support/gguf-info"
GGUF_INFO_SOURCE="$SCRIPT_DIR/Tools/gguf-info"
# Where Cadabra builds before this one kept agent-vm. Cadabra runs the installed
# ~/.local/bin/agent-vm now; prepare removes this folder when an earlier build left it.
AGENTVM_DIR="$APP_BUNDLE/Contents/Support/AgentVM"
AGENTVM_BIN="$AGENTVM_DIR/agent-vm"

# The Python tier lives under Contents/Library, not Contents/Support: Support holds the
# native engines this script builds, Library holds the embedded interpreter and the
# packages tier.
#
# BUNDLED_PYTHON is installed by AppletBuilder, not by this script - `appletbuilder
# create --python` for a new applet, `appletbuilder build --update-python` to refresh an
# existing one. Stage 5 therefore checks for it and points at that tool rather than
# falling back to the system python, whose site-packages would not travel with the app.
#
# Packages go in Contents/Library/Packages and never in the runtime's own site-packages:
# AppletBuilder replaces Contents/Library/Python wholesale when it updates the runtime,
# which would wipe anything installed inside it, whereas Packages/ survives. OMC also
# prepends Packages/ to PYTHONPATH for every handler, so it is the supported location.
PYTHON_DIR="$APP_BUNDLE/Contents/Library/Python"
BUNDLED_PYTHON="$PYTHON_DIR/bin/python3"
PACKAGES_DIR="$APP_BUNDLE/Contents/Library/Packages"
# Where a clean install builds the new tree before swapping it in. Kept beside the live
# directory so the swap is a rename rather than a 44 MB copy across filesystems, and
# swept by codesign_app so an interrupted run can never seal a duplicate into the bundle.
PACKAGES_STAGING="$APP_BUNDLE/Contents/Library/Packages.staging"
# Written into the staging dir only once the install AND the strip have both succeeded.
# Its presence is the sole signal that a staging tree is complete and safe to swap in.
STAGING_SENTINEL=".install-complete"
# Files OMC's AppletBuilder installs into Packages beside pip's output: the omc and
# actionui_remote Python modules and the ActionUI remote shell clients. A clean install
# replaces the whole directory, so carry_over_omc_files copies these from the live tree into
# the staged one. Installing and updating them stays AppletBuilder's job
# (update_python_packages and update_shell_clients in lib.build.sh overwrite them on every
# applet build). The names are read from AppletBuilder's own Contents/Library/Packages,
# the directory those functions copy from, so a file OMC adds later is kept without editing
# this script; this list is the fallback when no OMC checkout sits beside this repo.
OMC_PACKAGES_FALLBACK="omc.py actionui_remote.py actionui_remote.sh actionui_remote.zsh actionui_remote_escape.awk actionui_remote_walk.awk"

show_help() {
    cat <<EOF
Usage: $0 [OPTIONS]

Updates the runtime engines in $(/usr/bin/basename "$APP_BUNDLE"):
  llama.cpp -> Contents/Support/Llama.cpp/   (downloaded release, no WebUI - Cadabra is native)
  mlx-agent -> Contents/Support/MLX/         (from source, xcodebuild archive, Release)
  pdfutil   -> Contents/Support/pdfutil      (built from source with ./build.sh)
  replay    -> Contents/Support/replay       (built from source with xcodebuild)
  time-mcp  -> Contents/Support/time-mcp     (built from source with make)
  packages  -> Contents/Library/Packages     (pip install with the bundle's own python3)

Options:
  --version=VERSION   llama.cpp build tag (e.g. b8797), or:
                        auto     the newest official release (default; upstream tags these
                                 vX.Y.Z and points them at the build carrying the binaries)
                        nightly  the newest build, released or not
  --identity=CERT     codesign identity (default: - for ad-hoc)
  --agent-repo=PATH   mlx-agent repo (default: ../mlx-agent sibling checkout)
  --pdfutil-repo=PATH pdfutil repo (default: ../pdfutil sibling checkout)
  --replay-repo=PATH  replay repo (default: ../replay sibling checkout)
  --time-repo=PATH    time-mcp repo (default: ../time-mcp sibling checkout)
                      A checkout is built as it is. A tool with no checkout is built from
                      the source of its newest version tag, downloaded from GitHub.
  --skip-llama        leave llama.cpp untouched
  --skip-agent        leave mlx-agent untouched
  --skip-pdfutil      leave pdfutil untouched
  --skip-replay       leave replay untouched
  --skip-time         leave time-mcp untouched
  --skip-packages     leave the Python MCP packages untouched
  --skip-gguf-info    leave gguf-info (the GGUF header reader, Tools/gguf-info) untouched
  --clean-packages    reinstall Contents/Library/Packages from scratch, dropping orphaned
                      packages and old versions' metadata (the default; OMC's own modules
                      are kept)
  --no-clean-packages upgrade the installed packages in place instead (faster; leaves
                      whatever pip stops needing behind)
  --update-agent-packages
                      re-resolve mlx-agent's SPM dependencies to the newest versions its
                      project.yml allows and build with them; the new Package.resolved is
                      left in the mlx-agent repo to test, review and commit. Without this
                      flag mlx-agent is built against its committed Package.resolved, and a
                      check says (in its output and in the summary) when newer versions are out
  --skip-agent-package-check
                      build against the committed Package.resolved without checking for
                      newer versions (offline); --skip-agent-package-update is the old name.
                      A version built from GitHub's source never checks or updates
  --skip-build        deploy the existing build products without rebuilding (a tool
                      without a checkout: keep the one already in the bundle)
  --skip-codesign     do not codesign
  --help              show this message

Examples:
  ./update-cadabra.sh
  ./update-cadabra.sh --version=b8797
  ./update-cadabra.sh --version=nightly            # newest build instead of the latest release
  ./update-cadabra.sh --skip-llama                 # rebuild + redeploy the agent + MCP servers
  ./update-cadabra.sh --skip-agent                 # refresh llama.cpp + the MCP servers
  ./update-cadabra.sh --skip-llama --skip-agent    # rebuild + redeploy just the MCP servers
  ./update-cadabra.sh --skip-llama --skip-agent --skip-pdfutil   # just replay, time-mcp + packages
  ./update-cadabra.sh --skip-llama --skip-agent --skip-pdfutil --skip-replay --skip-time   # just the packages
EOF
    exit 0
}

while [ $# -gt 0 ]; do
    case "$1" in
        --help) show_help ;;
        --version=*) VERSION="${1#*=}" ;;
        --version) shift; VERSION="${1:-}" ;;
        --identity=*) SIGNING_IDENTITY="${1#*=}" ;;
        --identity) shift; SIGNING_IDENTITY="${1:-}" ;;
        --agent-repo=*) AGENT_REPO="${1#*=}" ;;
        --agent-repo) shift; AGENT_REPO="${1:-}" ;;
        --pdfutil-repo=*) PDFUTIL_REPO="${1#*=}" ;;
        --pdfutil-repo) shift; PDFUTIL_REPO="${1:-}" ;;
        --replay-repo=*) REPLAY_REPO="${1#*=}" ;;
        --replay-repo) shift; REPLAY_REPO="${1:-}" ;;
        --time-repo=*) TIME_REPO="${1#*=}" ;;
        --time-repo) shift; TIME_REPO="${1:-}" ;;
        --skip-llama) DO_LLAMA="no" ;;
        --skip-agent) DO_AGENT="no" ;;
        --skip-pdfutil) DO_PDFUTIL="no" ;;
        --skip-replay) DO_REPLAY="no" ;;
        --skip-time) DO_TIME="no" ;;
        --skip-packages) DO_PACKAGES="no" ;;
        --skip-gguf-info) DO_GGUF_INFO="no" ;;
        --clean-packages) CLEAN_PACKAGES="yes" ;;
        --no-clean-packages) CLEAN_PACKAGES="no" ;;
        --update-agent-packages) AGENT_PACKAGES="update" ;;
        --skip-agent-package-check|--skip-agent-package-update) AGENT_PACKAGES="pinned" ;;
        --skip-build) DO_BUILD="no" ;;
        --skip-codesign) DO_CODESIGN="no" ;;
        *) echo "Unknown option: $1"; show_help ;;
    esac
    shift
done

# Refuse contradictory combinations rather than silently honouring one of them: with
# --skip-build the packages stage reuses what is deployed and never runs pip, so
# --clean-packages would be quietly discarded and the user would be told "reusing
# existing packages" after asking for a wipe-and-reinstall.
if [ "$CLEAN_PACKAGES" = "yes" ]; then
    [ "$DO_BUILD" = "yes" ] \
        || { echo "${RED}--clean-packages cannot be combined with --skip-build: a clean install has to run pip.${RESET}" >&2; exit 1; }
    [ "$DO_PACKAGES" = "yes" ] \
        || { echo "${RED}--clean-packages cannot be combined with --skip-packages.${RESET}" >&2; exit 1; }
fi
# The default is not a request, so it follows the stages instead of tripping the refusal
# above: a run that installs no packages simply does not clean them.
if [ "$CLEAN_PACKAGES" = "default" ]; then
    if [ "$DO_BUILD" = "yes" ] && [ "$DO_PACKAGES" = "yes" ]; then
        CLEAN_PACKAGES="yes"
    else
        CLEAN_PACKAGES="no"
    fi
fi

cleanup() {
    # Only ever remove the mktemp dir this run created; never an inherited/empty value.
    if [ -n "$WORK_DIR" ] && [ -d "$WORK_DIR" ]; then
        /bin/rm -rf "$WORK_DIR"
    fi
    if [ -n "$SOURCES_WORK_DIR" ] && [ -d "$SOURCES_WORK_DIR" ]; then
        /bin/rm -rf "$SOURCES_WORK_DIR"
    fi
    if [ -n "$AGENT_CHECK_OUT" ] && [ -f "$AGENT_CHECK_OUT" ]; then
        /bin/rm -f "$AGENT_CHECK_OUT"
    fi
}

# llama.cpp changed its release scheme in August 2026. The macOS binaries still ship on the
# bNNNN build tags under unchanged asset names, but those tags are now all marked prerelease,
# and /releases/latest resolves to an official semver release (v0.3.0 as of this writing)
# whose only asset is nightly-tag.txt, naming the build the release was cut from. Reading a
# bNNNN tag straight off /releases/latest therefore matches nothing - that is what broke
# detection. Resolving "latest" is now two hops.
#
# We deliberately follow the official release rather than the head of the build list, and
# never silently fall back from one to the other: an unresolvable release is an error the
# caller has to answer, because quietly installing the newest untagged build is exactly the
# behavior the official releases exist to end. VERSION=nightly opts into that head build.

# Echoes the tag_name of the newest official (non-prerelease) release, or nothing.
latest_release_tag() {
    local _json="$(/usr/bin/curl -s --fail --max-time 10 \
        "https://api.github.com/repos/ggml-org/llama.cpp/releases/latest" 2>/dev/null)"
    # grep -o emits its matches in document order, so head -1 is the first tag_name in the
    # document whether or not the JSON is pretty-printed. A greedy sed would instead collapse
    # a minified (single-line) document down to its LAST occurrence.
    local _tag="$(echo "$_json" \
        | /usr/bin/grep -oE '"tag_name"[[:space:]]*:[[:space:]]*"[^"]+"' \
        | /usr/bin/head -1 | /usr/bin/sed -E 's/.*"([^"]+)"$/\1/')"
    if [ -n "$_tag" ]; then
        echo "$_tag"
        return 0
    fi

    # API unreachable or rate-limited (60 anonymous requests/hour): read the tag out of the
    # /releases/latest redirect instead, which is not rate-limited.
    local _redirect="$(/usr/bin/curl -s -I -o /dev/null -w '%{redirect_url}' --max-time 10 \
        "https://github.com/ggml-org/llama.cpp/releases/latest" 2>/dev/null)"
    echo "$_redirect" | /usr/bin/sed -n -E 's#.*/releases/tag/([^/?\#[:space:]]+)$#\1#p'
}

# Echoes the bNNNN build tag an official release points at, or nothing. $1 = release tag.
nightly_tag_of_release() {
    local _txt="$(/usr/bin/curl -sL --fail --max-time 10 \
        "https://github.com/ggml-org/llama.cpp/releases/download/$1/nightly-tag.txt" 2>/dev/null)"
    echo "$_txt" | /usr/bin/tr -d '[:space:]' | /usr/bin/grep -oE '^b[0-9]+$'
}

# Echoes the newest bNNNN tag in the releases list (build tags are prereleases now, so the
# list is the only place they appear). The list is newest-first.
newest_build_tag() {
    local _json="$(/usr/bin/curl -s --fail --max-time 15 \
        "https://api.github.com/repos/ggml-org/llama.cpp/releases?per_page=30" 2>/dev/null)"
    # Document order via grep -o, as in latest_release_tag: with a greedy sed, a minified
    # response would silently yield the OLDEST build in the page instead of the newest.
    echo "$_json" \
        | /usr/bin/grep -oE '"tag_name"[[:space:]]*:[[:space:]]*"b[0-9]+"' \
        | /usr/bin/head -1 | /usr/bin/grep -oE 'b[0-9]+'
}

detect_latest_version() {
    local _tag
    if [ "$VERSION" = "nightly" ]; then
        echo "  Detecting newest llama.cpp build..."
        _tag="$(newest_build_tag)"
        [ -n "$_tag" ] \
            || fail "No bNNNN tag in the llama.cpp releases list - github.com unreachable, or the API rate-limited this host. Specify --version=bNNNN explicitly."
        VERSION="$_tag"
        echo "    newest build: $VERSION"
        return 0
    fi

    echo "  Detecting latest llama.cpp release..."
    local _release="$(latest_release_tag)"
    [ -n "$_release" ] \
        || fail "Could not read a tag from github.com/ggml-org/llama.cpp/releases/latest - unreachable, or the API rate-limited this host. Specify --version=bNNNN explicitly."

    case "$_release" in
        b|b*[!0-9]*)
            # b-prefixed but not a bare build number (say b10-rc1): a release tag, not a
            # build tag. Fall through to the nightly-tag.txt hop rather than build a URL.
            ;;
        b[0-9]*)
            # Upstream tagging official releases bNNNN directly (the pre-v0.1.2 scheme).
            VERSION="$_release"
            echo "    latest release: $VERSION"
            return 0
            ;;
    esac

    _tag="$(nightly_tag_of_release "$_release")"
    [ -n "$_tag" ] \
        || fail "Release $_release has no readable nightly-tag.txt, so the build tag carrying the macOS binaries is unknown - the release scheme has changed again. Check https://github.com/ggml-org/llama.cpp/releases and pass --version=bNNNN, or --version=nightly for the newest build."
    VERSION="$_tag"
    echo "    latest release $_release -> build $VERSION"
}

# ── 0. Prepare ────────────────────────────────────────────────────────────────
prepare() {
    local _cand _running
    echo
    echo "==== Updating $(/usr/bin/basename "$APP_BUNDLE") ===="
    echo

    # Asked of the hardware rather than of uname -m, which says x86_64 in a Terminal running
    # under Rosetta on an Apple silicon Mac, where everything here still works.
    local apple_silicon="$(/usr/sbin/sysctl -n hw.optional.arm64 2>/dev/null)"
    [ "$apple_silicon" = "1" ] || fail "Cadabra is arm64 only: run this on a Mac with Apple silicon."

    if [ "$DO_LLAMA" = "yes" ]; then
        case "$VERSION" in
            auto|nightly) detect_latest_version ;;
        esac
        case "$VERSION" in
            b[0-9]*) ;;
            *) fail "Invalid --version: $VERSION (expected auto, nightly, or a build tag bNNNN)" ;;
        esac
        ASSET_NAME="llama-${VERSION}-bin-macos-${ARCH}.tar.gz"
        DOWNLOAD_URL="https://github.com/ggml-org/llama.cpp/releases/download/${VERSION}/${ASSET_NAME}"
        WORK_DIR="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/update-aichat.XXXXXX")" || fail "mktemp failed"
        TARBALL="$WORK_DIR/$ASSET_NAME"
        EXTRACT_DIR="$WORK_DIR/extracted"
    fi

    # THE FOUR BUILT TOOLS. Each is taken from a local checkout when there is one - the path
    # given, else ../<name> beside this repository (../../<name> is kept for checkouts still
    # laid out the pre-rebrand way, when this script lived one level deeper) - and built as it
    # is. Without a checkout, the source of the newest version tag is downloaded from GitHub
    # and built in a temporary folder; the tag is resolved here, the download is the stage's.
    # The paths that depend on where the source is are set by each stage.
    if [ "$DO_AGENT" = "yes" ]; then
        # mlx-agent (github.com/abra-code/mlx-agent, Apache 2.0), known by its Xcode PROJECT:
        # the repo has no Package.swift since it moved to an XcodeGen-generated project (Metal
        # shaders force xcodebuild anyway).
        if [ -z "$AGENT_REPO" ]; then
            for _cand in "$SCRIPT_DIR/../mlx-agent" "$SCRIPT_DIR/../../mlx-agent"; do
                [ -d "$_cand/mlx-agent.xcodeproj" ] && { AGENT_REPO="$(cd "$_cand" && pwd)"; break; }
            done
        fi
        if [ -n "$AGENT_REPO" ]; then
            [ -d "$AGENT_REPO/mlx-agent.xcodeproj" ] \
                || fail "No mlx-agent checkout at $AGENT_REPO (looked for mlx-agent.xcodeproj)."
            AGENT_REPO="$(cd "$AGENT_REPO" && pwd)"
        elif [ "$DO_BUILD" = "yes" ]; then
            AGENT_TAG="$(tag_for_missing_repo mlx-agent --skip-agent)" || { cleanup; exit 1; }
        fi
    fi

    if [ "$DO_PDFUTIL" = "yes" ]; then
        # pdfutil (github.com/abra-code/pdfutil, Apache 2.0), known by its build.sh: a
        # plain-swiftc build with no Xcode project and no Package.swift.
        if [ -z "$PDFUTIL_REPO" ]; then
            for _cand in "$SCRIPT_DIR/../pdfutil" "$SCRIPT_DIR/../../pdfutil"; do
                [ -f "$_cand/build.sh" ] && { PDFUTIL_REPO="$(cd "$_cand" && pwd)"; break; }
            done
        fi
        if [ -n "$PDFUTIL_REPO" ]; then
            [ -f "$PDFUTIL_REPO/build.sh" ] \
                || fail "No pdfutil checkout at $PDFUTIL_REPO (looked for build.sh)."
            PDFUTIL_REPO="$(cd "$PDFUTIL_REPO" && pwd)"
        elif [ "$DO_BUILD" = "yes" ]; then
            PDFUTIL_TAG="$(tag_for_missing_repo pdfutil --skip-pdfutil)" || { cleanup; exit 1; }
        fi
    fi

    if [ "$DO_REPLAY" = "yes" ]; then
        # replay (github.com/abra-code/replay, Apache 2.0), known by its Xcode PROJECT: the
        # repo does ship a Package.swift, but the xcodeproj is what this script builds.
        if [ -z "$REPLAY_REPO" ]; then
            for _cand in "$SCRIPT_DIR/../replay" "$SCRIPT_DIR/../../replay"; do
                [ -d "$_cand/replay.xcodeproj" ] && { REPLAY_REPO="$(cd "$_cand" && pwd)"; break; }
            done
        fi
        if [ -n "$REPLAY_REPO" ]; then
            [ -d "$REPLAY_REPO/replay.xcodeproj" ] \
                || fail "No replay checkout at $REPLAY_REPO (looked for replay.xcodeproj)."
            REPLAY_REPO="$(cd "$REPLAY_REPO" && pwd)"
        elif [ "$DO_BUILD" = "yes" ]; then
            REPLAY_TAG="$(tag_for_missing_repo replay --skip-replay)" || { cleanup; exit 1; }
        fi
    fi

    if [ "$DO_TIME" = "yes" ]; then
        # time-mcp (github.com/abra-code/time-mcp, Apache 2.0), known by its main source file.
        # It is built with its Makefile, which a checkout or a tag from before it replaced
        # CMake (version 0.1.0) does not have. Both are refused here, before any stage runs,
        # instead of failing after the long ones.
        if [ -z "$TIME_REPO" ]; then
            for _cand in "$SCRIPT_DIR/../time-mcp" "$SCRIPT_DIR/../../time-mcp"; do
                [ -f "$_cand/src/TimeTools.cpp" ] && { TIME_REPO="$(cd "$_cand" && pwd)"; break; }
            done
        fi
        if [ -n "$TIME_REPO" ]; then
            [ -f "$TIME_REPO/src/TimeTools.cpp" ] \
                || fail "No time-mcp checkout at $TIME_REPO (looked for src/TimeTools.cpp)."
            TIME_REPO="$(cd "$TIME_REPO" && pwd)"
            [ "$DO_BUILD" = "no" ] || [ -f "$TIME_REPO/Makefile" ] \
                || fail "The time-mcp checkout at $TIME_REPO has no Makefile: it is from before time-mcp was built with make. Update it (git pull), or re-run with --skip-time."
        elif [ "$DO_BUILD" = "yes" ]; then
            TIME_TAG="$(tag_for_missing_repo time-mcp --skip-time)" || { cleanup; exit 1; }
            [ "${TIME_TAG#v}" != "0.1.0" ] \
                || fail "time-mcp $TIME_TAG, its newest tagged version, is built with CMake, which this script no longer runs. Clone time-mcp beside this repository (its main branch is built with make), or re-run with --skip-time."
        fi
    fi

    # Cadabra no longer carries agent-vm: it runs the one AgentVM's package installs for the
    # user (~/.local/bin/agent-vm). An earlier build's Contents/Support/AgentVM is removed here,
    # before anything is signed, but not while a process runs its agent-vm: boxes started from
    # that Cadabra run it as their supervisor, and an image build takes agent-vm-guest from
    # beside it. Stopping them is left to the user; killing them from here would stop their
    # virtual machines uncleanly.
    if [ -d "$AGENTVM_DIR" ]; then
        if [ -e "$AGENTVM_BIN" ]; then
            _running="$(agentvm_running_pids)" \
                || fail "Could not list processes to check that no box runs from this bundle's old agent-vm (lsof failed)."
            [ -z "$_running" ] \
                || fail "This bundle's old agent-vm is running (PIDs: ${_running% }) - boxes started from Cadabra, or an image build. Stop the boxes ('$AGENTVM_BIN' box stop <name>) or let the build finish, then re-run."
        fi
        /bin/rm -rf "${AGENTVM_DIR:?}" || fail "Could not remove the old agent-vm folder $AGENTVM_DIR"
        echo "  ${YELLOW}Removed the old agent-vm folder${RESET} (Cadabra runs the installed ~/.local/bin/agent-vm now)"
    fi

    if [ "$DO_PACKAGES" = "yes" ]; then
        # Fail here rather than inside the stage: this is the one input the repo cannot
        # produce for you, so saying so before any building starts saves a full llama.cpp
        # download and two Xcode builds.
        [ -x "$BUNDLED_PYTHON" ] \
            || fail "No bundled interpreter at $BUNDLED_PYTHON. Install it with 'appletbuilder build \"$APP_BUNDLE\" --update-python' (AppletBuilder.app/Contents/Resources/Agents/appletbuilder), or re-run with --skip-packages."
        "$BUNDLED_PYTHON" -m pip --version >/dev/null 2>&1 \
            || fail "The bundled interpreter has no pip module; cannot install MCP packages. Re-run with --skip-packages."
    fi

    # Resolve a staging tree left by an interrupted --clean-packages run. Deliberately
    # OUTSIDE the DO_PACKAGES check: codesign_app runs regardless of --skip-packages, and
    # a stranded staging dir would otherwise be sealed into the bundle as a ~44 MB
    # duplicate of the whole package tree, .so files individually signed and all.
    #
    # The sentinel decides it, with no guessing. Present means pip and the strip both
    # finished and only the swap was missed, so the tree is complete and better than what
    # is live - swap it in. Absent means the install died partway, so it is junk and the
    # live packages were never touched - delete it. This is the payoff of staging over
    # rename-aside: with a backup there is no way to tell a complete copy from a
    # half-removed one, and the wrong guess destroys the good tree.
    if [ -d "$PACKAGES_STAGING" ]; then
        if [ -f "$PACKAGES_STAGING/$STAGING_SENTINEL" ]; then
            echo "  ${YELLOW}Completing an interrupted clean package install (staged tree is complete)${RESET}"
            swap_in_staged_packages
        else
            echo "  ${YELLOW}Discarding an incomplete staged package tree from an interrupted run${RESET}"
            /bin/rm -rf "${PACKAGES_STAGING:?}" || fail "Could not remove $PACKAGES_STAGING"
        fi
    fi

    echo "  App bundle : $APP_BUNDLE"
    echo "  llama.cpp  : $([ "$DO_LLAMA" = yes ] && echo "$VERSION" || echo "<skipped>")"
    # Spells out what happens to the SPM pins: the check and the update go to the network for
    # minutes, and the update changes a tracked file in a DIFFERENT repo.
    local agent_pins=""
    if [ "$DO_AGENT" = yes ] && [ -n "$AGENT_REPO" ] && [ "$DO_BUILD" = yes ]; then
        case "$AGENT_PACKAGES" in
            check) agent_pins=" (committed SPM pins; checks for newer versions)" ;;
            update) agent_pins=" (+ SPM update to the newest allowed versions)" ;;
            pinned) agent_pins=" (committed SPM pins, not checked)" ;;
        esac
    fi
    echo "  mlx-agent  : $(plan_line "$DO_AGENT" "$AGENT_REPO" "$AGENT_TAG")$agent_pins"
    echo "  pdfutil    : $(plan_line "$DO_PDFUTIL" "$PDFUTIL_REPO" "$PDFUTIL_TAG")"
    echo "  replay     : $(plan_line "$DO_REPLAY" "$REPLAY_REPO" "$REPLAY_TAG")"
    echo "  time-mcp   : $(plan_line "$DO_TIME" "$TIME_REPO" "$TIME_TAG")"
    echo "  packages   : $([ "$DO_PACKAGES" = yes ] && echo "${MCP_PACKAGES[*]}$([ "$CLEAN_PACKAGES" = yes ] && echo " (clean install)")" || echo "<skipped>")"
    echo "  gguf-info  : $(plan_line "$DO_GGUF_INFO" "$GGUF_INFO_SOURCE" "")"
    echo "  Codesign   : $([ "$DO_CODESIGN" = yes ] && echo "$SIGNING_IDENTITY" || echo "<skipped>")"
    echo
}

# ── 1. llama.cpp ──────────────────────────────────────────────────────────────
update_llama() {
    echo "==== llama.cpp $VERSION ($ARCH) ===="
    echo

    /bin/mkdir -p "$INSTALL_DIR" || fail "Could not create $INSTALL_DIR"

    echo "  Downloading $ASSET_NAME"
    /usr/bin/curl -L --fail --show-error --progress-bar -o "$TARBALL" "$DOWNLOAD_URL" \
        || fail "Download failed: $DOWNLOAD_URL"

    /bin/mkdir -p "$EXTRACT_DIR"
    /usr/bin/tar -xzf "$TARBALL" -C "$EXTRACT_DIR" || fail "Extraction failed"

    local found_binary
    found_binary=$(/usr/bin/find "$EXTRACT_DIR" -name "llama-server" ! -type d 2>/dev/null | head -1)
    [ -n "$found_binary" ] || fail "llama-server not found in the extracted archive"
    local src_dir
    src_dir="$(/usr/bin/dirname "$found_binary")"

    # Clear stale dylibs/LICENSEs so a prior version cannot linger beside the new one.
    # [ -e ] || [ -L ] catches dangling symlinks too ([ -e ] follows the link).
    local old
    for old in "$INSTALL_DIR"/*.dylib; do
        [ -e "$old" ] || [ -L "$old" ] || continue
        /bin/rm -f "$old"
    done
    for old in "$INSTALL_DIR"/LICENSE*; do
        [ -f "$old" ] || continue
        /bin/rm -f "$old"
    done

    echo "  Installing llama-server"
    /bin/cp "$src_dir/llama-server" "$INSTALL_DIR/llama-server"
    /bin/chmod +x "$INSTALL_DIR/llama-server"

    # Ship exactly what the binary asks for: only @rpath references need to travel with it,
    # system frameworks come from the OS.
    local required_dylibs
    required_dylibs=$(/usr/bin/otool -L "$src_dir/llama-server" \
        | /usr/bin/grep -oE '@rpath/[^ ]+\.dylib' | /usr/bin/sed 's|@rpath/||' | /usr/bin/sort -u)
    [ -n "$required_dylibs" ] || fail "otool -L found no @rpath dylibs - archive may be malformed"

    # Copies one dylib by name, then follows a symlink chain (libfoo.0.dylib ->
    # libfoo.0.9.11.dylib) so the whole chain lands intact.
    install_dylib() {
        local name="$1" src="$src_dir/$1" dest="$INSTALL_DIR/$1"
        [ -e "$src" ] || { echo "    ${RED}MISSING in archive: $name${RESET}"; return 1; }
        [ -e "$dest" ] && return 0   # already done (diamond-shaped symlink graphs)
        echo "    $name"
        /bin/cp -P "$src" "$dest"
        local target
        target=$(/usr/bin/readlink "$src" 2>/dev/null || echo "")
        [ -n "$target" ] && install_dylib "$target"
        return 0
    }

    echo "  dylibs (from otool -L, with symlink targets):"
    local install_ok="yes"
    local dylib_name
    while IFS= read -r dylib_name; do
        [ -z "$dylib_name" ] && continue
        install_dylib "$dylib_name" || install_ok="no"
    done <<EOF
$required_dylibs
EOF
    [ "$install_ok" = "yes" ] || fail "One or more required dylibs were missing from the archive"

    local license_path
    for license_path in "$src_dir"/LICENSE*; do
        [ -f "$license_path" ] || continue
        /bin/cp "$license_path" "$INSTALL_DIR/$(/usr/bin/basename "$license_path")"
    done

    LLAMA_STATUS="$VERSION"
    echo "  ${GREEN}Installed${RESET} llama.cpp $VERSION"
    echo
}

# ── 2. mlx-agent ──────────────────────────────────────────────────────────────

# mlx-agent's SPM dependencies. A release is built from the committed Package.resolved, so what
# ships is what was tested, and by default the newest allowed versions are resolved alongside and
# compared: when they differ, the check's banner and the final summary say so, so an update is never silent
# and gets tested before a release (--update-agent-packages). --update-agent-packages re-resolves
# and builds with the new versions.
#
# The work is mlx-agent's own tools/resolve_latest_packages.sh (--check for the comparison), shared with Interpreter's
# update script: every step in it dodges a trap of that repo's package graph (Package.resolved
# winning, stale build/SourcePackages checkouts winning - which once re-resolved ten packages
# DOWNWARD - and a project.yml range blocking a release), and two inline copies of that had
# already drifted apart. It backs up and restores the pins on failure or on a signal itself, and
# ends by listing any direct dependency whose newest release a version range still blocks.
# On success the update lands as a git diff in the mlx-agent repo - deliberately: Package.resolved
# is committed there so new versions get reviewed.

# INT/TERM/HUP/QUIT. An interrupted run removes its temporary folders: a tool built from a
# downloaded tag has its whole build tree there. Armed for the whole run (main). The mlx-agent
# package resolve needs nothing extra: the tool restores Package.resolved itself before it exits,
# and bash runs this handler only once that foreground child has finished.
interrupted() {
    echo >&2
    echo "${YELLOW}Interrupted${RESET}" >&2
    cleanup
    exit 130
}

# Newer versions than the committed pins: resolve them, list the differences, put the pins back.
# The list goes into AGENT_PACKAGES_NOTE for the summary, where it is the last thing on screen
# rather than scrolled away by the build. A check that cannot finish (offline, say) is said
# loudly but does not stop the build: the committed pins are what it builds either way.
check_agent_packages() {
    local tool="$AGENT_REPO/tools/resolve_latest_packages.sh"
    if [ ! -x "$tool" ]; then
        AGENT_PACKAGES_NOTE="could not check for newer SPM versions: no $tool"
        echo "  ${YELLOW}$AGENT_PACKAGES_NOTE${RESET}"
        return 0
    fi
    AGENT_CHECK_OUT="$(/usr/bin/mktemp "${TMPDIR:-/tmp}/update-cadabra-pins.XXXXXX")"
    if [ -z "$AGENT_CHECK_OUT" ] || [ ! -f "$AGENT_CHECK_OUT" ]; then
        AGENT_CHECK_OUT=""
        AGENT_PACKAGES_NOTE="could not check for newer SPM versions: mktemp failed"
        echo "  ${YELLOW}$AGENT_PACKAGES_NOTE${RESET}"
        return 0
    fi
    local out="$AGENT_CHECK_OUT"
    "$tool" --check | /usr/bin/tee "$out"
    local check_status=${PIPESTATUS[0]}
    if [ "$check_status" -gt 128 ]; then
        cleanup
        exit "$check_status"
    fi
    case "$check_status" in
        0) ;;
        3)
            local newer
            newer="$(/usr/bin/sed -n 's/^.*NEWER: /    /p' "$out")"
            AGENT_PACKAGES_NOTE="NEWER SPM VERSIONS ARE OUT; this build uses the committed ones:
$newer
  Test them before releasing: update-cadabra.sh --update-agent-packages (or mlx-agent's tools/resolve_latest_packages.sh), then commit Package.resolved in mlx-agent."
            ;;
        *)
            # A failed check normally put the pins back; one that could not (its message above
            # says how to recover) must not let the build resolve from scratch instead.
            [ -f "$AGENT_RESOLVED" ] \
                || fail "The package check could not put $AGENT_RESOLVED back (see its message above); stopping rather than building whatever a fresh resolve picks."
            AGENT_PACKAGES_NOTE="could not check for newer SPM versions (exit $check_status; see above); built with the committed ones"
            ;;
    esac
}

# Says loudly when the pins about to be built are not the committed ones: expected right after
# --update-agent-packages, a mistake in a release build.
note_uncommitted_agent_pins() {
    [ -d "$AGENT_REPO/.git" ] || [ -f "$AGENT_REPO/.git" ] || return 0
    local changed
    changed="$(/usr/bin/git -C "$AGENT_REPO" status --porcelain -- mlx-agent.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved 2>/dev/null)"
    [ -n "$changed" ] || return 0
    local line="Package.resolved in $AGENT_REPO has UNCOMMITTED changes; this build uses them. Commit them once tested."
    echo "  ${YELLOW}$line${RESET}"
    if [ -n "$AGENT_PACKAGES_NOTE" ]; then
        AGENT_PACKAGES_NOTE="$AGENT_PACKAGES_NOTE
$line"
    else
        AGENT_PACKAGES_NOTE="$line"
    fi
}

update_agent_packages() {
    local tool="$AGENT_REPO/tools/resolve_latest_packages.sh"
    [ -x "$tool" ] || fail "No $tool - update the mlx-agent checkout, or re-run without --update-agent-packages to build against the committed pins."
    "$tool"
    local resolve_status=$?
    # 128+N: interrupted. The tool has already restored the pins; stop here too rather than
    # build against whatever state an interrupted run might imply.
    if [ "$resolve_status" -gt 128 ]; then
        cleanup
        exit "$resolve_status"
    fi
    [ "$resolve_status" -eq 0 ] || fail "Re-resolving mlx-agent's packages failed (its message above says what became of Package.resolved). Re-run without --update-agent-packages to build against the committed pins."
}

update_agent() {
    echo "==== mlx-agent ===="
    echo

    if [ -z "$AGENT_REPO" ]; then
        if [ "$DO_BUILD" = "no" ]; then
            keep_bundled mlx-agent "$MLX_DIR/mlx-agent"
            AGENT_STATUS="reused"
            return 0
        fi
        fetch_tagged_source mlx-agent "$AGENT_TAG" mlx-agent.xcodeproj
        AGENT_REPO="$FETCHED_DIR"
        # A tagged version is built with the package versions it was tagged with.
        AGENT_PACKAGES="pinned"
    fi
    # An archive, not a plain build: an archive is what Xcode makes for distribution. A
    # plain build, in any configuration, gets com.apple.security.get-task-allow (a debugger
    # may attach), which the notary service refuses, and keeps its debug symbols in the
    # program. The archive holds the program alone, stripped, with its symbols beside it
    # in dSYMs.
    AGENT_ARCHIVE="$AGENT_REPO/build/mlx-agent.xcarchive"
    AGENT_BUILD_DIR="$AGENT_ARCHIVE/Products/usr/local/bin"
    # The resource bundles of the packages (the Metal library among them) are not installed
    # into the archive, since a command line tool has nowhere to hold them. The archive
    # build leaves them here, in its intermediate folder under -derivedDataPath.
    AGENT_BUNDLES_DIR="$AGENT_REPO/build/Build/Intermediates.noindex/ArchiveIntermediates/mlx-agent/IntermediateBuildFilesPath/UninstalledProducts/macosx"
    # The SPM pins for the Xcode project live here (there is no Package.swift in that
    # repo - see the header of mlx-agent/project.yml for why).
    AGENT_RESOLVED="$AGENT_REPO/mlx-agent.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"

    if [ "$DO_BUILD" = "yes" ]; then
        # MLX's Metal shaders need the Metal toolchain (a separate Xcode component). Without
        # it default.metallib never compiles and the agent aborts at runtime.
        /usr/bin/xcrun --find metal >/dev/null 2>&1 \
            || fail "Metal toolchain missing. Install once: xcodebuild -downloadComponent MetalToolchain"

        if [ "$AGENT_PACKAGES" = "update" ]; then
            update_agent_packages
        else
            # Without a Package.resolved the build below resolves from scratch - i.e. performs
            # exactly the upgrade the committed pins exist to prevent, and writes a new pin set on the
            # way past. Refuse rather than print the opposite of what is about to happen.
            # A tag's downloaded source: no flag was given and there is no git to restore from.
            [ -z "$AGENT_TAG" ] || [ -f "$AGENT_RESOLVED" ] \
                || fail "The mlx-agent $AGENT_TAG source has no Package.resolved, so the build would resolve its packages from scratch instead of using the versions the tag was made with. Clone mlx-agent beside this repository and build that, or re-run with --skip-agent."
            [ -f "$AGENT_RESOLVED" ] \
                || fail "There is no $AGENT_RESOLVED, so the build would resolve its packages from scratch instead of building the committed versions. Restore it (git -C '$AGENT_REPO' checkout -- mlx-agent.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved), or pass --update-agent-packages to resolve the newest versions on purpose."
            [ "$AGENT_PACKAGES" = "check" ] && check_agent_packages
            echo "  Building against the committed Package.resolved$([ -n "$AGENT_TAG" ] && echo " of $AGENT_TAG")"
        fi
        note_uncommitted_agent_pins

        # Release, not Debug: this binary ships inside the app, so it is built -O /
        # wholemodule. The configuration is passed explicitly rather than left to the
        # scheme's archive action, so a change in the scheme cannot change what ships.
        #
        # The old archive goes first: a build that fails must not leave the previous
        # program where the deploy step below would take it for the new one.
        /bin/rm -rf "$AGENT_ARCHIVE"
        echo "  Archiving (xcodebuild archive, Release - compiles the Metal shaders; never 'swift build')..."
        ( cd "$AGENT_REPO" && /usr/bin/xcodebuild \
            -project mlx-agent.xcodeproj \
            -scheme mlx-agent \
            -destination "platform=macOS,arch=$ARCH" \
            -derivedDataPath build \
            -configuration Release \
            -skipPackagePluginValidation \
            -skipMacroValidation \
            -archivePath "$AGENT_ARCHIVE" \
            archive ) 2>&1 | /usr/bin/grep -iE "error:|ARCHIVE (SUCCEEDED|FAILED)" | /usr/bin/tail -10
        [ "${PIPESTATUS[0]}" = 0 ] || fail "xcodebuild failed."
    else
        echo "  --skip-build: reusing existing build products"
    fi

    [ -x "$AGENT_BUILD_DIR/mlx-agent" ] \
        || fail "No archived mlx-agent at $AGENT_BUILD_DIR (drop --skip-build - note this deploys the product of xcodebuild archive, so a tree with only plain builds will not do)."
    [ -z "$AGENT_TAG" ] || check_tagged_version mlx-agent "$AGENT_TAG" "$AGENT_BUILD_DIR/mlx-agent"

    /bin/mkdir -p "$MLX_DIR" || fail "Could not create $MLX_DIR"
    /bin/cp -f "$AGENT_BUILD_DIR/mlx-agent" "$MLX_DIR/mlx-agent"
    /bin/chmod +x "$MLX_DIR/mlx-agent"

    # Prove the deployed binary IS the one just built. This has to happen HERE, before
    # codesigning: signing rewrites the signature blob in place, so afterwards the deployed
    # file legitimately differs from the build product and a byte-compare can never match.
    /usr/bin/cmp -s "$AGENT_BUILD_DIR/mlx-agent" "$MLX_DIR/mlx-agent" \
        || fail "Deployed mlx-agent differs from the build product - copy did not take."

    # The metallib bundle must travel with the binary it was built against; a stale one is a
    # runtime abort, so it is replaced wholesale rather than merged.
    local required_bundle="mlx-swift_Cmlx.bundle"
    [ -d "$AGENT_BUNDLES_DIR/$required_bundle" ] || fail "Required metallib bundle missing: $AGENT_BUNDLES_DIR/$required_bundle (the archive build's intermediate folder; if Xcode moved it, AGENT_BUNDLES_DIR needs the new place)"
    local b
    for b in "$required_bundle" swift-crypto_Crypto.bundle swift-transformers_Hub.bundle; do
        if [ -d "$AGENT_BUNDLES_DIR/$b" ]; then
            /bin/rm -rf "${MLX_DIR:?}/$b"
            /bin/cp -Rf "$AGENT_BUNDLES_DIR/$b" "$MLX_DIR/$b"
        fi
    done
    [ -f "$MLX_DIR/$required_bundle/Contents/Resources/default.metallib" ] \
        || fail "default.metallib not found after copy."
    [ -f "$AGENT_REPO/LICENSE" ] && /bin/cp -f "$AGENT_REPO/LICENSE" "$MLX_DIR/mlx-agent.LICENSE"

    AGENT_STATUS="deployed (archive, Release${AGENT_TAG:+, $AGENT_TAG})"
    echo "  ${GREEN}Deployed${RESET} mlx-agent + metallib"
    echo
}

# ── 3. pdfutil ────────────────────────────────────────────────────────────────
update_pdfutil() {
    echo "==== pdfutil ===="
    echo

    if [ -z "$PDFUTIL_REPO" ]; then
        if [ "$DO_BUILD" = "no" ]; then
            keep_bundled pdfutil "$PDFUTIL_BIN"
            PDFUTIL_STATUS="reused"
            return 0
        fi
        fetch_tagged_source pdfutil "$PDFUTIL_TAG" build.sh
        PDFUTIL_REPO="$FETCHED_DIR"
    fi
    # build.sh always writes the (single- or universal-arch) binary here.
    PDFUTIL_BUILD_BIN="$PDFUTIL_REPO/build/pdfutil"

    if [ "$DO_BUILD" = "yes" ]; then
        # build.sh is a plain `xcrun swiftc -O` build (zero third-party deps - only macOS
        # system frameworks), so no Metal/Xcode-project machinery is needed. Pass arm64:
        # bare, build.sh would build a universal binary. It ad-hoc signs its output, which the
        # bundle-wide codesign below overwrites anyway.
        echo "  Building (./build.sh $ARCH)..."
        ( cd "$PDFUTIL_REPO" && ./build.sh "$ARCH" ) 2>&1 | /usr/bin/tail -5
        [ "${PIPESTATUS[0]}" = 0 ] || fail "pdfutil build.sh failed."
    else
        echo "  --skip-build: reusing existing build product"
    fi

    [ -x "$PDFUTIL_BUILD_BIN" ] \
        || fail "No built pdfutil at $PDFUTIL_BUILD_BIN (build first, or drop --skip-build)."
    [ -z "$PDFUTIL_TAG" ] || check_tagged_version pdfutil "$PDFUTIL_TAG" "$PDFUTIL_BUILD_BIN"

    /bin/mkdir -p "$(/usr/bin/dirname "$PDFUTIL_BIN")" || fail "Could not create Support dir for pdfutil"
    /bin/cp -f "$PDFUTIL_BUILD_BIN" "$PDFUTIL_BIN"
    /bin/chmod +x "$PDFUTIL_BIN"

    # Prove the deployed binary IS the one just built - BEFORE codesigning, since signing
    # rewrites the signature blob in place and a byte-compare could never match afterwards
    # (same ordering rationale as update_agent).
    /usr/bin/cmp -s "$PDFUTIL_BUILD_BIN" "$PDFUTIL_BIN" \
        || fail "Deployed pdfutil differs from the build product - copy did not take."

    [ -f "$PDFUTIL_REPO/LICENSE" ] && /bin/cp -f "$PDFUTIL_REPO/LICENSE" "${PDFUTIL_BIN}.LICENSE"

    PDFUTIL_STATUS="deployed${PDFUTIL_TAG:+ ($PDFUTIL_TAG)}"
    echo "  ${GREEN}Deployed${RESET} pdfutil"
    echo
}

# ── 3b. replay ────────────────────────────────────────────────────────────────
update_replay() {
    echo "==== replay ===="
    echo

    if [ -z "$REPLAY_REPO" ]; then
        if [ "$DO_BUILD" = "no" ]; then
            keep_bundled replay "$REPLAY_BIN"
            REPLAY_STATUS="reused"
            return 0
        fi
        fetch_tagged_source replay "$REPLAY_TAG" replay.xcodeproj
        REPLAY_REPO="$FETCHED_DIR"
    fi
    # The project keeps SYMROOT inside the repo, so Release products land here.
    REPLAY_BUILD_BIN="$REPLAY_REPO/build/Release/replay"

    if [ "$DO_BUILD" = "yes" ]; then
        # The repo's own ./build.sh builds all four tools (replay, dispatch, fingerprint,
        # gate); only replay is bundled, so drive its scheme directly instead. ARCHS +
        # ONLY_ACTIVE_ARCH=NO pins the slice to arm64, the only architecture Cadabra ships.
        echo "  Building (xcodebuild -scheme replay -configuration Release, $ARCH)..."
        ( cd "$REPLAY_REPO" && /usr/bin/xcodebuild -project replay.xcodeproj -scheme replay \
            -configuration Release ARCHS="$ARCH" ONLY_ACTIVE_ARCH=NO build ) 2>&1 | /usr/bin/tail -5
        [ "${PIPESTATUS[0]}" = 0 ] || fail "replay xcodebuild failed."
    else
        echo "  --skip-build: reusing existing build product"
    fi

    [ -x "$REPLAY_BUILD_BIN" ] \
        || fail "No built replay at $REPLAY_BUILD_BIN (build first, or drop --skip-build)."
    [ -z "$REPLAY_TAG" ] || check_tagged_version replay "$REPLAY_TAG" "$REPLAY_BUILD_BIN"

    /bin/mkdir -p "$(/usr/bin/dirname "$REPLAY_BIN")" || fail "Could not create Support dir for replay"
    /bin/cp -f "$REPLAY_BUILD_BIN" "$REPLAY_BIN"
    /bin/chmod +x "$REPLAY_BIN"

    # Same pre-signing freshness proof as update_pdfutil: signing rewrites the signature
    # blob in place, so a byte-compare afterwards could never match.
    /usr/bin/cmp -s "$REPLAY_BUILD_BIN" "$REPLAY_BIN" \
        || fail "Deployed replay differs from the build product - copy did not take."

    [ -f "$REPLAY_REPO/LICENSE" ] && /bin/cp -f "$REPLAY_REPO/LICENSE" "${REPLAY_BIN}.LICENSE"
    # replay's recorder, which the Record a Pack window runs with the bundled Python.
    [ -f "$REPLAY_REPO/sandbox/sandbox-discover.py" ] \
        || fail "No sandbox/sandbox-discover.py in the replay checkout at $REPLAY_REPO."
    /bin/cp -f "$REPLAY_REPO/sandbox/sandbox-discover.py" "$APP_BUNDLE/Contents/Support/sandbox-discover.py" \
        || fail "Could not copy sandbox-discover.py into the bundle"

    REPLAY_STATUS="deployed${REPLAY_TAG:+ ($REPLAY_TAG)}"
    echo "  ${GREEN}Deployed${RESET} replay"
    echo
}

# ── 3c. time-mcp ──────────────────────────────────────────────────────────────
update_time() {
    echo "==== time-mcp ===="
    echo

    if [ -z "$TIME_REPO" ]; then
        if [ "$DO_BUILD" = "no" ]; then
            keep_bundled time-mcp "$TIME_BIN"
            TIME_STATUS="reused"
            return 0
        fi
        fetch_tagged_source time-mcp "$TIME_TAG" Makefile
        TIME_REPO="$FETCHED_DIR"
    fi
    # A build folder of this script's own inside build/, so a developer's own build there
    # (another architecture, a debug build) is neither used nor changed.
    TIME_BUILD_DIR="$TIME_REPO/build/cadabra"
    TIME_BUILD_BIN="$TIME_BUILD_DIR/time-mcp"

    if [ "$DO_BUILD" = "yes" ]; then
        # A plain C++ program with yyjson vendored: no Xcode project and no dependencies, built
        # with the make and the compiler that come with Xcode.
        # The architecture is passed because make would otherwise build for the machine
        # it runs on, which is the same today but is not this script's rule.
        echo "  Building (make, $ARCH)..."
        # The whole output goes to a log: make's last lines say only that it failed. The log
        # is shown on failure, since a temporary build folder goes when the script ends.
        /bin/mkdir -p "$TIME_BUILD_DIR" || fail "Could not create $TIME_BUILD_DIR"
        local time_log="$TIME_BUILD_DIR/update-cadabra.log"
        # The build folder is named from inside the checkout (make -C), not by its whole
        # path: make cannot work with a space in a file name, and the path may have one.
        /usr/bin/make -C "$TIME_REPO" BUILD_DIR="build/cadabra" ARCHS="$ARCH" time-mcp > "$time_log" 2>&1 \
            || { /usr/bin/tail -30 "$time_log"; fail "time-mcp build failed."; }
    else
        echo "  --skip-build: reusing existing build product"
    fi

    [ -x "$TIME_BUILD_BIN" ] \
        || fail "No built time-mcp at $TIME_BUILD_BIN (build first, or drop --skip-build)."
    [ -z "$TIME_TAG" ] || check_tagged_version time-mcp "$TIME_TAG" "$TIME_BUILD_BIN"

    /bin/mkdir -p "$(/usr/bin/dirname "$TIME_BIN")" || fail "Could not create Support dir for time-mcp"
    /bin/cp -f "$TIME_BUILD_BIN" "$TIME_BIN"
    /bin/chmod +x "$TIME_BIN"

    # Same pre-signing freshness proof as update_pdfutil.
    /usr/bin/cmp -s "$TIME_BUILD_BIN" "$TIME_BIN" \
        || fail "Deployed time-mcp differs from the build product - copy did not take."

    [ -f "$TIME_REPO/LICENSE" ] && /bin/cp -f "$TIME_REPO/LICENSE" "${TIME_BIN}.LICENSE"
    # yyjson is compiled into the program, and its license (MIT) asks for its notice to travel
    # with copies.
    [ -f "$TIME_REPO/vendor/yyjson/LICENSE" ] \
        && /bin/cp -f "$TIME_REPO/vendor/yyjson/LICENSE" "${TIME_BIN}.yyjson.LICENSE"

    TIME_STATUS="deployed${TIME_TAG:+ ($TIME_TAG)}"
    echo "  ${GREEN}Deployed${RESET} time-mcp"
    echo
}

# -- 3d. gguf-info -------------------------------------------------------------
# Cadabra's GGUF header reader: what a model is and needs, read from its header for every model
# the app lists (Tools/gguf-info/Sources/gguf-info/main.swift). Its source is in this repository,
# so there is no checkout to find and no tag to download.
update_gguf_info() {
    echo "==== gguf-info ===="
    echo

    # The build folder of SwiftPM's own, inside the package (git-ignored). --show-bin-path names
    # the product's folder without building.
    local build_dir="$GGUF_INFO_SOURCE/.build"
    if [ "$DO_BUILD" = "yes" ]; then
        echo "  Building (swift build, release, $ARCH)..."
        local gguf_log="$build_dir/update-cadabra.log"
        /bin/mkdir -p "$build_dir" || fail "Could not create $build_dir"
        /usr/bin/xcrun swift build -c release --arch "$ARCH" --package-path "$GGUF_INFO_SOURCE" \
            --scratch-path "$build_dir" > "$gguf_log" 2>&1
        local build_status=$?
        if [ "$build_status" -ne 0 ]; then
            /usr/bin/tail -30 "$gguf_log"
            fail "gguf-info build failed (the whole output is in $gguf_log)."
        fi
    else
        echo "  --skip-build: reusing existing build product"
    fi

    local bin_dir
    bin_dir="$(/usr/bin/xcrun swift build -c release --arch "$ARCH" --package-path "$GGUF_INFO_SOURCE" \
        --scratch-path "$build_dir" --show-bin-path 2>/dev/null)"
    local path_status=$?
    [ "$path_status" -eq 0 ] && [ -n "$bin_dir" ] || fail "swift build could not name the gguf-info build folder."
    local built="$bin_dir/gguf-info"
    [ -x "$built" ] || fail "No built gguf-info at $built (build first, or drop --skip-build)."

    /bin/mkdir -p "$(/usr/bin/dirname "$GGUF_INFO_BIN")" || fail "Could not create Support dir for gguf-info"
    # Removed first, not copied over: cp writes into the existing file, and a running reader
    # mapped from it would be killed (a signed executable changed in place).
    /bin/rm -f "$GGUF_INFO_BIN" || fail "Could not remove the old $GGUF_INFO_BIN"
    /bin/cp "$built" "$GGUF_INFO_BIN" || fail "Could not copy gguf-info into the bundle"
    /usr/bin/cmp -s "$built" "$GGUF_INFO_BIN" \
        || fail "Deployed gguf-info differs from the build product - copy did not take."

    GGUF_INFO_STATUS="deployed"
    echo "  ${GREEN}Deployed${RESET} gguf-info"
    echo
}

# ── 3e. Python MCP packages ───────────────────────────────────────────────────
update_packages() {
    echo "==== Python MCP packages ===="
    echo

    # --skip-build means "reuse what is already deployed" in every other stage; honour the
    # same reading here so a fast redeploy does not silently reach for the network.
    if [ "$DO_BUILD" = "no" ]; then
        [ -d "$PACKAGES_DIR" ] \
            || fail "No packages at $PACKAGES_DIR (install them first, or drop --skip-build)."
        echo "  --skip-build: reusing existing packages"
        PACKAGES_STATUS="reused"
        echo
        return 0
    fi

    echo "  Python   : $("$BUNDLED_PYTHON" --version 2>&1)"
    echo "  Target   : $PACKAGES_DIR"
    echo "  Packages : ${MCP_PACKAGES[*]}"
    echo

    # pip --target --upgrade never REMOVES anything, so a dir that has been upgraded across
    # dependency changes accumulates orphaned packages that are still importable and still
    # signed into the bundle, and it leaves the dist-info of every replaced version beside
    # the new one, where importlib.metadata may read the old version number. So the default
    # is a clean install; --no-clean-packages keeps the faster in-place upgrade.
    #
    # It builds the new tree in a STAGING directory and only swaps it in once the install
    # and the stripping have both succeeded. The obvious alternative - rename the live dir
    # aside, install in its place, move it back on failure - was written first and is a
    # trap: the "is there a backup?" state is not atomic, so a signal at the wrong moment
    # leaves a partially-removed backup that later gets mistaken for the good copy, and the
    # interrupt handler needed to delete the live tree before it could restore anything.
    # Every one of those windows is minutes long, because pip is network-bound.
    #
    # Staging inverts the risk: the live tree is untouched for the whole slow part, and the
    # only dangerous window is the final two renames, which take microseconds. Nothing has
    # to be restored on failure because nothing was taken away.
    local install_target="$PACKAGES_DIR"
    if [ "$CLEAN_PACKAGES" = "yes" ]; then
        # prepare() resolved any staging dir from an earlier run before we got here.
        /bin/rm -rf "${PACKAGES_STAGING:?}" || fail "Could not clear $PACKAGES_STAGING"
        install_target="$PACKAGES_STAGING"
        echo "  Clean install: building a fresh tree in $(/usr/bin/basename "$PACKAGES_STAGING")"
    fi

    /bin/mkdir -p "$install_target" || fail "Could not create $install_target"

    # --no-compile: .pyc files are regenerated on demand anyway, and baking them in both
    # inflates the signed payload and embeds absolute build-time paths.
    "$BUNDLED_PYTHON" -m pip install \
        --target "$install_target" \
        --no-compile --upgrade --no-input --disable-pip-version-check \
        "${MCP_PACKAGES[@]}" \
        || fail "pip install failed (network down, or a package no longer resolves).$([ "$CLEAN_PACKAGES" = yes ] && echo " The installed packages were left untouched.")"
    echo

    # Strip what should not be signed into the bundle: bytecode caches, pip's RECORD
    # manifests (they list files by hash and go stale the moment anything is stripped), and
    # the packages' own test suites. -prune stops find from descending into a directory it
    # is about to delete.
    echo "  Stripping __pycache__, RECORD, and test dirs..."
    /usr/bin/find "$install_target" -type d -name '__pycache__' -prune -exec /bin/rm -rf {} + 2>/dev/null
    /usr/bin/find "$install_target" -type f -name 'RECORD' -path '*.dist-info/*' -delete 2>/dev/null
    /usr/bin/find "$install_target" -type d \( -name tests -o -name test \) -prune -exec /bin/rm -rf {} + 2>/dev/null

    if [ "$CLEAN_PACKAGES" = "yes" ]; then
        # Before the sentinel, so a staged tree marked complete always has them.
        carry_over_omc_files "$PACKAGES_STAGING"

        # The sentinel is what makes recovery decidable. Written only after pip AND the
        # strip have succeeded, so prepare() can tell "complete tree waiting to be swapped
        # in" from "pip died halfway" without guessing - which is exactly the distinction
        # the rename-aside version could not make.
        : > "$PACKAGES_STAGING/$STAGING_SENTINEL" \
            || fail "Could not mark $PACKAGES_STAGING complete"
        swap_in_staged_packages
    fi

    PACKAGES_STATUS="installed"
    echo "  ${GREEN}Installed${RESET} ${MCP_PACKAGES[*]}"
    echo
}

# Copy OMC's own files (see OMC_PACKAGES_FALLBACK) from the live Packages into the staged
# tree, so a clean install replaces only what pip owns. Only files already present are
# copied: putting them there in the first place is AppletBuilder's job. A name pip has now
# installed too is a real import conflict, and it stops the run before the swap, with the
# live packages untouched.
carry_over_omc_files() { # <staging dir>
    local staging="$1"
    [ -d "$PACKAGES_DIR" ] || return 0

    local names="$OMC_PACKAGES_FALLBACK"
    local names_from="the built-in list"
    local ab_packages
    local listing
    local ls_rc
    for ab_packages in "$SCRIPT_DIR/../OMC/Distribution/AppletBuilder.app/Contents/Library/Packages" \
                       "$SCRIPT_DIR/../../OMC/Distribution/AppletBuilder.app/Contents/Library/Packages"; do
        [ -d "$ab_packages" ] || continue
        listing="$(/bin/ls "$ab_packages")"
        ls_rc=$?
        if [ "$ls_rc" -eq 0 ] && [ -n "$listing" ]; then
            names="$listing"
            names_from="$ab_packages"
        fi
        break
    done

    local kept=0
    local name
    local cp_rc
    for name in $names; do
        # A bytecode cache next to AppletBuilder's copies is not one of OMC's files, and
        # the strip above has already run on the staged tree.
        [ "$name" = "__pycache__" ] && continue
        [ -e "$PACKAGES_DIR/$name" ] || continue
        [ -e "$staging/$name" ] \
            && fail "pip installed $name, which is also an OMC file in Packages. One would shadow the other; resolve the conflict and rerun. The installed packages were left untouched."
        /bin/cp -Rp "$PACKAGES_DIR/$name" "$staging/$name"
        cp_rc=$?
        [ "$cp_rc" -eq 0 ] \
            || fail "Could not copy $name into $staging. The installed packages were left untouched."
        kept=$((kept + 1))
    done
    echo "  Kept $kept OMC file(s) from the live Packages (names from $names_from)"
}

# Replace the live packages with the completed staging tree. Split out because prepare()
# needs exactly this when a previous run was killed after the sentinel was written.
# Deliberately no trap: both renames are metadata-only, so the window where neither
# directory is in place is microseconds rather than the minutes a network install takes,
# and a kill inside it still leaves the staging tree with its sentinel for the next run.
swap_in_staged_packages() {
    /bin/rm -rf "${PACKAGES_DIR:?}" \
        || fail "Could not remove $PACKAGES_DIR to swap in the new packages. The complete new tree is at $PACKAGES_STAGING."
    /bin/mv "$PACKAGES_STAGING" "$PACKAGES_DIR" \
        || fail "Could not move $PACKAGES_STAGING into place. The complete new tree is still there - move it by hand."
    # Drop the marker only after the rename succeeded; removing it earlier would leave a
    # complete tree that the next run could no longer recognise as complete. A stray
    # zero-byte dotfile here would otherwise be signed into the bundle.
    /bin/rm -f "$PACKAGES_DIR/$STAGING_SENTINEL"
}

# ── 4. Codesign ───────────────────────────────────────────────────────────────
codesign_app() {
    echo "==== Codesigning ===="
    echo

    # Sweep stray bytecode out of every part of the bundle that Python touches, and do it
    # here rather than in update_packages so it runs no matter which stages were skipped.
    # Anything present now gets sealed in permanently.
    #
    # These caches never come from the app: the OMC runtime redirects them via
    # PYTHONPYCACHEPREFIX. They come from running the bundle's interpreter OUTSIDE that
    # environment - this script before the export above existed, a debugging session, a
    # test harness, someone poking at Contents/Library/Packages by hand. That is exactly
    # the kind of residue nobody notices until codesign seals it in, so sweep rather than
    # trust that no one ever did it.
    #
    # Two roots because the caches land in two different places: under Contents/Library
    # for the interpreter and the installed packages, and under Contents/Resources/Scripts
    # when a script there imports a SIBLING module, which puts the cache next to the
    # scripts rather than under Library at all.
    # prepare() resolves any staging tree before this runs, so reaching here with one is a
    # bug. Refuse rather than seal a ~44 MB duplicate of the package tree into the bundle.
    [ -e "$PACKAGES_STAGING" ] \
        && fail "$PACKAGES_STAGING still exists at signing time - refusing to seal a duplicate package tree into the bundle."

    # Contents/Library covers both PYTHON_DIR and PACKAGES_DIR in one walk; each root is
    # passed quoted so a bundle path containing spaces survives.
    local stale_pyc
    stale_pyc=$(/usr/bin/find "$APP_BUNDLE/Contents/Library" "$APP_BUNDLE/Contents/Resources/Scripts" \
        -type d -name '__pycache__' 2>/dev/null | /usr/bin/wc -l | /usr/bin/tr -d ' ')
    if [ "$stale_pyc" != "0" ]; then
        echo "  Removing $stale_pyc stray __pycache__ dir(s) before sealing"
        /usr/bin/find "$APP_BUNDLE/Contents/Library" "$APP_BUNDLE/Contents/Resources/Scripts" \
            -type d -name '__pycache__' -prune -exec /bin/rm -rf {} + 2>/dev/null
    fi

    # Tool residue: directories no part of this app ever creates, left behind when a shell or a
    # coding agent runs with its working directory INSIDE the bundle. `.claude` is the one that
    # has actually happened, repeatedly, and it is not a cosmetic problem: codesign refuses the
    # whole bundle with "bundle format unrecognized, invalid, or unsuitable ... In subcomponent:
    # .../.claude", which reads like a corrupt app rather than like an empty directory someone's
    # tooling dropped in Resources/Scripts.
    #
    # Swept across the WHOLE bundle, unlike __pycache__ above: this residue appears wherever a
    # command happened to be run, not in the two places Python writes. Add a name to the list
    # when a new tool leaves its own.
    local residue_dirs='.claude'
    local name stray
    for name in $residue_dirs; do
        stray=$(/usr/bin/find "$APP_BUNDLE" -type d -name "$name" 2>/dev/null | /usr/bin/wc -l | /usr/bin/tr -d ' ')
        if [ "$stray" != "0" ]; then
            echo "  Removing $stray stray $name dir(s) before sealing"
            /usr/bin/find "$APP_BUNDLE" -type d -name "$name" -prune -exec /bin/rm -rf {} + 2>/dev/null
        fi
    done

    # Anything else dot-prefixed is reported, not deleted. The next tool to leave residue here
    # will leave it under a name this script does not know, and a warning that names the path is
    # what turns the next "codesign says the bundle is invalid" into a one-line fix. Not fatal:
    # a signing run should not be blocked by a directory that might yet turn out to be legitimate.
    #
    # Contents/Library is excluded because pip-installed packages legitimately ship dot-dirs
    # (typer has a .agents), and this bundle signs today with them in place. A warning that fires
    # on every run is a warning nobody reads, which would defeat the point of having one.
    local unknown
    unknown=$(/usr/bin/find "$APP_BUNDLE" -path "$APP_BUNDLE/Contents/Library" -prune \
        -o -type d -name '.*' -print 2>/dev/null)
    if [ -n "$unknown" ]; then
        echo "  ${YELLOW}WARNING${RESET}: unexpected dot-directories inside the bundle - codesign may refuse it:"
        printf '    %s\n' $unknown
        echo "    If they are residue, delete them and add the name to residue_dirs in codesign_app()."
    fi

    # Beside this script at the repo root since the Cadabra rebrand; ../ is the
    # pre-rebrand location, kept as a fallback.
    local codesign_script="$SCRIPT_DIR/codesign_applet.sh"
    [ -f "$codesign_script" ] || codesign_script="$SCRIPT_DIR/../codesign_applet.sh"
    [ -f "$codesign_script" ] || fail "codesign_applet.sh not found at $codesign_script"
    "$codesign_script" "$APP_BUNDLE" "$SIGNING_IDENTITY" || fail "Codesigning failed"
    echo
}

# ── 5. Verify ─────────────────────────────────────────────────────────────────
verify() {
    echo "==== Verifying ===="
    echo

    if [ "$DO_LLAMA" = "yes" ]; then
        local server="$INSTALL_DIR/llama-server"
        [ -x "$server" ] || fail "llama-server missing after install"
        local version_out
        version_out=$("$server" --version 2>&1 | head -1 || echo "")
        [ -n "$version_out" ] || fail "llama-server --version produced no output - dylib load failure?"
        echo "  llama-server: $version_out"
        # --help exercises the full dylib load; only the exit code matters.
        "$server" --help >/dev/null 2>&1 || fail "llama-server --help failed - possible dylib load failure"
        echo "  ${GREEN}OK${RESET} llama-server launches"
    fi

    if [ "$DO_AGENT" = "yes" ]; then
        # Freshness is already proven by the cmp in update_agent, which runs BEFORE signing.
        # What is left to prove here is that the binary still loads once signed - i.e. the
        # signature and the metallib bundle beside it agree.
        #
        # --version reports what was actually deployed (the same string the agent puts in its
        # ACP agentInfo), so the log names a version rather than just "deployed". It answers
        # before any model, config or MLX work, so anything other than a version means the
        # process did not get that far - which is exactly what a post-signing probe isolates.
        #
        # stderr is DISCARDED, not merged: dyld writes "Library not loaded: ..." there and
        # exits nonzero, so a `2>&1` capture would be non-empty and a mere -n test would
        # report a load failure as the version. The answer is matched for shape instead.
        local agent_version="$( cd "$MLX_DIR" && ./mlx-agent --version 2>/dev/null | /usr/bin/head -1 )"
        case "$agent_version" in
            "mlx-agent "*) ;;
            *) fail "mlx-agent --version did not report a version (got: \"${agent_version:-<no output>}\") - a metallib/dylib load failure, or a broken signature." ;;
        esac
        echo "  mlx-agent: $agent_version"
        # --help additionally exercises the full startup path; only the exit code matters.
        ( cd "$MLX_DIR" && ./mlx-agent --help >/dev/null 2>&1 ) \
            || fail "mlx-agent --help failed - a metallib/dylib load failure, or a broken signature."
        echo "  ${GREEN}OK${RESET} mlx-agent launches (post-signing)"
    fi

    if [ "$DO_PDFUTIL" = "yes" ]; then
        # Freshness is already proven by the cmp in update_pdfutil (pre-signing). What is
        # left to prove is that the binary still loads once signed. --version is a full
        # process launch that exits 0.
        local pdfutil_version
        pdfutil_version=$("$PDFUTIL_BIN" --version 2>&1 | head -1 || echo "")
        [ -n "$pdfutil_version" ] || fail "pdfutil --version produced no output - load failure or broken signature?"
        echo "  pdfutil: $pdfutil_version"
        echo "  ${GREEN}OK${RESET} pdfutil launches (post-signing)"
    fi

    if [ "$DO_REPLAY" = "yes" ]; then
        # Freshness is proven by the cmp in update_replay (pre-signing); this proves the
        # binary still loads once signed.
        local replay_version
        replay_version=$("$REPLAY_BIN" --version 2>&1 | head -1 || echo "")
        [ -n "$replay_version" ] || fail "replay --version produced no output - load failure or broken signature?"
        echo "  replay: $replay_version"
        # replay is bundled for ONE job - being Cadabra's local files/shell MCP server - and
        # the app derives its permission prompts from the annotations in this reply, so a
        # binary that cannot answer tools/list is useless even if it launches.
        #
        # Capture the output and match the STRING rather than piping into grep. Two traps
        # avoided, both of which would report a healthy replay as broken:
        #   - `grep -c` prints 0 AND exits 1 on no-match, so a `|| echo 0` fallback captures
        #     "0\n0" and a numeric test then errors out instead of comparing.
        #   - `grep -q` exits the moment it matches, so replay takes SIGPIPE on anything it
        #     writes afterwards and exits 141; with `set -o pipefail` that 141 becomes the
        #     pipeline's status and the success path is never taken. Harmless only while
        #     tools/list stays under the pipe buffer, which is not a property worth relying on.
        # perl's alarm bounds the run: replay exits on stdin EOF today, but an MCP server
        # that answers and then lingers is exactly what the launch-path probe was rewritten
        # to survive, and this script should not be the thing that hangs instead.
        local tools_out
        tools_out=$(printf '%s\n' \
            '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"update-cadabra","version":"1"}}}' \
            '{"jsonrpc":"2.0","method":"notifications/initialized","params":{}}' \
            '{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}' \
            | /usr/bin/perl -e 'alarm 20; exec @ARGV or exit 127' \
              "$REPLAY_BIN" --mcp-server --allow-write "${TMPDIR:-/tmp}" 2>/dev/null)
        case "$tools_out" in
            *'"readOnlyHint"'*) ;;
            *) fail "replay answered no annotated tools/list - the MCP server mode is broken, it hung, or this build predates tool annotations." ;;
        esac
        echo "  ${GREEN}OK${RESET} replay launches and serves annotated tools (post-signing)"
    fi

    if [ "$DO_TIME" = "yes" ]; then
        local time_version
        time_version=$("$TIME_BIN" --version 2>&1 | head -1 || echo "")
        case "$time_version" in
            "time-mcp "*) ;;
            *) fail "time-mcp --version did not report a version (got: \"${time_version:-<no output>}\") - load failure or broken signature?" ;;
        esac
        echo "  time-mcp: $time_version"
        # The app takes the server's tools from tools/list and never asks before a tool
        # marked read-only, so both are checked, and one real call: it reads the system's
        # time zone files, which a launch alone does not prove. Captured and matched as a
        # string, and bounded by perl's alarm, for the reasons given at replay above.
        local time_out
        time_out=$(printf '%s\n' \
            '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"update-cadabra","version":"1"}}}' \
            '{"jsonrpc":"2.0","method":"notifications/initialized","params":{}}' \
            '{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}' \
            '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"get_current_time","arguments":{"timezone":"UTC"}}}' \
            | /usr/bin/perl -e 'alarm 20; exec @ARGV or exit 127' "$TIME_BIN" --local-timezone UTC 2>/dev/null)
        case "$time_out" in
            *'"readOnlyHint":true'*) ;;
            *) fail "time-mcp answered no annotated tools/list - it did not start, or it hung." ;;
        esac
        case "$time_out" in
            *'"isError":false'*) ;;
            *) fail "time-mcp could not tell the time in UTC - it cannot read the system's time zone files?" ;;
        esac
        echo "  ${GREEN}OK${RESET} time-mcp launches, serves annotated tools and tells the time (post-signing)"
    fi

    if [ "$DO_GGUF_INFO" = "yes" ]; then
        # Not a model file: every fact then takes its safe value, the first of which is
        # tools=false, and the status is still 0. That proves the program loads and runs as
        # signed without needing a model on this Mac.
        local gguf_out
        gguf_out=$("$GGUF_INFO_BIN" facts /dev/null 2>/dev/null)
        local gguf_status=$?
        [ "$gguf_status" -eq 0 ] \
            || fail "gguf-info did not run (status $gguf_status) - load failure or broken signature?"
        case "$gguf_out" in
            "tools=false"*) ;;
            *) fail "gguf-info printed no facts for a file that is not a model (got: \"${gguf_out:-<no output>}\")." ;;
        esac
        echo "  ${GREEN}OK${RESET} gguf-info runs (post-signing)"
    fi

    if [ "$DO_PACKAGES" = "yes" ]; then
        # Import each module the way the app will: the bundle's own interpreter with
        # PYTHONPATH pointing at Packages, matching how generate_mcp_configs.py spawns
        # them. A package that pip reports as installed can still fail to import - a
        # missing native wheel for this arch is the usual cause - and the launch probe
        # would then silently drop that server from the config rather than complain.
        #
        # See MCP_MODULES at the top for why these are the launched module names rather
        # than the top-level packages, and why importing them does not start a server.
        #
        # This is the invocation that MUST NOT write bytecode: it runs after codesign_app,
        # so a single .pyc here breaks the seal just applied. -B is passed explicitly on
        # top of the script-wide export because this is the one call site where losing it
        # is not a size regression but a broken signature - and unlike the app, this runs
        # outside the OMC environment, so nothing else is redirecting the cache.
        # The module name is passed as argv, never interpolated into the source, so a name
        # with a quote in it cannot become code.
        local module failed_modules=""
        for module in "${MCP_MODULES[@]}"; do
            if PYTHONPATH="$PACKAGES_DIR" \
                "$BUNDLED_PYTHON" -B -c '
import importlib, importlib.util, sys
name = sys.argv[1]
mod = importlib.import_module(name)          # proves the dependency graph resolves
# `python3 -m pkg` runs pkg/__main__.py, which importing the package never touches - so a
# package missing __main__.py imports fine here and dies at launch with "cannot be
# directly executed". Only packages need the check; plain modules are their own entry.
if getattr(mod, "__path__", None) is not None and importlib.util.find_spec(name + ".__main__") is None:
    sys.exit(1)
' "$module" >/dev/null 2>&1
            then
                echo "  ${GREEN}OK${RESET} $module imports"
            else
                failed_modules="$failed_modules $module"
            fi
        done
        [ -z "$failed_modules" ] || fail "Python MCP modules failed to import:$failed_modules"
    fi

    # Last, and only when we signed: prove the bundle the user is about to run still
    # satisfies its own seal. Every check above EXECUTES something inside the bundle,
    # and anything that writes a file there (bytecode caches being the classic) silently
    # invalidates the signature while every individual check still reports OK. Without
    # this the script's final word would be "ready" on a bundle that codesign rejects,
    # which is fatal for Developer ID and notarization and easy to miss locally.
    if [ "$DO_CODESIGN" = "yes" ]; then
        /usr/bin/codesign --verify --deep "$APP_BUNDLE" 2>/dev/null \
            || fail "$(/usr/bin/basename "$APP_BUNDLE") no longer satisfies its code signature - something written into the bundle after signing (stray __pycache__?). Run: codesign --verify --verbose=2 '$APP_BUNDLE'"
        echo "  ${GREEN}OK${RESET} code signature still valid after verification"
    fi
    echo
}

print_summary() {
    echo "==== Done ===="
    echo
    echo "  llama.cpp : $LLAMA_STATUS"
    echo "  mlx-agent : $AGENT_STATUS"
    if [ -n "$AGENT_PACKAGES_NOTE" ]; then
        printf '%s\n' "$AGENT_PACKAGES_NOTE" | while IFS= read -r line; do
            echo "              ${YELLOW}$line${RESET}"
        done
    fi
    echo "  pdfutil   : $PDFUTIL_STATUS"
    echo "  replay    : $REPLAY_STATUS"
    echo "  time-mcp  : $TIME_STATUS"
    echo "  packages  : $PACKAGES_STATUS"
    echo "  gguf-info : $GGUF_INFO_STATUS"
    echo
    echo "  ${GREEN}$(/usr/bin/basename "$APP_BUNDLE") is ready.${RESET}"
    echo
}

main() {
    trap interrupted INT TERM HUP QUIT
    prepare
    [ "$DO_LLAMA" = "yes" ] && update_llama
    [ "$DO_AGENT" = "yes" ] && update_agent
    [ "$DO_PDFUTIL" = "yes" ] && update_pdfutil
    [ "$DO_REPLAY" = "yes" ] && update_replay
    [ "$DO_TIME" = "yes" ] && update_time
    [ "$DO_GGUF_INFO" = "yes" ] && update_gguf_info
    # Before codesign, deliberately: the packages land inside the bundle, so installing
    # them afterwards would invalidate the seal that was just applied.
    [ "$DO_PACKAGES" = "yes" ] && update_packages
    [ "$DO_CODESIGN" = "yes" ] && codesign_app
    verify
    cleanup
    print_summary
}

main
