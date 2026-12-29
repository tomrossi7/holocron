# Holocron

**Free, open-source bookkeeping for the age of AI.**

How little bookkeeping software do we actually need?

The bookkeeping software I've used is expensive, complicated and does far more than I need. I started wondering what I'd build today, knowing that everyone has access to an intelligent assistant.

Holocron is my attempt to find out. It's a double-entry ledger with no bookkeeping screens. You connect your own assistant, then ask about your finances or tell it what to record. The assistant brings the judgment. Holocron keeps the accounting rules.

I've spent nearly 30 years building software businesses. This isn't one. I'm building Holocron to use personally and across my businesses, and sharing it freely. No subscriptions, no premium features, no plan to make money from it. You may pay for your assistant or hosting, but Holocron is free forever.

**Holocron is experimental.** Anything can change or be removed, including the database, and there may be no way to upgrade. Don't make it the only place you keep your books.

## The manifesto

Accounting's fundamental principles are remarkably simple. The software we've built around it has become remarkably complicated.

We believe intelligent assistants let us start again from first principles.

### 1. Stay small.

How little software do we actually need? Intelligent agents change the answer.

Before adding a feature, ask whether an agent could accomplish the same thing with the capabilities Holocron already provides.

Every feature has a permanent cost. Let real experience justify complexity.

### 2. Take the work out of bookkeeping.

People want to understand their finances. Few want to spend their time keeping books.

We shouldn't require someone to understand double-entry accounting to benefit from it.

That's one reason Holocron is for personal bookkeeping, too. If you buy groceries on credit, paying the card bill should reduce what you owe without counting the groceries twice.

An intelligent agent should be able to do most of the work, ask thoughtful questions when necessary and explain what it has done.

### 3. Bring your own intelligence.

Choose the agent you trust. Let it understand your circumstances, learn your preferences, investigate transactions and exercise judgment.

Holocron should work exceptionally well with any of them.

### 4. Trust the math.

Agents exercise judgment. Holocron enforces the rules.

Entries must balance. Money must be exact. Financial statements must faithfully represent the ledger. These guarantees should hold regardless of who or what is keeping the books.

Holocron should have strong opinions about what makes bookkeeping valid and very few about how it gets done.

### 5. Be forgiving.

People make mistakes. Agents will too.

Mistakes should be easy to identify, understand and correct. The difficulty of an operation should be proportional to the consequences of getting it wrong.

### 6. Preserve the evidence.

We should be able to understand what happened, where the information came from and why it was recorded the way it was.

An agent should be able to pick up where another left off.

### 7. Accounting is accounting.

A household, a small business and a larger company share the same accounting fundamentals.

Use established accounting concepts and terminology throughout the domain. Let agents and interfaces translate those concepts into language familiar to the people using them.

### 8. Keep it free and open.

Holocron is free forever. No subscriptions, premium features or artificial limits.

We're building useful software without building a company around it. Decisions should serve the people using it, because there's nothing to sell them.

Your books belong to you. Inspect the software, choose your tools, run it yourself and take your financial history wherever you go.

## Setup

You need Git, the Ruby in `.ruby-version`, and an `https` address that your assistant's servers can reach.

1. In a copy of this repository, run `bundle install`, then `bin/rails secret`. Keep the secret it gives you for the next step.

2. In a shell you use only for running Holocron, choose where your books live and the address they're served from. Keep the file and these settings out of the repository.

   ```sh
   export RAILS_ENV=production
   export SECRET_KEY_BASE=…   # The secret from step 1, the same one every time
   export DATABASE_URL=sqlite3:/path/to/books.sqlite3
   export HOLOCRON_URL=https://books.example.com
   ```

3. Create the database:

   ```sh
   bin/rails db:migrate assets:precompile
   ```

4. In `bin/rails console`, create your login and a book. Assistants can't create either yet, and nobody can sign up on the web.

   ```ruby
   User.create!(email_address: "you@example.com", password: "a long password that's only for this")
   Book.create!(name: "My books")
   ```

   A password needs at least 12 characters. Your assistant adds the book's accounts once it's connected.

