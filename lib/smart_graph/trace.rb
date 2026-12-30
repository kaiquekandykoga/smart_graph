# frozen_string_literal: true

require "securerandom"

module SmartGraph
  # Sends +hook.call(event)+ for the start, and the end or error, of every graph and node that runs inside the block,
  # of every model call of an agent or of SmartGraph.ask, of every tool that an agent runs, and of every block of
  # SmartGraph.span. Every start is followed by one end or error, also when the block is left with return, break or
  # throw, or the thread is killed, which give an end without output. The ends of nodes that are killed can come after
  # the error of their graph. A trace inside another takes its place until its block is done. A StandardError of the
  # hook is printed with +warn+, and the run goes on.
  #
  # @param hook [#call] takes an Event, from several threads when nodes run in parallel
  # @param trace_id [String, nil] the trace_id of the events, 32 random hex digits when not given
  # @param parent_id [String, nil] the parent_id of the outermost events, to continue a trace
  # @return [Object] the value of the block
  # @raise [ArgumentError] when the hook does not respond to +call+, there is no block, an id is not a String that is
  #   not empty, or there is a parent_id without a trace_id
  def self.trace(hook, trace_id: nil, parent_id: nil, &)
    raise ArgumentError, "the hook has to respond to call: #{hook.inspect}" unless hook.respond_to?(:call)
    raise ArgumentError, "trace needs a block" unless block_given?

    Tracer.check_ids(trace_id:, parent_id:)
    raise ArgumentError, "parent_id needs a trace_id" if parent_id && !trace_id

    Tracer.within([hook, -(trace_id || SecureRandom.hex(16)), parent_id && -parent_id], &)
  end

  # Where the trace is, to continue it with +SmartGraph.trace(hook, **SmartGraph.trace_context)+ in a thread that was
  # already running, or in a job.
  #
  # @return [Hash{Symbol => String, nil}, nil] the +trace_id:+, and as +parent_id:+ the id of the innermost graph, node,
  #   model, tool or span that is running, nil directly inside the trace. Frozen. nil outside a trace
  def self.trace_context
    Tracer.context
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
    # The fiber storage key of the hook, the trace id, and the id and the Details of what is running, which new threads
    # inherit.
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

    def self.context
      _, trace_id, parent_id = Fiber[KEY]
      { trace_id:, parent_id: }.freeze if trace_id
    end

    def self.check_ids(**ids)
      ids.compact.each do |key, id|
        next if id.is_a?(String) && !id.empty?

        raise ArgumentError, "#{key} has to be a String that is not empty, not #{id.inspect}"
      end
    end

    def self.annotate(details)
      _, _, _, collected = Fiber[KEY]
      collected&.add(details)
      nil
    end

    # Runs the block, with the events of one graph, node, model, tool or span around it.
    def self.span(type, name, input, &)
      hook, trace_id, parent_id = Fiber[KEY]
      return yield unless hook

      event = { id: SecureRandom.hex(8), parent_id:, type:, name:, trace_id: }
      record(hook, event, input) { |details| within([hook, trace_id, event[:id], details], &) }
    end

    # Sends the start of the event, runs the block, and sends one end or error, however the block is left.
    def self.record(hook, event, input)
      details = Details.new
      started = clock
      closed = false
      close = lambda do |phase, **fields|
        # Set first, so that a hook that raises from this event does not get a second one.
        closed = true
        emit(hook, event, phase, duration: clock - started, details: details.to_h, **fields)
      end
      begin
        emit(hook, event, :start, input:)
        started = clock
        output = yield details
        close.call(:end, output:)
        output
      rescue Exception => e # rubocop:disable Lint/RescueException
        close.call(:error, error: e) unless closed
        raise
      ensure
        # Only open here after a return, break or throw, or when the thread is killed.
        close.call(:end, output: nil) unless closed
      end
    end
    private_class_method :record

    def self.clock = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    private_class_method :clock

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
