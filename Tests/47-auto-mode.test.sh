#!/bin/sh
# Tests/47-auto-mode.test.sh - Auto Mode: a local model's tools run without asking, but for the
# tools that could send data out over the network once the conversation holds content from the
# web, on this Mac (in an AgentVM box none asks). Covers the default of Agentic Session Tools, the window's own setting, the options the
# window's config is generated with, the policy the generator writes into the config, the toggle
# in the model bar and its handler, and the dialog's checkbox.
#
# mlx-agent itself is not started here (it would need a model): a stand-in process carries its
# command line and records the signal. How the agent applies gatedOnlyAfterOutsideContent and
# outsideContentTools is mlx-agent's own test (tools/acp_permission_smoke.py).
#
# Needs the sandbox off (ps). POSIX sh only. Validate with "sh -n", never "bash -n".
. "${OMCTEST_LIB:?set OMCTEST_LIB, or run via: appletbuilder test}"
. "$OMCTEST_TESTS/lib.test.cadabra.sh"

LIB=aichat.allow.folder.library.sh
AGENT="$OMC_APP_BUNDLE_PATH/Contents/Support/MLX/mlx-agent"
SUPPORT="$HOME/Library/Application Support/Cadabra"
SESSION="$SUPPORT/Sessions/w1"
CFG="$SESSION/mcp-config.json"
LIST="$SESSION/window-folders.json"
TAB=$(printf '\t')
NL="
"

WORK="$(cd "$OMCTEST_WORK" && pwd -P)/auto-mode"
/bin/rm -rf "$WORK"
/bin/mkdir -p "$WORK/project"
HUP_FILE="$WORK/hup"
export HUP_FILE

lib() { cad_call_lib "$LIB" "$@"; }
# generate [options...]  ->  the window's config generated as chat init does; messages dropped.
generate() {
    ( PYTHONDONTWRITEBYTECODE=1; export PYTHONDONTWRITEBYTECODE
      cad_call_lib aichat.mcp.servers.library.sh generate_stdio_mcp_config "$CFG" "$@" >/dev/null 2>&1 )
}
names() { /usr/bin/jq -r '[.servers[].name] | join(" ")' "$1" 2>/dev/null; }
# list_of <config> <server> <key>  ->  that list of the server, names joined by spaces; "-" when
# the server has no such key.
list_of() {
    /usr/bin/jq -r --arg n "$2" --arg k "$3" \
        '.servers[] | select(.name == $n) | if has($k) then .[$k] | join(" ") else "-" end' "$1" 2>/dev/null
}
# window_args <window> <engine>  ->  mcp_window_args as one line, options separated by "|".
_window_args() {
    mcp_window_config_args "$1" "$2"
    _status=$?
    printf '%s|%s\n' "$_status" "$mcp_window_args" | /usr/bin/tr '\n' '|'
}
window_args() { cad_call_lib aichat.mcp.servers.library.sh _window_args "$1" "$2" 2>/dev/null; }
stand_in() {
    /bin/bash -c 'exec -a "$1" /bin/sh -c "trap \"echo hup >> \\\"\$HUP_FILE\\\"\" HUP; while :; do /bin/sleep 0.1; done" acp --backend foundation --mcp-config "$2"' _ "$AGENT" "$1" &
    STAND_IN=$!
    /bin/sleep 0.3
}
stop_stand_in() {
    /bin/kill "$STAND_IN" 2>/dev/null
    wait "$STAND_IN" 2>/dev/null
}

cad_reset
cad_call mcp_prefs_write_defaults >/dev/null 2>&1
cad_call mcp_prefs_set_string servers/local/project "$WORK/project"

