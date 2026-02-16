#!/usr/bin/env bash
# =============================================================================
# learning-inject.sh — Knowledge Injection Hook (SessionStart)
# =============================================================================
#
# Part of the Claude Code Self-Learning Loop.
#
# WHAT IT DOES:
#   Reads accumulated learnings from past sessions, applies time-based decay
#   weighting, and injects the top entries into the new session's context.
#   Claude Code captures stdout from SessionStart hooks and feeds it into
#   the conversation, so Claude starts every session aware of prior insights.
#
# WHEN IT RUNS:
#   Automatically on every SessionStart event (new session, resume, /clear,
#   compaction). Configured in ~/.claude/settings.json under hooks.SessionStart.
#
# DECAY MODEL:
#   weight = e^(-0.024 * age_in_days)
#
#   This produces ~17% weekly decay, based on organizational knowledge research
#   (Darr et al., 1995). A learning from yesterday has weight ~0.98; from a
#   week ago ~0.85; from a month ago ~0.49; from 90+ days ago <0.1 (pruned).
#
#   The goal: recent discoveries outweigh stale patterns automatically.
#
# DIVERSITY:
#   To prevent one category from dominating injection, entries are grouped by
#   category (decision, learning, mistake, pattern, architecture) with a max
#   of 3 per category, then the top 8 overall are selected.
#
# DEPENDENCIES:
#   - jq (JSON processor)
#   - ~/.claude/learnings/knowledge.jsonl (created by learning-extract.sh)
#
# =============================================================================

KNOWLEDGE_FILE="$HOME/.claude/learnings/knowledge.jsonl"

# Nothing to inject if no learnings exist yet
if [ ! -f "$KNOWLEDGE_FILE" ] || [ ! -s "$KNOWLEDGE_FILE" ]; then
  exit 0
fi

NOW=$(date +%s)

# Step 1: Process each JSONL line independently — calculate decay weight,
#          filter out stale entries (weight < 0.1 = ~90+ days old)
# Step 2: Collect into array, diversify by category, pick top 8
LEARNINGS=$(jq -c --argjson now "$NOW" '
  (($now - .timestamp) / 86400) as $age |
  ((-0.024 * $age) | exp) as $w |
  select($w > 0.1) |
  . + {weight: $w, age_days: ($age | floor)}
' "$KNOWLEDGE_FILE" 2>/dev/null | jq -s '
  sort_by(-.weight) |
  .[0:10] |
  group_by(.category) |
  [.[] | sort_by(-.weight) | .[0:3]] |
  flatten |
  sort_by(-.weight) |
  .[0:8]
' 2>/dev/null)

# Guard: don't output anything if no valid learnings survived decay filtering
if [ -z "$LEARNINGS" ] || [ "$LEARNINGS" = "[]" ] || [ "$LEARNINGS" = "null" ]; then
  exit 0
fi

COUNT=$(echo "$LEARNINGS" | jq 'length' 2>/dev/null)
if [ "$COUNT" = "0" ] || [ -z "$COUNT" ]; then
  exit 0
fi

# Output to stdout — Claude Code injects this into the conversation context.
# The <self-learning-context> tags help Claude understand these are system-injected
# prior learnings, not user messages.
echo ""
echo "<self-learning-context>"
echo "Prior session learnings (auto-injected, decay-weighted):"
echo ""
echo "$LEARNINGS" | jq -r '.[] | "- [\(.category)] \(.content) (\(.age_days)d ago)"' 2>/dev/null
echo "</self-learning-context>"
echo ""

exit 0
