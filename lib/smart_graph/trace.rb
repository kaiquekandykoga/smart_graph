# frozen_string_literal: true

require "securerandom"

module SmartGraph
  # Sends +hook.call(event)+ for the start, and the end or error, of every graph and node that runs inside the block,
  # of every model call of an agent or of SmartGraph.ask, and of every tool that an agent runs. A trace inside another
  # takes its place until its block is done. A StandardError of the hook is printed with +warn+, and the run goes on.
  #
  # @param hook [#call] takes an Event, from several threads when nodes run in parallel
  # @return [Object] the value of the block
  # @raise [ArgumentError] when the hook does not respond to +call+, or there is no block
  def self.trace(hook, &)
    raise ArgumentError, "the hook has to respond to call: #{hook.inspect}" unless hook.respond_to?(:call)
    raise ArgumentError, "trace needs a block" unless block_given?

    Tracer.within([hook, nil], &)
  end

  # @api private
  module Tracer
    # The fiber storage key of the hook and of the id of what is running, which new threads inherit.
    KEY = :smart_graph_trace

    def self.active? = !Fiber[KEY].nil?

    # Runs the block, with the events of one graph, node, model or tool around it.
    def self.span(type, name, input, &)
      hook, parent_id = Fiber[KEY]
      return yield unless hook

      event = { id: SecureRandom.hex(8), parent_id:, type:, name: }
      emit(hook, event, :start, input:)
      begin
        output = within([hook, event[:id]], &)
      rescue Exception => e # rubocop:disable Lint/RescueException
        emit(hook, event, :error, error: e)
        raise
      else
        emit(hook, event, :end, output:)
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
