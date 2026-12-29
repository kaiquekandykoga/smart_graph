# frozen_string_literal: true

module SmartGraph
  # A function that a model may ask to run.
  class Tool
    attr_reader :name, :description, :input_schema

    # @param name [String, Symbol]
    # @param description [String] tells the model what the tool does
    # @param parameters [Hash] the properties of a JSON schema
    # @param required [Array<Symbol, String>] the parameters that have to be given, by default all
    # @yield gets the parameters as keyword arguments, and returns the result
    def initialize(name, description:, parameters: {}, required: parameters.keys, &block)
      raise ArgumentError, "Tool.new needs a block" unless block

      @name = name.to_s
      @description = description
      @input_schema = { type: "object", properties: parameters, required: required.map(&:to_s),
                        additionalProperties: false }
      @block = block
    end

    # @param input [Hash] the arguments, with String or Symbol keys
    # @raise [ArgumentError] if the input is not a Hash, as when a model writes arguments that are not a JSON object
    def call(input = {})
      raise ArgumentError, "the arguments are not a JSON object: #{input.inspect}" unless input.is_a?(Hash)

      @block.call(**input.transform_keys(&:to_sym))
    end
  end
end
