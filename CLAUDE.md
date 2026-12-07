# HealthDashboard

## Plan discipline

- Start of every prompt: run `scripts/plan-status.sh` and read Now, Next and Gates in `HealthDashboard-Build-Plan.md`.
- If the task is not the Now item or does not serve it, say so before starting.
- End of every prompt: update Now/Next/Follow-ups/Decisions in the SAME commit as the code. Never make a plan-only commit on a feature branch.
- Never write a hash, test count or branch state into Now/Next/Gates/Follow-ups. Hashes belong only in Decisions and Specs; git facts come from `scripts/plan-status.sh`.
- A new gate needs an exit criterion and a Review-by date, or it is not added.
- A passed Review-by date is resolved by a Decisions entry, not by moving the date without one. `BuildPlanStructureTests` fails when a date passes.
- History lives in `HealthDashboard-Build-Plan-Archive.md`; do not move it back.

## Methodology invariants

- No code before architecture sign-off. Each phase has explicit exit gates.
- **Recon before implementation:** read source files, locate anchors, confirm structure before authoring any prompt or diff. For this file specifically: confirm it is on disk first.
- Scoring logic lives in engines, never re-derived downstream. Messaging strings derive from the same computed values shown in the UI.
- Additive-only changes to existing consumers when extending data models.
- Named tunable constants for all weights and thresholds.
- Compute-once / display-many for bridge metrics; raw data stays in extractors.
- Observability before fixes — root cause confirmed via diagnostic reads before any code is written.
- Tests go red first to confirm aim before fixes are applied.
- A mutation table must state, for every row, the file and line mutated and the exact test scope run (full suite unless stated). A table without these is not evidence.