5. Start the server with `bin/rails server -b 127.0.0.1`. It answers on port 3000 without `https`, so put a proxy or tunnel that provides `https` in front of it. Forward the whole site, not just `/mcp`, with the `Host` unchanged.

6. Open your address and sign in. The page shows the address to give your assistant.

Don't put a development server on the internet: its error pages show code and settings.

## Connecting your assistant

Holocron works with assistants that support MCP. Add a custom connector with your address followed by `/mcp`, such as `https://books.example.com/mcp`. It sends you to Holocron to sign in and approve what it asked for:

- **Read** lets it see books, accounts, journal entries, income statements, balance sheets, feed entries and reconciliations.
- **Write** lets it record journal entries, and correct or void them. Each entry keeps the user who recorded it and the one who edited it last. It also lets it add what your bank reported, match that to the books, and correct or delete it. And it lets it add accounts, rename them, and delete one that nothing uses.

**You approve everything it asks for, or nothing.** If an assistant asks for both, you can't grant only one.

**Every login can read every book, and an assistant that can write can change every book.** There are no per-book permissions yet, so give a login only to someone you'd trust with all of them.

**What your assistant reads goes to the company that runs its model,** unless the model runs on your own computer. Holocron keeps what it asks out of the logs.

Once it's connected, try:

- "Set up accounts for checking, opening balances, sales and hosting."
- "Which accounts are in my books?"
- "Record an opening balance of $5,000 in checking on January 1."
- "I paid $20 for hosting from checking yesterday."
- "That hosting charge was $25, not $20. Fix it."
- "How much have I spent on hosting?"
- "Here's this month's checking statement. Bring the books up to date."

### Managing logins and connections

An assistant stays connected until you disconnect it, even if you change your password. In `bin/rails console`, use the lines you need:

```ruby
user = User.find_by!(email_address: "you@example.com")
user.update!(password: "another long password")  # Change a password
user.sessions.destroy_all                         # Sign out every browser
user.access_grants.each(&:revoke)                 # Disconnect every assistant: revoke both of these
user.access_tokens.each(&:revoke)
user.destroy                                      # Remove the login, with its sessions and connections
```

A login can't be removed while a journal entry names it as the one who recorded it or edited it last.

## What to expect

- **Entries balance.** Debits equal credits in every entry, and amounts are exact to the cent.
- **Books stay separate.** An entry can't use another book's account.
- **Statements come from the ledger.** Balances aren't stored, and books are never closed. The balance sheet works out retained and current-year earnings when you ask for it.
- **Entries keep their evidence.** An entry can store its source, the source's own id, the original line and the reasoning. Only the reasoning can be edited later.
- **Mistakes are corrected in place.** One purchase stays one entry. An entry that shouldn't exist is voided: it stays on record but counts for nothing, and can be brought back.
- **Nobody overwrites an edit they haven't seen.** An edit names the version it's based on, and an outdated one is refused.
- **Accounts keep their history.** An account's kind is asset, liability, equity, revenue or expense, and can't change. Renaming an account relabels everything it has ever held, in every statement. An account can't be deleted while a posting, feed entry or reconciliation uses it, even a posting in a voided entry.
- **An account's name is used once in its book, whatever its case.** "Bank fees" and "BANK  FEES" are the same name. SQLite compares case in unaccented letters only, so "Café" and "CAFÉ" are two.
- **Likely duplicates are questioned.** An entry with an id its source has already used in that book is always refused. When an assistant records an entry that looks like an existing one, it's refused until the assistant says they're different.

And what it doesn't do:

- **Earlier values aren't kept.** Editing an entry can change a statement you've already given someone, with no record of what it said. Keep a copy.
- **It can't catch every duplicate,** such as a payment recorded again with a different amount. To find those, compare the account with a bank statement line by line.
- **It can't merge accounts or retire one that's in use.** Two accounts for the same thing are combined by moving one's entries to the other, one at a time.
- **It doesn't connect to banks.** Your assistant brings what the bank reported, from a file you give it or a connection of its own.
- **It assumes US dollars and a calendar fiscal year.** Cash-basis books come from posting revenue and expenses when money moves.

