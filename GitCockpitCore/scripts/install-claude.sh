#!/bin/zsh
# Builds gitcockpit and gitcockpit-mcp in release mode, installs them to a fixed place and
# registers the MCP server and the Git Cockpit skill with Claude Code (user scope, all projects).
#
#   scripts/install-claude.sh              # install to ~/.local/bin
#   PREFIX=/usr/local/bin scripts/install-claude.sh
#   scripts/install-claude.sh --no-claude  # only build and install the binaries
#   CODESIGN_IDENTITY="Apple Development: …" scripts/install-claude.sh
#
# Re-run it after pulling changes; it replaces the binaries and the registration.
#
# The binaries are signed with your "Apple Development" certificate and a fixed identifier, so
# the keychain recognizes them across rebuilds: answer the keychain prompt for the GitHub token
# once with "Always Allow". Without such a certificate they stay ad-hoc signed (prompt each build).

set -euo pipefail

PACKAGE_DIR="${0:A:h:h}"
PREFIX="${PREFIX:-$HOME/.local/bin}"
SKILLS_DIR="${CLAUDE_SKILLS_DIR:-$HOME/.claude/skills}"
REGISTER_CLAUDE=1
IDENTIFIER_PREFIX="com.CodebyCR"
[[ "${1:-}" == "--no-claude" ]] && REGISTER_CLAUDE=0

echo "→ Building release binaries"
swift build -c release --package-path "$PACKAGE_DIR" --product gitcockpit
swift build -c release --package-path "$PACKAGE_DIR" --product gitcockpit-mcp
BIN_DIR="$(swift build -c release --package-path "$PACKAGE_DIR" --show-bin-path)"

# Signing identity: $CODESIGN_IDENTITY, else the first valid "Apple Development" certificate.
IDENTITY="${CODESIGN_IDENTITY:-}"
if [[ -z "$IDENTITY" ]]; then
    IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
        | sed -n 's/^ *[0-9]*) [0-9A-F]* "\(Apple Development: .*\)"$/\1/p' | head -n 1)"
fi
if [[ -n "$IDENTITY" ]]; then
    echo "→ Signing with \"$IDENTITY\""
else
    echo "! No \"Apple Development\" certificate found; signing ad hoc (keychain asks after every build)." >&2
fi

echo "→ Installing to $PREFIX"
mkdir -p "$PREFIX"
for tool in gitcockpit gitcockpit-mcp; do
    # Copy to a temporary name and rename, so a running MCP server keeps its old file.
    cp "$BIN_DIR/$tool" "$PREFIX/.$tool.new"
    # A stable identifier and certificate give a stable designated requirement, which is what
    # the keychain's "Always Allow" remembers.
    codesign --force --sign "${IDENTITY:--}" --identifier "$IDENTIFIER_PREFIX.$tool" "$PREFIX/.$tool.new"
    mv -f "$PREFIX/.$tool.new" "$PREFIX/$tool"
done
# SwiftPM resource bundles (README renderer) must sit next to the executables.
for bundle in "$BIN_DIR"/*.bundle(N); do
    rm -rf "$PREFIX/${bundle:t}"
    cp -R "$bundle" "$PREFIX/"
done

if (( REGISTER_CLAUDE )); then
    if ! command -v claude >/dev/null; then
        echo "! claude not found; skipping the Claude Code registration." >&2
    else
        echo "→ Registering MCP server 'gitcockpit' with Claude Code (user scope)"
        claude mcp remove --scope user gitcockpit >/dev/null 2>&1 || true
        # No GITHUB_TOKEN needed: the server falls back to the token the app keeps in the keychain.
        claude mcp add --scope user gitcockpit -- "$PREFIX/gitcockpit-mcp"
    fi

    echo "→ Installing skill to $SKILLS_DIR/gitcockpit"
    mkdir -p "$SKILLS_DIR/gitcockpit"
    cp "$PACKAGE_DIR/Skills/gitcockpit/SKILL.md" "$SKILLS_DIR/gitcockpit/SKILL.md"
fi

echo "✓ $("$PREFIX/gitcockpit" --version) installed. Restart running Claude Code sessions to pick up the server."
