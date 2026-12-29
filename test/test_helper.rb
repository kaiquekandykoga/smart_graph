# frozen_string_literal: true

require "test/unit"
require "webmock/test_unit"
require "smart_graph"

module WithoutGems
  # Runs the code in a Ruby that has this library, but no gems.
  def without_gems(code)
    lib = File.expand_path("../lib", __dir__)
    env = { "RUBYOPT" => nil, "RUBYLIB" => nil, "BUNDLE_GEMFILE" => nil }
    IO.popen(env, [RbConfig.ruby, "--disable-gems", "-I", lib, "-e", code], &:read)
  end
end
