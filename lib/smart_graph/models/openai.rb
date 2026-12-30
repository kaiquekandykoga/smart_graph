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
      # @param schema [Hash, nil] a JSON schema that the reply has to match
      # @return [Reply] with the parsed value as +data+, when there is a schema and the reply asks for no tool
      # @raise [ArgumentError] when the schema is not supported, before anything is sent
      # @raise [IncompleteReplyError]
      # @raise [InvalidReplyError] when the reply is not JSON, or does not match the schema
      def call(messages:, tools: [], system: nil, schema: nil)
        # Made first, so that a schema that is not supported sends nothing.
        wanted = Schema.new(schema) unless schema.nil?
        response = @client.chat.completions.create(**request(messages, tools, system, schema))
        reply = reply_of(response)
        wanted ? wanted.check(reply) : reply
      end

      # @return [Hash] the +model:+ and the +options:+, for the events of SmartGraph.trace
      def trace_details
        # request_options are settings of the HTTP request, such as extra headers, which can have a key.
        { model: @model, options: @options.except(:request_options) }
      end

      private

      def reply_of(response)
        choice = response.choices.first
        message = choice.message
        unless COMPLETE.include?(choice.finish_reason)
          raise IncompleteReplyError.new(choice.finish_reason, **told_by(response))
        end
        # A refusal comes with the finish reason "stop".
        raise IncompleteReplyError.new(:refusal, **told_by(response)) unless message.refusal.to_s.empty?

        tool_calls = message.tool_calls.to_a.map { |call| tool_call(call) }
        Reply.new(message: assistant(message), text: message.content.to_s, tool_calls:, **told_by(response))
      end

      # The accessors of the gem raise for a null in a required field, so usage and model are read raw.
      def told_by(response)
        raw = response.deep_to_h
        { usage: usage_of(raw[:usage]), model: raw[:model]&.to_s }
      end

      def usage_of(usage)
        input, output = usage&.values_at(:prompt_tokens, :completion_tokens)
        return unless input && output

        # prompt_tokens has the cached ones already.
        details = usage[:prompt_tokens_details]
        Usage.new(input_tokens: input, output_tokens: output, cache_read_tokens: details&.[](:cached_tokens),
                  cache_write_tokens: details&.[](:cache_write_tokens))
      end

      def default_client(base_url)
        require "openai"
        return ::OpenAI::Client.new unless base_url

        # The gem needs a key, and would send the key, organization and project of the environment to that server.
        ::OpenAI::Client.new(base_url:, api_key: "unused", organization: nil, project: nil)
      rescue LoadError => e
        raise unless e.path == "openai"

        raise LoadError, "SmartGraph::Models::OpenAI needs the openai gem: bundle add openai"
      end

      def request(messages, tools, system, schema)
        messages = messages.flat_map { |message| encode(message) }
        messages.unshift({ role: "system", content: system }) unless system.nil?
        request = { model: @model, messages: }
        request[:tools] = tools.map { |tool| definition(tool) } unless tools.empty?
        request.merge!(@options)
        request[:response_format] = response_format(schema) if schema
        request
      end

      def response_format(schema)
        { type: "json_schema", json_schema: { name: "reply", schema:, strict: true } }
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
