# frozen_string_literal: true

require "json"

module SmartGraph
  # A graph in which a model and its tools take turns, until the model asks for no tool.
  #
  # @param model [#call] takes +messages:+, +tools:+ and +system:+, and +schema:+ when there is one, and returns a
  #   Reply. It may tell +{ model:, options: }+ with +trace_details+, for the events of SmartGraph.trace
  # @param tools [Array<Tool>]
  # @param system [String, nil] the system prompt
  # @param max_steps [Integer] as in Graph.new, 100 when not given
  # @param name [String, Symbol, nil] as in Graph.new
  # @param schema [Hash, nil] a JSON schema that the reply has to match. The model then takes +schema:+ too, and the
  #   text of its final reply is checked, whatever the model did
  # @return [Graph] takes +messages+, and adds +answer+, the new messages and, with a schema, +data+
  # @raise [ArgumentError] when the model does not respond to +call+, two tools have the same name, the schema is not
  #   supported, or max_steps or the name is not what Graph.new takes
  # @raise [InvalidReplyError] when the graph runs and the reply does not match the schema, as the cause of a NodeError
  # @raise [TypeError] when the graph runs and the model returns no Reply, as the cause of a NodeError
  def self.agent(model:, tools: [], system: nil, schema: nil, **graph_options)
    check(model, tools)
    wanted = Schema.new(schema) unless schema.nil?
    extra = schema_option(schema)

    Graph.new(**graph_options) do |g|
      g.merge(:messages) { |old, new| old + new }

      g.node(:model) do |state|
        reply = call_model(model, wanted, messages: state[:messages], tools:, system:, **extra)
        update_of(reply, wanted)
      end

      g.node(:tools) do |state|
        results = state[:tool_calls].map { |call| tool_result(tools, call) }
        { messages: [{ role: "tool", results: }], tool_calls: [] }
      end

      g.edge(:model) { |state| state[:tool_calls].empty? ? FINISH : :tools }
      g.edge :tools, :model
    end
  end

  # Calls a model once, as an agent does in each of its turns. Inside SmartGraph.trace it is a +:model+ event, which a
  # direct +model.call+ is not. The tools that the reply asks for are not run.
  #
  # @param model [#call] takes +messages:+, +tools:+ and +system:+, and +schema:+ when there is one, and returns a
  #   Reply. It may tell +{ model:, options: }+ with +trace_details+, for the events of SmartGraph.trace
  # @param messages [Array<Hash>] the conversation
  # @param tools [Array<Tool>]
  # @param system [String, nil] the system prompt
  # @param schema [Hash, nil] a JSON schema that the reply has to match. The model then takes +schema:+ too, and the
  #   text of a reply that asks for no tool is checked, whatever the model did
  # @return [Reply] with +data+, when there is a schema and the reply asks for no tool
  # @raise [ArgumentError] when the model does not respond to +call+, two tools have the same name, or the schema is not
  #   supported
  # @raise [InvalidReplyError] when the reply does not match the schema
  # @raise [TypeError] when the model returns no Reply
  def self.ask(model:, messages:, tools: [], system: nil, schema: nil)
    check(model, tools)
    wanted = Schema.new(schema) unless schema.nil?
    call_model(model, wanted, messages:, tools:, system:, **schema_option(schema))
  end

  def self.check(model, tools)
    raise ArgumentError, "the model has to respond to call: #{model.inspect}" unless model.respond_to?(:call)

    duplicate, = tools.map(&:name).tally.find { |_, count| count > 1 }
    raise ArgumentError, "two tools are named #{duplicate}" if duplicate
  end
  private_class_method :check

  # A model that knows nothing of schemas still takes the plain replies.
  def self.schema_option(schema) = schema.nil? ? {} : { schema: }
  private_class_method :schema_option

  def self.call_model(model, wanted, **request)
    Tracer.span(:model, model.class.to_s, model_input(model, request)) do
      reply = model.call(**request)
      raise TypeError, "the model has to return a SmartGraph::Reply, not a #{reply.class}" unless reply.is_a?(Reply)

      wanted ? wanted.check(reply) : reply
    end
  end
  private_class_method :call_model

  # The request and, inside a trace, which model gets it, when the model tells that with trace_details.
  def self.model_input(model, request)
    return request unless Tracer.active? && model.respond_to?(:trace_details)

    request.merge(model.trace_details.slice(:model, :options))
  rescue StandardError => e
    warn "SmartGraph: the trace details of the model failed: #{e.class}: #{e.message.tr("\n", " ")}"
    request
  end
  private_class_method :model_input

  # What the model node writes, which has data only with a schema.
  def self.update_of(reply, wanted)
    update = { messages: [reply.message], answer: reply.text, tool_calls: reply.tool_calls }
    wanted ? update.merge(data: reply.data) : update
  end
  private_class_method :update_of

  def self.tool_result(tools, call)
    tool = tools.find { |candidate| candidate.name == call.name }
    return { id: call.id, content: "Unknown tool: #{call.name}", error: true } unless tool

    value = Tracer.span(:tool, tool.name, call.input) { tool.call(call.input) }
    { id: call.id, content: value.is_a?(String) ? value : JSON.generate(value), error: false }
  rescue StandardError => e
    { id: call.id, content: "#{e.class}: #{e.message}", error: true }
  end
  private_class_method :tool_result
end
