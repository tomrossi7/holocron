# Holocron

An open-source, agent-native bookkeeping application. **Your books. Your data. Your agent.**

So far it has a double-entry ledger and a command line that lets an AI agent explore it and record entries.

## Setup

You need the Ruby in `.ruby-version` and the `sqlite3` command-line tool.

```sh
bin/setup --skip-server
bin/rails test
```

## Using books with an agent

Tell your agent to run `bin/holocron --help`. That one page explains every command, and answers are JSON:

```sh
bin/holocron books
bin/holocron accounts --book "My books" --as-of 2026-12-31
bin/holocron entries --book "My books" --account Hosting --from 2026-01-01 --to 2026-12-31
bin/holocron income-statement --book "My books" --from 2026-01-01 --to 2026-12-31
bin/holocron balance-sheet --book "My books" --as-of 2026-12-31
bin/holocron post --book "My books" < entry.json
```

Only `post` can change your books. To let an agent read and nothing else, set `HOLOCRON_READ_ONLY=1` where the agent can't unset it, or allow it only the other commands.

The reading commands open the database read-only. That needs a database in SQLite's WAL mode, which Rails sets the first time it opens one. For a backup in another mode, run `bin/rails runner Book.count` on it once first. That covers `bin/holocron` only. An agent that can run other programs could still open the database another way, so limit it to `bin/holocron`.

### Where entries come from

Each entry an agent posts keeps the `source` of the information, the source's own id for it (`external_id`), the original line as the source wrote it (`source_record`), who recorded it (`recorded_by`) and, where the source doesn't make it plain, the reasoning (`notes`). Like the rest of a posted entry, these never change. `recorded_by` is what the agent says about itself, not proof.

### Recording something twice

- **The same id from the same source is always refused.** The database enforces this for every entry, however it's added.
- **Running a `post` again is always refused,** with or without an id, because it matches the entry it made the first time. So after an interruption, run it again. Two agents posting at once are handled one after the other.
- **A likely duplicate is questioned.** `post` stops when an account already has the same amount on the same date, or within five days if it came from a different source. The agent can say they're different transactions by naming each existing entry in `distinct_from`. This is a prompt to check, not a rule of the ledger, and entries added from the Rails console skip it.

None of this catches a payment recorded with a different amount, or one that the same source later gives a different date and id. Comparing the account with a bank statement does.

Whatever an agent reads goes to the company that runs its model, unless the model runs on your own computer.

## Using the ledger

A `Book` is one set of financial records. It has `Account`s and `JournalEntry` records, and each entry has `Posting`s to accounts.

```ruby
book = Book.create!(name: "My books")
checking = book.accounts.create!(name: "Checking", kind: :asset)
opening  = book.accounts.create!(name: "Opening balances", kind: :equity)

book.journal_entries.create!(date: "2026-01-01", description: "Opening balance", postings_attributes: [
  { account: checking, amount_cents: 5_000_00 },
  { account: opening,  amount_cents: -5_000_00 }
])

checking.balance(Date.new(2026, 1, 31))
book.balances(Date.new(2026, 1, 31))                          # where each account stands
book.activity(Date.new(2026, 1, 1)..Date.new(2026, 1, 31))    # how much each account changed
book.income_statement(Date.new(2026, 1, 1)..Date.new(2026, 12, 31)).net_income
book.balance_sheet(Date.new(2026, 12, 31)).total_assets
```

Amounts are integer cents. In a posting, debits are positive and credits are negative. Balances, activity and statements use each account's normal side, so a loan you owe is a positive number.

An account's kind is asset, liability, equity, revenue or expense, and can't change later. Its category is an optional label for grouping, such as "Cash and Bank".

## Rules the ledger keeps

- **Entries balance.** An entry needs at least two postings that add up to zero. The model explains the problem, and the database refuses to mark an unbalanced entry as posted even if validations are skipped. Only posted entries count in balances and statements.
- **Books stay separate.** Foreign keys that include the book stop an entry from using another book's account.
- **Posted entries are permanent.** Creating an entry posts it, and database triggers then refuse any change, addition or deletion. To correct a mistake, post another entry that reverses or adjusts it. An account's kind can't change either, because that would rewrite past statements.
- **Statements come from the ledger.** Nothing stores a balance. Books are never closed: the balance sheet works out retained and current-year earnings when you ask for it.

Holocron assumes US dollars and a calendar fiscal year. It records what you post, so cash-basis books come from posting revenue and expenses when money moves. Opening balances are an ordinary entry against an equity account.

## Database requirements

SQLite is Holocron's supported database, so your books are one file that you own. The models and the `CreateLedger` migration use portable Rails features. These parts depend on SQLite:

- The `ProtectPostedEntries` and `AddProvenanceToJournalEntries` migrations, which create the triggers. No portable constraint can compare postings with each other or refuse a change, so another database needs its own version that enforces the same rules.
- `db/structure.sql`, which Rails generates for one database. It replaces `schema.rb`, which can't record triggers.
- Recording one entry at a time. `post` looks for similar entries and then saves. SQLite lets one connection write at a time, and Rails takes that lock before the check, so two agents can't both record the same transaction. A database that allows several writers would need to lock the book first.

**When changing `accounts`, `journal_entries` or `postings`:** for some changes, such as `change_column`, Rails rebuilds the SQLite table and silently drops its triggers. Recreate them in the same migration. The tests fail if any go missing.

The triggers can't stop someone who edits the database's structure or removes the triggers. SQLite also checks foreign keys only when a connection turns them on. Rails does; other tools may not.

## Checking it against Wave

`bin/rails test` includes an invented example. To check your own books, keep the exports **outside this repository**, with one folder per book:

1. In Wave, choose Settings > Data Export > "Export all transactions as CSV". Unzip the emailed file into `data-export/`.
2. Under Reports, open the report you want, choose Details for a P&L or balance sheet, then Export > CSV. Name the files:
   - `profit-and-loss-detail_2025-01-01_2025-12-31.csv`
   - `balance-sheet-detail_2025-12-31.csv`
   - `trial-balance_2025-12-31.csv`
3. Import and compare:

```sh
bin/rails "wave:import[My books,/path/to/exports/my-books/data-export/accounting.csv]"
bin/rails "wave:reconcile[My books,/path/to/exports/my-books]"
```

Importing again skips transactions already in the book. It does not pick up later edits made to them in Wave.

The comparison doesn't split out cost of goods sold, or current and long-term liabilities. A book that uses them shows differences on Wave's lines for them, and on "Gross Profit" and "Total Operating Expenses" if it has cost of goods sold.

To compare every folder as a test, point `HOLOCRON_WAVE_EXPORTS` at the folder that holds them:

```sh
HOLOCRON_WAVE_EXPORTS=/path/to/exports bin/rails test test/lib/private_wave_books_test.rb
```

## License

[MIT](LICENSE)
