# frozen_string_literal: true

appraise "rails_6.1_sprockets" do
  gem "rails", "~> 6.1.0"
  remove_gem "propshaft"
  gem "logger"
  gem "sqlite3", "~> 1.4"
  gem "bigdecimal"
  gem "mutex_m"
  gem "drb"
end

appraise "rails_7.0_sprockets" do
  gem "rails", github: "rails/rails", branch: "7-0-stable"
  remove_gem "propshaft"
  gem "sprockets-rails"
  gem "sqlite3", "~> 1.4"
end

appraise "rails_7.0_propshaft" do
  gem "rails", github: "rails/rails", branch: "7-0-stable"
  gem "sqlite3", "~> 1.4"
end

appraise "rails_7.1_sprockets" do
  gem "rails", "~> 7.1.0"
  remove_gem "propshaft"
  gem "sprockets-rails"
end

appraise "rails_7.1_propshaft" do
  gem "rails", "~> 7.1.0"
end

# 7.2.4 is the first 7.2 that works with json 3, which Ruby 4.1 ships. It caps
# minitest below 6, so Bundler picks 7.2.3 with minitest 6 unless told not to.
appraise "rails_7.2_sprockets" do
  gem "rails", "~> 7.2.4"
  remove_gem "propshaft"
  gem "sprockets-rails"
end

appraise "rails_7.2_propshaft" do
  gem "rails", "~> 7.2.4"
end

appraise "rails_8.0_propshaft" do
  gem "rails", "~> 8.0.0"
end

appraise "rails_8.1_propshaft" do
  gem "rails", "~> 8.1.0"
end

appraise "rails_main_propshaft" do
  gem "rails", github: "rails/rails", branch: "main"
end
