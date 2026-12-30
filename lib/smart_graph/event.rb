# frozen_string_literal: true

module SmartGraph
  # What the hook of SmartGraph.trace gets for the start, and the end or error, of a graph, node, model, tool or span.
  # +type+ is :graph, :node, :model, :tool or :span, and +phase+ is :start, :end or :error. The events of one run
  # have the same +id+, and +parent_id+ is the id of what it runs inside, or nil. A start has the +input+, an end the
  # +output+, and an error the +error+. A run that is left with return, break or throw, or whose thread is killed, gets
  # an end without output. The input of a model is what it gets, and its +model:+ and +options:+ when it tells them with
  # +trace_details+. +details+ is what SmartGraph.annotate added while it ran, a frozen Hash in an end or error event,
  # and empty in a start. +trace_id+ is a String that all events of one SmartGraph.trace share. +duration+ is the
  # seconds that the run took, a Float in an end or error event, and nil in a start.
  Event = Data.define(:id, :parent_id, :type, :name, :phase, :time, :input, :output, :error, :details, :trace_id,
                      :duration) do
    def initialize(id:, parent_id:, type:, name:, phase:, time:, input: nil, output: nil, error: nil,
                   details: {}.freeze, trace_id: nil, duration: nil)
      super
    end
  end
end
