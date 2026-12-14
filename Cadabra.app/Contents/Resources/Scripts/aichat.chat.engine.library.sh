#!/bin/sh
# aichat.chat.engine.library.sh
# One question, asked by everything that changes what a chat window is talking to: what has to
# happen before this window can talk?
#
# It was the tail of aichat.chat.init.sh, and it moved out the day a window could open with no
# model at all. Three entry points need every word of it now - the window that launches WITH a
# model, the empty window handed one afterwards (aichat.chat.load.model.sh), and the window whose
# conversation is moved to another model (chat_engine_switch, below) - and the four engine
# branches are exactly the kind of code that goes wrong when it exists twice: the escape hatch,
# the availability gate, the port pinning and the "refusing to inject an empty transport" checks
# each guard a failure that is invisible until a user hits it. So they live here once, in
# chat_engine_transport_config, and every entry point reaches the same code rather than a copy.
#
# WHY A LATE ENGINE WORKS AT ALL, AND WHY A SWITCH DOES TOO. The Chat element defers building its
# transport until states["config"] lands - so a window that never received one is not broken, it
# is waiting, and its composer stays disabled until this library speaks. It does not FREEZE what
# it built: re-injecting an identical config is ignored, and a different viable one re-configures
# the element in place - the old agent is stopped, a new one is built from the new argv and
# primed from the transcript on screen. That is the whole mechanism behind chat_engine_switch,
# and it is why every pair of local engines is reachable and not just gguf-to-gguf.
[ -n "${__AICHAT_CHAT_ENGINE_LIB:-}" ] && return 0
__AICHAT_CHAT_ENGINE_LIB=1

source "$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/aichat.server.library.sh"
source "$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/aichat.model.library.sh"
source "$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/aichat.acp.agents.library.sh"
source "$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/aichat.boxsession.library.sh"
source "$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/aichat.allow.folder.library.sh"
# For history_marker_lead: a window that can answer holds a line saying what is answering it,
# ready for its first message. Both callers already source this; the guard inside makes that free.
source "$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/aichat.history.library.sh"

# The chat window's own ids, named here because this library writes to all three.
CHAT_ELEMENT_ID=1
CHAT_MODEL_BTN_ID=542

# chat_model_bar_set <win> <label> - name what is driving this window in the model bar.
#
# There is no "and nothing is driving it" call, deliberately. That state is DECLARED in
# aichat.chat.json - the button ships saying "Choose a Model" - so a window that opens without
# an engine is already correct and its init writes nothing at all. Which is the point: that
# branch finishes within milliseconds of the window being created, far sooner than any path
# before it, and a write that early is a write that can outrun its own window.
chat_model_bar_set() {
	"$dialog" "$1" "$CHAT_MODEL_BTN_ID" omc_set_property "title" "$2"
}

# THE TITLE IS NOT ONE OF THIS LIBRARY'S OUTPUTS. There was a chat_engine_title here, guarding
# the one rule the title had left - a window showing a saved conversation keeps its name, so
# only an unbound window was retitled with the model. The guard is what made the bug: a load
# slow enough to reach wait_for_server's ten-second mark had its status written STRAIGHT to the
# title, past the guard, and every call that would have put the title back was the guarded one.
# A window with a conversation open therefore kept "still loading model…" for as long as it
# stayed open, over a model that had finished loading and was answering.
#
# Deleting the guard would have fixed that and left the rest: a title strip over the sidebar,
# too narrow for either of the things it was being asked to name. So the whole channel is gone
# (see aichat.library.sh). What this library reports, it reports through the model bar and the
# loading overlay, both of which are as wide as the window.

# chat_engine_physical_mlx_dir <model-path> - resolve an MLX model directory to its PHYSICAL path,
# left in CHAT_ENGINE_MODEL_PATH. 0 when it resolved, 1 after alerting when it did not.
#
# mlx-swift-lm's weight loader fails to map sharded or quantized tensors when handed a SYMLINKED
# model dir (it reports "Key model.norm.weight not found"), which reads as a corrupt model rather
# than a symlink problem. The result is re-checked because a dir that vanished between the engine
# detection and here makes `cd` fail and `pwd -P` yield "" - and an empty --model must never be
# injected.
#
# Same reason as the refusal above: both the first load and the switch resolve before they stamp,
# because the stamp has to name the path that was actually loaded.
CHAT_ENGINE_MODEL_PATH=""
chat_engine_physical_mlx_dir() {
	local alert_message
	CHAT_ENGINE_MODEL_PATH=$(cd "$1" 2>/dev/null && pwd -P)
	if [ -z "$CHAT_ENGINE_MODEL_PATH" ] || [ ! -d "$CHAT_ENGINE_MODEL_PATH" ]; then
		CHAT_ENGINE_MODEL_PATH=""
		alert_message="The selected model folder is no longer available."
		echo "$alert_message"
		"$alert" --level "stop" --title "$APPLET_NAME" --ok "OK" "$alert_message"
		return 1
	fi
	return 0
}

# chat_engine_remember_recent <model-path> - remember a model that lives outside the standard
# caches, so the picker can offer it again.
#
# Its own function because a first load and an in-place switch remember a model for exactly the
# same reason, and the only decision here - whether this path is worth remembering at all - is
# the kind that must not exist in two places to be disagreed with later.
chat_engine_remember_recent() {
	local model_path="$1"
	# Persist model path as a recent if it lives outside the standard caches.
	# The model selector init script reads this list and deduplicates against cache results.
	case "$model_path" in
		# The on-device model is not a path and is never "recent": the picker lists it
		# unconditionally, from its own probe. Letting the sentinel into this list would put a
		# second, unbadged copy of the row in the picker on the next open.
		"$FOUNDATION_MODEL_ID") ;;
		"$HOME/Library/Application Support/Cadabra/Models/"*|\
		"$HOME/.cache/huggingface/"*|"$HOME/.lmstudio/"*|\
		"$HOME/.ollama/"*|"$HOME/.localai/"*|\
		"$HOME/Library/Application Support/Jan/"*|\
		"$HOME/Library/Application Support/nomic.ai/"*) ;;
		*)
			# The list, the dedup and the cap belong to model_recents_add - see the note there
			# for why this moved out of the com.abracode.Cadabra domain. What stays here is the
			# only part that is this handler's business: deciding that this path is worth
			# remembering at all.
			model_recents_add "$model_path"
			echo "saved recent model ($(model_recents_list | /usr/bin/grep -c . | /usr/bin/tr -d ' ') entries)"
			;;
	esac
}

# chat_engine_box_memory_check <run-in> [window]  ->  0 to go on, 1 when the user canceled the
# memory warning (warn_ram_pressure_for_new_box): the memory of the box <run-in> is about to start,
# with the models and boxes already running. A new box has its image's memory; a kept box that
# runs adds nothing. The window's own disposable box, if it has one from an earlier start, is not
# counted: the new start releases it, and a disposable box nobody uses goes. Nothing is asked
# when the size cannot be read.
#
# The same list says what system the box runs, and it is slow to ask for twice (image list
# takes about 2 s), so this leaves it in chat_engine_box_guest for the caller: agent-vm's
# "macos" or "linux", or "-" or nothing when it is not known.
chat_engine_box_guest=""
chat_engine_box_memory_check() {
	local run_in="$1" win="${2:-}" gb="" label="" rows=""
	local status
	chat_engine_box_guest=""
	case "$run_in" in
		new:*)
			rows="$(agentvm_images)"
			status=$?
			[ "$status" -eq 0 ] || { agentvm_last_error "$status" >/dev/null; rows=""; }
			gb="$(printf '%s\n' "$rows" | /usr/bin/awk -F'\t' -v name="${run_in#new:}" '$1 == name { print $12; exit }')"
			chat_engine_box_guest="$(printf '%s\n' "$rows" | /usr/bin/awk -F'\t' -v name="${run_in#new:}" '$1 == name { print $16; exit }')"
			label="a new AgentVM box from ${run_in#new:}" ;;
		box:*)
			rows="$(agentvm_boxes)"
			status=$?
			[ "$status" -eq 0 ] || { agentvm_last_error "$status" >/dev/null; rows=""; }
			# A kept box that runs already holds its memory, and is counted among the running ones.
			gb="$(printf '%s\n' "$rows" | /usr/bin/awk -F'\t' -v name="${run_in#box:}" '$1 == name && $2 != "running" { print $6; exit }')"
			chat_engine_box_guest="$(printf '%s\n' "$rows" | /usr/bin/awk -F'\t' -v name="${run_in#box:}" '$1 == name { print $19; exit }')"
			label="the AgentVM box ${run_in#box:}" ;;
	esac
	case "$gb" in
		''|*[!0123456789]*|0*) return 0 ;;
	esac
	local own=""
	if [ -n "$win" ]; then
		own="$(boxsession_registry_row "$win" | /usr/bin/awk -F'\t' '$3 == "yes" { print $2 }')"
	fi
	warn_ram_pressure_for_new_box "$(( gb * 1073741824 ))" "$label" "$own"
}

# chat_engine_agentvm_ready <what>  ->  0 when boxes can be used, else 1 after an alert that
# starts "<what> set to run in an AgentVM box" ("This agent is", "Cadabra's tools are"). A
# missing or old agent-vm is one click away: Open AgentVM opens the AgentVM app, which installs
# and updates it. The conversation still does not start now.
chat_engine_agentvm_ready() {
	local what="$1"
	local unavailable
	unavailable="$(agentvm_available)"
	local available_status=$?
	if [ "$available_status" -eq 0 ]; then
		return 0
	fi
	echo "box: agent-vm unavailable: $unavailable"
	local fixable=""
	case "$available_status" in
		"$agentvm_not_installed"|"$agentvm_too_old") fixable="yes" ;;
	esac
	if [ -z "$fixable" ]; then
		"$alert" --level "stop" --title "$APPLET_NAME" --ok "OK" \
			"$what set to run in an AgentVM box, and boxes cannot be used here.

$unavailable"
		return 1
	fi
	"$alert" --level "caution" --title "$APPLET_NAME" --ok "Open AgentVM" --cancel "Cancel" \
		"$what set to run in an AgentVM box, and boxes cannot be used yet.

$unavailable

Start the conversation again when it is done."
	if [ $? -eq 0 ]; then
		agentvm_app_show
	fi
	return 1
}

