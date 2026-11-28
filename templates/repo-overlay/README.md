# Repo overlay

Everything a product repo keeps: a version pin plus pointers. Copy both files, set the pin, run the installer.

## `.agent-kit-version`

One line: the kit tag this repo installs (for example `v0.2.0`). Install the pinned version with `./install.sh --version pin --repo /path/to/repo`.

## `AGENTS.md` (overlay)

Keep it to pointers: who owns this repo, where its services start and stop, and the two or three docs that define its contracts. Everything shared stays in the kit. See `AGENTS.md.overlay.example` in this folder.
