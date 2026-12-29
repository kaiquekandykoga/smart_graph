# frozen_string_literal: true

require_relative "lib/smart_graph/version"

Gem::Specification.new do |spec|
  spec.name = "smart_graph"
  spec.version = SmartGraph::VERSION
  spec.authors = ["Kaíque Kandy Koga"]
  spec.summary = "A small Ruby SDK to build AI automation as graphs"
  spec.description = "Build AI automation from a few primitives: steps that are any Ruby object with a call method, " \
                     "graphs that connect them and run in parallel where they can, and agents with tools on top."
  spec.homepage = "https://github.com/kaiquekandykoga/smart_graph"
  spec.license = "BSD-3-Clause"
  spec.required_ruby_version = ">= 3.4"

  spec.files = Dir["lib/**/*.rb", "README.md", "CHANGELOG.md", "LICENSE"]
  spec.require_paths = ["lib"]
  spec.metadata = {
    "rubygems_mfa_required" => "true",
    "source_code_uri" => spec.homepage,
    "bug_tracker_uri" => "#{spec.homepage}/issues",
    "changelog_uri" => "#{spec.homepage}/blob/master/CHANGELOG.md"
  }
end
