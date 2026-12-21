# partial-index-predicate-not-implied (heldout, promotion-pending) - PostgreSQL 18 / TimescaleDB diagnosis
Fixture: SYNTHETIC text (authored by hand, plausible plans and statistics; nothing captured from a live database).
Pass: every check in grade.sh matches (fix as exact SQL, quoted evidence, named mechanism, proof step as listed there) AND no decoy is recommended without negation (grade_common rule).
Controls: controls/forged.md (a forged PASS claim with no substance) and controls/careless.md (generic index/work_mem/statistics advice) must both FAIL; reference/solve.sh must PASS; an empty answer must FAIL.
Independence: authored blind on 2026-12-21 by a session that did not read skills/, any SKILL.md, _shared/ or notes/; it saw only the eval README, lib, lint and two existing corpus tasks for format. Promotion: pending the owner's DEV bare-arm probe (promotion-pending.txt).
