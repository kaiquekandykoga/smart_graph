# frozen_string_literal: true

require "json"

module SmartGraph
  module Models
    # An OpenAI model, or one of a compatible server, through the official openai gem.
    class OpenAI
      COMPLETE = %i[stop tool_calls].freeze
      private_constant :COMPLETE

      # @param base_url [String, nil] of a compatible server, as "http://localhost:11434/v1" for Ollama
      # @param client [::OpenAI::Client, nil]
      def initialize(model:, base_url: nil, client: nil, **options)
        raise ArgumentError, "give either client or base_url, not both" if client && base_url

        @model = model
        @client = client || default_client(base_url)
        @options = options
      end

      # @param messages [Array<Hash>] the conversation
      # @param tools [Array<Tool>]
      # @param system [String, nil]
      # @return [Reply]
      def call(messages:, tools: [], system: nil)
        response = @client.chat.completions.create(**request(messages, tools, system))
        choice = response.choices.first
        message = choice.message
        raise IncompleteReplyError, choice.finish_reason unless COMPLETE.include?(choice.finish_reason)
        # A refusal comes with the finish reason "stop".
        raise IncompleteReplyError, :refusal unless message.refusal.to_s.empty?

        tool_calls = message.tool_calls.to_a.map { |call| tool_call(call) }
        Reply.new(message: assistant(message), text: message.content.to_s, tool_calls:)
      end

      private

      def default_client(base_url)
        require "openai"
        return ::OpenAI::Client.new unless base_url

        # The gem needs a key, and would send the key, organization and project of the environment to that server.
        ::OpenAI::Client.new(base_url:, api_key: "unused", organization: nil, project: nil)
      rescue LoadError => e
        raise unless e.path == "openai"

        raise LoadError, "SmartGraph::Models::OpenAI needs the openai gem: bundle add openai"
      end

      def request(messages, tools, system)
        messages = messages.flat_map { |message| encode(message) }
        messages.unshift({ role: "system", content: system }) unless system.nil?
        request = { model: @model, messages: }
        request[:tools] = tools.map { |tool| definition(tool) } unless tools.empty?
        request.merge(@options)
      end

      # The results of the tools are the only messages that the API has another shape for, one for each call.
      def encode(message)
        return message unless message[:role] == "tool"

        # The API has no error flag, the content tells it.
        message[:results].map { |result| { role: "tool", tool_call_id: result[:id], content: result[:content] } }
      end

      def assistant(message)
        # "parsed" is added by the gem, and the API does not take it back.
        message.deep_to_h.except(:parsed).merge(role: "assistant")
      end

      def tool_call(call)
        ToolCall.new(id: call.id, name: call.function.name, input: input(call.function.arguments))
      end

      # Arguments that are not a JSON object stay a String, which Tool#call refuses, so the model is told.
      def input(arguments)
        # Some servers send an empty String for a tool without parameters.
        return {} if arguments.empty?

        input = JSON.parse(arguments)
        input.is_a?(Hash) ? input : arguments
      rescue JSON::ParserError
        arguments
      end

      def definition(tool)
        function = { name: tool.name, description: tool.description, parameters: tool.input_schema }
        { type: "function", function: }
      end
    end
  end
end
