#!/usr/bin/env bash
# =============================================================================
# setup.sh — One-command installer for Claude Code Self-Learning Loop
# =============================================================================
#
# Usage:
#   git clone https://github.com/YOUR_USER/claude-self-learning.git
#   cd claude-self-learning
#   bash setup.sh
#
# What it does:
#   1. Checks that jq is installed
#   2. Copies hook scripts to ~/.claude/hooks/
#   3. Auto-configures settings.json with SessionStart + SessionEnd hooks
#   4. Appends the self-learning section to CLAUDE.md
#   5. Seeds the knowledge file with an initial entry
#
# Safe to run multiple times — skips steps that are already done.
# =============================================================================
set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

echo ""
echo "  Claude Code Self-Learning Loop — Setup"
echo "  ======================================="
echo ""

# ---------------------------------------------------------------------------
# Step 1: Check dependencies
# ---------------------------------------------------------------------------
if ! command -v jq &> /dev/null; then
  echo "  ERROR: jq is required but not installed."
  echo ""
  echo "    macOS:   brew install jq"
  echo "    Ubuntu:  sudo apt install jq"
  echo "    Fedora:  sudo dnf install jq"
  echo ""
  exit 1
fi
echo "  [1/5] jq found"

# ---------------------------------------------------------------------------
# Step 2: Copy hook scripts
# ---------------------------------------------------------------------------
mkdir -p ~/.claude/hooks
mkdir -p ~/.claude/learnings

cp "$SCRIPT_DIR/hooks/learning-inject.sh" ~/.claude/hooks/
cp "$SCRIPT_DIR/hooks/learning-extract.sh" ~/.claude/hooks/
chmod +x ~/.claude/hooks/learning-inject.sh
chmod +x ~/.claude/hooks/learning-extract.sh

echo "  [2/5] Hook scripts installed to ~/.claude/hooks/"

# ---------------------------------------------------------------------------
# Step 3: Auto-configure settings.json
# ---------------------------------------------------------------------------
SETTINGS_FILE="$HOME/.claude/settings.json"

if [ -f "$SETTINGS_FILE" ]; then
  # Check if hooks are already configured
  if grep -q '"SessionStart"' "$SETTINGS_FILE" && grep -q '"SessionEnd"' "$SETTINGS_FILE"; then
    echo "  [3/5] Hooks already configured in settings.json — skipped"
  else
    # settings.json exists but doesn't have our hooks yet
    # Use jq to safely merge in the new hook configuration
    TEMP_SETTINGS=$(mktemp)

    # Build the new hooks to merge
    NEW_HOOKS='{}'

    # Only add SessionStart if not present
    if ! grep -q '"SessionStart"' "$SETTINGS_FILE"; then
      NEW_HOOKS=$(echo "$NEW_HOOKS" | jq '.SessionStart = [{"matcher": "", "hooks": [{"type": "command", "command": "bash ~/.claude/hooks/learning-inject.sh", "timeout": 5000, "statusMessage": "Loading prior learnings..."}]}]')
    fi

    # Only add SessionEnd if not present
    if ! grep -q '"SessionEnd"' "$SETTINGS_FILE"; then
      NEW_HOOKS=$(echo "$NEW_HOOKS" | jq '.SessionEnd = [{"hooks": [{"type": "command", "command": "bash ~/.claude/hooks/learning-extract.sh", "timeout": 60000}]}]')
    fi

    # Merge into existing settings
    jq --argjson new_hooks "$NEW_HOOKS" '
      .hooks = (.hooks // {}) + $new_hooks
    ' "$SETTINGS_FILE" > "$TEMP_SETTINGS"

    if [ -s "$TEMP_SETTINGS" ] && jq empty "$TEMP_SETTINGS" 2>/dev/null; then
      mv "$TEMP_SETTINGS" "$SETTINGS_FILE"
      echo "  [3/5] Added SessionStart + SessionEnd hooks to settings.json"
    else
      rm -f "$TEMP_SETTINGS"
      echo "  [3/5] WARNING: Could not auto-configure settings.json"
      echo "         Please add hooks manually from examples/settings-snippet.json"
    fi
  fi
else
  # No settings.json exists — create a minimal one
  cat > "$SETTINGS_FILE" <<'SETTINGS_EOF'
{
  "hooks": {
    "SessionStart": [
      {
        "matcher": "",
        "hooks": [
          {
            "type": "command",
            "command": "bash ~/.claude/hooks/learning-inject.sh",
            "timeout": 5000,
            "statusMessage": "Loading prior learnings..."
          }
        ]
      }
    ],
    "SessionEnd": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "bash ~/.claude/hooks/learning-extract.sh",
            "timeout": 60000
          }
        ]
      }
    ]
  }
}
SETTINGS_EOF
  echo "  [3/5] Created settings.json with self-learning hooks"
