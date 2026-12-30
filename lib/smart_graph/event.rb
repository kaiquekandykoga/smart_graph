# frozen_string_literal: true

module SmartGraph
  # What the hook of SmartGraph.trace gets for the start, and the end or error, of a graph, node, model, tool or span.
  # +type+ is :graph, :node, :model, :tool or :span, and +phase+ is :start, :end or :error. The events of one run
  # have the same +id+, and +parent_id+ is the id of what it runs inside, or nil. A start has the +input+, an end the
  # +output+, and an error the +error+. The input of a model is what it gets, and its +model:+ and +options:+ when it
  # tells them with +trace_details+. +details+ is what SmartGraph.annotate added while it ran, a frozen Hash in an end
  # or error event, and empty in a start.
  Event = Data.define(:id, :parent_id, :type, :name, :phase, :time, :input, :output, :error, :details) do
    def initialize(id:, parent_id:, type:, name:, phase:, time:, input: nil, output: nil, error: nil,
                   details: {}.freeze)
      super
    end
  end
end