# chat_engine_tools_box <win> <use-tools>
#   A local model whose tools run in an agent-vm box (/servers/runIn, chosen in Agentic Session
#   Tools): 0 once the box runs with the project shared and Cadabra's tools copied in, and the
#   window's tools record is set, so the transport built next generates its MCP config in box
#   mode (aichat_acp_transport_json). Also 0, doing nothing, when tools are off or run on this
#   Mac. 1 after an alert, with nothing left registered. A Linux box or image is refused before
#   anything starts: the tools are macOS programs, and Agentic Session Tools offers no such
#   place (a setting stored before it stopped offering them gets here).
#
#   The model stays on this Mac: only the MCP servers go into the box, each started by mlx-agent
#   through `agent-vm exec`. The box is registered for this window first thing, as an agent's box
#   is, so the window's close releases it (aichat.chat.cancel.sh) and chat_engine_load releases
#   it when the engine itself then fails.
chat_engine_tools_box() {
	local win="$1" use_tools="$2"
	case "$use_tools" in
		true|readonly) ;;
		*) return 0 ;;
	esac
	local run_in="$(mcp_tools_run_in)"
	case "$run_in" in
		mac) return 0 ;;
		damaged)
			echo "tools box: where the tools run is unreadable"
			"$alert" --level "stop" --title "$APPLET_NAME" --ok "OK" \
				"Could not start the conversation with its tools.