section "the default for new windows"
check "off after Reset to Defaults"            "false|false" "$(cad_raw /auto-approve)|$(cad_call mcp_auto_mode_default)"
cad_call mcp_auto_mode_set_default true
check "turned on"                              "true|true" "$(cad_raw /auto-approve)|$(cad_call mcp_auto_mode_default)"
"$cad_plister" remove "$cad_settings" /auto-approve >/dev/null 2>&1
check "a settings file from before Auto Mode: off" "false" "$(cad_call mcp_auto_mode_default)"
cad_call mcp_auto_mode_set_default true
check "  and it can be turned on there"        "true" "$(cad_raw /auto-approve)"
cad_call mcp_auto_mode_set_default maybe
check "a value that is not true or false is refused" "2|true" "$?|$(cad_raw /auto-approve)"
cad_call mcp_prefs_write_defaults >/dev/null 2>&1
check "Reset to Defaults turns it off again"   "false" "$(cad_raw /auto-approve)"
cad_call mcp_prefs_set_string servers/local/project "$WORK/project"

section "the window's own setting"
cad_pb_set aichatv2_auto_w1 ""
cad_pb_set aichatv2_auto_w2 ""
check "a window takes the default"             "false|false" "$(cad_call mcp_window_auto_mode w1)|$(cad_pb_get aichatv2_auto_w1)"
cad_call mcp_auto_mode_set_default true
check "  and keeps it when the default changes" "false" "$(cad_call mcp_window_auto_mode w1)"
check "a new window takes the new default"     "true" "$(cad_call mcp_window_auto_mode w2)"
cad_call mcp_auto_mode_set_default false

section "the options the window's config is generated with"
cad_pb_set aichatv2_auto_w1 false
check "nothing for a plain window"             "0||" "$(window_args w1 openai)"
/bin/mkdir -p "$SESSION"
printf '{}\n' > "$LIST"
check "its folders"                            "0|--window-folders|$LIST|" "$(window_args w1 openai)"
cad_pb_set aichatv2_auto_w1 true
check "  and Auto Mode"                        "0|--window-folders|$LIST|--auto-approve|" "$(window_args w1 openai)"
check "neither for an external agent"          "0||" "$(window_args w1 external)"
cad_pb_set aichatv2_boxtools_w1 "b1${TAB}/p${TAB}no${TAB}/g${TAB}/c"
case "$(window_args w1 openai)" in
    "0|--box|b1|"*"|--project|/p|"*"|--auto-approve|") boxed=yes ;;
    *) boxed="no: $(window_args w1 openai)" ;;
esac
check "a box window: the box options, no folders, and Auto Mode" "yes" "$boxed"
cad_pb_set aichatv2_boxtools_w1 "b1${TAB}relative"
check "an unusable box record is refused"      "1|" "$(window_args w1 openai | /usr/bin/cut -d'|' -f1-2)"
cad_pb_set aichatv2_boxtools_w1 ""
/bin/rm -f "$LIST"

section "the policy written into the config, network off"
cad_call mcp_prefs_set_bool allow-network false
generate
check "without Auto Mode, every tool that is not read-only asks" "local pdf time|1|-" \
    "$(names "$CFG")|$(list_of "$CFG" local gatedTools | /usr/bin/grep -c execute_command)|$(list_of "$CFG" local gatedOnlyAfterOutsideContent)"
# gated_split <config>  ->  for every server: defaultGated, and whether gatedTools and
# ungatedTools share no name; "true true" per server, joined by "|".
gated_split() {
    /usr/bin/jq -r '[.servers[] | "\(.defaultGated) \(((.gatedTools // []) - ((.gatedTools // []) - (.ungatedTools // []))) | length == 0)"] | join("|")' "$1" 2>/dev/null
}
check "  every server asks by default, for a tool the probe never saw" "true true|true true|true true" "$(gated_split "$CFG")"
check "  the read-only tools are named as running without asking" "1|0|0" \
    "$(list_of "$CFG" local ungatedTools | /usr/bin/grep -c read_file)|$(list_of "$CFG" local ungatedTools | /usr/bin/grep -c execute_command)|$(list_of "$CFG" local ungatedTools | /usr/bin/grep -c write_file)"
