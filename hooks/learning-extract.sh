#!/usr/bin/env bash
# =============================================================================
# learning-extract.sh — AI-Powered Knowledge Extraction (SessionEnd)
# =============================================================================
#
# Part of the Claude Code Self-Learning Loop.
#
# WHAT IT DOES:
#   When a Claude Code session ends, this hook uses Claude itself (via
#   `claude -p` pipe mode) to analyze the full conversation transcript and
#   extract high-quality learnings across five categories:
#
#   | Category     | What It Captures                                       |
#   |-------------|--------------------------------------------------------|
#   | decision     | Technical choices (framework, library, approach)        |
#   | learning     | Discoveries (root causes, API behaviors, debugging)     |
#   | mistake      | Errors and corrections (bugs, wrong assumptions)        |
#   | pattern      | Reusable knowledge (gotchas, caveats, best practices)   |
#   | architecture | Design decisions (code organization, trade-offs)        |
#
#   Each extracted insight is stored as a structured JSONL entry in
#   ~/.claude/learnings/knowledge.jsonl with a timestamp for decay weighting.
#
# HOW IT WORKS:
#   1. Reads the session transcript (provided by Claude Code as JSONL)
#   2. Extracts assistant text, truncates to ~50K chars (~12K tokens)
#   3. Sends transcript to Claude (opus) with a structured extraction prompt
#   4. Validates each line of output as proper JSONL with required fields
#   5. Appends valid entries to the knowledge file with metadata
#   6. Falls back to grep-based pattern matching if AI extraction fails
#
# RECURSION GUARD:
#   The `claude -p` call creates its own session, which would trigger this
#   hook again when it ends → infinite loop. A lock file (.extraction.lock)
#   prevents this. Stale locks older than 5 minutes are auto-cleaned.
#
# FALLBACK:
#   If `claude` CLI isn't found or the AI call fails, extraction falls back
#   to grep-based pattern matching (same approach as v1). This catches
#   ~60-70% of insights vs ~95% with AI, but works with zero dependencies.
#
# PRUNING:
#   After extraction, entries older than 90 days are removed. At that age,
#   the decay weight is ~0.11 — barely above the injection threshold.
#
# WHEN IT RUNS:
#   Automatically on every SessionEnd event. Configured in
#   ~/.claude/settings.json under hooks.SessionEnd.
#
# INPUT (via stdin from Claude Code):
#   {
#     "session_id": "abc123",
#     "transcript_path": "/path/to/transcript.jsonl",
#     "cwd": "/current/working/directory",
#     "hook_event_name": "SessionEnd"
#   }
#
# DEPENDENCIES:
#   - jq (JSON processor) — required
#   - claude CLI (Claude Code) — optional, enables AI extraction
#
# =============================================================================

KNOWLEDGE_DIR="$HOME/.claude/learnings"
KNOWLEDGE_FILE="$KNOWLEDGE_DIR/knowledge.jsonl"
LOCK_FILE="$KNOWLEDGE_DIR/.extraction.lock"

# ---------------------------------------------------------------------------
# Parse hook input from stdin (JSON provided by Claude Code)
# ---------------------------------------------------------------------------
INPUT=$(cat)

TRANSCRIPT_PATH=$(echo "$INPUT" | jq -r '.transcript_path // empty' 2>/dev/null)
SESSION_ID=$(echo "$INPUT" | jq -r '.session_id // empty' 2>/dev/null)
CWD=$(echo "$INPUT" | jq -r '.cwd // empty' 2>/dev/null)

# Bail if no transcript available
if [ -z "$TRANSCRIPT_PATH" ] || [ ! -f "$TRANSCRIPT_PATH" ]; then
  exit 0
fi

# ---------------------------------------------------------------------------
# RECURSION GUARD
# When claude -p runs, it creates its own session. That session ending would
# trigger this hook again → infinite loop. A lock file prevents this.
# Stale locks (>5 min) are cleaned up automatically.
# ---------------------------------------------------------------------------
if [ -f "$LOCK_FILE" ]; then
  # stat -f %m is macOS, stat -c %Y is Linux
  LOCK_MTIME=$(stat -f %m "$LOCK_FILE" 2>/dev/null || stat -c %Y "$LOCK_FILE" 2>/dev/null || echo 0)
  LOCK_AGE=$(( $(date +%s) - LOCK_MTIME ))
  if [ "$LOCK_AGE" -lt 300 ]; then
    exit 0
  fi
  rm -f "$LOCK_FILE"
