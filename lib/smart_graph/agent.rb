# frozen_string_literal: true

require "json"

module SmartGraph
  # A graph in which a model and its tools take turns, until the model asks for no tool.
  #
  # @param model [#call] takes +messages:+, +tools:+ and +system:+, and returns a Reply
  # @param tools [Array<Tool>]
  # @param system [String, nil] the system prompt
  # @param max_steps [Integer]
  # @return [Graph] takes +messages+, and adds +answer+ and the new messages
  def self.agent(model:, tools: [], system: nil, max_steps: 100)
    duplicate, = tools.map(&:name).tally.find { |_, count| count > 1 }
    raise ArgumentError, "two tools are named #{duplicate}" if duplicate

    Graph.new(max_steps:) do |g|
      g.merge(:messages) { |old, new| old + new }

      g.node(:model) do |state|
        reply = model.call(messages: state[:messages], tools:, system:)
        { messages: [reply.message], answer: reply.text, tool_calls: reply.tool_calls }
      end

      g.node(:tools) do |state|
        results = state[:tool_calls].map { |call| tool_result(tools, call) }
        { messages: [{ role: "tool", results: }], tool_calls: [] }
      end

      g.edge(:model) { |state| state[:tool_calls].empty? ? FINISH : :tools }
      g.edge :tools, :model
    end
  end

  def self.tool_result(tools, call)
    tool = tools.find { |candidate| candidate.name == call.name }
    return { id: call.id, content: "Unknown tool: #{call.name}", error: true } unless tool

    value = tool.call(call.input)
    { id: call.id, content: value.is_a?(String) ? value : JSON.generate(value), error: false }
  rescue StandardError => e
    { id: call.id, content: "#{e.class}: #{e.message}", error: true }
  end
  private_class_method :tool_result
end
