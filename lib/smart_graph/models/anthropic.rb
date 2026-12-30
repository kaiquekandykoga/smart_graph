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
      # @param schema [Hash, nil] a JSON schema that the reply has to match
      # @return [Reply] with the parsed value as +data+, when there is a schema and the reply asks for no tool
      # @raise [ArgumentError] when the schema is not supported, before anything is sent
      # @raise [IncompleteReplyError]
      # @raise [InvalidReplyError] when the reply is not JSON, or does not match the schema
      def call(messages:, tools: [], system: nil, schema: nil)
        # Made first, so that a schema that is not supported sends nothing.
        wanted = Schema.new(schema) unless schema.nil?
        response = @client.messages.create(**request(messages, tools, system, schema))
        reply = reply_of(response)
        wanted ? wanted.check(reply) : reply
      end

      # @return [Hash] the +model:+ and the +options:+, with max_tokens, for the events of SmartGraph.trace
      def trace_details
        # request_options are settings of the HTTP request, such as extra headers, which can have a key.
        { model: @model, options: { max_tokens: @max_tokens, **@options.except(:request_options) } }
      end

      private

      def reply_of(response)
        unless COMPLETE.include?(response.stop_reason)
          raise IncompleteReplyError.new(response.stop_reason, **told_by(response))
        end

        # "parsed" is added by the gem, and the API does not take it back.
        blocks = response.content.map { |block| block.deep_to_h.except(:parsed) }
        text = of_type(blocks, "text").map { |block| block[:text] }.join
        tool_calls = of_type(blocks, "tool_use").map { |block| ToolCall.new(**block.slice(:id, :name, :input)) }
        Reply.new(message: { role: "assistant", content: blocks }, text:, tool_calls:, **told_by(response))
      end

      # The accessors of the gem raise for a null in a required field, so usage and model are read raw.
      def told_by(response)
        raw = response.deep_to_h
        { usage: usage_of(raw[:usage]), model: raw[:model]&.to_s }
      end

      # The API leaves the cached tokens out of input_tokens.
      def usage_of(usage)
        input, output = usage&.values_at(:input_tokens, :output_tokens)
        return unless input && output

        read, write = usage.values_at(:cache_read_input_tokens, :cache_creation_input_tokens)
        Usage.new(input_tokens: input + read.to_i + write.to_i, output_tokens: output,
                  cache_read_tokens: read, cache_write_tokens: write)
      end

      def default_client
        require "anthropic"
        ::Anthropic::Client.new
      rescue LoadError => e
        raise unless e.path == "anthropic"

        raise LoadError, "SmartGraph::Models::Anthropic needs the anthropic gem: bundle add anthropic"
      end

      def request(messages, tools, system, schema)
        request = { model: @model, max_tokens: @max_tokens, messages: messages.map { |message| encode(message) } }
        request[:tools] = tools.map { |tool| definition(tool) } unless tools.empty?
        # The gem calls it system_, as Kernel has a system method.
        request[:system_] = system unless system.nil?
        request.merge!(@options)
        request[:output_config] = output_config(schema) if schema
        request
      end

      # Keeps the other settings of the options, as the effort. The gem calls the format format_, as Kernel has a
      # format method, and takes a Hash or an OutputConfig.
      def output_config(schema)
        given = @options[:output_config].to_h.transform_keys(&:to_sym).except(:format_)
        given.merge(format: { type: "json_schema", schema: })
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