fi

# ---------------------------------------------------------------------------
# Step 4: Append self-learning section to CLAUDE.md (if not already there)
# ---------------------------------------------------------------------------
CLAUDE_MD="$HOME/.claude/CLAUDE.md"

if [ -f "$CLAUDE_MD" ]; then
  if grep -q "Self-Learning Loop" "$CLAUDE_MD"; then
    echo "  [4/5] CLAUDE.md already has self-learning section — skipped"
  else
    cat >> "$CLAUDE_MD" <<'CLAUDE_EOF'

## Self-Learning Loop (Automatic)
- Prior session learnings are auto-injected at session start (decay-weighted, top 8)
- Decisions, learnings, mistakes, and patterns are auto-extracted at session end
- Storage: `~/.claude/learnings/knowledge.jsonl`
- Decay: ~17% weekly freshness decay — recent insights outweigh stale ones
- Help the extractor: use signal words like "decided to", "learned that", "the issue was", "gotcha", "the trick is" when making key observations
CLAUDE_EOF
    echo "  [4/5] Added self-learning section to CLAUDE.md"
  fi
else
  cat > "$CLAUDE_MD" <<'CLAUDE_EOF'
# Claude Code Instructions

## Self-Learning Loop (Automatic)
- Prior session learnings are auto-injected at session start (decay-weighted, top 8)
- Decisions, learnings, mistakes, and patterns are auto-extracted at session end
- Storage: `~/.claude/learnings/knowledge.jsonl`
- Decay: ~17% weekly freshness decay — recent insights outweigh stale ones
- Help the extractor: use signal words like "decided to", "learned that", "the issue was", "gotcha", "the trick is" when making key observations
CLAUDE_EOF
  echo "  [4/5] Created CLAUDE.md with self-learning section"
fi

# ---------------------------------------------------------------------------
# Step 5: Seed initial knowledge entry
# ---------------------------------------------------------------------------
NOW=$(date +%s)
if [ ! -f ~/.claude/learnings/knowledge.jsonl ] || [ ! -s ~/.claude/learnings/knowledge.jsonl ]; then
  echo "{\"timestamp\":$NOW,\"category\":\"pattern\",\"content\":\"Self-learning loop active — decisions, learnings, mistakes, and patterns are auto-captured and injected into future sessions\",\"session\":\"setup\",\"project\":\"global\"}" > ~/.claude/learnings/knowledge.jsonl
  echo "  [5/5] Seeded initial knowledge entry"
else
  echo "  [5/5] Knowledge file already exists — skipped"
fi

# ---------------------------------------------------------------------------
# Done
# ---------------------------------------------------------------------------
echo ""
echo "  Setup complete! The self-learning loop is active."
echo ""
echo "  What happens now:"
echo "    - Every session end: learnings are extracted from your conversation"
echo "    - Every session start: top learnings are injected into context"
echo "    - Knowledge decays ~17%/week — recent insights always win"
echo ""
echo "  View your learnings:"
echo "    cat ~/.claude/learnings/knowledge.jsonl | jq '.content'"
echo ""
echo "  That's it. Just use Claude Code normally. It gets smarter on its own."
echo ""
