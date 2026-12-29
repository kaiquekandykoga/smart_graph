# frozen_string_literal: true

module SmartGraph
  # Every error of the gem.
  class Error < StandardError; end

  # The graph is not well made, or a router chose no node of it.
  class InvalidGraph < Error; end

  # Two nodes of one step wrote a key that has no merge.
  class ConflictError < Error; end

  # A node, or its router, raised an error, which is the cause.
  class NodeError < Error
    # @return [Symbol] the name of the node
    attr_reader :node

    def initialize(node, error)
      @node = node
      super("node #{node.inspect} failed: #{error.class}: #{error.message}")
    end
  end

  # The graph is still running after max_steps steps.
  class StepLimitError < Error; end

  # The reply of a model is not complete, as when it refused or reached max_tokens.
  class IncompleteReplyError < Error
    # @return [Symbol] why the model stopped
    attr_reader :reason

    def initialize(reason)
      @reason = reason
      super("the reply is not complete, the model stopped because of #{reason.inspect}")
    end
  end

  # An input or an update is not a Hash with symbol keys.
  class InvalidStateError < Error; end
end
