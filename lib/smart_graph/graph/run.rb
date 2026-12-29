# frozen_string_literal: true

module SmartGraph
  class Graph
    # One run of a graph, step by step.
    #
    # @api private
    class Run
      def initialize(nodes:, edges:, merges:, start:, max_steps:)
        @nodes = nodes
        @edges = edges
        @merges = merges
        @start = start
        @max_steps = max_steps
      end

      def call(input, initials)
        check_state(input, "the input")
        state = input.merge(initials) { |_key, given, _initial| given }.freeze
        active = [@start]
        number = 0
        until active.empty?
          check_limit(number, active)
          updates = run_step(active, state)
          state = apply(state, active, updates)
          number += 1
          yield Step.new(number:, updates: active.zip(updates).to_h.freeze, state:) if block_given?
          active = successors(active, state)
        end
        state
      end

      private

      def check_limit(steps, pending)
        return if steps < @max_steps

        names = pending.map(&:inspect).join(", ")
        raise StepLimitError, "still running after #{steps} steps, with #{names} to run next"
      end

      def run_step(active, state)
        return [run_node(active.first, state)] if active.one?

        in_threads(active, state).map do |ok, result|
          raise result unless ok

          result
        end
      end

      def in_threads(active, state)
        threads = []
        # One by one into the array, so that ensure also has the ones that started before an interrupt.
        active.each { |name| threads << Thread.new { outcome(name, state) } } # rubocop:disable Style/MapIntoArray
        threads.map(&:value)
      ensure
        # Only still running when the calling thread was interrupted, as by Timeout.
        threads.each(&:kill)
      end

      # What a thread hands over: an error is raised in the calling thread, once every node is done.
      def outcome(name, state)
        [true, run_node(name, state)]
      rescue Exception => e # rubocop:disable Lint/RescueException
        [false, e]
      end

      def run_node(name, state)
        Tracer.span(:node, name, state) do
          update = guard(name) { invoke(@nodes[name], state) } || {}
          check_state(update, "the update of node #{name.inspect}")
          update
        end
      end

      def invoke(node, state)
        node.is_a?(Graph) ? node.__send__(:update_for, state, @merges.keys) : node.call(state)
      end

      def guard(name)
        yield
      rescue StandardError => e
        raise NodeError.new(name, e)
      end

      def check_state(hash, what)
        return if hash.is_a?(Hash) && hash.each_key.all?(Symbol)

        raise InvalidStateError, "#{what} has to be a Hash with symbol keys, not #{hash.inspect}"
      end

      # The updates are applied in the order of the nodes, not in the one they finished in.
      def apply(state, names, updates)
        check_conflicts(names, updates)
        updates.reduce(state) do |current, update|
          current.merge(update) { |key, old, new| @merges.key?(key) ? @merges[key].call(old, new) : new }
        end.freeze
      end

      def check_conflicts(names, updates)
        writers = {}
        names.zip(updates).each do |name, update|
          (update.keys - @merges.keys).each do |key|
            other = writers[key]
            raise ConflictError, "#{key.inspect} is written by #{other.inspect} and #{name.inspect}" if other

            writers[key] = name
          end
        end
      end

      def successors(active, state)
        targets = active.flat_map do |name|
          @edges.fetch(name, []).flat_map { |to| to.respond_to?(:call) ? route(name, to, state) : to }
        end
        targets.uniq - [FINISH]
      end

      def route(name, router, state)
        choice = guard(name) { router.call(state) }
        targets = choice.is_a?(Array) ? choice : [choice]
        return targets if targets.all? { |target| target == FINISH || @nodes.key?(target) }

        raise InvalidGraph, "the router of node #{name.inspect} returned #{choice.inspect}, which is not a node"
      end
    end
  end
end
