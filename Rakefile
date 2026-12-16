require "rake"
require "rake/testtask"
require_relative "lib/ontoportal/testkit"
require "standard/rake"

# The testkit's own unit tests (host Ruby, no Docker).
Rake::TestTask.new(:test) do |t|
  t.libs << "lib" << "test"
  t.test_files = FileList["test/**/test_*.rb"]
  t.warning = false
end
