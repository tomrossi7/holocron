require "test_helper"

# Real books stay outside the repository. Point HOLOCRON_WAVE_EXPORTS at a directory
# holding one folder of Wave exports per book to run this.
class PrivateWaveBooksTest < ActiveSupport::TestCase
  test "every exported Wave statement is reproduced to the penny" do
    skip "HOLOCRON_WAVE_EXPORTS is not set" unless ENV["HOLOCRON_WAVE_EXPORTS"]

    directories = Dir.glob("#{ENV["HOLOCRON_WAVE_EXPORTS"]}/*/")
    assert_not_empty directories
    books = directories.index_with { Book.create!(name: it) }
    books.each { |directory, book| WaveImport.new(book, "#{directory}/data-export/accounting.csv").call }

    books.each do |directory, book|
      comparisons = WaveReconciliation.new(book, directory).comparisons
      assert_not_empty comparisons
      assert_empty comparisons.reject(&:match?)
    end
  end
end
