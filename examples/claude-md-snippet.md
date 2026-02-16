## Self-Learning Loop (Automatic)
- Prior session learnings are auto-injected at session start (decay-weighted, top 8)
- Decisions, learnings, mistakes, and patterns are auto-extracted at session end
- Storage: `~/.claude/learnings/knowledge.jsonl`
- Decay: ~17% weekly freshness decay — recent insights outweigh stale ones
- Help the extractor: use signal words like "decided to", "learned that", "the issue was", "gotcha", "the trick is" when making key observations