Where Cadabra's tools run cannot be read from Cadabra's settings. Choose it again in Agentic Session Tools."
			return 1 ;;
	esac
	chat_engine_agentvm_ready "Cadabra's tools are" || return 1
	local project="$(mcp_prefs_get_string servers/local/project)"
	case "$project" in
		/*) ;;
		*)  project="" ;;
	esac
	if [ -z "$project" ] || [ ! -d "$project" ]; then
		echo "tools box: no usable project folder (${project:-none})"
		"$alert" --level "stop" --title "$APPLET_NAME" --ok "OK" \
			"Cadabra's tools run in an AgentVM box, which works on one project folder shared with it.

Choose the Project folder in Agentic Session Tools, then start the conversation again."
		return 1
	fi
	# Refused rather than read as "no", which would let the tools change a project the user may
	# have asked them only to read.
	local read_only="$(mcp_tools_read_only)"
	case "$read_only" in
		yes|no) ;;
		*)
			echo "tools box: read-only setting unreadable ($read_only)"
			"$alert" --level "stop" --title "$APPLET_NAME" --ok "OK" \
				"Could not start the conversation with its tools.

Whether the project is shared read-only cannot be read from Cadabra's settings. Choose it again in Agentic Session Tools."
			return 1 ;;
	esac
	chat_engine_box_memory_check "$run_in" "$win"
	if [ $? -ne 0 ]; then
		echo "tools box: not started, the memory warning was canceled ($run_in)"
		return 1
	fi
	if [ "$chat_engine_box_guest" = "linux" ]; then
		echo "tools box: $run_in runs Linux, where Cadabra's tools cannot run"
		"$alert" --level "stop" --title "$APPLET_NAME" --ok "OK" \
			"Cadabra's tools cannot run in a Linux AgentVM box.

${run_in#*:} runs Linux, and the tools are macOS programs. Choose This Mac, or a macOS box or image, under Where tools run in Agentic Session Tools, then start the conversation again."
		return 1
	fi
	chat_loading_overlay_note "$win" "Starting the AgentVM box and copying Cadabra's tools into it..."
	local box
	box="$(boxsession_start_tools "$win" "$run_in" "$project" "$read_only")"
	local box_status=$?
	if [ "$box_status" -ne 0 ]; then
		local why="$(agentvm_last_error "$box_status")"
		echo "tools box: start failed ($run_in, status $box_status): $why"
		boxsession_release "$win"
		"$alert" --level "stop" --title "$APPLET_NAME" --ok "OK" \
			"Could not start the AgentVM box for Cadabra's tools.

$why"
		return 1
	fi
	# The window may have closed during the start, as for an agent's box.
	chat_window_is_open "$win"
	local still_open=$?
	if [ "$still_open" -ne 0 ]; then
		echo "tools box: the window closed while $box started; releasing it"
		boxsession_close "$win"
		return 1
	fi
	echo "tools box: $box ($run_in, project $project, read-only $read_only)"
	case "$run_in" in
		new:?*) boxsession_stamp_image "$win" "$box" "${run_in#new:}" ;;
	esac
	# The box line under the model button. No agent id: the Network window then offers only
	# Allow in This Box.
	boxsession_line_show "$win" "$box" ""
	return 0
}

# chat_engine_box_transport <win> <command> <agent id> <run-in> <use-tools>
#   The external agent in an agent-vm box: 0 with CHAT_ENGINE_CONFIG set, or 1 after an alert.
#   A plain command like chat_engine_transport_config, for the same reasons.
#
#   The box is started here, under the loading overlay, before the transport exists: the
#   transport is `agent-vm exec` into a running box, and the element starts the agent the moment
#   the config lands. The box is registered for this window first thing (boxsession_start), so a
#   failure anywhere below is released here, and a window that closes later releases it through
#   aichat.chat.cancel.sh.
#
#   The project is the one folder shared with the box, at the same path: the Project folder of
#   Agentic Session Tools, which every boxed session is routed through, and where the user also
#   chooses whether it is shared read-only (acp_agent_read_only). With tools on (Use Tools in
#   Select ACP Agent), Cadabra's MCP servers are copied into the box and handed to the agent at
#   their box paths, following the box pane's settings (boxsession_transport); the agent starts
#   them there. Its own tools run in the box either way. In a Linux box the agent gets its own
#   tools only: Cadabra's servers are macOS programs, so tools are off there whatever the launch
#   carries (Select ACP Agent turns Use Tools off for such a place; one whose system was not
#   known then gets here with it on).
#
#   <agent id> is the stored id. Only a catalog id is handed on as the agent's recipe: "custom"
#   (an edited command) and "custom:N" (a saved agent) run their command as typed, with no
#   recipe, no secret and no network rules - a box made for them reaches no host until the user
#   allows one.
chat_engine_box_transport() {
	local win="$1" command="$2" agent="$3" run_in="$4" use_tools="$5"
	chat_engine_agentvm_ready "This agent is" || return 1
	local project="$(mcp_prefs_get_string servers/local/project)"
	case "$project" in
		/*) ;;
		*)  project="" ;;
	esac
	if [ -z "$project" ] || [ ! -d "$project" ]; then
		echo "box: no usable project folder (${project:-none})"
		"$alert" --level "stop" --title "$APPLET_NAME" --ok "OK" \
			"This agent runs in an AgentVM box, which works on one project folder shared with it.

Choose the Project folder in Agentic Session Tools, then start the conversation again."
		return 1
	fi
	case "$use_tools" in
		true|readonly) ;;
		*) use_tools=false ;;
	esac
	local recipe="$agent"
	case "$agent" in
		custom|custom:*) recipe="" ;;
	esac
	local level="$(acp_agent_level "$agent")"
	# Whether the project is shared read-only (Agentic Session Tools). A value that cannot be
	# read is refused rather than read as "no", which would let the agent change a project the
	# user may have asked it only to read.
	local read_only="$(acp_agent_read_only "$agent")"
	case "$read_only" in
		yes|no) ;;
		*)
			echo "box: read-only setting unreadable ($read_only)"
			"$alert" --level "stop" --title "$APPLET_NAME" --ok "OK" \
				"Could not start the agent in its AgentVM box.

Whether its project is shared read-only cannot be read from Cadabra's settings. Choose it again in Agentic Session Tools."
			return 1 ;;
	esac
	# The key chosen for the agent is checked before a box is made, since a start takes 10-30 s:
	# a key that is not in the Keychain would otherwise be found only after it, by the transport.
	if [ -n "$recipe" ]; then
		boxsession_secret "$recipe" >/dev/null
		local secret_status=$?
		if [ "$secret_status" -ne 0 ]; then
			local why="$(agentvm_last_error "$secret_status")"
			echo "box: key refused: $why"
			"$alert" --level "stop" --title "$APPLET_NAME" --ok "OK" \
				"Could not start the agent in its AgentVM box.

$why"
			return 1
		fi
	fi

	# Memory: the box's, with the models and boxes already running, before it starts, rather
	# than found in the middle of a turn. Cancel leaves nothing to release.
	chat_engine_box_memory_check "$run_in" "$win"
	if [ $? -ne 0 ]; then
		echo "box: not started, the memory warning was canceled ($run_in)"
		return 1
	fi
	if [ "$chat_engine_box_guest" = "linux" ] && [ "$use_tools" != "false" ]; then
		echo "box: $run_in runs Linux; Cadabra's tools are not handed to the agent"
		use_tools=false
		# The window's stamp too, which chat_engine_load wrote from what the launch carried: the
		# model bar's next pick reads it as what this conversation runs with.
		pb_set "aichatv2_tools_${win}" "false"
	fi

	if [ "$use_tools" = "false" ]; then
		chat_loading_overlay_note "$win" "Starting the AgentVM box..."
	else
		chat_loading_overlay_note "$win" "Starting the AgentVM box and copying Cadabra's tools into it..."
	fi
	local box
	box="$(boxsession_start "$win" "$run_in" "$agent" "$project" "$read_only" "$use_tools")"
	local box_status=$?
	if [ "$box_status" -ne 0 ]; then
		local why="$(agentvm_last_error "$box_status")"
		echo "box: start failed ($run_in, status $box_status): $why"
		boxsession_release "$win"
		"$alert" --level "stop" --title "$APPLET_NAME" --ok "OK" \
			"Could not start the AgentVM box.

$why"
		return 1
	fi
	CHAT_ENGINE_CONFIG="$(boxsession_transport "$command" "$win" "$recipe" "$box" "$project" "$read_only" "$level" "$use_tools")"
	local transport_status=$?
	if [ "$transport_status" -ne 0 ] || [ -z "$CHAT_ENGINE_CONFIG" ]; then
		local why="$(agentvm_last_error "$transport_status")"
		CHAT_ENGINE_CONFIG=""
		echo "box: transport refused ($box, level $level): $why"
		boxsession_release "$win"
		"$alert" --level "stop" --title "$APPLET_NAME" --ok "OK" \
			"Could not prepare the agent in its AgentVM box.

$why"
		return 1
	fi
	# The window may have closed during the start, which takes 10-30 s. A close before the row
	# existed released nothing, so the box would run for a window that is gone until Cadabra
	# quits; a close after it left the release to its handler. Either way, nothing is injected.
	# boxsession_close, not boxsession_release: it is that window's close, so a kept box no window
	# uses any more gets the stop question; after the handler's own close there is no row left.
	chat_window_is_open "$win"
	local still_open=$?
	if [ "$still_open" -ne 0 ]; then
		CHAT_ENGINE_CONFIG=""
		echo "box: the window closed while $box started; releasing it"
		boxsession_close "$win"
		return 1
	fi
	echo "box: agent in $box ($run_in, level $level, project $project, read-only $read_only)"
	# The image a disposable box came from, for the conversation's record (meta.json).
	case "$run_in" in
		new:?*) boxsession_stamp_image "$win" "$box" "${run_in#new:}" ;;
	esac
	# The box line under the model button; the entry handler keeps its counts current.
	boxsession_line_show "$win" "$box" "$agent"
	return 0
}

# chat_engine_snapshot <win> <external-active> <use-tools>
#   The project snapshot (aichat.snapshot.library.sh): 0 once it is taken, or when none is wanted;
#   also 0 when the user chose to start without one after it failed. 1 when the user canceled the
#   start then, or the window closed meanwhile, with nothing of it left registered.
#
#   Called last before the transport goes to the window, since the agent starts the moment it
#   lands and the snapshot must come first: after an agent's or the tools' box started, so the
#   window's place is known from its box row (the project shared with the box, and whether
#   read-only). Wanted when Agentic Session Tools' setting for that place says so, for a project
#   the session can change: not a project shared read-only, and not for a local model without
#   tools, which reads and writes no file. A window on this Mac with no usable Project folder has
#   none to take (its agent then works in the home folder, which agent-vm refuses anyway).
chat_engine_snapshot() {
	local win="$1" external_active="$2" use_tools="$3"
	if [ "$external_active" != "true" ]; then
		case "$use_tools" in
			true|readonly) ;;
			*) return 0 ;;
		esac
	fi
	local place=mac read_only=no project
	local box_row="$(boxsession_registry_row "$win")"
	if [ -n "$box_row" ]; then
		place=box
		project="$(printf '%s\n' "$box_row" | /usr/bin/cut -f4)"
		read_only="$(printf '%s\n' "$box_row" | /usr/bin/cut -f5)"
	else
		project="$(mcp_prefs_get_string servers/local/project)"
	fi
	local wanted="$(mcp_snapshot_setting "$place")"
	if [ "$wanted" != "true" ]; then
		return 0
	fi
	if [ "$read_only" = "yes" ]; then
		echo "snapshot: none for a project shared read-only ($project)"
		return 0
	fi
	case "$project" in
		/*) ;;
		*)  project="" ;;
	esac
	if [ -z "$project" ] || [ ! -d "$project" ]; then
		echo "snapshot: no usable project folder (${project:-none})"
		return 0
	fi
	chat_loading_overlay_note "$win" "Taking a snapshot of the project..."
	local why id
	why="$(agentvm_available 2>/dev/null)"
	local snap_status=$?
	if [ "$snap_status" -eq 0 ]; then
		id="$(snapshot_start "$win" "$project")"
		snap_status=$?
		if [ "$snap_status" -ne 0 ]; then
			why="$(agentvm_last_error "$snap_status")"
		fi
	else
		why="A snapshot needs AgentVM. ${why:-agent-vm cannot be used on this Mac.}"
	fi
	if [ "$snap_status" -ne 0 ]; then
		echo "snapshot: refused ($project, status $snap_status): $why"
		"$alert" --level "caution" --title "$APPLET_NAME" --ok "Start Without Snapshot" --cancel "Cancel" \
			"Could not take a snapshot of the project, so what this session changes cannot be reviewed or undone in Cadabra.

$why"
		local answer=$?
		if [ "$answer" -eq 0 ]; then
			echo "snapshot: starting without one"
			return 0
		fi
		echo "snapshot: start canceled"
		return 1
	fi
	# A window closed while the snapshot was taken: its close handler may have run before the row
	# existed, so nothing else would end the session before Cadabra quits.
	chat_window_is_open "$win"
	local still_open=$?
	if [ "$still_open" -ne 0 ]; then
		echo "snapshot: the window closed while $id started; releasing it"
		snapshot_release "$win"
		return 1
	fi
	echo "snapshot: session $id ($place, project $project)"
	snapshot_line_show "$win"
	return 0
}

# chat_engine_transport_config <win> <engine> <model-path> <use-tools> <external-command> [port]
#                              [retiring-model-path] [retiring-window]
#   Everything ONE engine needs to exist before the window can talk, ending in the ACP transport
#   JSON: the availability gate on foundation, the resolved directory on mlx, the llama-server
#   launch on gguf, the configured command line on external.
#
#   The last two are only ever set by the one caller that starts a server while the engine it
#   replaces is still resident - the switch arriving at gguf from mlx - and are passed through to
#   launch_model_on_port, which is where they mean something. The window among them is a claim that
#   the caller can find its own agent in the process table, not simply a repeat of <win>.
#
#   Split out of chat_engine_load for the in-place model switch, which prepares exactly the same
#   four engines for a window that already has one. What stayed behind in the load is what only a
#   FIRST load does: claiming the window's port, stamping it, and minting the line the
#   conversation opens with.
#
#   CALL IT AS A PLAIN COMMAND, NEVER IN $( ). It returns 0 with the JSON in CHAT_ENGINE_CONFIG,
#   or 1 with CHAT_ENGINE_CONFIG empty - and every path that returns 1 has already put an alert
#   in front of the user. It cannot hand the JSON back on stdout: the branches below, and
#   launch_model_on_port under them, log their progress there and that log is the handler's own
#   record of what happened. A command substitution would capture those lines in front of the
#   JSON, the element would reject the value it was given, and the load would look like a silent
#   no-op on the old engine. The gguf branch also reports its label out of band, in
#   LAUNCHED_MODEL_LABEL, which a subshell would lose along with everything else it set.
CHAT_ENGINE_CONFIG=""
chat_engine_transport_config() {
	local win="$1" engine="$2" model_path="$3" use_tools="$4" external_command="$5" port_num="$6"
	local retiring="$7" retiring_win="$8"
	local agent_bin base_url engine_ready
	local fm_probe fm_reason fm_summary
	# All four engines end at the same place - one ACP transport in states["config"] - and differ
	# only in what has to exist first, and therefore in what can fail. The element builds its
	# transport when this config lands, so the composer enables exactly when the engine is ready;
	# on a switch it REPLACES the transport it has, which is the same moment for the same reason.
	agent_bin="$OMC_APP_BUNDLE_PATH/Contents/Support/MLX/mlx-agent"
	CHAT_ENGINE_CONFIG=""

	# Dispatched on the ENGINE alone - "external" is one of its values here, set by the caller,
	# rather than the separate external_active flag chat_engine_load is handed. A switch has no
	# such flag to pass, and one variable saying what is being prepared is what lets every caller
	# reach the same four branches.
	if [ "$engine" = "external" ]; then
		# An ACP agent the user configured instead of the bundled one - opencode, the Claude
		# Code ACP adapter, anything that speaks ACP over stdio. It is checked FIRST, and the model
		# path it is handed is ignored: the picker's engine describes which weights mlx-agent would
		# load, and on this path mlx-agent is not in the picture at all - the external agent brings
		# its own model, its own provider credentials and its own tool loop.
		#
		# Nothing is launched or health-checked out here. There is no server to own (that is the
		# agent's business) and no weights to find, so the transport is complete as soon as there
		# is a command to run - exactly like the mlx branch, and for the same reason. A bad
		# command surfaces as an ACP launch error in the window, which is where the user can see
		# and fix it, rather than as an alert out here that cannot say much more than "it failed".
		echo "external agent: $external_command"
		if [ "$AICHAT_FORCE_OPENAI_SSE" = "1" ]; then
			# Same as the other no-server paths: the escape hatch IS the direct-to-llama-server
			# transport, and this path runs no llama-server.
			echo "AICHAT_FORCE_OPENAI_SSE=1 ignored: an external ACP agent runs no llama-server"
		fi
		if [ -z "$external_command" ]; then
			engine_ready=1
			echo "external agent: no command configured"
			"$alert" --level "stop" --title "$APPLET_NAME" --ok "OK" \
				"No external agent command is configured.

Choose one under Tools > External ACP Agent, or pick a local model instead."
		else
			# Where the agent runs is the user's choice per agent (Select ACP Agent). A box has
			# its own path below; this Mac keeps the one that was always here.
			local stored_agent="$(acp_agent_stored_id)"
			stored_agent="${stored_agent:-custom}"
			local run_in="$(acp_agent_run_in "$stored_agent")"
			if [ "$run_in" != "mac" ]; then
				chat_engine_box_transport "$win" "$external_command" "$stored_agent" "$run_in" "$use_tools"
				return $?
			fi
			# How much it asks on this Mac. A value that cannot be read is refused rather than
			# read as the agent's own settings, which may be freer than the user chose.
			local mac_level="$(acp_agent_mac_level "$stored_agent")"
			local mac_recipe="$stored_agent"
			case "$stored_agent" in
				custom|custom:*) mac_recipe="" ;;
			esac
			case "$mac_level" in
				default|free|ask|plan)
					CHAT_ENGINE_CONFIG=$(aichat_acp_transport_json "$agent_bin" external "$external_command" "$win" "$use_tools" "$mac_level" "$mac_recipe") ;;
				*)
					CHAT_ENGINE_CONFIG=""
					echo "external agent: level on this Mac unreadable ($mac_level)" ;;
			esac
			if [ -n "$CHAT_ENGINE_CONFIG" ]; then
				engine_ready=0
			else
				engine_ready=1
				echo "external agent: transport JSON came back empty; refusing to inject"
				"$alert" --level "stop" --title "$APPLET_NAME" --ok "OK" \
					"Could not prepare the external agent for this conversation.

If it was set to ask before changes, only plan or work without asking, choose that again under Tools > External ACP Agent."
			fi
		fi
	elif [ "$engine" = "foundation" ]; then
		# The lightest path of the three: no server to launch, no weights to map, no model to
		# name. The model belongs to the OS, so mlx-agent is handed a backend and nothing else -
		# passing --model here would be refused, since there is only one model and it is not ours.
		#
		# This is also THE LAST AVAILABILITY GATE, and it cannot be left to the picker. The
		# picker's check is not the last thing before launch: with tools on, the user is routed
		# through the MCP servers dialog first and may spend minutes there (its Start handler
		# re-arms the launch queue with a fresh epoch for exactly that reason), and this window
		# can also open from the launch queue or a restored session, neither of which probed at
		# all. Apple Intelligence can be switched off in any of those gaps.
		#
		# Without a gate here the failure lands badly. Building this transport cannot realistically
		# fail, so the window would open looking ready - a model named in its bar, an enabled
		# composer - and then mlx-agent would exit 2 at spawn with its reason on stderr, leaving a
		# dead composer or a raw transport error where the app already knows how to show an
		# actionable alert.
		if [ "$AICHAT_FORCE_OPENAI_SSE" = "1" ]; then
			# Same reasoning as the mlx branch: that escape hatch IS the direct-to-llama-server
			# transport, and there is no server on this path. Say it is ignored rather than
			# pointing the window at a port nothing is listening on.
			echo "AICHAT_FORCE_OPENAI_SSE=1 ignored: the foundation engine runs no llama-server"
		fi
		echo "foundation engine: mlx-agent uses Apple's on-device model; no llama-server, no weights"
		fm_probe=$(foundation_probe)
		fm_reason=$(printf '%s' "$fm_probe" | /usr/bin/cut -f1)
		fm_summary=$(printf '%s' "$fm_probe" | /usr/bin/cut -f2)
		if [ "$fm_reason" != "available" ]; then
			engine_ready=1
			echo "foundation engine: not usable ($fm_reason: $fm_summary)"
			"$alert" --level "stop" --title "$APPLET_NAME" --ok "OK" \
				"The on-device model is not available right now.

${fm_summary}"
		else
			CHAT_ENGINE_CONFIG=$(aichat_acp_transport_json "$agent_bin" foundation "" "$win" "$use_tools")
			# Injecting "" would leave the composer disabled under a model bar naming a loaded
			# model, and nothing on this path would inject again.
			if [ -n "$CHAT_ENGINE_CONFIG" ]; then
				engine_ready=0
			else
				engine_ready=1
				echo "foundation engine: transport JSON came back empty; refusing to inject"
				"$alert" --level "stop" --title "$APPLET_NAME" --ok "OK" \
					"Could not prepare the on-device model for this conversation."
			fi
		fi
	elif [ "$engine" = "mlx" ]; then
		# No server on this path. mlx-agent maps the weights itself, so there is nothing to
		# launch, health-check, register or reap, and nothing to be ready FOR: the transport is
		# complete the moment we can name the model directory. A bad or unloadable model surfaces
		# as an ACP error in the window instead of a failed health probe out here.
		if [ "$AICHAT_FORCE_OPENAI_SSE" = "1" ]; then
			# The escape hatch is llama-server-only by construction (it IS the direct-to-server
			# transport). There is no server on the mlx path, so honour it would mean pointing the
			# window at a dead port. Say so rather than failing mysteriously.
			echo "AICHAT_FORCE_OPENAI_SSE=1 ignored: the mlx engine runs no llama-server"
		fi
		echo "mlx engine: mlx-agent loads $model_path in-process; no llama-server"
		CHAT_ENGINE_CONFIG=$(aichat_acp_transport_json "$agent_bin" mlx "$model_path" "$win" "$use_tools")
		# There is no health probe on this path, so the transport JSON is the ONLY thing that can
		# be wrong before injection. Injecting "" would leave the composer disabled under a model
		# bar naming a loaded model, and nothing on this path would inject again - failing
		# silently in the one place with no server to blame.
		if [ -n "$CHAT_ENGINE_CONFIG" ]; then
			engine_ready=0
		else
			engine_ready=1
			echo "mlx engine: transport JSON came back empty; refusing to inject"
			"$alert" --level "stop" --title "$APPLET_NAME" --ok "OK" \
				"Could not prepare the MLX engine for this model."
		fi
	else
		# The port belongs to the WINDOW, not to this call, and the CALLER is what claims it: a
		# first load takes a free one from the range (see aichat.library.sh) and stamps it; a
		# gguf-to-gguf switch hands back the port that window already owns, which is why its agent
		# never has to be replaced; and a switch arriving from an engine that had no server claims
		# one of its own. Other windows keep their own servers on their own ports throughout.
		if [ -z "$port_num" ]; then
			# A caller is expected to claim a port before it calls, and to say so in its own words
			# when it cannot. This is here because the alternative to refusing is a baseURL with no
			# port in it - built, injected and accepted - which is the one failure on this path that
			# nothing downstream would report. It alerts like every other refusal here, rather than
			# leaving a dead composer on screen with the reason only in the handler log.
			engine_ready=1
			echo "gguf engine: no port to launch on; refusing to inject"
			"$alert" --level "stop" --title "$APPLET_NAME" --ok "OK" \
				"Could not prepare the llama-server engine for this model."
		else
			base_url="http://127.0.0.1:${port_num}/v1"

			echo "Starting llama-server on port $port_num..."
			launch_model_on_port "$model_path" "$win" "$port_num" "$retiring" "$retiring_win"
			engine_ready=$?
		fi

		if [ "$engine_ready" = 0 ]; then
			if [ "$AICHAT_FORCE_OPENAI_SSE" = "1" ]; then
				# Escape hatch: talk to llama-server directly, no agent, no tools. Kept only to
				# isolate an ACP-vs-server problem during the transition; removed in a later phase.
				CHAT_ENGINE_CONFIG=$(/usr/bin/printf '{"protocol":"openai-sse","transport":{"baseURL":"%s","model":"auto","params":{"reasoning_format":"auto","stream_options":{"include_usage":true}}}}' "$base_url")
				echo "AICHAT_FORCE_OPENAI_SSE=1: injecting the legacy openai-sse transport"
			else
				# All-ACP: the window speaks ACP to the bundled mlx-agent, which runs the tool loop
				# and the MCP stdio servers and generates through the llama-server we just launched
				# (--backend openai --base-url). The applet keeps FULL ownership of llama-server;
				# mlx-agent only talks to it, which is why the agent gets no --model here.
				CHAT_ENGINE_CONFIG=$(aichat_acp_transport_json "$agent_bin" openai "$base_url" "$win" "$use_tools")
			fi
			# The same refusal the other three branches make, and the only one with a RUNNING
			# server behind it. Injecting "" would leave the composer permanently disabled under a
			# model bar naming a loaded model, and llama-server would go on holding the weights
			# for a window that can never reach it. So the caller undoes the launch, exactly as it
			# does for a launch that never came up: a first load stops the server and rolls its
			# stamps back.
			if [ -z "$CHAT_ENGINE_CONFIG" ]; then
				engine_ready=1
				echo "gguf engine: transport JSON came back empty; refusing to inject"
				"$alert" --level "stop" --title "$APPLET_NAME" --ok "OK" \
					"Could not prepare the llama-server engine for this model."
			fi
		fi
	fi
	return $engine_ready
}


# chat_engine_load <win> <model-path> <use-tools> <external-active>
#   Prepares the engine for <win> and injects the ACP transport into the Chat element's
#   states["config"], which is the moment the composer comes alive. Stamps the per-window model
#   / agent keys, remembers the model as a recent, names it in the model bar, and raises and
#   drops the loading overlay around the whole thing.
#
#   Returns 0 when the window can talk, 1 when it cannot - and every path that returns 1 has
#   already put an alert in front of the user, because out here there is nothing left to say
#   about it that they could act on.
chat_engine_load() {
	local win="$1" model_path="$2" use_tools="$3" external_active="$4"
	local engine model_label chat_config engine_ready
	local external_command port_num

	# ── Which engine? ─────────────────────────────────────────────────────────────
	# The model's SHAPE decides, not a setting: a .gguf FILE runs on llama-server (this applet
	# owns the server; mlx-agent reaches it with --backend openai), while a safetensors
	# DIRECTORY is loaded in-process by mlx-agent itself (--model, no server anywhere). Detect
	# once, here, and branch on it below - the picker made the same call using the same helper.
	engine=$(model_engine "$model_path")
	if [ -z "$engine" ] && [ "$external_active" = "true" ]; then
		# Expected on this path and not a problem: there may be no model path at all, and even if
		# a stale one is still queued from a previous pick, mlx-agent is not what is being
		# launched. The dispatch below ignores $engine entirely when the external agent is on.
		echo "external agent active: skipping model/engine detection"
	elif [ -z "$engine" ]; then
		model_alert_not_loadable "$model_path"
		return 1
	elif [ "$engine" = "gguf" ] && [ "$external_active" != "true" ]; then
		# A helper file, or a model without its lookup table: refused with the reason rather
		# than left to llama-server's "tensor not found".
		model_alert_gguf_problem "$model_path" && return 1
	fi

	# The external check joins the two guards above for the same reason they have it: this branch
	# can abort the launch over a model the external path was never going to load, and it exits
	# before BOTH per-window stamps below, leaving the window with no engine identity at all.
	if [ "$engine" = "mlx" ] && [ "$external_active" != "true" ]; then
		chat_engine_physical_mlx_dir "$model_path" || return 1
		model_path="$CHAT_ENGINE_MODEL_PATH"
	fi

	# One label for both engines: for a gguf this is the filename minus .gguf (exactly what the
	# server library's LAUNCHED_MODEL_LABEL used to produce), for an mlx dir it is <org>/<name>
	# rather than the snapshot hash.
	if [ "$external_active" = "true" ]; then
		# Named here rather than in the dispatch below, because the loading overlay is raised
		# before it and would otherwise be labeled with the empty string that
		# model_display_label returns for an absent model path.
		#
		# acp_agent_display_label, not the bare acp_agent_stored_label: this value is ALSO what
		# the aichatv2_agent_ stamp below carries, and the two are read by different code paths -
		# the model bar is written from this one, while chat_engine_label reads the stamp for the
		# line that opens the conversation and for meta.json. When they disagreed the bar named
		# "opencode" and the transcript named "opencode 1.17.13". init cannot call
		# chat_engine_label itself - it runs before its own stamps exist - so computing the richer
		# label once here and reusing it is what keeps the two in step.
		model_label=$(acp_agent_display_label)
	else
		model_label=$(model_display_label "$model_path")
	fi
	echo "engine = $engine, model_label = $model_label"

	# WHAT THIS WINDOW CLAIMED BEFORE WE TOUCHED IT, so a load that fails can put it back. The
	# stamps below go in BEFORE the five branches that can fail (no free port, a launch that
	# never answers, a transport that comes back empty on mlx / external / foundation), and a
	# window left stamped with a model it never loaded is not merely untidy - it is stuck. The
	# picker reads exactly this pair to decide a window is still empty, so the retry is refused
	# as "model unchanged", and a retry with a DIFFERENT gguf is routed to the in-place switch,
	# which relaunches a server under a Chat element that never received a config: a window
	# naming a loaded model over a composer that can never enable.
	#
	# aichat.chat.switch.model.sh has carried this rollback since the day a failed switch could
	# strand a window; a first load needs it for the same reason and could not have it until the
	# stamps started naming the right window.
	local prev_model_path prev_agent prev_port prev_tools
	prev_model_path=$(pb_get "aichatv2_modelpath_${win}")
	prev_agent=$(pb_get "aichatv2_agent_${win}")
	prev_port=$(pb_get "aichatv2_port_${win}")
	prev_tools=$(pb_get "aichatv2_tools_${win}")

	# Stamp the model path for this window so the history entry handler (aichat.chat.entry.sh)
	# can record it in the session's meta.json (list display + info line) and so the model
	# switch handler can compare against the currently-loaded model. Stamped AFTER the mlx
	# symlink resolution above, so the comparison is against the path actually loaded.
	pb_set "aichatv2_modelpath_${win}" "$model_path"

	# The same stamp for the other kind of conversation. An external agent has no model path, so
	# without this the entry handler recorded an EMPTY model into meta.json and every external
	# conversation showed a blank where every other row names its model - in the history list, in
	# the info strip, and in the preview. Empty for a local model, which is what keeps the two
	# mutually exclusive downstream.
	if [ "$external_active" = "true" ]; then
		# Reuses the value computed above rather than calling the label function a second time.
		# Not just to save the forks: two independent reads of a MUTABLE plist can disagree, and
		# the Test dialog writes verifiedVersion, so a badly timed press between them would
		# reintroduce exactly the bar-versus-stamp mismatch this pairing exists to prevent. One
		# read, one value, and the agreement is structural instead of coincidental.
		pb_set "aichatv2_agent_${win}" "$model_label"
		# And blank the model path, so the exclusivity the readers rely on is ENFORCED here rather
		# than merely documented. AICHAT_MODEL_PATH is normally already empty on this path, but it
		# is resolved after the explicit-model-wins override above, so a stale legacy pasteboard
		# value could still reach this line and produce a meta.json claiming both a model and an
		# agent. The agent is what actually ran; the model path would be a lie about a file that
		# was never loaded.
		#
		# DO NOT REMOVE AS REDUNDANT. It also carries a second property, further away: the pair is
		# how every reader tells an agent's window from a model's, and the switch is the reader with
		# teeth - it refuses an agent's window outright (a conversation cannot be moved from an agent
		# to a local model) and decides the whole engine matrix from these two stamps plus the port.
		# A stale model path here would present an agent's window as a model's, and the switch would
		# respawn its agent as a local model - leaving the agent stamp attached to a conversation the
		# local model produced.
		pb_set "aichatv2_modelpath_${win}" ""
	else
		pb_set "aichatv2_agent_${win}" ""
	fi

	# WHAT THIS WINDOW RUNS WITH, kept because nothing else remembers it. The tools decision is
	# made once per window - in the picker, or in the MCP servers dialog behind it - and then lives
	# only in the agent's argv, where no handler can read it back. The model bar's next pick needs
	# it: without this the picker offers an unchecked box, and a switch would answer "no tools" for
	# a conversation that has been using them, silently rebuilding the agent without its servers.
	pb_set "aichatv2_tools_${win}" "$use_tools"

	chat_engine_remember_recent "$model_path"

	chat_loading_overlay_show "$win" "$model_label"

	# ── A clean slate before anything of ours is launched ────────────────────────
	# Both callers need this and neither should have to remember it, which is why it sits
	# inside the load rather than in front of the two calls to it.
	#
	# UNDER THE SPINNER, and that is the whole reason it sits here rather than at the top of the
	# function where it used to. Two process-table walks and, when it finds victims, a half-second
	# grace before the KILL - a second of work in the worst case, during which the window would
	# otherwise sit there showing an empty chat and saying nothing at all. It used to write
	# "loading model" to the title first, for exactly this stretch; the title says nothing now, so
	# the sweep moved under the overlay instead.
	#
	# ORDER STILL HOLDS, which is what makes the move safe: everything that runs between the old
	# position and this one is pasteboard stamps and label work, and the two things this must
	# precede - the port claim below and the llama-server launch inside the transport builder -
	# both still come after it. A sweep that ran after the port scan would let a port held by an
	# orphan push this window onto a different one, or run the range out entirely.
	[ -f "$prefs" ] && "$plister" delete "$prefs" "/server-windows" 2>/dev/null

	stop_orphaned_servers

	# Safety net: kill any of this bundle's llama-server / MCP server / mlx-agent processes that
	# a previous session orphaned onto launchd. Pairs with the registry-based
	# stop_orphaned_servers above, and runs before this session launches its server.
	reap_orphaned_bundle_processes

	# The engine itself, prepared by the same function the in-place switch calls. Everything
	# above this line is what makes a window ready to RECEIVE an engine; everything below is what
	# a window does once it has one.
	if [ "$external_active" = "true" ]; then
		# So the ready/failed lines at the bottom name what actually ran. $engine still holds the
		# engine of whatever model the picker last selected, which is not what is being launched.
		engine="external"
		external_command=$(acp_agent_stored_command)
	fi

	engine_ready=0
	if [ "$engine" = "gguf" ]; then
		# Multi-model: claim a free port for THIS window from the range (see aichat.library.sh)
		# and stash it, so the in-place switch handler relaunches on the same port. Claimed out
		# here because allocating one is what a FIRST load does: a switch either reuses this
		# stamp or, arriving from an engine that never had a server, claims its own.
		port_num=$(find_free_port_in "$LLAMA_PORT_RANGE_START" "$LLAMA_PORT_RANGE_END")
		if [ -z "$port_num" ]; then
			engine_ready=1
			echo "no free llama-server port in ${LLAMA_PORT_RANGE_START}-${LLAMA_PORT_RANGE_END}"
			"$alert" --level "stop" --title "$APPLET_NAME" --ok "OK" \
				"Too many models are already running. Close a model window and try again."
		else
			pb_set "aichatv2_port_${win}" "$port_num"
		fi
	fi

	# A local model's tools in an AgentVM box: the box first, since the MCP config the transport
	# generates runs its servers there. Before the llama-server launch, so a box that cannot start
	# costs no model load.
	if [ "$engine_ready" = 0 ] && [ "$external_active" != "true" ]; then
		chat_engine_tools_box "$win" "$use_tools"
		engine_ready=$?
	fi

	if [ "$engine_ready" = 0 ]; then
		chat_engine_transport_config "$win" "$engine" "$model_path" "$use_tools" \
			"$external_command" "$port_num"
		engine_ready=$?
		chat_config="$CHAT_ENGINE_CONFIG"
	fi

	# The project snapshot, last before the transport goes in: the agent starts the moment it lands.
	if [ "$engine_ready" = 0 ]; then
		chat_engine_snapshot "$win" "$external_active" "$use_tools"
		engine_ready=$?
	fi

	if [ "$engine_ready" = 0 ]; then
		"$dialog" "$win" "$CHAT_ELEMENT_ID" omc_set_state config "$chat_config"
		chat_model_bar_set "$win" "$model_label"
		allow_folder_button "$win"
		echo "chat ready ($engine, $model_label) - injected states[config]"
		# THE CONVERSATION'S OPENING LINE, minted at the moment its model becomes known - this
		# window can answer as of the line above - and HELD for the first message, which is the
		# only place it can lead the conversation instead of interrupting it. Displayed and
		# recorded by that message, and by nothing else: a window that is only read shows no line
		# and records none. See the marker section in aichat.history.library.sh.
		#
		# "resumed" when a saved conversation is already loaded here. That is the empty window
		# opened to READ one, now being handed its first model: the click that loaded the
		# conversation could not mint a marker, because there was no engine yet to name in it.
		#
		# DECIDED BY WHAT THE WINDOW IS SHOWING, not by what the sidebar armed, because the two can
		# disagree. A click whose conversation fails to load clears the arm and leaves the PREVIOUS
		# one displayed and bound (aichat.history.selection.changed.sh), so a window reading the arm
		# would announce a fresh start at the bottom of a conversation it is still showing.
		#
		# And the arm is re-set from the binding, so the marker shown here is one a turn can
		# actually record: aichat.chat.entry.sh commits only for the conversation the arm names.
		# In the ordinary path this writes back the value that is already there.
		local resume_sid
		resume_sid=$(pb_get "aichatv2_session_${win}")
		if [ -n "$resume_sid" ]; then
			pb_set "aichatv2_resume_pending_${win}" "$resume_sid"
			history_marker_lead "$win" "$CHAT_ELEMENT_ID" resumed "$model_label"
		else
			history_marker_lead "$win" "$CHAT_ELEMENT_ID" started "$model_label"
		fi
	else
		# Every path that sets engine_ready=1 has already alerted: wait_for_server /
		# report_server_launch_failure / the no-port branch on gguf, the empty-transport check on
		# each of the four engines, and the availability refusal on foundation.
		#
		# The server first, when there is one to stop. A gguf launch that came up and was then
		# refused an empty transport leaves llama-server running and REGISTERED to this window,
		# holding the whole model in memory for a conversation that never started. It would go on
		# doing that until the window closes, and a second attempt would claim a different port and
		# launch a second server beside it. Nothing to stop on the other engines (they launch no
		# server) or when the port claim itself failed, and stop_window_server says so and returns.
		[ -n "$port_num" ] && stop_window_server "$win" "ENGINE-LOAD-FAILED"
		# And the box, when one was started for an engine that then failed or a start the user
		# canceled at the snapshot: nothing will use it. An agent's box that failed itself was
		# released where it failed, and a window without a box has nothing to release. The box line
		# goes with it, since it would describe a box the window no longer has.
		boxsession_release "$win"
		"$dialog" "$win" "$boxsession_line_row_id" omc_remove_element 2>/dev/null
		# Un-claim the window next. Nothing was injected, so it is driving nothing, and the
		# stamps are what every other handler reads to decide what it is driving - leaving them
		# set describes a model that is not loaded and locks the window out of a second attempt.
		# The port goes back too: it was claimed before the launch that failed, and a stamped
		# port is what lets the in-place switch believe this window has a server to restart.
		pb_set "aichatv2_modelpath_${win}" "$prev_model_path"
		pb_set "aichatv2_agent_${win}" "$prev_agent"
		pb_set "aichatv2_port_${win}" "$prev_port"
		pb_set "aichatv2_tools_${win}" "$prev_tools"
		echo "engine load failed (engine=$engine, engine_ready=$engine_ready)"
	fi

	# Load finished (success or failure): remove the loading spinner overlay.
	chat_loading_overlay_hide "$win"

	return $engine_ready
}

# chat_engine_switch <win> <model-path> <use-tools>
#   Change the model of an OPEN conversation, in place. The window keeps its transcript and its
#   session binding; what changes is what answers the next message, and the model bar that names
#   it.
#
#   Returns 0 when the window is talking to the new model, 1 when it is still talking to the old
#   one - and every path that returns 1 has already alerted, or had nothing to say that the user
#   could act on (an external agent's window, which the picker refuses before it ever chains here).
#
#   THE MATRIX, and why there is one. What a model IS decides what has to happen to change it:
#
#     current  target        what changes                                       re-inject?
#     gguf     gguf          llama-server restarts on the window's own port      only if the
#                                                                                tools decision
#                                                                                changed
#     gguf     mlx/found.    the agent's argv, and the server is no longer ours   yes, then stop it
#     mlx/f.   gguf          a server has to exist before the agent asks for it   yes, after launch
#     mlx/f.   mlx/found.    the agent's argv                                     yes
#
#   Only the first cell can be done under the SAME agent process: llama-server serves whichever
#   model it has loaded, the agent's argv never mentions it, and the agent's own conversation
#   array survives the restart - which is the semantics that cell wants. Every other cell changes
#   the argv, so the agent must be replaced, and replacing it is exactly what re-injecting
#   states["config"] does: ChatStore stops the old transport (SIGTERM, SIGKILL after a grace),
#   attaches the new one and re-primes it from the transcript on screen, so the conversation
#   carries over to a process that never saw it. The element was long believed to freeze its
#   transport on the first config; it does not, and never did (ChatStore.reconcileConfig).
#
#   WHAT THE WINDOW HAS decides the current side, not model_engine of its stamped path: a model
#   deleted from disk since it was loaded reports no engine at all, and that window is still
#   running it. A stamped port is a server; no port is mlx or the on-device model, which are the
#   same thing on the way out (nothing to stop).
chat_engine_switch() {
	local win="$1" model_path="$2" use_tools="$3"
	local current_agent prev_model_path prev_port prev_tools target_engine model_label
	local port_num engine_ready inject_needed retiring_win=""

	# Defense, not a policy: aichat.select.local.model.ok.sh refuses an agent window with the
	# "Open in a New Window?" alert and never chains here. A conversation cannot be moved from an
	# agent to a local model - the agent owns the session, the context and the tool loop, and none
	# of it is portable - so if one ever arrives, leave it exactly as it is.
	current_agent=$(pb_get "aichatv2_agent_${win}")
	if [ -n "$current_agent" ]; then
		echo "window $win runs the external agent \"$current_agent\"; not switching it to a local model"
		return 1
	fi

	target_engine=$(model_engine "$model_path")
	if [ -z "$target_engine" ]; then
		model_alert_not_loadable "$model_path"
		return 1
	fi
	if [ "$target_engine" = "gguf" ]; then
		model_alert_gguf_problem "$model_path" && return 1
	fi
	if [ "$target_engine" = "mlx" ]; then
		chat_engine_physical_mlx_dir "$model_path" || return 1
		model_path="$CHAT_ENGINE_MODEL_PATH"
	fi
	model_label=$(model_display_label "$model_path")

	prev_model_path=$(pb_get "aichatv2_modelpath_${win}")
	prev_port=$(pb_get "aichatv2_port_${win}")
	prev_tools=$(pb_get "aichatv2_tools_${win}")

	# The model this window is already running, picked again. The picker refuses that as "model
	# unchanged", but it compares the path it LISTED against the path this window stamped, and for
	# an MLX model reached through a symlink those differ - the stamp is the physical directory,
	# which is what mlx-swift-lm has to be given. Comparing after the resolution is what makes the
	# two agree, and what stops a pick that changes nothing from killing the agent, respawning it
	# and re-priming the whole conversation.
	# An EMPTY previous decision counts as unchanged here, exactly as it does in the gguf-to-gguf
	# rebuild test below and in the picker's own gate. A window loaded before the stamp existed has
	# no recorded decision to have changed, and reading "unknown" as "changed" would respawn its
	# agent - or restart its server, minutes on a large model - for a pick that asked for nothing.
	if [ "$model_path" = "$prev_model_path" ] && \
	   { [ -z "$prev_tools" ] || [ "$use_tools" = "$prev_tools" ]; }; then
		# NOTHING IS REPAIRED ON THE WAY OUT, and there is nothing left that needs it. This
		# branch used to re-set the title, because a failed switch left "failed to load model"
		# in it while the model bar went on naming the model that was still running, and
		# re-picking that model was the gesture most likely to reach here. The failure says so
		# in an alert now and writes nothing that outlives it, so the window this returns from
		# is already describing itself correctly.
		echo "window $win already runs $model_label; nothing to switch"
		return 0
	fi

	# TOOLS TURNED ON BY THE SWITCH, while Where tools run names an AgentVM box. A window whose tools
	# already run somewhere keeps them there (its tools record, or none for this Mac), but one that
	# had no tools has no box, and the config built below would run its servers on this Mac. The
	# box is started by a load, so the switch is refused rather than move the tools to this Mac.
	case "$use_tools:$prev_tools" in
		true:true|true:readonly|readonly:true|readonly:readonly|false:*|:*) ;;
		*)
			local box_tools_record="$(mcp_box_tools_get "$win")"
			local tools_run_in="$(mcp_tools_run_in)"
			if [ -z "$box_tools_record" ] && [ "$tools_run_in" != "mac" ]; then
				echo "switch refused: tools turned on for window $win, set to run in $tools_run_in, and it has no box"
				"$alert" --level "stop" --title "$APPLET_NAME" --ok "OK" \
					"Could not turn on tools for this conversation.

Cadabra's tools are set to run in an AgentVM box, and this conversation started without tools, so it has no box. Start a new conversation with tools on, or choose This Mac under Where tools run in Agentic Session Tools."
				return 1
			fi ;;
	esac
	echo "switching window $win to $model_label ($target_engine)"

	# A switch in progress shows in the loading overlay, and only there. This handler used to
	# retitle the window at every step of it, which is how a named conversation ended up with a
	# model's name where the user's title had been.
	chat_loading_overlay_show "$win" "$model_label"
	# THE PROJECT SNAPSHOT for a window that has none: a switch can turn tools on in a conversation
	# that started without them, and the tools then work on the project. Taken first, while the old
	# engine still answers, so a Cancel at its question leaves the window exactly as it was. A
	# window with a snapshot keeps it: taking another would end the one its changes are counted in.
	local snapshot_row="$(snapshot_registry_row "$win")"
	if [ -z "$snapshot_row" ]; then
		chat_engine_snapshot "$win" false "$use_tools"
		if [ $? -ne 0 ]; then
			echo "switch canceled at the snapshot; window $win stays on $prev_model_path"
			chat_loading_overlay_hide "$win"
			return 1
		fi
	fi
	# Stamped BEFORE the engine work because that work can run for minutes (up to a 300 s wait for
	# a large copy-loaded model) and other handlers in this window read the stamp while it is in
	# flight. Nothing between here and the launch reads it - the overlay and the button are passed
	# their labels - so the early stamp is about concurrency, not about this script.
	#
	# Rolled back below when the preparation fails. Leaving a failed model stamped used to be
	# invisible; it is not any more, because the resume marker reads this label at send time and
	# would name a model that never loaded.
	pb_set "aichatv2_modelpath_${win}" "$model_path"

	engine_ready=1
	inject_needed=0
	CHAT_ENGINE_CONFIG=""
	if [ -n "$prev_port" ] && [ "$target_engine" = "gguf" ]; then
		# ── gguf -> gguf: the cell that usually has nothing to re-inject ──────
		# The agent's argv names the PORT, not the model, so restarting llama-server under it is
		# the whole switch: launch_model_on_port frees this window's own port first (TERMing the
		# outgoing server and waiting for it to exit), and the agent's conversation array carries
		# over untouched to re-prefill against the new model on the next turn. That carry-over is
		# this cell's one real advantage, and it is worth keeping.
		#
		# Unless the TOOLS decision changed, which is the one part of the argv a switch can alter
		# here (--mcp-config appears or goes). Then the agent has to be replaced like anywhere else,
		# and building the transport is what replaces it.
		#
		# DECIDED BEFORE THE BUILD, not after. Building a transport is not a question: it
		# regenerates this window's MCP config from current preferences, or deletes it, as a side
		# effect of being asked - so a cell that keeps its agent must not ask. An empty previous
		# value is a window loaded before this stamp existed; that counts as unchanged, rather than
		# reading "unknown" as "changed" and rebuilding an agent that was fine.
		if [ -n "$prev_tools" ] && [ "$use_tools" != "$prev_tools" ]; then
			echo "tools decision changed ($prev_tools -> $use_tools); the agent is rebuilt with it"
			chat_engine_transport_config "$win" gguf "$model_path" "$use_tools" "" "$prev_port"
			engine_ready=$?
			if [ "$engine_ready" = 0 ]; then
				model_label="$LAUNCHED_MODEL_LABEL"
				inject_needed=1
			fi
		else
			launch_model_on_port "$model_path" "$win" "$prev_port"
			engine_ready=$?
			[ "$engine_ready" = 0 ] && model_label="$LAUNCHED_MODEL_LABEL"
		fi
		# ONE RESIDUAL, NAMED. If the launch above succeeds and the transport build after it does
		# not, the rollback below puts the model stamp back to the model this window WAS running -
		# but the server on its port is now serving the new one, and the old agent is still pointed
		# at that port, so the window would answer as the new model while every label named the old.
		# Not reachable in practice: on this engine the transport builder writes JSON on every path
		# it can take, including the one where the bundled Python is missing. Left as it is rather
		# than branched around, because the branch would be a second definition of "failed" in the
		# one cell that already has the most.
	elif [ "$target_engine" = "gguf" ]; then
		# ── mlx / on-device -> gguf: a server has to exist before the agent asks ──
		# ORDER IS FORCED. The new agent health-checks llama-server during session/new and gives up
		# after about seven seconds, which is far less than a model load, so the server must be up
		# BEFORE the injection - and that means the window's outgoing mlx-agent is still holding its
		# weights while the server is sized and started. Injecting first would free them but land
		# the new agent on a port nothing is listening to, which surfaces as an error in the
		# conversation.
		#
		# So the sizing is told what is leaving. Without it the outgoing model is charged as a live
		# sibling against a server that keeps its decision for the rest of its life, and the bill is
		# not small: a 4.4 GiB MLX model retiring under a 31B GGUF arrival cost 5987 MiB of a
		# 24248 MiB cap, which is what pushed --fit past dropping layers and down to its --fit-ctx
		# floor of 8192 tokens - too little to hold the conversation being switched, so the first
		# message after the switch failed.
		#
		# NOT A PROMISE THAT THE MEMORY IS FREE, and the difference matters. The outgoing agent dies
		# when the element reconciles the config injected BELOW, which cannot happen until this call
		# returns - and this call returns only after wait_for_server, whose limit scales with the
		# model and reaches 300 s. Both engines are therefore resident for the whole load of the
		# incoming one, so what may be discounted is bounded by the RAM the Metal cap leaves outside
		# itself. compute_server_memory_args owns that arithmetic.
		#
		# THE WINDOW IS PASSED ONLY WHEN THIS WINDOW'S AGENT CAN BE FOUND, which is when it was
		# launched with tools: that is what puts --mcp-config .../Sessions/<win>/ in its argv, and
		# an agent with no such marker is indistinguishable from any other window's. Saying so lets
		# the scan take a no-match as proof that our agent is already gone - a window whose agent
		# died still carries its model stamp, and without this the scan would discount whichever
		# OTHER window happens to be running the same model. An unstamped decision counts as no,
		# for the same reason it counts as unchanged everywhere else in this function.
		[ "$prev_tools" = "true" ] && retiring_win="$win"
		port_num=$(find_free_port_in "$LLAMA_PORT_RANGE_START" "$LLAMA_PORT_RANGE_END")
		if [ -z "$port_num" ]; then
			echo "no free llama-server port in ${LLAMA_PORT_RANGE_START}-${LLAMA_PORT_RANGE_END}"
			"$alert" --level "stop" --title "$APPLET_NAME" --ok "OK" \
				"Too many models are already running. Close a model window and try again."
		else
			pb_set "aichatv2_port_${win}" "$port_num"
			chat_engine_transport_config "$win" gguf "$model_path" "$use_tools" "" "$port_num" \
				"$prev_model_path" "$retiring_win"
			engine_ready=$?
			if [ "$engine_ready" = 0 ]; then
				model_label="$LAUNCHED_MODEL_LABEL"
				inject_needed=1
			else
				# The server may be UP and registered to this window: the launch succeeded and the
				# transport was refused after it. Nothing will ever talk to it, and the close handler
				# stops one server per window, so a later gguf-to-gguf switch on a fresh port would
				# strand this one until the app quits. A launch that never came up leaves nothing
				# registered and this says so and returns.
				stop_window_server "$win" "SWITCH-FAILED"
			fi
		fi
	else
		# ── anything -> mlx / on-device: the argv, and nothing else to build ──
		# The old agent is still answering until the injection below replaces it, so a failure here
		# costs nothing: nothing has been stopped, and the conversation continues on the old model.
		chat_engine_transport_config "$win" "$target_engine" "$model_path" "$use_tools" ""
		engine_ready=$?
		[ "$engine_ready" = 0 ] && inject_needed=1
	fi

	if [ "$engine_ready" != 0 ]; then
		# Put the window back the way it was found. On the gguf-to-gguf cell the previous server is
		# ALREADY GONE - launch_model_on_port frees the port before it spawns anything - so the
		# stamp goes back to the model the model bar is still showing, the only model this window
		# can honestly claim.
		#
		# THE TIMEOUT IS NOT AN EXCEPTION, though it looks like one. wait_for_server's 13 is a
		# /health poll that never checks the pid, so a model that died during tensor load reports
		# exactly like one still loading. And a server that timed out never reaches
		# register_started_server, so it is unprotected: the next chat window to open reaps it.
		# Keeping it stamped would name a model that is unregistered, unreachable and about to be
		# killed - and would leave prev_model_path pointing at it, so the NEXT failed switch would
		# roll back to a model that never loaded either.
		pb_set "aichatv2_modelpath_${win}" "$prev_model_path"
		pb_set "aichatv2_port_${win}" "$prev_port"
		echo "switch failed (target=$target_engine); window $win stays on $prev_model_path"
		chat_loading_overlay_hide "$win"
		return 1
	fi

	if [ "$inject_needed" = 1 ] && [ -n "$CHAT_ENGINE_CONFIG" ]; then
		# THE SWITCH ITSELF, for every cell that needed a different agent. The element stops the
		# process it has, attaches one built from this argv and primes it from the transcript on
		# screen; the conversation the user is looking at is what the new model is handed.
		"$dialog" "$win" "$CHAT_ELEMENT_ID" omc_set_state config "$CHAT_ENGINE_CONFIG"
		echo "injected states[config] for $target_engine"
		# THE OUTGOING SERVER, and only an outgoing one. The stamped port names the server this
		# window is LEAVING - unless the target is gguf, where the same port now carries the server
		# just launched for the model being switched TO. Without the second test, a gguf-to-gguf
		# switch that rebuilt its agent (a changed tools decision) would kill the server it had
		# just started, report success, and leave a live composer pointed at a dead port.
		if [ -n "$prev_port" ] && [ "$target_engine" != "gguf" ]; then
			# Stopped AFTER the injection and never before it. The injection is
			# what ends the old agent, and until it returns that agent may be mid-request against
			# this server: stopping it first would fail that request, and the failure would reach the
			# transcript as an error item and the journal as an error entry, moments before the agent
			# was going to be replaced anyway. Its memory overlaps the new agent's load only for the
			# time between the call above returning and the TERM below.
			stop_window_server "$win" "SWITCH"
			pb_set "aichatv2_port_${win}" ""
		fi
	fi

	pb_set "aichatv2_tools_${win}" "$use_tools"
	chat_engine_remember_recent "$model_path"
	chat_model_bar_set "$win" "$model_label"
	# After the tools stamp above: a switch may have turned the window's tools on or off.
	allow_folder_button "$win"

	# The handover, recorded in the conversation it happened in. This is the case the info pane
	# cannot describe at all: it names the model the session STARTED with, and an in-place switch
	# keeps the same session, so without a marker the transcript has two stretches of assistant
	# turns written by different models and nothing saying where one ends.
	#
	# It reaches the display NOW, through the element's append state: the transcript is never
	# re-injected by a switch (the cells that respawn the agent re-prime it from what is already
	# on screen), and re-injecting purely to show a marker would replace the display with the
	# journal's version of itself.
	#
	# Unless this window is still holding the marker that OPENS its next stretch of conversation -
	# minted when the window became able to answer, and still waiting because nothing has been said
	# into it since. Then the switch queues behind that marker instead of being recorded on its
	# own: both lead the first message, and the pair is recorded together by the turn that finally
	# arrives (aichat.chat.entry.sh). Recording it here could not work anyway - a brand-new window
	# has no session directory to record into yet - and this is what keeps the transcript agreeing
	# with what the user watched happen in the window.
	if [ -n "$(history_marker_pending "$win")" ]; then
		history_marker_lead "$win" "$CHAT_ELEMENT_ID" modelChanged "$model_label"
	else
		# The ordinary case: a conversation that has been spoken to, being handed to another model
		# between turns. The end of the transcript is exactly where this belongs, so it is recorded
		# and shown in one step.
		#
		# The armed-resume check stays as a floor under the queue. A conversation opened in a
		# window that had no engine to name shows no marker and queues nothing, so the queue alone
		# would read that state as "spoken to" and record a switch into a transcript nothing has
		# happened in - which is what this check has always been here to refuse.
		local switch_sid
		switch_sid=$(pb_get "aichatv2_session_${win}")
		if [ -n "$switch_sid" ] && \
		   [ "$(pb_get "aichatv2_resume_pending_${win}")" != "$switch_sid" ]; then
			history_mark_and_show "$win" "$CHAT_ELEMENT_ID" "$switch_sid" modelChanged "$model_label"
		fi
	fi

	echo "switched to $model_label"
	chat_loading_overlay_hide "$win"
	return 0
}
