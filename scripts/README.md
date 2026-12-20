# scripts/

Every `stoa-*` command, grouped by what it does. `install.sh` links each one
into `~/.local/bin` under its short name (`scripts/wallpaper/stoa-walls.sh` →
`stoa-walls`), so nothing you type changes with the folder it lives in.

| Folder | What lives there |
|---|---|
| `desktop/` | Session and shell: `stoa-bar`, `stoa-bar-toggle`, `stoa-wm`, `stoa-display`, `stoa-osd`, `stoa-screensaver`, `stoa-keybinds-bar`, `stoa-keybinds-toggle`, and the `stoa-settings` panel |
| `wallpaper/` | Wallpapers and the memento widget: `stoa-walls` (+ `stoa-walls-ai.py`), `stoa-quotes-sync`, `stoa-memento-data` |
| `drive/` | Cloud drives (rclone): `stoa-drive`, `stoa-drive-status`, `-pin`, `-unpin`, `-emblems` |
| `health/` | Checks and status for the bar pills: `stoa-doctor`, `stoa-doctor-status`, `stoa-health`, `stoa-vitals-status`, `stoa-hardware.py`, `stoa-load.py` (what is slowing the machine) |
| `system/` | System administration: `stoa-maintain`, `stoa-gpu-setup`, `stoa-firewall`, `stoa-locksmith`, `stoa-snapshot`, `stoa-snapshots/`, `stoa-footprint/` (disk map) |
| `files/` | File actions (Thunar "Stoatools"), `stoa-dfm/` (the dotfile manager fork), `stoa-sift/` (folder rules), `stoa-inspect.py` and `thunar-stoa/` (Thunar extension, C) |
| `input/` | Paste, OCR and text prediction: `stoa-paste`, `stoa-ocr`, `stoa-predict` (+ `.py`, `stoa-predict-protocols/`) |
| `ai/` | Local LLMs, one entry point: `stoa-models` (chooser: llama.cpp or Ollama, both in the browser as StoaAI), plus `stoa-models-llama` (llama serve with the GGUFs in `~/Models/texto`; presets in `config/llama/`), `stoa-models-ollama` (the llama chat UI talking to Ollama), `stoa-models-watch` (stops everything when the last chat tab closes), `stoa-models-ui.py` (renames the llama chat to StoaAI) and `stoa-mcp-web` (MCP server for web search/fetch) |
| `localai/` | LocalAI (text and image models in one server): `stoa-localai` (start/stop/open; models listed in `config/localai/models.yaml`) |
| `unsloth/` | Unsloth Studio (chat, fine-tuning and export) as a user service like LocalAI: `stoa-unsloth` (start/stop/open/logs; 127.0.0.1:8888, no Cloudflare tunnel, `~/Models/texto` added as a model folder) |
| `packages/` | Software: `stoa-store` (+ `stoa-store/`), `stoa-bauh.py`, `stoa-pkg-snapshot` |
| `tools/` | Everything else: `stoa-fetch`, `stoa-history.py`, `stoa-sync` |
| `lib/` | Shared libraries: shell (`stoa-paths.sh`, `stoa-wm.sh`, `stoa-yad.sh`) and Python (`stoa_ask.py`, one way to ask an AI, redacted) |
| `vendor/` | Upstream copies of the projects the Stoa forks track; see `vendor/README.md` |

## Adding a script

- Put it in the folder that matches what it does; a folder only makes sense
  if two or more scripts share it, so prefer an existing one.
- Find shared code relative to the script, not to the repo root. From
  `scripts/<folder>/stoa-x.sh`, the libraries are at `../lib` and the repo
  root is `../..` (resolve symlinks first: `readlink -f "${BASH_SOURCE[0]}"`).
- A script that needs a sibling (`stoa-walls` → `stoa-walls-ai.py`) keeps it
  in the same folder, so the lookup is just the script's own directory.
- Add the `_link` line to `install.sh`.
