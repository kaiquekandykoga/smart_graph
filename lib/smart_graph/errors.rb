# frozen_string_literal: true

module SmartGraph
  # Every error of the gem.
  class Error < StandardError; end

  # The graph is not well made, or a router chose no node of it.
  class InvalidGraph < Error; end

  # Two nodes of one step wrote a key that has no merge.
  class ConflictError < Error; end

  # A node, or its router, raised an error, which is the cause. When graphs are nested, the cause can be the NodeError
  # of the inner graph, and the message names the whole path and the root cause.
  class NodeError < Error
    # @return [Symbol] the name of the node
    attr_reader :node

    # @return [Array<Symbol>] the names of the nodes from the outer graph to the one that failed, frozen
    attr_reader :path

    # @return [Exception] the first error down the chain of causes that is not a NodeError
    attr_reader :root_cause

    def initialize(node, error)
      @node = node
      @path = (error.is_a?(NodeError) ? [node, *error.path] : [node]).freeze
      @root_cause = error.is_a?(NodeError) ? error.root_cause : error
      super("node #{@path.map(&:inspect).join(" > ")} failed: #{@root_cause.class}: #{@root_cause.message}")
    end
  end

  # The graph is still running after max_steps steps.
  class StepLimitError < Error; end

  # The reply of a model is not complete, as when it refused or reached max_tokens.
  class IncompleteReplyError < Error
    # @return [Symbol] why the model stopped
    attr_reader :reason

    # @return [Usage, nil] the tokens of the call, which the provider may charge for, nil when not told
    attr_reader :usage

    # @return [String, nil] the model that answered, nil when not told
    attr_reader :model

    def initialize(reason, usage: nil, model: nil)
      @reason = reason
      @usage = usage
      @model = model
      super("the reply is not complete, the model stopped because of #{reason.inspect}")
    end
  end

  # The text of a reply is not JSON, or does not match the schema. The cause of the first is the JSON::ParserError.
  class InvalidReplyError < Error
    # @return [String] the text of the reply
    attr_reader :text

    # @return [Usage, nil] the tokens of the call, which the provider may charge for, nil when not told
    attr_reader :usage

    # @return [String, nil] the model that answered, nil when not told
    attr_reader :model

    def initialize(text, problem, usage: nil, model: nil)
      @text = text
      @usage = usage
      @model = model
      super("the reply #{problem}")
    end
  end

  # An input or an update is not a Hash with symbol keys.
  class InvalidStateError < Error; end
end
