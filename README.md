# Holocron

An open-source, agent-native bookkeeping application. **Your books. Your data. Your agent.**

So far it has a double-entry ledger, a place to keep what banks and other sources report, and a command line that lets an AI agent use both, match one to the other, and reconcile accounts with their statements. An assistant such as Claude or ChatGPT can also connect over the web to read the books, and to record and correct journal entries if you let it.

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
bin/holocron edit --book "My books" < edit.json
bin/holocron feed-entries --book "My books" --account Checking --from 2026-01-01
bin/holocron import --book "My books" --account Checking < feed.json
bin/holocron match --book "My books" --feed-entry 12 --posting 345
bin/holocron unmatch --book "My books" --feed-entry 12 --posting 345
bin/holocron reconcile --book "My books" --account Checking < reconciliation.json
bin/holocron reconciliations --book "My books" --account Checking
```

Only `post` and `edit` can change your books. `import` adds feed entries, `match` and `unmatch` connect them to postings, and `reconcile` and `remove-reconciliation` record how accounts compare with their statements. To let an agent read and nothing else, set `HOLOCRON_READ_ONLY=1` where the agent can't unset it, or allow it only the other commands.

The reading commands open the database read-only. That needs a database in SQLite's WAL mode, which Rails sets the first time it opens one. For a backup in another mode, run `bin/rails runner Book.count` on it once first. That covers `bin/holocron` only. An agent that can run other programs could still open the database another way, so limit it to `bin/holocron`.

### Where entries come from

Each entry an agent posts keeps the `source` of the information, the source's own id for it (`external_id`), the original line as the source wrote it (`source_record`), the user it was recorded for (`recorded_by`) and, where the source doesn't make it plain, the reasoning (`notes`). Except for `notes`, these can't be edited later.

On the command line, `recorded_by` is the email address of one of this Holocron's users. Nobody signs in there, so it's what the agent says, not proof. An assistant connected over the web records as the user who signed in.

### Recording something twice

- **The same id from the same source is always refused.** The database enforces this for every entry, however it's added.
- **Running a `post` again is refused** if the entry it made can still be recognized: by its id, by the same amount on the same date, or, once it's been edited, by its source record. So after an interruption, run it again. Two agents posting at once are handled one after the other.
- **One case can be recorded twice:** an entry with no id and no source record, whose date or amounts were edited before the `post` was run again. Holocron doesn't keep the original, so look for the entry first.
- **A likely duplicate is questioned.** `post` stops when an account already has the same amount on the same date, or within five days if it came from a different source. The agent can say they're different transactions by naming each existing entry in `distinct_from`. This is a prompt to check, not a rule of the ledger, and entries added from the Rails console skip it.

None of this catches a payment recorded with a different amount, or one that the same source later gives a different date and id. Comparing the account with a bank statement does.

### Correcting an entry

A mistake is fixed in the entry that has it, so one purchase stays one entry. `edit` changes the date, description, notes or postings, and what the source reported stays as it was. An entry that shouldn't exist, such as a duplicate, is voided: it stays on record but counts for nothing, and can be brought back.

- **Nobody overwrites an edit they haven't seen.** Each entry has a `version`, and an edit to an outdated one is refused.
- **Earlier values aren't kept.** An entry keeps the user who first recorded it and the user who edited it last, and shows when that was. If the reason for a change matters, put it in the notes. A statement you've already given someone can change, with no record of what it said, so keep a copy.

### Feed entries

A feed entry is what an outside source, such as a bank, reported about an asset or liability account. It's kept whether or not the transaction is in your books, and it never affects balances or statements. The agent reads the source's file or API and turns it into JSON for `import`. `bin/holocron --help` describes the format.

- **`money_in` and `money_out`** say which way the money moved, because sources disagree about plus and minus. A card purchase is money out, and a payment to the card is money in. They're stored with the same sign as the posting for the same transaction.
- **`metadata`** holds anything else the source gave, as a JSON object. `feed-entries` leaves it out unless you add `--metadata`.
- **Importing something twice is safe.** An id counts once per account and source. Without ids, `import` counts identical transactions, so two equal purchases on one day are both kept, and an overlapping file adds only what's new.
- **A doubtful batch is refused whole.** That happens when a stored id comes back with a different date, amount or description, or when a transaction has the same date and amount as a stored one but a different description, source or id. The answer lists each one with what's stored, so the agent can leave it out or say it's different.

Without ids, whole days need to arrive together. If two identical purchases from one day come in separate batches, the second looks like a repeat. Importing both in one batch adds the missing one. The same transaction from two sources that date it differently is stored twice.

What a feed entry reports can't be changed, and agents can't remove one. To undo a mistaken import, use its `import_id`, which `feed-entries` shows. This removes only what that import added. Any matches go with it, and the postings stay and become unmatched:

```sh
bin/rails runner 'puts FeedEntry.where(import_id: "IMPORT_ID").delete_all'
```

### Matching

A match says that a feed entry and a posting are the same activity: what the bank reported, and how the books recorded it. The agent decides. Holocron doesn't suggest matches, but it refuses any where the account or the amount differs, the journal entry is voided, or either side is already matched. The dates can differ. Matching never changes a balance, a statement, a posting or what the source reported.

A match is a feed entry's `posting_id`, so whatever has no match is found by looking, not from a status. `entries --account Checking --unmatched` and `feed-entries --unmatched` list what's left on each side. `unmatch` needs the posting as well as the feed entry, so an agent can't undo a match that someone has changed since it looked.

- **An unmatched posting isn't always a problem.** Opening balances, reversals, adjustments and anything older than the feed have nothing to match.
- **A match can go out of date.** It covers what the source reported when it was imported. If the source changes the transaction later, such as when a tip is added, the match and the stored amount stay as they were. When the source gives ids, `import` refuses the new version as `changed` and shows the posting it's matched to. Without ids, the new version is stored as another feed entry, unmatched, beside the outdated one. Either way the agent should report it, and the books may need a correction.
- **A match holds until it's undone.** A matched posting's account and amount can't be edited, and its entry can't be voided. The entry's other postings can be corrected without touching the match.
- **One feed entry matches one posting, for exactly the same amount.** One bank line that covers several postings can't be matched, nor can a lender's report of a whole payment when the books record only the principal. If the books have the wrong amount, edit the entry and then match it.

Whatever an agent reads goes to the company that runs its model, unless the model runs on your own computer.

### Reconciling

A reconciliation records the balance reported for an account on a date. Each associated posting identifies activity accepted as having cleared by that date. Holocron calculates whether the cumulative accepted activity agrees with the reported balance. A difference of zero means the account is reconciled. The agent judges what has cleared and whether the work is complete.

`reconcile` takes the statement's date, balance and source, and what had cleared, in one of two ways:

- **What was outstanding.** Everything else up to that date is accepted, so a first statement can cover years of history. Nobody has chosen those postings one by one, so it's refused unless the difference is zero.
- **What cleared, posting by posting.** This can be saved with a difference. Each posting comes with its entry's version, so an agent can't accept one that has changed since it looked.

After that:

- **An accepted posting is protected, even if there's a difference.** Its amount and account can't change, and its entry can't be voided or dated after the statement. To correct it, detach it, edit it and attach it again. Everything else about the entry can be edited.
- **Nothing is locked.** Entries can still be added or edited in a period that's been reconciled. Differences are calculated when you ask, so a change to an old statement shows in later ones.
- **A mistyped statement is corrected in place.** Its postings stay accepted. Only a reconciliation with no postings can be removed.
- **Changing or removing one takes the version you read.** The version goes up with every change, including to its postings, so nobody replaces work they haven't seen. This is Rails' optimistic locking, as for `edit`.
- **The same date and totals don't mean the same postings.** Two equal deposits can be swapped without changing either. After a lost answer, compare the postings.
- **It doesn't say when something cleared.** Accepted means someone judged that it had cleared by that date. Outstanding means it wasn't accepted by then, as the books stand now. For a date that has no reconciliation, the books can't say what was outstanding.
- **An agreeing total isn't proof.** Two mistakes can cancel out. `recorded_by` names who recorded the statement, and there's no record of who changed it or its postings later.
- **A posting dated after the statement can't be accepted.** Banks can date the two sides of a transfer differently. If those two dates are all you know, use the earlier one for the entry.

## Connecting an assistant

Claude, ChatGPT and other assistants that use MCP can work with your books over the web. An assistant asks for permission to read, to write, or both, and you approve it when it connects:

- **Read** gives it the seven reading commands as tools: `books`, `accounts`, `entries`, `income_statement`, `balance_sheet`, `feed_entries` and `reconciliations`.
- **Write** gives it `post` and `edit`, which work as they do on the command line. The entry stores you as who recorded or edited it, and the assistant can't name anyone else.

An assistant that asks for neither can only read. The other commands that change something, such as `import` and `reconcile`, are only on the command line.

**Every login can read every book, and an assistant it lets write can change every book.** There are no per-book permissions yet, so give a login only to someone you'd trust with all of them.

1. Start the server in production mode, at an `https` address the assistant's servers can reach. `HOLOCRON_URL` is that address:

   ```sh
   export RAILS_ENV=production SECRET_KEY_BASE=… DATABASE_URL=sqlite3:/path/to/books.sqlite3
   export HOLOCRON_URL=https://books.example.com
   bin/rails db:migrate assets:precompile
   bin/rails server
   ```

   Sign-in, the address assistants connect to and the only host the server answers to all come from `HOLOCRON_URL`, so keep it out of the repository. Production mode expects whatever provides `https` to forward requests with their `Host` unchanged. Don't put a development server on the internet: it shows its code and settings in error pages.

2. Create a login from the console, with a password of at least 12 characters. Nobody can sign up on the web.

   ```ruby
   # bin/rails console
   User.create!(email_address: "you@example.com", password: "a long password that's only for this")
   ```

3. In the assistant, add a custom connector with the address `https://books.example.com/mcp`. It sends you to Holocron to sign in and approve what it asked for. Signing in at `https://books.example.com` shows the address again.

