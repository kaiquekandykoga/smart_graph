# frozen_string_literal: true

require "securerandom"

module SmartGraph
  # Sends +hook.call(event)+ for the start, and the end or error, of every graph and node that runs inside the block,
  # of every model call of an agent or of SmartGraph.ask, of every tool that an agent runs, and of every block of
  # SmartGraph.span. A trace inside another takes its place until its block is done. A StandardError of the hook is
  # printed with +warn+, and the run goes on.
  #
  # @param hook [#call] takes an Event, from several threads when nodes run in parallel
  # @return [Object] the value of the block
  # @raise [ArgumentError] when the hook does not respond to +call+, or there is no block
  def self.trace(hook, &)
    raise ArgumentError, "the hook has to respond to call: #{hook.inspect}" unless hook.respond_to?(:call)
    raise ArgumentError, "trace needs a block" unless block_given?

    Tracer.within([hook, nil], &)
  end

  # Runs the block with a span around it in the trace, for work that is no graph, node, model or tool. It sends the
  # :start, and the :end or :error, events of type :span to the hook of SmartGraph.trace, and what runs inside has the
  # span as its parent. Outside a trace it only runs the block.
  #
  # @param name [String, Symbol] the name in the events, where it is a String
  # @param input [Object] the input in the start event
  # @return [Object] the value of the block
  # @raise [ArgumentError] when the name is no String or Symbol, or there is no block
  # @raise [Exception] what the block raises, as it is
  def self.span(name, input = nil, &)
    unless name.is_a?(String) || name.is_a?(Symbol)
      raise ArgumentError, "name has to be a String or a Symbol, not #{name.inspect}"
    end
    raise ArgumentError, "span needs a block" unless block_given?

    Tracer.span(:span, -name.to_s, input, &)
  end

  # Adds details to the :end or :error event of the graph, node, model, tool or span that is running, the innermost one.
  # Calls in the same run are merged, and the last one wins for a key. The gem gives the keys no meaning. Outside a
  # trace, or when nothing is running in it, it does nothing. It can be called from the threads of what is running.
  #
  # @param details [Hash] what to add, as keywords
  # @return [nil]
  def self.annotate(**details)
    Tracer.annotate(details)
  end

  # @api private
  module Tracer
    # The fiber storage key of the hook, and of the id and the Details of what is running, which new threads inherit.
    KEY = :smart_graph_trace

    # What one run was annotated with. Its threads can add at once.
    class Details
      def initialize
        @mutex = Mutex.new
        @hash = {}.freeze
      end

      def add(more)
        @mutex.synchronize { @hash = @hash.merge(more).freeze }
      end

      def to_h
        @mutex.synchronize { @hash }
      end
    end

    def self.active? = !Fiber[KEY].nil?

    def self.annotate(details)
      _, _, collected = Fiber[KEY]
      collected&.add(details)
      nil
    end

    # Runs the block, with the events of one graph, node, model, tool or span around it.
    def self.span(type, name, input, &)
      hook, parent_id = Fiber[KEY]
      return yield unless hook

      event = { id: SecureRandom.hex(8), parent_id:, type:, name: }
      emit(hook, event, :start, input:)
      details = Details.new
      begin
        output = within([hook, event[:id], details], &)
      rescue Exception => e # rubocop:disable Lint/RescueException
        emit(hook, event, :error, error: e, details: details.to_h)
        raise
      else
        emit(hook, event, :end, output:, details: details.to_h)
        output
      end
    end

    def self.within(value)
      previous = Fiber[KEY]
      Fiber[KEY] = value
      yield
    ensure
      Fiber[KEY] = previous
    end

    def self.emit(hook, event, phase, **)
      hook.call(Event.new(**event, phase:, time: Time.now, **))
    rescue StandardError => e
      warn "SmartGraph: the trace hook failed: #{e.class}: #{e.message.tr("\n", " ")}"
    end
    private_class_method :emit
  end
end
