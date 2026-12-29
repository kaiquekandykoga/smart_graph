# frozen_string_literal: true

require_relative "graph/builder"
require_relative "graph/run"

module SmartGraph
  # Nodes and the edges between them, over a shared state. A graph does not change after it is built, and it responds
  # to +call+ as a node does, so it can be a node of another graph.
  class Graph
    # @param name [String, Symbol, nil] what the events of SmartGraph.trace call this graph, as a String. Without one
    #   they call it by its class
    # @param max_steps [Integer] how many steps a run may take
    # @yieldparam builder [Builder] takes the nodes, the edges, the start and the merges
    # @raise [ArgumentError] when the name is no String, Symbol or nil, or max_steps is not a positive Integer
    # @raise [InvalidGraph] when the graph is not well made
    def initialize(name: nil, max_steps: 100, &)
      unless max_steps.is_a?(Integer) && max_steps.positive?
        raise ArgumentError, "max_steps has to be a positive Integer, not #{max_steps.inspect}"
      end

      unless name.nil? || name.is_a?(String) || name.is_a?(Symbol)
        raise ArgumentError, "name has to be a String or a Symbol, not #{name.inspect}"
      end

      @name = name && -name.to_s
      @max_steps = max_steps
      build(&)
      freeze
    end

    # Runs the graph until no node is left to run.
    #
    # @param state [Hash{Symbol => Object}] the input, which is not changed
    # @yieldparam step [Step] what every step did
    # @return [Hash{Symbol => Object}] the final state, frozen. It has the keys of the initial values of the merges
    # @raise [Error]
    def call(state = {}, &)
      run_graph(state, &)
    end

    private

    def build
      builder = Builder.new
      yield builder if block_given?
      builder.finish
      @nodes = builder.nodes
      @edges = builder.edges
      @merges = builder.merges
      @initials = builder.initials
      @start = builder.first || @nodes.keys.first
    end

    # What this graph wrote, which is what goes back when it is a node of another graph. A key that both graphs merge
    # goes back as what was added, so that the other graph does not add the input a second time.
    #
    # @api private
    def update_for(state, merged_outside)
      written = {}
      added = {}
      result = run_graph(state) do |step|
        step.updates.each_value do |update|
          written.merge!(update)
          added.merge!(update.slice(*@merges.keys)) { |key, old, new| @merges[key].call(old, new) }
        end
      end
      result.slice(*written.keys).merge(added.slice(*merged_outside))
    end

    def run_graph(state, &)
      Tracer.span(:graph, @name || self.class.to_s, state) { run.call(state, @initials, &) }
    end

    def run
      Run.new(nodes: @nodes, edges: @edges, merges: @merges, start: @start, max_steps: @max_steps)
    end
  end
end
