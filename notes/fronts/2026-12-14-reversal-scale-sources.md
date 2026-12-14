# Reversal-scale sources (p129), checked 2026-12-14

Finding: `prod-architect/references/decision-loop.md` cited its R0-R4 sources "from memory".
Each source was fetched from the primary page and the attributed idea looked for.

| Source | URL | Result |
|---|---|---|
| Amazon 2015 shareholder letter | https://www.sec.gov/Archives/edgar/data/1018724/000119312516530910/d168744dex991.htm (Exhibit 99.1; the aboutamazon.com 2015 page 404s) | CONFIRMED. "one-way doors" for consequential, near-irreversible decisions made slowly; "two-way doors" for reversible Type 2 ones. The 2016 letter (aboutamazon.com) says it repeats this "from last year's letter", so 2015 is the right year. |
| Nygard, Documenting Architecture Decisions | https://www.cognitect.com/blog/2011/11/15/documenting-architecture-decisions (2011-11-15) | PARTLY CORRECTED. Real: record context, decision, status, consequences, "All consequences should be listed here, not just the positive ones". NOT there: a list of options with downsides. The skill now says "all consequences". |
| MADR | https://adr.github.io/madr/ (MADR 4.0.0, 2024-09-17) | CONFIRMED for options: template has "Considered Options" and "Pros and Cons of the Options". The options-with-downsides claim moved here from Nygard. |
| Matts and Maassen, Real Options Underlie Agile Practices | https://www.infoq.com/articles/real-options-enhance-agility/ (InfoQ, 2007) | CORRECTED. Real: "Options have value. Options expire. Never commit early unless you know why"; the expiry of a real option is "conditional rather than contractual". NOT there: an option having a price; the article says Black-Scholes cannot price real options. The skill now says value and expiry. |
| Reinertsen, The Principles of Product Development Flow (Celeritas, 2009) | bibliographic record only (Open Library, Google Books); the publisher and author sites failed TLS, not bypassed | NOT VERIFIED. Title, author, year, publisher confirmed; the cost-of-delay content was not read. The claim is DROPPED from the skill rather than shipped unchecked. Reopen when someone has the book. |

Registry: four `paper:` rows in `prod-architect/references/sources.tsv` (not the card index: card-coverage demands that every index source be backed by cards, and these are cited by a reference file only; card-lint resolves `[cite:]` in references/*.md against index.tsv or sources.tsv); the skill text cites them as `[cite: paper:...]`. No `doc:` row, because a doc row must name the cards that cite it.