generate --auto-approve
check "with it, nothing asks: no network, so nothing could be sent out" "-|-|-" \
    "$(list_of "$CFG" local gatedTools)|$(list_of "$CFG" pdf gatedTools)|$(list_of "$CFG" time gatedTools)"
check "  and nothing is held back"             "-|-" "$(list_of "$CFG" local gatedOnlyAfterOutsideContent)|$(list_of "$CFG" pdf gatedOnlyAfterOutsideContent)"
check "  the tools Auto Mode lets run are named, an unknown one still asks" "true true|true true|true true|1" \
    "$(gated_split "$CFG")|$(list_of "$CFG" local ungatedTools | /usr/bin/grep -c execute_command)"

section "the policy written into the config, network on"
cad_call mcp_prefs_set_bool allow-network true
generate
check "without Auto Mode the search server's tools are outside content" "search fetch_content expand_link" "$(list_of "$CFG" search outsideContentTools)"
check "  and none is held back, as they all ask" "-|expand_link fetch_content search" \
    "$(list_of "$CFG" search gatedOnlyAfterOutsideContent)|$(list_of "$CFG" search gatedTools | /usr/bin/tr ' ' '\n' | /usr/bin/sort | /usr/bin/tr '\n' ' ' | /usr/bin/sed 's/ $//')"
check "  no other server has outside content"  "-|-|-" "$(list_of "$CFG" local outsideContentTools)|$(list_of "$CFG" pdf outsideContentTools)|$(list_of "$CFG" time outsideContentTools)"
generate --auto-approve
check "with Auto Mode the shell, which reaches the network, is held back" "execute_command|execute_command" \
    "$(list_of "$CFG" local gatedTools)|$(list_of "$CFG" local gatedOnlyAfterOutsideContent)"
check "  the file tools run without asking"     "0" "$(list_of "$CFG" local gatedTools | /usr/bin/grep -c -e write_file -e edit_file -e delete_file)"
check "  a held-back tool is not named as running without asking" "true true|true true|true true|true true" "$(gated_split "$CFG")"
check "  the PDF tools too"                    "-" "$(list_of "$CFG" pdf gatedTools)"
check "a page fetch is held back; a search is not" "fetch_content expand_link|fetch_content expand_link" \
    "$(list_of "$CFG" search gatedTools)|$(list_of "$CFG" search gatedOnlyAfterOutsideContent)"
check "  and the search server's tools stay outside content" "search fetch_content expand_link" "$(list_of "$CFG" search outsideContentTools)"
check "a held-back tool always stays in gatedTools, for an agent that knows only that list" "0" \
    "$(/usr/bin/jq '[.servers[] | (.gatedOnlyAfterOutsideContent // [])[] as $t | select(((.gatedTools // []) | index($t)) == null)] | length' "$CFG")"
generate --all-servers --auto-approve
check "not with the catalog of every server"   "no" "$([ -f "$CFG" ] && echo yes || echo no)"
printf '{}\n' > "$LIST"
generate --window-folders "$LIST" --auto-approve
check "with the window's folders"              "execute_command" "$(list_of "$CFG" local gatedOnlyAfterOutsideContent)"
generate --auto-approve --window-folders "$LIST"
check "  in either order"                      "execute_command" "$(list_of "$CFG" local gatedOnlyAfterOutsideContent)"
generate --window-folders "$LIST" --box b1 --auto-approve
check "  but the folders are still not an option of a box" "no" "$([ -f "$CFG" ] && echo yes || echo no)"
/bin/rm -f "$LIST"

section "the policy written into the config, tools in a box"
# A stand-in for agent-vm exec: it applies the --env options, drops the rest up to "--" and runs
# the server here, from the bundle as the box's tools folder, so the generator's probe works
# without a running box.
FAKE_VM="$WORK/agent-vm"
printf '%s\n' '#!/bin/sh' \
    'while [ $# -gt 0 ] && [ "$1" != "--" ]; do' \
    '    if [ "$1" = "--env" ]; then export "$2"; shift; fi' \
    '    shift' \
    'done' \
    'shift' \
    'exec "$@"' > "$FAKE_VM"
