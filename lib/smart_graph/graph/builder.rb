# frozen_string_literal: true

module SmartGraph
  class Graph
    # What the block of Graph.new gets.
    class Builder
      # @api private
      attr_reader :nodes, :edges, :first, :merges

      def initialize
        @nodes = {}
        @edges = {}
        @merges = {}
        @first = nil
      end

      # Adds a node, which is a callable or a block that gets the state and returns what changes, or nil.
      #
      # @param name [Symbol]
      # @param callable [#call, nil]
      def node(name, callable = nil, &block)
        invalid("node name #{name.inspect} has to be a Symbol") unless name.is_a?(Symbol)
        invalid("#{name.inspect} is FINISH, and cannot be a node") if name == FINISH
        invalid("node #{name.inspect} is added twice") if @nodes.key?(name)
        invalid("node #{name.inspect} needs a callable or a block, and not both") unless callable.nil? ^ block.nil?

        callable ||= block
        invalid("node #{name.inspect} has to respond to call") unless callable.respond_to?(:call)

        @nodes[name] = callable
      end

      # Goes from a node to the given nodes, or to those that the block picks from the state.
      #
      # @param from [Symbol]
      # @param to [Array<Symbol>]
      def edge(from, *to, &router)
        invalid("an edge from #{from.inspect} needs nodes or a block, and not both") unless to.empty? ^ router.nil?

        (@edges[from] ||= []).concat(router ? [router] : to)
      end

      # Starts at this node, in place of the first one.
      #
      # @param name [Symbol]
      def start(name)
        invalid("start is given twice") if @first

        @first = name
      end

      # Combines a new value of the key with the one in the state, as the block tells.
      #
      # @param key [Symbol]
      def merge(key, &block)
        invalid("the merge of #{key.inspect} needs a block") unless block
        invalid("the merge of #{key.inspect} is given twice") if @merges.key?(key)

        @merges[key] = block
      end

      # @api private
      # Checks the graph, once all of it is there, and closes it.
      def finish
        invalid("a graph needs a block that adds at least one node") if @nodes.empty?
        check_names("start is", [@first].compact)
        check_edges
        [@nodes, @edges, @merges, *@edges.values, self].each(&:freeze)
      end

      private

      def check_edges
        @edges.each do |from, to|
          check_names("an edge starts", [from])
          check_names("an edge from #{from.inspect} goes", to.grep_v(Proc) - [FINISH])
        end
      end

      def check_names(what, names)
        unknown = names.reject { |name| @nodes.key?(name) }
        invalid("#{what} at #{unknown.first.inspect}, which is not a node") unless unknown.empty?
      end

      def invalid(reason)
        raise InvalidGraph, reason
      end
    end
  end
end
