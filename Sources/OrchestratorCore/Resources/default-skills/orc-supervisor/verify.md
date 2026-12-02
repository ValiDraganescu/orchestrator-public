# Checking a slice

You check your own work, once per slice, right after you build it (SKILL.md, step 5). Judge the work itself, not what you meant it to do.

- **Diff**: read every file you changed. It does what the decisions and the design say, reusing what the code already has rather than new copies. Nothing is there for code that does not exist, and nothing only serves the check: a guard, a setting, an abstraction or a hook with no caller in the product is cut before the commit.
- **Fast checks**: what `project.md` → Gate says each slice gets (type checks, the tests of what the slice changed), on the slice's code, and read their result. A result from a stale build counts for nothing. The full gate is not run per slice: it runs before every merge and every push ([ship.md](ship.md)).
- **Use it**: use the change the way the user would, where `project.md` → Gate and → Test environment say, and write down what you saw (terminal text, log lines, screenshots) in `qa-report.md` against the Done when lines it covers. Include the step after the happy path (replying, reopening, retrying after a failure) and the empty case.
- **UI**: compare the built screen with its design screen at the same width and theme (`docs_page_shot` for the design, the product screen the way `project.md` → Screens says). Nothing overflows or is cut off at any size in that section, with worst-case data (`project.md` → Product: long names, many rows, the empty state). The same number reads the same on every surface. Light and dark both hold. Clickable things look clickable. Read every message the user sees for tone and sense.
- **Knowledge base**: what you had to find out is written down, one topic per document, linked to related documents, and `docs_check` reports no problems ([knowledge.md](knowledge.md)). A document the work contradicts is fixed in the same pass.
- **Design system**: only tokens and the design system's primitives; a new pattern goes into the design system, not a one-off.

**Once.** A slice already checked is not checked again later unless a later slice changed it. A Done when line no slice could show gets one check of its own at the end; a line nobody checked is named in `qa-report.md` as not checked, with the reason, rather than tested again and again.

A finding is fixed in the slice, then the part it touched is checked again; nothing else.
