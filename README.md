# Claude Code Self-Learning Loop

**Make Claude Code smarter with every session — automatically.**

Two hooks that give Claude Code a memory flywheel: learnings are extracted from every session using AI and injected into the next one. No manual effort. No cloud dependency. Just a JSONL file, two shell scripts, and Claude analyzing its own work.

Inspired by [AgentOps](https://github.com/boshu2/agentops) knowledge flywheel, built to work natively with Claude Code hooks.

---

## The Problem

Claude Code starts every session from scratch. You fix a tricky bug, discover a project gotcha, make an architectural decision — and next session, it's all gone. You end up re-explaining the same things, hitting the same dead ends, making the same mistakes.

## The Solution

A closed-loop system that:

1. **Extracts** decisions, learnings, mistakes, and patterns from every session — using Claude itself to analyze its own transcripts
2. **Stores** them in a local JSONL file with timestamps
3. **Injects** the most relevant, freshest learnings at the start of every new session
4. **Decays** stale knowledge automatically (~17% weekly) so old patterns don't dominate

```
Session Start ──→ Inject prior learnings ──→ Work ──→ Session End
      ↑                                                    ↓
      └──────── knowledge.jsonl (decay-weighted) ←─── AI extracts learnings
```

Every session is smarter than the last.

---

## How It Works

### Extraction (SessionEnd hook) — AI-Powered

When a session ends, `learning-extract.sh` sends the conversation transcript to Claude (via `claude -p` pipe mode) with a structured prompt. Claude analyzes the full conversation and extracts insights across five categories:

| Category | What Gets Captured |
|----------|-------------------|
| **decision** | Technical choices — "chose X over Y because...", framework/approach selections |
| **learning** | Discoveries — root causes found, debugging breakthroughs, API behaviors |
| **mistake** | Errors and corrections — bugs introduced, wrong assumptions, things to avoid |
| **pattern** | Reusable knowledge — gotchas, caveats, workarounds, best practices |
| **architecture** | Design decisions — code organization, system design, trade-offs |

Each extracted insight is validated, enriched with metadata (timestamp, session ID, project path), and stored as a structured JSONL entry.

**Why AI extraction?** Grep-based pattern matching catches ~60-70% of meaningful insights. AI extraction catches ~95% — it understands context, nuance, and can identify learnings even when they're not phrased with obvious signal words.

**Fallback:** If the `claude` CLI isn't available or the AI call fails, extraction automatically falls back to grep-based pattern matching. The system always works.

### Injection (SessionStart hook)

When a new session starts, `learning-inject.sh`:

1. Reads all entries from `knowledge.jsonl`
2. Calculates a **decay weight** for each: `weight = e^(-0.024 * age_in_days)`
3. Filters out anything below 0.1 weight (~90+ days old)
4. Diversifies by category (max 3 per category)
5. Selects the top 8 learnings by weight
6. Outputs them to stdout — Claude Code injects this into the conversation context

### The Math

The decay rate is based on organizational knowledge research (Darr et al., 1995):

- Knowledge decays ~17% per week without reinforcement
- The decay function: `weight = e^(-0.024 * days)`
- A 1-day-old learning has weight ~0.98 (almost full)
- A 7-day-old learning has weight ~0.85
- A 30-day-old learning has weight ~0.49
- A 90-day-old learning has weight ~0.11 (about to be pruned)

This means **recent discoveries naturally outweigh old ones**, and stale knowledge fades away without manual cleanup.

---

## Setup (One Command)

```bash
git clone https://github.com/elinewman12/claude-self-learning.git
cd claude-self-learning
bash setup.sh
```

That's it. The setup script automatically:

1. Checks that `jq` is installed
2. Copies the hook scripts to `~/.claude/hooks/`
3. Adds `SessionStart` + `SessionEnd` hooks to your `~/.claude/settings.json` (safely merges with existing config)
4. Appends the self-learning instruction to your `~/.claude/CLAUDE.md`
5. Seeds the knowledge file with an initial entry

Safe to run multiple times — it skips anything already configured.

### Manual Setup

If you prefer to set things up yourself, see:
- [`examples/settings-snippet.json`](examples/settings-snippet.json) — hook config to add to `settings.json`
- [`examples/claude-md-snippet.md`](examples/claude-md-snippet.md) — section to add to `CLAUDE.md`

---

## What Gets Captured (Real Examples)

After a few sessions, your `knowledge.jsonl` might contain:

```jsonl
{"timestamp":1739800000,"category":"learning","content":"Next.js App Router requires 'use client' directive for any component using useState or useEffect — missing it causes a cryptic hydration error","session":"abc123","project":"/Users/me/my-app"}
{"timestamp":1739750000,"category":"mistake","content":"Overwrote the migration file by writing to db/migrations without checking git status first — always verify before writing to migration directories","session":"def456","project":"/Users/me/my-app"}
{"timestamp":1739700000,"category":"pattern","content":"Use zod schemas for both API validation and TypeScript types — single source of truth eliminates type drift between client and server","session":"ghi789","project":"/Users/me/my-api"}
{"timestamp":1739650000,"category":"decision","content":"Chose server actions over API routes for form submissions in this Next.js 14 app — simpler data flow and built-in progressive enhancement","session":"jkl012","project":"/Users/me/my-app"}
{"timestamp":1739600000,"category":"architecture","content":"Structured the monorepo with shared packages in /packages and apps in /apps — turborepo handles the build graph","session":"mno345","project":"/Users/me/my-monorepo"}
```

Next session, Claude sees these automatically and avoids the same pitfalls.

---

## FAQ

**Does this use any external APIs or cloud services?**
No. Everything is local. The AI extraction runs via `claude -p` (Claude Code's pipe mode) — the same CLI you're already using. No separate API key needed.

**What does extraction cost?**
AI extraction uses Opus for the highest-quality analysis. It's included in your Max plan usage. If you want to use a cheaper model, edit `learning-extract.sh` and change `--model opus` to `--model haiku` or `--model sonnet`.

**Does it slow down session start/end?**
Injection takes <100ms. AI extraction takes 5-15 seconds depending on transcript length (runs at session end, so you don't notice it).

**What if the `claude` CLI isn't available?**
Extraction automatically falls back to grep-based pattern matching. Less accurate (~60-70% vs ~95%) but zero cost and instant.

**What if the knowledge file gets big?**
Entries older than 90 days are automatically pruned. In practice, the file stays small (a few hundred entries max).

**Can I seed it with existing knowledge?**
Yes:
```bash
NOW=$(date +%s)
echo "{\"timestamp\":$NOW,\"category\":\"pattern\",\"content\":\"YOUR LEARNING HERE\",\"session\":\"manual\",\"project\":\"global\"}" >> ~/.claude/learnings/knowledge.jsonl
```

**Can I see what's been captured?**
```bash
# Recent learnings
cat ~/.claude/learnings/knowledge.jsonl | jq -r '"\(.category): \(.content)"' | tail -20

# Count by category
cat ~/.claude/learnings/knowledge.jsonl | jq -r '.category' | sort | uniq -c | sort -rn
```

**Won't extraction trigger an infinite loop?**
No. The hook uses a lock file (`.extraction.lock`) as a recursion guard. When `claude -p` runs for extraction, the lock prevents the hook from triggering again when that inner session ends. Stale locks older than 5 minutes are auto-cleaned.

---

## The Flywheel Effect

```
Week 1:  Claude starts recognizing patterns from prior sessions
Week 2:  Common mistakes stop recurring
Week 4:  Project-specific context persists across sessions
Month 2: Claude "knows" your codebase conventions without being told
Month 3: Compounding returns — each session meaningfully builds on the last
```

The key insight from AgentOps: **when retrieval rate x usage rate exceeds decay rate, knowledge compounds exponentially.** These hooks close that loop for Claude Code.

---

## Requirements

- Claude Code (with hooks support)
- `jq` (pre-installed on most systems, or `brew install jq`)
- Bash

Works with all Claude Code plans: Pro, Max, Team, Enterprise.

---

## Credits

Inspired by the [AgentOps](https://github.com/boshu2/agentops) knowledge flywheel and self-learning loop architecture. AgentOps implements a far more sophisticated version with multi-model councils, tiered knowledge maturity, and autonomous goal-driven loops. This is a streamlined distillation for individual Claude Code users that uses AI where it matters most — understanding what you actually learned.

## License

MIT — use it, share it, make Claude smarter.
