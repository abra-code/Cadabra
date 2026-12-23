# Cadabra.app
![Cadabra Icon](Icon/Cadabra-macOS-256x256@1x.png)

Cadabra.app - macOS applet to run large language models locally, to chat with coding agents
that speak ACP (Agent Client Protocol), and to keep either one's work in an AgentVM box, a
virtual machine on your Mac

**[See how Cadabra works - an interactive presentation](https://abracode.com/Projects/Cadabra/)**

<a href="https://abracode.com/Projects/Cadabra/">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://abracode.com/Projects/Cadabra/images/poster-dark.png">
    <img src="https://abracode.com/Projects/Cadabra/images/poster-light.png" alt="Cadabra at a glance">
  </picture>
</a>

**What Cadabra does**

- **Local models.** Runs MLX and GGUF models on your Mac, with a native chat and tools the model
  can call (files and shell, web search, PDF, time).
- **ACP agents.** Drives external agents such as Claude Code, Codex, OpenCode or Gemini from the
  same chat window: any local agent that speaks ACP.
- **AgentVM boxes.** An agent can run in a separate macOS or Linux in a virtual machine instead of
  on your Mac, with one project folder shared, and so can a local model's tools (in a macOS box).
  Needs macOS 27 and the AgentVM app: https://github.com/abra-code/AgentVMApp
- **Review and undo.** A snapshot of the project before a session lets you see what the session
  changed and put any of it back.

Cadabra needs a Mac with Apple silicon and macOS 14.6 or later. The notarized app and its release
notes are at:<br>
https://github.com/abra-code/Cadabra/releases/latest

Cadabra is self-contained with the exception of external model files, which can be downloaded
from within the app or manually from:<br>
https://huggingface.co/models<br>
or<br>
https://www.modelscope.cn/models<br>

After the initial setup no network is required to query the local LLMs. An external agent uses
whatever service it is set up for.

---

## In Detail

One etymology of *abra-cadabra* is "I create as I speak" - the speaking carries over from the
app's old name, AIChat.

The chat is **native**: an ActionUI Chat element talking to the model over ACP, not a web view.
There is no bundled WebUI.

**Two engines, picked from the model itself:**

- **MLX** - an Apple-silicon model directory holding `config.json` + `*.safetensors` shards, run by
  the embedded `mlx-agent` (MLX / Metal, arm64 only):<br>
  https://github.com/abra-code/mlx-agent
- **GGUF** - a `.gguf` file, or a large model split into several, run by `llama-server` from the
  llama.cpp project:<br>
  https://github.com/ggml-org/llama.cpp/

Selecting a model is enough - a *file* is treated as GGUF, a *directory* with safetensors shards as
MLX - so both formats sit side by side in the same model list.

**Features**

- Local Models browser with a model selector, RAM-fit advisory, and per-model benchmark
- Faster generation with MTP (multi-token prediction), turned on by itself for GGUF models that
  have it; the benchmark compares the speed with it and without
- GGUF models in several files handled as one: split models, and models published without their
  embedding table or MTP part, which can use the one in another GGUF file on your Mac
- Identical GGUF files stored once: a download reuses a file you already have, and a button in the
  model selector finds the duplicates already on the disk
- Hugging Face browser for searching, filtering (Any / MLX / GGUF), downloading, and starting models
- Chat history: named, persisted conversations you can rename, reveal, delete, and continue
- In-place model switching from the chat toolbar, without opening a second window
- **MCP tool support** over stdio, owned by `mlx-agent`, with a servers dialog and an inspector:
  - Time (embedded `time-mcp`, a native program, no network)
  - Web Search & Fetch (`duckduckgo-mcp-server`)
  - PDF (embedded `pdfutil`, no network): inspection always, plus optional editing - merge, page ops, metadata, form fill, watermark, shrink - whose outputs are always new files (never an overwrite) and are permission-gated per call
  - Local files & shell, sandboxed via `replay`, with explicit read-only and read-write path lists
  - a session-wide **Allow Network** master switch that hard-gates the networked servers
  - **Auto Mode**, off by default, runs a local model's tools without asking each time. On your Mac,
    tools that could send data over the network ask again once a web page or search result is in the
    conversation.

**External ACP agents**

ACP (Agent Client Protocol) is the protocol a chat application and an agent talk over. Cadabra's
own chat with a local model uses it, and so can any agent installed on your Mac that speaks it.

- **Select ACP Agent** keeps the agents by name. A catalog comes with Cadabra: Claude Code and
  Codex (through their ACP adapters), OpenCode, Gemini, GitHub Copilot, Cursor, Grok, Kilo,
  Kimi Code, Mistral Vibe and Qwen Code. Any other agent is added by its command.
- Cadabra does not install the agents. Test says whether an agent is on this Mac and answers.
- For each agent you choose how much of Cadabra's MCP tooling it gets: nothing, the read-only
  servers, or all of them.
- **Runs in** chooses where the agent works: this Mac, or an AgentVM box.
- **Agent Autonomy** sets how much the agent may do on its own: work without asking, ask before
  changes, or only plan. On your Mac the default is the agent's own settings, and working without
  asking has no sandbox around it, so a box is the safer place for that.

**AgentVM boxes** (macOS 27 or later)

An agent that can run commands can do anything your account can. An AgentVM box is a separate
macOS or Linux running in a virtual machine on your Mac. What happens there stays there, apart
from the one project folder you share with it.

- **An external agent in a box.** The agent and every tool it starts run inside the box: a kept
  box, or a new disposable one that is deleted when the chat window closes.
- **A local model's tools in a box.** The model stays on your Mac, since it needs the Mac's memory
  and graphics processor; every tool call it makes runs in a macOS box.
- **Network.** A box reaches only the hosts its rules allow. A window lists the hosts it reached
  and those it was refused, and a refused host can be allowed there.
- **Keys.** An agent in a box cannot read the keys on your Mac. Keys... stores an API key in your
  login Keychain and gives the agent the one key you choose.
- **Review and undo.** Cadabra snapshots the project before a session (on by default for a box).
  Review Changes lists what the session changed, shows each file's differences, and undoes one
  change or all of them. Changes that could run something on your Mac later, such as a git hook,
  are flagged and listed first.
- **Tools > AgentVM Boxes** lists the boxes and starts and stops them.
- Linux boxes run external agents with the agents' own tools. Cadabra's MCP servers are macOS
  programs and run in macOS boxes only.

Images and boxes are made in the AgentVM app, a separate application:<br>
https://github.com/abra-code/AgentVMApp/releases<br>
On a macOS older than 27 everything runs on your Mac, as before. Help > AgentVM Boxes Help in the
app explains all of it.

**Sandbox on your Mac**

- The Local server (files and shell) runs in a sandbox that allows the project and a list of
  folders. **Sandbox packs** are named sets of folders for one kind of work (Xcode and Swift,
  CMake, Node.js, Python, Homebrew and others); you can record one of your own from a command.
- **Allow a Folder...** and **Allow Packs...** in a chat window let the tools use more while a
  conversation is running.
- The engines can run in a sandbox too: llama-server with Run Engine in Sandbox on, and mlx-agent
  when no tools run on your Mac.

Preferences and state live under `~/Library/Application Support/Cadabra` and the
`com.abracode.Cadabra` preference domains.

---

## Populating and Updating the App Bundle

The instructions below are needed only if you are cloning the repo and not running a pre-built
notarized app from a distribution archive.

`Cadabra.app` requires binaries that are excluded from git.

### Engines and tools (update-cadabra.sh)

`update-cadabra.sh` installs the runtime engines and tools into `Cadabra.app`, then codesigns the
bundle and verifies that they actually launch (`--help` lists every option):

```bash
./update-cadabra.sh                              # everything: llama.cpp (latest release) and the rest built from source
./update-cadabra.sh --version=b8797              # pin the llama.cpp build tag
./update-cadabra.sh --skip-llama                 # rebuild and redeploy everything but llama.cpp
```

| Component | Destination | Source |
| --- | --- | --- |
| `llama-server` + dylibs | `Contents/Support/Llama.cpp/` | downloaded GitHub release |
| `mlx-agent` + resource bundles | `Contents/Support/MLX/` | built from source with `xcodebuild` |
| `pdfutil` | `Contents/Support/` | built from source with `./build.sh` |
| `replay` | `Contents/Support/` | built from source with `xcodebuild` |
| `time-mcp` | `Contents/Support/` | built from source with `make` |
| `gguf-info` (reads GGUF model headers) | `Contents/Support/` | built from `Tools/gguf-info` in this repository with `swift build` |
| Python MCP server (search) | `Contents/Library/Packages/` | `pip install` with the bundle's own `python3` |

mlx-agent, pdfutil, replay and time-mcp are built from sibling checkouts (`--agent-repo=`,
`--pdfutil-repo=`, `--replay-repo=`, `--time-repo=`), each as it is. A tool with no checkout is
built from the source of its newest version tag, which the script downloads from GitHub.
gguf-info, the program that reads what a GGUF model is and needs from its header, is Cadabra's
own and is built from `Tools/gguf-info` (`--skip-gguf-info` leaves it as it is).

Cadabra carries no agent-vm and does not install one. Boxes need macOS 27 or later and run the
agent-vm that the AgentVM app (https://github.com/abra-code/AgentVMApp) installs for the user
(`~/.local/bin/agent-vm`), the same one Terminal runs. The AgentVM app also makes the images and
boxes; Cadabra's Tools > AgentVM Boxes only shows the boxes and starts and stops them. The developer
setting `/developer/agent-vm` in Cadabra's settings file points it at another
build, such as `~/Development/agent-vm/.build/signed/release/agent-vm`. An earlier build's
`Contents/Support/AgentVM/` is removed by the script.

**arm64 only:** Cadabra runs only on Macs with Apple silicon, so every engine is built and deployed
for arm64 alone, and the script refuses to run on an Intel Mac.

### Framework and executable (AppletBuilder.app)

Use **AppletBuilder.app** from Command Workshop (formerly OMC), version 6 or later, to add the
framework and executable binary:

- **Command.framework** -> `Cadabra.app/Contents/Frameworks/`
- **Cadabra** -> `Cadabra.app/Contents/MacOS/`

These are managed separately from the engine distributions and should be added via
AppletBuilder.app's workflow.

### Binaries excluded from git

Only the sources under `Contents/Resources` plus `Info.plist`/`PkgInfo` are tracked. Excluded:

```
Cadabra.app/Contents/Frameworks     Command.framework
Cadabra.app/Contents/MacOS          Cadabra
Cadabra.app/Contents/Library        embedded Python + MCP packages
Cadabra.app/Contents/Support        llama-server + dylibs, mlx-agent, pdfutil, replay, time-mcp, gguf-info
Cadabra.app/Contents/_CodeSignature
Cadabra.app/Contents/CodeResources  stapled notarization ticket
```

Sources:
  https://github.com/abra-code/OMC/releases (AppletBuilder.app, with the framework and applet executable)
  https://github.com/ggml-org/llama.cpp/releases (llama-server, dylibs)
  https://github.com/abra-code/mlx-agent (mlx-agent)
  https://github.com/abra-code/replay (replay)
  https://github.com/abra-code/pdfutil (pdfutil)
  https://github.com/abra-code/time-mcp (time-mcp)

---

**Legacy:** `AIChat.app` in this repo is Cadabra's predecessor, a GGUF-only chat in llama.cpp's own web
page. It is no longer developed. `update-llama-cpp.sh` installs its engine, and its framework and
executable come from an OMC 5 release.