fi

mkdir -p "$KNOWLEDGE_DIR"
NOW=$(date +%s)
touch "$LOCK_FILE"

TEMP_FILE=$(mktemp)
cleanup() {
  rm -f "$LOCK_FILE" "$TEMP_FILE"
}
trap cleanup EXIT

# ---------------------------------------------------------------------------
# Extract assistant text from the transcript JSONL
# Handles multiple transcript formats defensively (the format may vary
# between Claude Code versions)
# ---------------------------------------------------------------------------
ASSISTANT_TEXT=$(jq -r '
  select(.role == "assistant" or .type == "assistant") |
  if .content then
    if (.content | type) == "string" then .content
    elif (.content | type) == "array" then
      [.content[] | select(.type == "text") | (.text // empty)] | join("\n")
    else empty
    end
  elif .message then
    if (.message.content | type) == "string" then .message.content
    elif (.message.content | type) == "array" then
      [.message.content[] | select(.type == "text") | (.text // empty)] | join("\n")
    else empty
    end
  else empty
  end
' "$TRANSCRIPT_PATH" 2>/dev/null)

# Nothing to extract from an empty conversation
if [ -z "$ASSISTANT_TEXT" ]; then
  exit 0
fi

# Truncate to ~50K chars to manage cost (~12K tokens)
TRANSCRIPT_CHUNK=$(echo "$ASSISTANT_TEXT" | head -c 50000)

# ---------------------------------------------------------------------------
# AI-POWERED EXTRACTION via claude -p (pipe mode)
#
# Sends the transcript to Claude with a structured prompt. Claude analyzes
# the full conversation and outputs JSONL with categorized insights.
# This catches ~95% of meaningful learnings vs ~60-70% with grep.
# ---------------------------------------------------------------------------
EXTRACTION_PROMPT="You are a knowledge extraction system for a developer's Claude Code sessions. Analyze this session transcript and extract the most valuable insights for future sessions.

Output ONLY valid JSONL — one JSON object per line. No markdown, no explanation, no code fences, no extra text.

Each JSON object must have exactly these two fields:
{\"category\":\"<category>\",\"content\":\"<insight>\"}

Categories:
- decision: Technical choices made (\"chose X over Y because...\", framework/library/approach selections)
- learning: Discoveries about how things work (root causes found, debugging breakthroughs, API behaviors)
- mistake: Errors made and lessons learned (bugs introduced, wrong assumptions, things to avoid next time)
- pattern: Reusable techniques and gotchas (workarounds, caveats, best practices, \"the trick is...\")
- architecture: Design and structural decisions (code organization, system design, trade-offs made)

Rules:
- Extract 3-10 insights maximum — quality over quantity
- Each insight MUST be self-contained — someone reading it months later with NO context should understand it
- Skip trivial observations — only extract insights that would genuinely help in future coding sessions
- Content should be 50-200 characters, specific and actionable
- Do NOT extract things like \"I read the file\" or \"I ran the tests\" — those are actions, not insights
- If the session was routine with no meaningful learnings, output NOTHING (zero lines)

SESSION TRANSCRIPT:
$TRANSCRIPT_CHUNK"

AI_SUCCESS=false

if command -v claude &> /dev/null; then
  # Use opus for highest-quality extraction
  AI_RESULT=$(echo "$EXTRACTION_PROMPT" | claude -p --model opus 2>/dev/null)
  AI_EXIT=$?

  if [ $AI_EXIT -eq 0 ] && [ -n "$AI_RESULT" ]; then
    # Parse each line, validate as proper JSON with required fields
    echo "$AI_RESULT" | while IFS= read -r line; do
      # Skip empty lines and markdown artifacts
      [ -z "$line" ] && continue
      echo "$line" | grep -qE '^(\s*```|#|$)' && continue

      # Must be valid JSON
      echo "$line" | jq empty 2>/dev/null || continue

      # Must have category and content
      CAT=$(echo "$line" | jq -r '.category // empty' 2>/dev/null)
      CONTENT=$(echo "$line" | jq -r '.content // empty' 2>/dev/null)
      [ -z "$CAT" ] || [ -z "$CONTENT" ] && continue

      # Category must be one of the five valid types
      case "$CAT" in
        decision|learning|mistake|pattern|architecture) ;;
        *) continue ;;
      esac

      # Content length sanity check (10-500 chars)
      CLEN=${#CONTENT}
      [ "$CLEN" -lt 10 ] || [ "$CLEN" -gt 500 ] && continue

      # Build full entry with metadata
      jq -n -c \
        --argjson ts "$NOW" \
        --arg cat "$CAT" \
        --arg content "$CONTENT" \
        --arg sid "${SESSION_ID:-unknown}" \
        --arg proj "${CWD:-unknown}" \
        '{timestamp: $ts, category: $cat, content: $content, session: $sid, project: $proj}'
    done >> "$TEMP_FILE"

    # Check if AI produced valid entries
    if [ -s "$TEMP_FILE" ]; then
      AI_SUCCESS=true
    fi
  fi
fi

# ---------------------------------------------------------------------------
# FALLBACK: Grep-based pattern matching
#
# If the claude CLI isn't available or the AI call failed, fall back to
# regex-based signal extraction. Less accurate (~60-70% vs ~95%) but
# zero cost and instant execution.
# ---------------------------------------------------------------------------
if [ "$AI_SUCCESS" = false ]; then

  extract_signals() {
    local category="$1"
    local pattern="$2"

    echo "$ASSISTANT_TEXT" | grep -iE "$pattern" | while IFS= read -r line; do
      # Skip lines that look like code (imports, declarations, brackets)
      if echo "$line" | grep -qE '^\s*(import |from |const |let |var |function |class |def |if \(|for \(|return |export |{|}|//|#!)'; then
        continue
      fi

      # Clean whitespace, truncate to 250 chars
      CLEAN=$(echo "$line" | sed 's/^[[:space:]]*//' | sed 's/[[:space:]]*$//' | head -c 250)

      # Skip very short (fragments) or very long (noise)
      LEN=${#CLEAN}
      if [ "$LEN" -lt 25 ] || [ "$LEN" -gt 250 ]; then
        continue
      fi

      # Skip markdown formatting artifacts
      if echo "$CLEAN" | grep -qE '^(#{1,6} |---|\*\*\*|```|<|>)'; then
        continue
      fi

      # Write structured JSONL entry
      jq -n -c \
        --argjson ts "$NOW" \
        --arg cat "$category" \
        --arg content "$CLEAN" \
        --arg sid "${SESSION_ID:-unknown}" \
        --arg proj "${CWD:-unknown}" \
        '{timestamp: $ts, category: $cat, content: $content, session: $sid, project: $proj}'
    done
  }

  # Mine the transcript for each category of learning signal
  extract_signals "decision" \
    "(decided to|chose to|choosing|went with|opted for|switched to|using .+ instead of|better approach)" \
    >> "$TEMP_FILE" 2>/dev/null

  extract_signals "learning" \
    "(learned that|discovered that|realized|turns out|the issue was|root cause was|the problem was|found that|TIL)" \
    >> "$TEMP_FILE" 2>/dev/null

  extract_signals "mistake" \
    "(mistake|my error|I was wrong|incorrect|accidentally|shouldn't have|bug I introduced|I broke|apologi)" \
    >> "$TEMP_FILE" 2>/dev/null

  extract_signals "pattern" \
    "(the trick is|important to note|remember to|make sure to|gotcha|caveat|workaround|the key insight)" \
    >> "$TEMP_FILE" 2>/dev/null

  extract_signals "architecture" \
    "(design decision|trade-?off|architectural|the approach|structured as|pattern we.re using)" \
    >> "$TEMP_FILE" 2>/dev/null
fi

# ---------------------------------------------------------------------------
# Write extractions to the main knowledge file (deduplicated)
# ---------------------------------------------------------------------------
if [ -s "$TEMP_FILE" ]; then
  sort -u "$TEMP_FILE" >> "$KNOWLEDGE_FILE" 2>/dev/null
fi

# ---------------------------------------------------------------------------
# Prune entries older than 90 days
# At 90 days, decay weight is ~0.11 — barely above the 0.1 injection threshold.
# Pruning keeps the file small and avoids accumulating dead weight.
# ---------------------------------------------------------------------------
if [ -f "$KNOWLEDGE_FILE" ]; then
  CUTOFF=$((NOW - 7776000))  # 90 days in seconds
  PRUNED=$(mktemp)
  jq -c "select(.timestamp > $CUTOFF)" "$KNOWLEDGE_FILE" > "$PRUNED" 2>/dev/null
  if [ -s "$PRUNED" ]; then
    mv "$PRUNED" "$KNOWLEDGE_FILE"
  else
    rm -f "$PRUNED"
  fi
fi

exit 0
