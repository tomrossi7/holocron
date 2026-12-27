# Project agent guidance

Holocron is a small, trustworthy accounting engine that people use through their own AI agent. Read the [manifesto](MANIFESTO.md) for our goals and the [README](README.md) for how the ledger works, its rules and the setup.

If `.ai/private/AGENTS.md` exists, read it at the start of each session. Searches can skip it because git ignores it.

This guidance is for any agent. Keep it that way: put project knowledge here or in `.ai/private/`, never only in one tool's memory or settings. `CLAUDE.md` just points here.

## Never commit private data

- Real financial records, exports, credentials and company names stay out of the repository, including in tests, commit messages and examples.
- Tests and examples use invented data. Working notes and plans go in `.ai/private/`, which git ignores.

## Nothing is legacy yet

Holocron is experimental and pre-release. It has no customers, no production commitments and no backward compatibility to keep. Databases, migrations, authentication, MCP connections, commands, APIs, terminology, experimental data and whole features can be rebuilt, rewritten or removed.

- Keep asking: "If we were building this for the first time today, would we build it this way?" If not, change it.
- Don't design compatibility layers, deprecation strategies, upgrade paths or data migrations, and don't work to preserve existing connections.
- Protect original external financial records, credentials and anything the project owner has explicitly designated as valuable.

This doesn't relax accounting integrity, security, testing or sound architecture. Revisit it when Holocron is ready for production.

## Trust Rails

- We trust agents to bring intelligence.
- We trust Rails to provide application infrastructure.
- We concentrate our own software on bookkeeping.

Start with conventional Active Record models, associations, validations, transactions, optimistic locking, database constraints, migrations and tests. Staying close to Rails lets us benefit as the framework evolves.

Holocron must maintain accounting integrity through every supported operation, including imports. Use database constraints for relationships and values they express well. Choose where to enforce each guarantee by considering how it can fail and the consequences. Developers who write directly to the database or deliberately bypass application behavior take responsibility for those writes.

Departures from Rails conventions need a compelling, demonstrated reason. When proposing or reviewing one, show the failure it prevents, why ordinary Rails falls short and what it costs to maintain, migrate and upgrade.

## How the code is built

- Use what Rails provides before adding a gem, a layer or an abstraction. Add one only for a problem you can demonstrate.
- Use standard accounting terms: book, account, journal entry, posting, income statement, balance sheet. A balance is where an account stands on a date. Activity is its change over a period.
- Money is integer cents. Never use floating point.
- Accounting rules and calculations belong in the models. `bin/holocron` only presents them, and later interfaces should use the same models.
- Before changing a table, read [Database requirements](README.md#database-requirements).
- When you change a protection, check that a test fails without it.

Run `bin/ci` before you finish. It also applies pending migrations to your development database.
