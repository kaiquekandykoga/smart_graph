# frozen_string_literal: true

require "test_helper"

class ToolTest < Test::Unit::TestCase
  def test_describes_its_input_as_a_json_schema
    properties = { city: { type: "string" }, unit: { type: "string" } }
    tool = SmartGraph::Tool.new(:get_weather, description: "Get the weather", parameters: properties) { nil }

    assert_equal("get_weather", tool.name)
    assert_equal("Get the weather", tool.description)
    assert_equal({ type: "object", properties:, required: %w[city unit], additionalProperties: false },
                 tool.input_schema)
  end

  def test_only_the_named_parameters_are_required
    tool = SmartGraph::Tool.new("w", description: "d", parameters: { city: {}, unit: {} }, required: [:city]) { nil }

    assert_equal(["city"], tool.input_schema[:required])
  end

  def test_needs_a_block
    assert_raise(ArgumentError) { SmartGraph::Tool.new("w", description: "d") }
  end

  def test_calls_the_block_with_the_input_as_keywords
    tool = SmartGraph::Tool.new("w", description: "d", parameters: { city: {} }) { |city:| "Sunny in #{city}" }

    assert_equal("Sunny in Tokyo", tool.call("city" => "Tokyo"))
    assert_equal("Sunny in Lima", tool.call(city: "Lima"))
    assert_raise(ArgumentError) { tool.call }
    assert_raise(ArgumentError) { tool.call(city: "Lima", country: "Peru") }
  end

  def test_a_tool_without_parameters_is_called_without_input
    tool = SmartGraph::Tool.new("now", description: "d") { "noon" }

    assert_equal("noon", tool.call)
  end

  def test_tells_when_the_input_is_not_an_object
    tool = SmartGraph::Tool.new("w", description: "d", parameters: { city: {} }) { |city:| city }

    error = assert_raise(ArgumentError) { tool.call('{"city":') }

    assert_equal('the arguments are not a JSON object: "{\"city\":"', error.message)
  end
end
