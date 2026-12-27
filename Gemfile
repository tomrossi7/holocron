source "https://rubygems.org"

gem "rails", github: "rails/rails", branch: "main"
# The modern asset pipeline for Rails [https://github.com/rails/propshaft]
gem "propshaft"
# Use sqlite3 as the database for Active Record
gem "sqlite3", ">= 2.1"
# Use the Puma web server [https://github.com/puma/puma]
gem "puma", ">= 5.0"

# Windows does not include zoneinfo files, so bundle the tzinfo-data gem
gem "tzinfo-data", platforms: %i[ windows jruby ]

group :development, :test do
  # See https://guides.rubyonrails.org/debugging_rails_applications.html#debugging-with-the-debug-gem
  gem "debug", platforms: %i[ mri windows ], require: "debug/prelude"
end

# Wave imports; no longer part of Ruby's default gems
gem "csv"

# Sign-in, and the OAuth and MCP servers that let an assistant use the books
gem "bcrypt", "~> 3.1"
gem "doorkeeper", github: "doorkeeper-gem/doorkeeper", branch: "main"
gem "mcp", "~> 1.15"
