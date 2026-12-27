require "test_helper"

class FeedImportTest < ActiveSupport::TestCase
  test "repeating an import adds nothing, with or without ids" do
    { checking: [ coffee, coffee, ferry ], savings: [ coffee(external_id: "1"), coffee(external_id: "2") ] }.each do |name, rows|
      assert_equal rows.size, import(*rows, account: accounts(name)).added.size
      assert_empty import(*rows.reverse, account: accounts(name)).added
    end
  end

  test "overlapping exports add only what's new, and count identical transactions" do
    import coffee(date: "2024-01-01"), coffee

    assert_equal [ Date.new(2024, 1, 2), Date.new(2024, 1, 3) ], import(coffee, coffee, coffee(date: "2024-01-03")).added.map(&:date)
    assert_equal 4, FeedEntry.count
  end

  test "a row that's already stored is found, as each stored entry it could be" do
    import coffee, coffee, ferry(external_id: "1")
    first, second, with_id = FeedEntry.order(:id).to_a

    assert_equal [ first, second ], import(coffee).already_stored
    assert_equal [ with_id ], import(ferry(external_id: "1")).already_stored
    assert_empty import(coffee(date: "2024-01-05")).already_stored
  end

  test "different ids from one source are different transactions" do
    import coffee(external_id: "1")

    assert_equal 1, import(coffee(external_id: "2")).added.size
  end

  test "a stored id that comes back changed is refused, not dropped or stored twice" do
    import coffee(external_id: "1")
    stored = FeedEntry.sole

    [ { amount_cents: -5_00 }, { date: "2024-01-09" }, { description: "COFFEE SHOP" } ].each do |change|
      problem = refused(ferry, coffee(external_id: "1", **change)).sole

      assert_equal [ 1, :changed, [ stored ] ], [ problem.index, problem.kind, problem.existing ]
    end
  end

  test "a transaction reported differently is questioned" do
    import coffee
    { coffee(description: "Coffee shop") => "First Harbor", coffee(external_id: "1") => "First Harbor", coffee => "Bayside" }.each do |row, source|
      assert_equal [ :similar, FeedEntry.all.to_a ], refused(row, source:).sole.then { [ it.kind, it.existing ] }
    end

    import ferry(external_id: "1")
    assert_equal [ :similar ], refused(ferry).map(&:kind)
  end

  test "an answer settles the question, and holds when the batch is sent again" do
    import coffee
    answered = coffee(description: "Tea", distinct_from: [ FeedEntry.sole.id ])

    assert_equal 1, import(answered).added.size
    assert_empty import(answered).added
    assert_empty import(coffee, answered.except(:distinct_from)).added
  end

  test "answering for the row in question is enough, wherever it is among identical rows" do
    import coffee(description: "Tea"), coffee
    tea = FeedEntry.find_by!(description: "Tea")
    assert_equal [ [ tea ] ], refused(coffee, coffee).map(&:existing)

    [ [ coffee, coffee(distinct_from: [ tea.id ]) ], [ coffee(distinct_from: [ tea.id ]), coffee ] ].each do |rows|
      assert_equal 1, import(*rows).added.size
      FeedEntry.last.delete
    end
  end

  test "identical transactions are told apart only by counting them" do
    import coffee, coffee, coffee(description: "Tea")
    first, second, tea = FeedEntry.ids

    problem = refused(coffee, coffee(distinct_from: [ second ])).sole
    assert_equal [ 1, :identical, [ second ] ], [ problem.index, problem.kind, problem.existing.map(&:id) ]
    assert_empty import(coffee(distinct_from: [ tea, 0 ]), coffee(distinct_from: [ tea ])).added
    assert_equal 1, import(coffee, coffee, coffee(distinct_from: [ tea ])).added.size
  end

  test "a changed row doesn't hide a question about another row" do
    import coffee(external_id: "1")

    assert_equal %i[ changed similar ], refused(coffee(external_id: "1", amount_cents: -5_00), coffee(description: "Tea")).map(&:kind)
  end

  test "a purchase and its refund on the same day aren't confused" do
    import coffee

    assert_equal 1, import(coffee(amount_cents: 4_50)).added.size
  end

  test "an entry can't choose another account, source or import" do
    import = import(coffee(account: accounts(:rental_checking), source: "Bayside", import_id: "1"))

    assert_equal [ accounts(:checking), "First Harbor", import.id ], FeedEntry.sole.then { [ it.account, it.source, it.import_id ] }
  end

  test "an id can appear only once in a batch" do
    problem = refused(coffee(external_id: "1"), ferry(external_id: " 1 ")).sole

    assert_equal [ 1, :repeated_id ], [ problem.index, problem.kind ]
  end

  test "each account keeps its own feed" do
    import coffee(external_id: "1")

    assert_equal 1, import(coffee(external_id: "1"), account: accounts(:credit_card)).added.size
  end

  test "overlapping exports in any order end up matching what happened" do
    random = Random.new(1)

    50.times do
      account = books(:studio).accounts.create!(name: "Account #{it}", kind: :asset)
      happened = Array.new(30) { { date: Date.new(2024, 1, random.rand(1..10)), amount_cents: [ -4_50, -20_00 ].sample(random:), description: %w[ Coffee Ferry ].sample(random:) } }
      covered = Array.new(6) { random.rand(1..10).then { |day| day..(day + random.rand(5)) } }
      covered.each do |days|
        rows = happened.select { days.cover?(it[:date].day) }.shuffle(random:)
        import(*rows, account:) if rows.any?
      end

      expected = happened.select { |row| covered.any? { it.cover?(row[:date].day) } }
      assert_equal expected.map(&:values).tally, account.feed_entries.pluck(:date, :amount_cents, :description).tally
    end
  end

  private
    def coffee(**) = { date: "2024-01-02", amount_cents: -4_50, description: "Coffee", ** }
    def ferry(**) = { date: "2024-01-02", amount_cents: -20_00, description: "Ferry", ** }

    def import(*entries, account: accounts(:checking), source: "First Harbor")
      FeedImport.new(account, source:, entries:).tap { assert it.save, it.problems.inspect }
    end

    def refused(*entries, account: accounts(:checking), source: "First Harbor")
      import = FeedImport.new(account, source:, entries:)
      assert_no_difference(-> { FeedEntry.count }) { assert_not import.save }
      import.problems
    end
end
