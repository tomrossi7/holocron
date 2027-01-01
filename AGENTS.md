# Project agent guidance

Holocron is a small, trustworthy accounting engine that people use through their own AI agent. Read the [README](README.md) for the [manifesto](README.md#the-manifesto), the setup and what the ledger guarantees. Use the manifesto to weigh trade-offs.

This guidance is for any agent. Put project knowledge here, never only in one tool's memory or settings. `CLAUDE.md` just points here.

## Stay small

- Before deciding where something belongs in Holocron, ask whether it belongs in Holocron at all. Be as comfortable deleting software as adding it.
- Add a feature, dependency or abstraction only for a need you can demonstrate. Prefer a small experiment to long analysis, and let real use decide what gets built.
- Stop when further work adds little value.

## Nothing is legacy yet

Holocron is experimental and pre-release. It has no customers, no production commitments and no backward compatibility to keep. Anything can be rebuilt, rewritten or removed: the database, the tools, the terminology, whole features.

- Keep asking: "If we were building this for the first time today, would we build it this way?" If not, change it.
- Don't design compatibility layers, deprecation strategies, upgrade paths or data migrations.
- Protect original financial records, credentials and irreplaceable user data.

This doesn't relax accounting integrity, security, testing or sound architecture. Revisit it when Holocron is ready for production.

## Trust Rails

- We trust agents to bring intelligence.
- We trust Rails to provide application infrastructure.
- We concentrate our own software on bookkeeping.

Start with conventional Active Record models, associations, validations, transactions, optimistic locking, database constraints, migrations and tests. Staying close to Rails lets us benefit as the framework evolves.

Holocron must maintain accounting integrity through every supported operation, including imports. Use database constraints for relationships and values they express well. Choose where to enforce each guarantee by considering how it can fail and the consequences. Developers who write directly to the database or deliberately bypass application behavior take responsibility for those writes.

Departures from Rails conventions need a compelling, demonstrated reason. When proposing or reviewing one, show the failure it prevents, why ordinary Rails falls short and what it costs to maintain, migrate and upgrade.

## How the code is built

- Use standard accounting terms: book, account, journal entry, posting, income statement, balance sheet. A balance is where an account stands on a date. Activity is its change over a period.
- Money is integer cents. Never use floating point.
- Accounting rules and calculations belong in the models. The MCP tools only present them, and later interfaces should use the same models.
- Before changing a table, read [Database requirements](README.md#database-requirements).
- When you change a protection, check that a test fails without it.
- Run `bin/ci` before you finish. It also applies pending migrations to your development database.

## Agent usability testing

Automated tests verify that Holocron behaves correctly. Agent usability testing shows whether agents can use it successfully.

Do it when you introduce a capability or materially change how agents interact with Holocron. Let the significance of the change decide how much. Most changes need none.

- Use fresh agents that haven't seen the implementation, and give them requests a real person would make.
- Judge the books they leave behind, whether what they tell the person is accurate, and whether they recover from their mistakes.
- Look for wrong conclusions drawn from correct output, not only failed calls.
- When an agent struggles, first consider whether the tools or their descriptions could be improved.

## Production access

For agents working on the code, not those keeping the books. The live database is the one in the server's `DATABASE_URL`. Never run tests or `bin/ci` with the server's settings loaded: they would replace it.

- **Read** with `sqlite3 -readonly`.
- **Write** only when asked, through the Rails models or migrations. Show the exact code and its expected effects, and run it once, only after the user replies exactly `RUN`.
- **If it fails or is interrupted,** don't retry. Report what ran and what's uncertain, and propose a fix for a fresh `RUN`.

## Protect private data

- Real financial records, exports, credentials and company names stay out of the repository, including in tests, commit messages and examples. Use invented data.
- Git ignores `.ai/private/`. Keep plans, experiments and real records there. Never run `git clean` with `-x` or `-X`: it would delete them.