/bin/chmod 755 "$FAKE_VM"
/bin/mkdir -p "$WORK/pycache"
box_generate() {
    generate --box b1 --agent-vm "$FAKE_VM" --project "$WORK/project" \
        --guest-tools "$OMC_APP_BUNDLE_PATH/Contents" --guest-pycache "$WORK/pycache" "$@"
}
cad_call_lib aichat.mcp.servers.library.sh mcp_box_set_setting internet true
box_generate
check "without Auto Mode the shell and the search server's tools ask in a box too" \
    "local pdf time search|1|expand_link fetch_content search" \
    "$(names "$CFG")|$(list_of "$CFG" local gatedTools | /usr/bin/grep -c execute_command)|$(list_of "$CFG" search gatedTools | /usr/bin/tr ' ' '\n' | /usr/bin/sort | /usr/bin/tr '\n' ' ' | /usr/bin/sed 's/ $//')"
box_generate --auto-approve
check "with it nothing in the box asks, outside content or not: the box is the boundary" "-|-|-|-|-|-" \
    "$(list_of "$CFG" local gatedTools)|$(list_of "$CFG" local gatedOnlyAfterOutsideContent)|$(list_of "$CFG" search gatedTools)|$(list_of "$CFG" search gatedOnlyAfterOutsideContent)|$(list_of "$CFG" pdf gatedTools)|$(list_of "$CFG" time gatedTools)"
check "  and search results still count as outside content" "search fetch_content expand_link" \
    "$(list_of "$CFG" search outsideContentTools)"
cad_call_lib aichat.mcp.servers.library.sh mcp_box_set_setting internet false

section "the toggle in the model bar"
toggled() { cad_journal 548 | /usr/bin/grep 'omc_insert_element {"type":"Toggle","id":568' | /usr/bin/tail -1 | /usr/bin/sed 's/^omc_insert_element //'; }
cad_pb_set aichatv2_auto_w1 false
cad_pb_set aichatv2_agent_w1 ""
/bin/rm -f "$CFG"
cad_journal_reset
lib allow_folder_button w1 >/dev/null 2>&1
check "no tools, no toggle"                    "" "$(toggled)"
generate
cad_journal_reset
lib allow_folder_button w1 >/dev/null 2>&1
check "a local model with tools gets it, off"   "false|aichat.chat.auto.mode" "$(toggled | /usr/bin/jq -r '[(.properties.isOn | tostring), .properties.actionID] | join("|")')"
check "  after Allow a Folder..."              "1" "$(cad_journal 548 | /usr/bin/awk '/"id":549/ { f = NR } /"id":568/ { t = NR } END { print (f && t > f) ? 1 : 0 }')"
cad_pb_set aichatv2_auto_w1 true
cad_journal_reset
lib allow_folder_button w1 >/dev/null 2>&1
check "  shown on when the window's setting is" "true" "$(toggled | /usr/bin/jq -r '.properties.isOn | tostring')"
cad_pb_set aichatv2_boxtools_w1 "b1${TAB}/p${TAB}no${TAB}/g${TAB}/c"
cad_journal_reset
lib allow_folder_button w1 >/dev/null 2>&1
check "tools in a box get it too, without Allow a Folder..." "true|0" \
    "$(toggled | /usr/bin/jq -r '.properties.isOn | tostring')|$(cad_journal 548 | /usr/bin/grep -c '"id":549')"
cad_pb_set aichatv2_boxtools_w1 ""
cad_pb_set aichatv2_agent_w1 "opencode"
cad_journal_reset
lib allow_folder_button w1 >/dev/null 2>&1
check "an external agent does not"             "|1" "$(toggled)|$(cad_has "$(cad_journal 568)" omc_remove_element)"
cad_pb_set aichatv2_agent_w1 ""