## Bank records and reconciling

Holocron can also keep what your bank reported and compare it with your books.

- **A feed entry** is a transaction as a bank or other source reported it. It never affects balances or statements.
- **A match** says that a feed entry and a posting, one line of a journal entry, are the same activity. They must have the same account and amount.
- **A reconciliation** records a statement's balance and which postings had cleared by then. A difference of zero means the account is reconciled. That isn't proof, because two mistakes can cancel out.

An assistant can import a month of feed entries and then work through them, or record each transaction as it understands it: the feed entry, the journal entry and the match in one call. Either way ends with the same books, and Holocron doesn't prefer one.

- **Sending the same thing again records nothing twice.** An import adds only what isn't stored yet, and a feed entry that's already matched is refused when it's recorded again.
- **Holocron has only what the assistant gave it.** A row it typed can be wrong or missing. An import answers with counts and totals to check against the source. Reconciling to a statement shows that the balances agree, not that nothing is missing: two missing transactions can offset each other. Compare individual transactions against the statement to check for missing or incorrect entries.
- **A feed entry can be corrected or deleted while it's unmatched.** Earlier values aren't kept. Its metadata, whatever else the source gave, can be added to even while it's matched.

A matched or reconciled posting keeps its account and amount, and its entry can't be voided, until it's unmatched or detached. Reconciling doesn't lock a period: other changes to the books can still alter its difference. An assistant can read reconciliations over MCP, but for now it can't record or change one.

## Database requirements

SQLite is Holocron's supported database, so your books are one file that you own. The models keep the accounting rules. Foreign keys, unique indexes and checks in `db/schema.rb` back them up where they can: books stay separate, an account's name is used once in its book, an account in use can't be deleted, a source's id is used once, cents are whole, a match has the same account and amount, and a reconciliation has postings from its own account.

**Change your books only through Holocron.** The database can't tell whether an entry balances, so another program could unbalance one without anything noticing. SQLite also checks foreign keys only when a connection turns them on. Rails does; other tools may not.

The file also holds the logins, browser sessions and assistant connections. Passwords and tokens are stored hashed.

Recording depends on SQLite letting one connection write at a time. Holocron takes the write lock before it looks for similar entries, so of two agents posting at once, the second is checked against what the first recorded. A database that allows several writers would need to lock the book first.

## Development

You need the Ruby in `.ruby-version` and the `sqlite3` command-line tool. Use a new shell, without the settings from [Setup](#setup), because tests replace the database they're pointed at.

```sh
bin/ci   # Installs what's needed, prepares the development database and runs the tests
```

[AGENTS.md](AGENTS.md) has the guidance for working on the code, for people and agents alike.

A `Book` has `Account`s and `JournalEntry` records, and each entry has `Posting`s to accounts. Amounts are integer cents. In a posting, debits are positive and credits are negative. Balances and statements use each account's normal side, so a loan you owe is a positive number.

In a development console:

```ruby
user = User.create!(email_address: "dev@example.com", password: "a long development password")
book = Book.create!(name: "Example Co")
checking = book.accounts.create!(name: "Checking", kind: :asset)
opening  = book.accounts.create!(name: "Opening balances", kind: :equity)

entry = book.journal_entries.create!(date: "2026-01-01", description: "Opening balance", recorded_by: user, notes: "Counted", postings_attributes: [
  { account: checking, amount_cents: 5_000_00 },
  { account: opening,  amount_cents: -5_000_00 }
])

checking.balance(Date.new(2026, 1, 31))
book.income_statement(Date.new(2026, 1, 1)..Date.new(2026, 12, 31)).net_income
book.balance_sheet(Date.new(2026, 12, 31)).total_assets

# Postings are the complete list. Any you leave out are removed.
entry.edit(version: entry.lock_version, edited_by: user, notes: "Counted again", postings: [
  { id: entry.postings.first.id, amount_cents: 5_100_00 },
  { id: entry.postings.last.id,  amount_cents: -5_100_00 }
])
```

## License

[MIT](LICENSE)
