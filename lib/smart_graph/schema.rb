# frozen_string_literal: true

require "json"

module SmartGraph
  # A JSON schema that the text of a reply has to match.
  #
  # @api private
  class Schema
    # What a value of each type is called, and what matches it.
    TYPES = {
      "object" => ["an object", ->(value) { value.is_a?(Hash) }],
      "array" => ["an array", ->(value) { value.is_a?(Array) }],
      "string" => ["a string", ->(value) { value.is_a?(String) }],
      "number" => ["a number", ->(value) { value.is_a?(Numeric) }],
      # 1.0 is an integer. The remainder of Infinity is NaN, which is not zero.
      "integer" => ["an integer", ->(value) { value.is_a?(Numeric) && (value % 1).zero? }],
      "boolean" => ["a boolean", ->(value) { [true, false].include?(value) }],
      "null" => ["null", lambda(&:nil?)]
    }.freeze
    # What means something else in Ruby than in the patterns of a JSON schema, which are ECMA: the anchors are the ends
    # of the text and not of its lines, and a dot matches no line separator.
    ECMA = { "^" => "\\A", "$" => "\\z", "." => "[^\\n\\r\\u2028\\u2029]" }.freeze
    # An escape, a character class, or one of the characters of ECMA.
    TOKEN = /\\.|\[(?:\\.|[^\]\\])*\]|[\^$.]/m
    # Keywords that only describe, so there is nothing to check.
    NOTES = %i[title description default examples format $schema $comment].freeze
    private_constant :TYPES, :ECMA, :TOKEN, :NOTES

    # @param hash [Hash] with String or Symbol keys
    # @raise [ArgumentError] when the schema is not well made, or has a keyword that is not checked
    def initialize(hash)
      @schema = compile(JSON.parse(JSON.generate(hash), symbolize_names: true))
    end

    # @param usage [Usage, nil] of the reply that had the text, for the error
    # @param model [String, nil] of the reply, for the error
    # @return [Object] the parsed value of the text, with Symbol keys
    # @raise [InvalidReplyError]
    def parse(text, usage: nil, model: nil)
      value = JSON.parse(text, symbolize_names: true)
      problem = problem(@schema, value, "$")
      raise InvalidReplyError.new(text, "does not match the schema: #{problem}", usage:, model:) if problem

      value
    rescue JSON::ParserError => e
      raise InvalidReplyError.new(text, "is not JSON: #{e.message}", usage:, model:)
    end

    # The reply with the parsed value of its text as data. A reply that asks for tools is not the final one, so it
    # is not checked, and has no data.
    #
    # @return [Reply]
    # @raise [InvalidReplyError]
    def check(reply)
      data = parse(reply.text, usage: reply.usage, model: reply.model) if reply.tool_calls.empty?
      reply.with(data:)
    end

    private

    def compile(schema)
      raise ArgumentError, "the schema has a subschema that is not a Hash: #{schema.inspect}" unless schema.is_a?(Hash)

      schema.except(*NOTES).to_h { |keyword, value| [keyword, compile_value(keyword, value)] }
    end

    # A keyword that is not checked would make the check a lie, so it is refused.
    def compile_value(keyword, value)
      case keyword
      when :type then valid(keyword, value, types?(value))
      when :enum then valid(keyword, value, list?(value))
      when :const then value
      when :required then valid(keyword, value, value.is_a?(Array) && value.all?(String))
      when :pattern then [value, regexp(valid(keyword, value, value.is_a?(String)))]
      when :properties, :additionalProperties, :items, :anyOf then compile_inside(keyword, value)
      else raise ArgumentError, "the schema has a keyword that is not supported: #{keyword}"
      end
    end

    def compile_inside(keyword, value)
      case keyword
      when :properties then valid(keyword, value, value.is_a?(Hash)).transform_values { |property| compile(property) }
      when :anyOf then valid(keyword, value, list?(value)).map { |choice| compile(choice) }
      when :additionalProperties then [true, false].include?(value) ? value : compile(value)
      else compile(value)
      end
    end

    def valid(keyword, value, is_valid)
      return value if is_valid

      raise ArgumentError, "the schema has a value for #{keyword} that is not valid: #{value.inspect}"
    end

    def list?(value)
      value.is_a?(Array) && !value.empty?
    end

    def types?(value)
      types = Array(value)
      !types.empty? && types.all? { |type| TYPES.key?(type) }
    end

    def regexp(pattern)
      source = pattern.gsub(TOKEN) do |token|
        token.length > 1 && token.start_with?("[") ? character_class(token) : ECMA.fetch(token, token)
      end
      Regexp.new(source)
    rescue RegexpError
      valid(:pattern, pattern, false)
    end

    # In a class, "[" and "&" are only characters in ECMA, and Ruby reads a nested class and an intersection.
    def character_class(token)
      inside = token[1...-1].gsub(/\\.|\[|&+/m) do |part|
        # A class takes each character once, and Ruby warns of a second "&".
        part.start_with?("\\") ? part : "\\#{part[0]}"
      end
      "[#{inside}]"
    end

    # The first thing that is wrong with the value, or nil.
    def problem(schema, value, path)
      expected = expectation(schema, value)
      return "#{path} #{expected}" if expected

      case value
      when Hash then object_problem(schema, value, path)
      when Array then array_problem(schema, value, path)
      end
    end

    def array_problem(schema, value, path)
      return unless schema.key?(:items)

      value.each_with_index.lazy.filter_map { |item, index| problem(schema[:items], item, "#{path}[#{index}]") }.first
    end

    def object_problem(schema, value, path)
      missing = schema[:required]&.find { |name| !value.key?(name.to_sym) }
      return "#{path}.#{missing} is required" if missing

      value.each do |name, item|
        rule = schema[:properties]&.[](name) || schema.fetch(:additionalProperties, true)
        next if rule == true

        found = rule ? problem(rule, item, "#{path}.#{name}") : "#{path}.#{name} is not allowed"
        return found if found
      end
      nil
    end

    # What the value itself has to be, apart from what is inside it, or nil.
    def expectation(schema, value)
      type_expectation(schema, value) || value_expectation(schema, value) || match_expectation(schema, value)
    end

    def type_expectation(schema, value)
      types = Array(schema[:type]).map { |type| TYPES.fetch(type) }
      return if types.empty? || types.any? { |_, matches| matches.call(value) }

      "has to be #{types.map(&:first).join(" or ")}"
    end

    def value_expectation(schema, value)
      if schema.key?(:enum) && !schema[:enum].include?(value)
        "has to be one of #{JSON.generate(schema[:enum])}"
      elsif schema.key?(:const) && schema[:const] != value
        "has to be #{JSON.generate(schema[:const])}"
      end
    end

    def match_expectation(schema, value)
      pattern, regexp = schema[:pattern]
      if regexp && value.is_a?(String) && !regexp.match?(value)
        "has to match the pattern #{pattern}"
      elsif schema[:anyOf]&.all? { |choice| problem(choice, value, "$") }
        "has to match one of anyOf"
      end
    end
  end
end
