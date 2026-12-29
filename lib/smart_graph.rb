# frozen_string_literal: true

require_relative "smart_graph/errors"
require_relative "smart_graph/event"
require_relative "smart_graph/trace"
require_relative "smart_graph/graph"
require_relative "smart_graph/step"
require_relative "smart_graph/tool"
require_relative "smart_graph/reply"
require_relative "smart_graph/schema"
require_relative "smart_graph/models/anthropic"
require_relative "smart_graph/models/openai"
require_relative "smart_graph/agent"
require_relative "smart_graph/version"

module SmartGraph
  # Where a path ends.
  FINISH = :finish
end
