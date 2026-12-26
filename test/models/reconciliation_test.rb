require "test_helper"

class ReconciliationTest < ActiveSupport::TestCase
  test "a first statement can accept years of history except what's outstanding, if the rest agrees" do
    post "2022-01-01", checking: 1_000_00, opening_balances: -1_000_00
    post "2023-06-01", checking: -200_00, hosting: 200_00
    check, late = spend("2024-01-30", 75_00), spend("2024-02-01", 9_00)
    first = reconciliation(reported_balance_cents: 800_00)

    assert_not first.record(all_except: [])
    assert_equal 75_00, first.errors.where(:base, :difference).sole.options[:cents]
    assert_not first.persisted?
    assert_equal 0, attached.count

    assert first.record(all_except: [ check.id ])
    assert_equal [ 800_00, 0, [ check ], 2 ], [ first.accepted_balance, first.difference, first.outstanding.to_a, attached.count ]
    assert_nil late.reload.reconciliation
  end

  test "chosen postings are accepted even with a difference" do
    deposit = posting("2024-01-02", 50_00)
    january = reconciliation(reported_balance_cents: 60_00)

    assert_empty january.postings.to_a
    assert january.record(postings: versions(deposit))
    assert_equal [ [ deposit ], 50_00, 10_00, false ], [ january.postings.to_a, january.accepted_balance, january.difference, january.reconciled? ]
    assert correct(january, reported_balance_cents: 50_00)
    assert january.reconciled?
  end

  test "each statement adds to what earlier ones accepted, and an item stays outstanding until it's accepted" do
    deposit, check = posting("2024-01-02", 500_00), spend("2024-01-30", 75_00)
    january = record(reported_balance_cents: 500_00, postings: versions(deposit))
    fee = spend("2024-02-10", 5_00)
    february = record(date: "2024-02-29", reported_balance_cents: 420_00, postings: versions(check, fee))
    march = record(date: "2024-03-31", reported_balance_cents: 420_00)

    assert_equal [ 0, 0, 0 ], [ january, february, march ].map(&:difference)
    assert_equal [ [ check ], [], [] ], [ january, february, march ].map { it.outstanding.to_a }
    assert_equal accounts(:checking).balance(january.date), january.accepted_balance + january.outstanding_balance
  end

  test "a loan or card is reported as what's owed, and can be overpaid or zero" do
    purchase, payment = posting("2024-01-02", -60_00, :credit_card), posting("2024-01-03", 85_00, :credit_card)
    january = record(account: accounts(:credit_card), reported_balance_cents: 60_00, postings: versions(purchase))
    february = record(account: accounts(:credit_card), date: "2024-02-29", reported_balance_cents: -25_00, all_except: [])

    assert_equal [ 0, 0 ], [ january, february ].map(&:difference)
    assert_equal [ [ payment ], -85_00 ], [ january.outstanding.to_a, january.outstanding_balance ]
    assert record(account: accounts(:savings), reported_balance_cents: 0).difference.zero?
  end

  test "only assets and liabilities can be reconciled" do
    assert_equal %w[ asset liability ], Account.kinds.keys.select { reconciliation(account: Account.new(kind: it, book: books(:studio))).valid? }
  end

  test "an account is reconciled once for a date, in whole cents" do
    record
    assert_not reconciliation.record
    assert_not reconciliation(date: "2024-02-29", reported_balance_cents: 10.5).valid?

    assert_database_refuses("UNIQUE constraint failed") { reconciliation.save!(validate: false) }
    assert_database_refuses("CHECK constraint failed") { Reconciliation.connection.execute("UPDATE reconciliations SET reported_balance_cents = 10.5") }
  end

  test "a posting is refused if it's in another account, voided, too late or taken, and then nothing is attached" do
    good, taken = posting("2024-01-02", 1_00), posting("2024-01-03", 2_00)
    voided, late = posting("2024-01-04", 3_00), posting("2024-02-01", 4_00)
    edit(voided.journal_entry, voided: true)
    december = record(date: "2024-01-15", reported_balance_cents: 2_00, postings: versions(taken))
    january = record

    { good.journal_entry.postings.last => "isn't one of this account's", voided => "voided", late => "after the statement", taken => "already in reconciliation #{december.id}" }.each do |posting, message|
      [ -> { change(january, attach: versions(good, posting)) }, -> { reconciliation(date: "2024-01-30").record(postings: versions(good, posting)) },
        -> { reconciliation(date: "2024-01-30").tap { |bulk| bulk.reported_balance_cents = 3_00 }.record(all_except: [ posting.id ]) } ].each { assert_not it.call }
      assert_match message, january.errors.full_messages.to_sentence
    end
    assert_equal [ taken ], attached
    assert_equal 2, Reconciliation.count
  end

  test "a posting whose entry changed after it was read isn't attached" do
    deposit, other = posting("2024-01-02", 45_00), posting("2024-01-03", 1_00)
    seen = versions(deposit, other)
    edit(deposit.journal_entry, postings: amounts(deposit.journal_entry, 54_00))

    assert_not reconciliation.record(postings: seen)
    assert_not change(record, attach: seen)
    assert_empty attached
  end

  test "postings are detached by naming the reconciliation they're in, and later differences follow" do
    deposit, fee = posting("2024-01-02", 500_00), spend("2024-01-05", 75_00)
    january = record(reported_balance_cents: 425_00, postings: versions(deposit, fee))
    february = record(date: "2024-02-29", reported_balance_cents: 425_00)

    assert_not change(february, detach: [ fee.id ])
    assert_match "is in reconciliation #{january.id}", february.errors.full_messages.to_sentence
    2.times { assert change(january, detach: [ fee.id ]) }
    assert_equal [ -75_00, -75_00 ], [ january, february ].map(&:difference)

    assert change(february, attach: versions(fee))
    assert_equal [ -75_00, 0 ], [ january, february ].map(&:difference)
  end

  test "attaching and detaching together happens completely or not at all" do
    wrong, right, late = spend("2024-01-02", 200_00), spend("2024-01-20", 200_00), spend("2024-02-02", 200_00)
    january = record(reported_balance_cents: -200_00, postings: versions(wrong))

    assert_not change(january, detach: [ wrong.id ], attach: versions(late))
    assert_equal [ wrong ], attached
    assert change(january, detach: [ wrong.id ], attach: versions(right))
    assert_equal [ right ], attached
  end

  test "a statement is corrected in place, keeping its postings and later differences" do
    deposit = posting("2024-01-02", 500_00)
    january = record(reported_balance_cents: 50_00, postings: versions(deposit))
    february = record(date: "2024-02-29", reported_balance_cents: 500_00)

    assert correct(january, reported_balance_cents: 500_00, source: "January statement, page 2")
    assert_equal [ 0, 0, "Test agent" ], [ january.difference, february.difference, january.reload.recorded_by ]
    assert_equal [ deposit ], attached
  end

  test "nobody corrects, changes or removes a reconciliation that changed after they read it" do
    deposit = posting("2024-01-02", 1_00)
    january, someone_else = record, Reconciliation.sole
    stale = {
      correct: -> { january.correct(version: 0, reported_balance_cents: 3_00) }, attach: -> { january.change_postings(version: 0, attach: versions(deposit)) },
      detach: -> { january.change_postings(version: 0, detach: [ deposit.id ]) }, remove: -> { january.remove(version: 0) },
      update: -> { Reconciliation.find(january.id).tap { it.lock_version = 0 }.update(source: "Stale") }
    }

    assert someone_else.correct(version: 0, reported_balance_cents: 2_00)
    stale.each { |name, change| assert_raises(ActiveRecord::StaleObjectError, name.to_s) { change.call } }
    assert_equal [ 2_00, 1 ], january.reload.values_at(:reported_balance_cents, :lock_version)
    assert_empty attached

    assert january.change_postings(version: 1, attach: versions(deposit))
    assert_raises(ActiveRecord::StaleObjectError) { someone_else.change_postings(version: 1, detach: [ deposit.id ]) }
    assert_equal [ deposit ], attached
  end

  test "the version goes up with every real change, and with nothing else" do
    deposit, fee = posting("2024-01-02", 5_00), spend("2024-01-03", 1_00)
    january = record(postings: versions(deposit))

    {
      -> { change(january, attach: versions(fee)) } => 1, -> { change(january, detach: [ fee.id ]) } => 2, -> { change(january, detach: [ deposit.id ], attach: versions(fee)) } => 3,
      -> { change(january, detach: [ deposit.id ]) } => 3, -> { change(january) } => 3, -> { change(january, detach: [ fee.id ], attach: { 0 => 0 }) } => 3,
      -> { correct(january, source: " ") } => 3, -> { correct(january, source: "Page 2") } => 4, -> { correct(january, source: "Page 2") } => 4
    }.each_with_index do |(change, version), index|
      change.call
      assert_equal [ version, version ], [ january.lock_version, Reconciliation.find(january.id).lock_version ], "change #{index}"
    end
  end

  test "a corrected date can't leave a posting behind or land on another statement" do
    deposit = posting("2024-01-20", 1_00)
    january = record(reported_balance_cents: 1_00, postings: versions(deposit))
    february = record(date: "2024-02-29", reported_balance_cents: 1_00)

    assert_not correct(january, date: Date.new(2024, 1, 19))
    assert_match "2024-01-20", january.errors.full_messages.to_sentence
    assert_not correct(january, date: february.date)
    assert correct(january, date: Date.new(2024, 1, 20))
    assert_equal 0, january.difference

    assert correct(january, date: Date.new(2024, 3, 31))
    assert_equal [ 0, 1_00 ], [ january, february ].map(&:difference)
  end

  test "a change reports the other differences it moved" do
    early, deposit = posting("2024-01-05", 3_00), posting("2024-01-20", 10_00)
    march = record(date: "2024-03-31", reported_balance_cents: 10_00, postings: versions(deposit))
    february = record(date: "2024-02-29", reported_balance_cents: 0)
    april = record(date: "2024-04-30", reported_balance_cents: 10_00)
    card = record(account: accounts(:credit_card), date: "2024-04-30")
    assert_empty april.affected_differences

    january = record(postings: versions(early))
    assert_moved january, february => [ 0, -3_00 ], march => [ 0, -3_00 ], april => [ 0, -3_00 ]
    assert change(january, detach: [ early.id ])
    assert_moved january, february => [ -3_00, 0 ], march => [ -3_00, 0 ], april => [ -3_00, 0 ]
    assert_not change(january, attach: { 0 => 0 })
    assert_moved january, {}

    assert correct(march, date: Date.new(2024, 1, 25))
    assert_moved march, january => [ 0, -10_00 ], february => [ 0, -10_00 ]
    assert correct(march, date: Date.new(2024, 4, 15))
    assert_moved march, january => [ -10_00, 0 ], february => [ -10_00, 0 ]
    assert_equal 0, card.difference
  end

  test "swapping equal amounts moves no other difference, but is still a new version" do
    wrong, right = posting("2024-01-02", 50_00), posting("2024-01-03", 50_00)
    january = record(reported_balance_cents: 50_00, postings: versions(wrong))
    record(date: "2024-02-29", reported_balance_cents: 50_00)

    assert_equal [ wrong ], january.postings.to_a
    assert change(january, detach: [ wrong.id ], attach: versions(right))
    assert_moved january, {}
    assert_equal [ [ right ], 0, 1 ], [ january.postings.to_a, january.difference, january.lock_version ]
  end

  test "correcting a balance or source, or adding the latest statement, recalculates no other statement" do
    january = record(postings: versions(posting("2024-01-02", 1_00)))
    3.times { record(date: "2024-0#{it + 2}-28") }

    assert_no_queries_match(/SUM/) { assert correct(january, reported_balance_cents: 1_00, source: "Page 2") }
    assert_queries_match(/SUM/, count: 1) { record(date: "2024-05-31", postings: versions(posting("2024-05-02", 1_00))) }
  end

  test "the account and who recorded it can't be corrected" do
    january = record

    assert_raises(ActiveRecord::ReadonlyAttributeError) { january.update!(account: accounts(:savings)) }
    assert_raises(ActiveRecord::ReadonlyAttributeError) { january.update!(recorded_by: "Grace") }
  end

  test "only an empty reconciliation can be removed" do
    deposit = posting("2024-01-02", 1_00)
    january = record(postings: versions(deposit))

    2.times { assert_not january.remove(version: 0) }
    assert_equal 1, january.errors.size
    assert_database_refuses("FOREIGN KEY constraint failed") { january.delete }
    assert change(january, detach: [ deposit.id ])
    assert january.remove(version: 1)
    assert_empty Reconciliation.all
  end

  test "an attached posting keeps its account and amount, and its entry isn't voided or dated after the statement, whatever the difference" do
    paid = spend("2024-01-02", 45_00)
    entry, other = paid.journal_entry, paid.journal_entry.postings.last
    january = record(reported_balance_cents: 0, postings: versions(paid))
    assert_not january.difference.zero?

    refused = { voided: true }, { date: "2024-02-01" }, { postings: amounts(entry, -54_00) },
      { postings: [ { id: other.id }, { id: paid.id, account: accounts(:savings) } ] },
      { postings: [ { id: other.id }, { account: accounts(:checking), amount_cents: -45_00 } ] }
    refused.each do |changes|
      assert_not edit(entry, **changes), changes
      assert_match "reconciliation #{january.id}", entry.errors.full_messages.to_sentence
    end
    entry.reload.voided = true
    assert_not entry.valid?(:recording)
    assert_match "reconciliation #{january.id}", entry.errors.full_messages.to_sentence

    assert edit(entry, date: "2024-01-31", description: "Hosting", notes: "Checked", postings: [ { id: paid.id, description: "Card" }, { id: other.id, account: accounts(:interest) } ])
    assert change(january, detach: [ paid.id ])
    refused.each do |changes|
      JournalEntry.transaction(requires_new: true) do
        assert edit(entry, **changes), entry.errors.full_messages.to_sentence
        raise ActiveRecord::Rollback
      end
    end
  end

  test "someone who read an entry before its posting was attached can't change the posting" do
    paid = spend("2024-01-02", 45_00)
    stale = JournalEntry.find(paid.journal_entry_id).tap { it.postings.load }
    record(postings: versions(paid))

    assert_not stale.update(edited_by: "Editor", postings_attributes: amounts(stale, -54_00))
    assert_not stale.reload.edit(version: 0, edited_by: "Editor", voided: true)
  end

  test "a transfer is dated by the earliest statement either side is in" do
    transfer = post("2024-01-31", checking: -500_00, savings: 500_00)
    record(date: "2024-02-15", postings: versions(transfer.postings.first))
    record(account: accounts(:savings), postings: versions(transfer.postings.last))

    assert_not edit(transfer, date: "2024-02-01")
    assert edit(transfer, date: "2024-01-30")
  end

  test "recording or editing an entry can't put a posting in a reconciliation" do
    january, deposit = record, posting("2024-01-02", 1_00)
    entry, other = deposit.journal_entry, deposit.journal_entry.postings.last
    unsaved = -> { reconciliation(date: "2024-02-29") }

    [ { reconciliation: january }, { reconciliation: unsaved.call }, { reconciliation_id: january.id } ].each do |details|
      new_posting = { account: accounts(:checking), amount_cents: 1_00, **details }
      new_entry = books(:studio).journal_entries.new(date: "2024-01-05", description: "New", recorded_by: "Test agent", notes: "Receipt", postings_attributes: [ new_posting, { account: accounts(:hosting), amount_cents: -1_00 } ])

      assert_not new_entry.save
      assert_not new_entry.save(context: :recording)
      assert_not edit(entry, postings: [ new_posting, { id: other.id } ])
      assert_raises(ActiveRecord::ReadonlyAttributeError) { edit(entry, postings: [ { id: deposit.id, **details }, { id: other.id } ]) }
    end
    assert_empty attached
    assert_equal [ january ], Reconciliation.all
  end

  test "a correction changes only the statement" do
    deposit = posting("2024-01-02", 1_00)
    january = record(postings: versions(deposit))

    [ { posting_ids: [], source: "" }, { updated_at: 1.year.ago }, { lock_version: 5 } ].each { |changes| assert_raises(ArgumentError) { january.correct(version: 0, **changes) } }
    assert_equal [ deposit ], attached
  end

  test "an entry is protected by every attached posting, even one that wasn't loaded" do
    split = post("2024-01-10", checking: -50_00, hosting: 50_00, savings: 100_00, subscriptions: -100_00)
    january = record(reported_balance_cents: -50_00, postings: versions(split.postings.first))
    partial = -> { JournalEntry.eager_load(:postings).where(postings: { account: accounts(:savings, :subscriptions) }).find(split.id) }

    [ { voided: true }, { date: "2024-02-01" } ].each { assert_not partial.call.update(edited_by: "Editor", **it) }
    assert_equal accounts(:checking).balance(january.date), january.accepted_balance
  end

  test "a refused change leaves nothing behind for the next" do
    january = record(reported_balance_cents: 1_00)

    assert_not change(january, attach: { 0 => 0 })
    assert change(january)
    assert_empty january.errors
    assert_not correct(january, source: " ")
    assert_equal "First Harbor statement", january.source
    assert correct(january, reported_balance_cents: 2_00)
  end

  test "a reconciliation is recorded once, in one of the two ways" do
    assert_raises(ArgumentError) { record.record }
    assert_raises(ArgumentError) { reconciliation(date: "2024-02-29").record(postings: { 0 => 0 }, all_except: []) }
  end

  test "the database keeps a posting in its own account's reconciliation" do
    january, saved = record, posting("2024-01-02", 1_00, :savings)
    deposit = posting("2024-01-02", 1_00)
    assert change(january, attach: versions(deposit))

    assert_database_refuses("FOREIGN KEY constraint failed") { Posting.where(id: saved.id).update_all(reconciliation_id: january.id) }
    assert_database_refuses("FOREIGN KEY constraint failed") { Posting.where(id: deposit.id).update_all(account_id: accounts(:savings).id) }
  end

  test "matching doesn't affect a reconciliation, or the other way round" do
    deposit = posting("2024-01-02", 1_00)
    january = record(reported_balance_cents: 1_00, postings: versions(deposit))
    feed_entry = FeedEntry.create!(account: accounts(:checking), import_id: "1", date: "2024-01-02", description: "Deposit", amount_cents: 1_00, source: "First Harbor")

    assert feed_entry.match(deposit)
    assert change(january, detach: [ deposit.id ])
    assert change(january, attach: versions(deposit))
    assert feed_entry.unmatch(deposit)
    assert_equal 0, january.difference
  end

  private
    def reconciliation(**attributes)
      Reconciliation.new(account: accounts(:checking), date: "2024-01-31", reported_balance_cents: 0, source: "First Harbor statement", recorded_by: "Test agent", **attributes)
    end

    def record(postings: {}, all_except: nil, **)
      reconciliation(**).tap { |new| assert new.record(postings:, all_except:), new.errors.full_messages.to_sentence }
    end

    def posting(date, amount_cents, account = :checking) = post(date, account => amount_cents, hosting: -amount_cents).postings.first
    def spend(date, cents) = posting(date, -cents)
    def change(reconciliation, **) = reconciliation.change_postings(version: reconciliation.reload.lock_version, **)
    def correct(reconciliation, **) = reconciliation.correct(version: reconciliation.reload.lock_version, **)

    def assert_moved(reconciliation, differences)
      assert_equal differences, reconciliation.affected_differences.to_h { [ it.reconciliation, [ it.before, it.after ] ] }
      differences.each { |other, (_, after)| assert_equal after, other.reload.difference }
    end

    def versions(*postings) = postings.to_h { [ it.id, it.journal_entry.reload.lock_version ] }
    def attached = Posting.where.not(reconciliation_id: nil)
    def edit(entry, **) = entry.edit(version: entry.reload.lock_version, edited_by: "Editor", **)
    def amounts(entry, cents) = entry.postings.map { |posting| { id: posting.id, amount_cents: posting.account == accounts(:checking) ? cents : -cents } }

    def assert_database_refuses(message, &change)
      error = assert_raises(ActiveRecord::StatementInvalid) { Reconciliation.transaction(requires_new: true) { change.call } }
      assert_match message, error.message
    end
end
