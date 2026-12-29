# frozen_string_literal: true

module SmartGraph
  # What the hook of SmartGraph.trace gets for the start, and the end or error, of a graph, node, model or tool.
  # +type+ is :graph, :node, :model or :tool, and +phase+ is :start, :end or :error. The events of one run have the same
  # +id+, and +parent_id+ is the id of what it runs inside, or nil. A start has the +input+, an end the +output+, and an
  # error the +error+.
  Event = Data.define(:id, :parent_id, :type, :name, :phase, :time, :input, :output, :error) do
    def initialize(id:, parent_id:, type:, name:, phase:, time:, input: nil, output: nil, error: nil)
      super
    end
  end
end
