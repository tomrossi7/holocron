# Project agent guidance

Holocron is a small, trustworthy accounting engine that people use through their own AI agent. Read the [README](README.md) for how the ledger works, its rules and the setup.

If `.ai/private/AGENTS.md` exists, read it at the start of each session. Searches can skip it because git ignores it.

This guidance is for any agent. Keep it that way: put project knowledge here or in `.ai/private/`, never only in one tool's memory or settings. `CLAUDE.md` just points here.

## Never commit private data

- Real financial records, exports, credentials and company names stay out of the repository, including in tests, commit messages and examples.
- Tests and examples use invented data. Working notes and plans go in `.ai/private/`, which git ignores.

## How the code is built

- Use what Rails provides before adding a gem, a layer or an abstraction. Add one only for a problem you can demonstrate.
- Use standard accounting terms: book, account, journal entry, posting, income statement, balance sheet. A balance is where an account stands on a date. Activity is its change over a period.
- Money is integer cents. Never use floating point.
- Accounting rules and calculations belong in the models. `bin/holocron` only presents them, and later interfaces should use the same models.
- The rules that protect the ledger are enforced in the database as well as in the models. Before changing a table, read "Database requirements" in the README: Rails can silently drop SQLite triggers.
- When you change a protection, check that a test fails without it.

Run `bin/ci` before you finish. It also applies pending migrations to your development database.