section "the toggle's handler"
HARNESS_WINDOW="${OMC_ACTIONUI_WINDOW_UUID:-}"
OMC_ACTIONUI_WINDOW_UUID=w1
export OMC_ACTIONUI_WINDOW_UUID
cad_pb_set aichatv2_auto_w1 false
generate
stand_in "$CFG"
/bin/rm -f "$HUP_FILE"
omc_control 568 true
omc_run aichat.chat.auto.mode
/bin/sleep 0.5
check "on: the window's setting"               "true" "$(cad_pb_get aichatv2_auto_w1)"
check "  the config now holds the shell back"  "execute_command" "$(list_of "$CFG" local gatedOnlyAfterOutsideContent)"
check "  and the agent was told"               "1" "$(/usr/bin/grep -c hup "$HUP_FILE" 2>/dev/null)"
check "  the default was not changed"          "false" "$(cad_raw /auto-approve)"
omc_run aichat.chat.auto.mode
/bin/sleep 0.3
check "the same value again: the agent is not told again" "1" "$(/usr/bin/grep -c hup "$HUP_FILE" 2>/dev/null)"
omc_control 568 false
omc_run aichat.chat.auto.mode
/bin/sleep 0.5
check "off: every tool that is not read-only asks again" "true|-" \
    "$([ -n "$(list_of "$CFG" local gatedTools | /usr/bin/grep write_file)" ] && echo true)|$(list_of "$CFG" local gatedOnlyAfterOutsideContent)"
check "  and the agent was told"               "2" "$(/usr/bin/grep -c hup "$HUP_FILE" 2>/dev/null)"
stop_stand_in
omc_control 568 true
omc_run aichat.chat.auto.mode
check "with the model not running, the setting is kept for its next start" "true" "$(cad_pb_get aichatv2_auto_w1)"
omc_control 568 ""
cad_pb_set aichatv2_auto_w1 false
omc_run aichat.chat.auto.mode
check "a toggle with no value changes nothing" "false" "$(cad_pb_get aichatv2_auto_w1)"
/bin/mkdir "$SESSION/auto-mode.lock"
omc_control 568 true
omc_run aichat.chat.auto.mode
check "a click while a change is applied is dropped, and the toggle shows the setting" "false|false" \
    "$(cad_pb_get aichatv2_auto_w1)|$(ui_value 568)"
/usr/bin/touch -t 202001010000 "$SESSION/auto-mode.lock"
omc_control 568 true
omc_run aichat.chat.auto.mode
check "  a lock left by a handler that was ended is taken over" "true|no" \
    "$(cad_pb_get aichatv2_auto_w1)|$([ -d "$SESSION/auto-mode.lock" ] && echo yes || echo no)"
cad_pb_set aichatv2_auto_w1 false

section "Allow a Folder... keeps Auto Mode"
cad_pb_set aichatv2_auto_w1 true
generate --auto-approve
stand_in "$CFG"
lib allow_folder_add w1 "$WORK/project" read-only >/dev/null 2>&1
( PYTHONDONTWRITEBYTECODE=1; export PYTHONDONTWRITEBYTECODE; lib allow_folder_apply w1 >/dev/null 2>&1 )
check "a folder allowed for the window leaves the shell held back" "0|execute_command" "$?|$(list_of "$CFG" local gatedOnlyAfterOutsideContent)"
stop_stand_in
/bin/rm -f "$LIST" "$LIST.before"

section "the checkbox of Agentic Session Tools"
OMC_ACTIONUI_WINDOW_UUID="$HARNESS_WINDOW"
omc_control_defaults aichat.mcp.servers
ui_reset
cad_journal_reset
cad_call mcp_auto_mode_set_default true
omc_run aichat.mcp.servers.init
check "it shows the default"                   "true" "$(ui_value 314)"
omc_control 314 false
omc_run aichat.mcp.servers.start
check "Start stores it"                        "false" "$(cad_raw /auto-approve)"
omc_run aichat.mcp.servers.reset
check "Reset to Defaults shows it off"         "false" "$(ui_value 314)"

/bin/rm -rf "$WORK"
omctest_end
