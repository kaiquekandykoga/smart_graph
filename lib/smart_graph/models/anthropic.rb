# frozen_string_literal: true

module SmartGraph
  module Models
    # A Claude model as the model of an agent, through the official anthropic gem.
    class Anthropic
      COMPLETE = %i[end_turn stop_sequence tool_use].freeze
      private_constant :COMPLETE

      # @param client [::Anthropic::Client, nil]
      def initialize(model: "claude-opus-5-6", max_tokens: 16_000, client: nil, **options)
        @model = model
        @max_tokens = max_tokens
        @client = client || default_client
        @options = options
      end

      # @param messages [Array<Hash>] the conversation
      # @param tools [Array<Tool>]
      # @param system [String, nil]
      # @return [Reply]
      def call(messages:, tools: [], system: nil)
        response = @client.messages.create(**request(messages, tools, system))
        raise IncompleteReplyError, response.stop_reason unless COMPLETE.include?(response.stop_reason)

        # "parsed" is added by the gem, and the API does not take it back.
        blocks = response.content.map { |block| block.deep_to_h.except(:parsed) }
        text = of_type(blocks, "text").map { |block| block[:text] }.join
        tool_calls = of_type(blocks, "tool_use").map { |block| ToolCall.new(**block.slice(:id, :name, :input)) }
        Reply.new(message: { role: "assistant", content: blocks }, text:, tool_calls:)
      end

      private

      def default_client
        require "anthropic"
        ::Anthropic::Client.new
      rescue LoadError => e
        raise unless e.path == "anthropic"

        raise LoadError, "SmartGraph::Models::Anthropic needs the anthropic gem: bundle add anthropic"
      end

      def request(messages, tools, system)
        request = { model: @model, max_tokens: @max_tokens, messages: messages.map { |message| encode(message) } }
        request[:tools] = tools.map { |tool| definition(tool) } unless tools.empty?
        # The gem calls it system_, as Kernel has a system method.
        request[:system_] = system unless system.nil?
        request.merge(@options)
      end

      # The results of the tools are the only messages that the API has another shape for.
      def encode(message)
        return message unless message[:role] == "tool"

        content = message[:results].map do |result|
          { type: "tool_result", tool_use_id: result[:id], content: result[:content], is_error: result[:error] }
        end
        { role: "user", content: }
      end

      def of_type(blocks, type)
        blocks.select { |block| block[:type].to_s == type }
      end

      def definition(tool)
        { name: tool.name, description: tool.description, input_schema: tool.input_schema }
      end
    end
  end
end