The console is also where you manage logins and connections:

```ruby
user = User.find_by(email_address: "you@example.com")
user.update!(password: "another long password")  # Change a password
user.sessions.destroy_all                         # Sign out every browser
user.access_grants.each(&:revoke)                 # Disconnect every assistant: revoke both of these
user.access_tokens.each(&:revoke)
user.destroy                                      # Remove the login, with its sessions and connections
```

A login that has recorded or edited a journal entry can't be removed, because the entry refers to it.

An assistant stays connected until you disconnect it. Changing a password doesn't. Disconnecting takes both lines because an approval is good for ten minutes before the assistant turns it into tokens, so revoking tokens alone would miss one you had just given.

What an assistant asks is kept out of the logs, as it is on the command line, but it does pass through the company that runs the assistant.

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

To correct an entry, say which version you're editing and which user you are. Postings are the complete list, with ids for the ones you're keeping:

```ruby
entry = book.journal_entries.last
entry.edit(version: entry.lock_version, edited_by: User.find_by!(email_address: "you@example.com"), notes: "Counted again", postings: [
  { id: entry.postings.first.id, amount_cents: 5_100_00 },
  { id: entry.postings.last.id,  amount_cents: -5_100_00 }
])
```

Amounts are integer cents. In a posting, debits are positive and credits are negative. Balances, activity and statements use each account's normal side, so a loan you owe is a positive number.

An account's kind is asset, liability, equity, revenue or expense, and can't change later. Its category is an optional label for grouping, such as "Cash and Bank".

## Rules the ledger keeps

- **Entries balance.** An entry needs at least two postings that add up to zero. The model checks this on every save, and postings are saved only with their entry. Voided entries don't count in balances and statements.
- **Books stay separate.** Foreign keys that include the book stop an entry from using another book's account.
- **Accepted activity stays put.** A posting in a reconciliation keeps its account and amount until it's detached. The models check this. The database checks only that the account is the same.
- **Every edit is deliberate.** It names the editor and the version being edited. An entry's book, its source and who recorded it can't change. Neither can an account's kind, because that would rewrite past statements.
- **Statements come from the ledger.** Nothing stores a balance. Books are never closed: the balance sheet works out retained and current-year earnings when you ask for it.

Holocron assumes US dollars and a calendar fiscal year. It records what you post, so cash-basis books come from posting revenue and expenses when money moves. Opening balances are an ordinary entry against an equity account.

## Database requirements

SQLite is Holocron's supported database, so your books are one file that you own. The models keep the accounting rules. Foreign keys, unique indexes and checks in `db/schema.rb` back them up where they can: books stay separate, a source's id is used once, cents are whole, a match has the same account and amount, and a reconciliation has postings from its own account.

**Change your books only through Holocron.** The database can't tell whether an entry balances, so another program could unbalance one without anything noticing. SQLite also checks foreign keys only when a connection turns them on. Rails does; other tools may not.

The same file holds the logins: users with their password digests, browser sessions, and the assistants that have connected with their tokens, which are stored hashed. A copy of the file is a copy of those too. The tables are `users`, `sessions`, `oauth_applications`, `oauth_access_grants` and `oauth_access_tokens`. Journal entries refer to `users` for who recorded and last edited them.

Recording depends on SQLite letting one connection write at a time. `post` looks for similar entries and then saves. Rails takes the write lock before the check, so two agents can't both record the same transaction. `edit`, `import`, `match`, `unmatch` and `reconcile` work the same way. A database that allows several writers would need to lock the book first.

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

Importing again skips transactions already in the book. It does not pick up later edits made to them in Wave, or undo edits made in Holocron.

The comparison doesn't split out cost of goods sold, or current and long-term liabilities. A book that uses them shows differences on Wave's lines for them, and on "Gross Profit" and "Total Operating Expenses" if it has cost of goods sold.

To compare every folder as a test, point `HOLOCRON_WAVE_EXPORTS` at the folder that holds them:

```sh
HOLOCRON_WAVE_EXPORTS=/path/to/exports bin/rails test test/lib/private_wave_books_test.rb
```

## License

[MIT](LICENSE)
