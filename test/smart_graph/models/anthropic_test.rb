# frozen_string_literal: true

require "test_helper"
require "anthropic"

class AnthropicTest < Test::Unit::TestCase
  include WithoutGems

  URL = "https://api.anthropic.com/v1/messages"

  def anthropic(**)
    SmartGraph::Models::Anthropic.new(client: Anthropic::Client.new(api_key: "test", max_retries: 0), **)
  end

  # Answers every request with the next of the replies, and keeps the bodies that were sent. A reply may end with
  # fields that change those of the response, or leave them out with :absent.
  def stub_anthropic(*replies)
    bodies = []
    stub_request(:post, URL).to_return do |request|
      bodies << JSON.parse(request.body)
      content, stop_reason, fields = replies.shift
      message = { id: "msg_1", type: "message", role: "assistant", model: "claude-opus-5-6", content:, stop_reason:,
                  stop_sequence: nil, usage: { input_tokens: 1, output_tokens: 1 }, **fields }
      body = JSON.generate(message.reject { |_, value| value == :absent })
      { status: 200, headers: { "content-type" => "application/json" }, body: }
    end
    bodies
  end

  def text(value) = { type: "text", text: value }

  def hello = [{ role: "user", content: "Hello" }]

  def test_sends_the_conversation_with_the_defaults_and_returns_a_reply
    bodies = stub_anthropic([[text("Hi "), text("there")], "end_turn"])

    reply = anthropic.call(messages: hello)

    assert_equal([{ "model" => "claude-opus-5-6", "max_tokens" => 16_000,
                    "messages" => [{ "role" => "user", "content" => "Hello" }] }], bodies)
    assert_equal("Hi there", reply.text)
    assert_equal([], reply.tool_calls)
    assert_equal("assistant", reply.message[:role])
    assert_equal(JSON.parse(JSON.generate([text("Hi "), text("there")])),
                 JSON.parse(JSON.generate(reply.message[:content])))
  end

  def test_sends_the_system_prompt_the_tools_and_other_options
    bodies = stub_anthropic([[text("Hi")], "end_turn"])
    tool = SmartGraph::Tool.new("w", description: "Weather", parameters: { city: { type: "string" } }) { nil }
    model = anthropic(model: "claude-test", max_tokens: 10, output_config: { effort: "high" })

    model.call(messages: hello, tools: [tool], system: "Be brief.")

    body = bodies.first
    assert_equal(["claude-test", 10, "Be brief.", { "effort" => "high" }],
                 body.values_at("model", "max_tokens", "system", "output_config"))
    schema = { "type" => "object", "properties" => { "city" => { "type" => "string" } }, "required" => ["city"],
               "additionalProperties" => false }
    assert_equal([{ "name" => "w", "description" => "Weather", "input_schema" => schema }], body["tools"])
  end

  def test_tells_the_model_and_the_options_without_the_client_and_the_request_options
    model = anthropic(model: "claude-test", max_tokens: 10, output_config: { effort: "high" },
                      request_options: { extra_headers: { "x-key" => "secret" } })

    assert_equal({ model: "claude-test", options: { max_tokens: 10, output_config: { effort: "high" } } },
                 model.trace_details)
  end

  def test_tells_only_the_max_tokens_when_there_are_no_options
    assert_equal({ model: "claude-opus-5-6", options: { max_tokens: 16_000 } }, anthropic.trace_details)
  end

  def test_sends_no_tools_when_there_are_none
    bodies = stub_anthropic([[text("Hi")], "end_turn"])

    anthropic.call(messages: hello, tools: [], system: nil)

    assert_equal(%w[max_tokens messages model], bodies.first.keys.sort)
  end

  def test_returns_the_tool_calls_of_the_reply
    stub_anthropic([[{ type: "tool_use", id: "toolu_1", name: "w", input: { city: "Tokyo" } }], "tool_use"])

    reply = anthropic.call(messages: hello)

    assert_equal([SmartGraph::ToolCall.new(id: "toolu_1", name: "w", input: { city: "Tokyo" })], reply.tool_calls)
    assert_equal("", reply.text)
  end

  def test_an_agent_sends_back_what_it_received_and_the_results_of_the_tools
    first = [{ type: "thinking", thinking: "Look it up.", signature: "sig==" }, text("Let me see."),
             { type: "tool_use", id: "toolu_1", name: "w", input: { city: "Tokyo" }, caller: { type: "direct" } },
             { type: "tool_use", id: "toolu_2", name: "nope", input: {} }]
    bodies = stub_anthropic([first, "tool_use"], [[text("Sunny.")], "end_turn"])
    tool = SmartGraph::Tool.new("w", description: "Weather", parameters: { city: {} }) { |city:| "Sunny in #{city}" }
    agent = SmartGraph.agent(model: anthropic, tools: [tool])

    result = agent.call(messages: hello)

    results = [{ "type" => "tool_result", "tool_use_id" => "toolu_1", "content" => "Sunny in Tokyo",
                 "is_error" => false },
               { "type" => "tool_result", "tool_use_id" => "toolu_2", "content" => "Unknown tool: nope",
                 "is_error" => true }]
    assert_equal([{ "role" => "user", "content" => "Hello" },
                  { "role" => "assistant", "content" => JSON.parse(JSON.generate(first)) },
                  { "role" => "user", "content" => results }], bodies.last["messages"])
    assert_equal("Sunny.", result[:answer])
  end

  def test_a_reply_that_is_not_complete_raises
    stub_anthropic([[text("I ca")], "max_tokens"], [[], "refusal"])

    assert_equal(:max_tokens, assert_raise(SmartGraph::IncompleteReplyError) { anthropic.call(messages: hello) }.reason)
    assert_equal(:refusal, assert_raise(SmartGraph::IncompleteReplyError) { anthropic.call(messages: hello) }.reason)
  end

  def test_a_reply_that_ends_at_a_stop_sequence_is_complete
    stub_anthropic([[text("Hi")], "stop_sequence"])

    assert_equal("Hi", anthropic(stop_sequences: ["."]).call(messages: hello).text)
  end

  def test_counts_the_cached_tokens_as_input
    cached = { input_tokens: 5, cache_creation_input_tokens: 20, cache_read_input_tokens: 100, output_tokens: 7 }
    none = { input_tokens: 5, cache_creation_input_tokens: nil, output_tokens: 7 }
    zero = { input_tokens: 5, cache_creation_input_tokens: 0, cache_read_input_tokens: 0, output_tokens: 7 }
    stub_anthropic(*[cached, none, zero].map { |usage| [[text("Hi")], "end_turn", { usage: }] })

    assert_equal(SmartGraph::Usage.new(input_tokens: 125, output_tokens: 7, cache_read_tokens: 100,
                                       cache_write_tokens: 20), anthropic.call(messages: hello).usage)
    assert_equal(SmartGraph::Usage.new(input_tokens: 5, output_tokens: 7), anthropic.call(messages: hello).usage)
    assert_equal(SmartGraph::Usage.new(input_tokens: 5, output_tokens: 7, cache_read_tokens: 0,
                                       cache_write_tokens: 0), anthropic.call(messages: hello).usage)
  end

  def test_returns_the_model_that_the_response_names
    stub_anthropic([[text("Hi")], "end_turn", { model: "claude-other-1" }], [[text("Hi")], "end_turn"])

    assert_equal("claude-other-1", anthropic.call(messages: hello).model)
    # An id that the gem knows, which it gives as a Symbol.
    assert_equal("claude-opus-5-6", anthropic(model: "claude-test").call(messages: hello).model)
  end

  def test_a_reply_has_no_usage_when_the_response_does_not_tell_both_counts
    usages = [:absent, nil, {}, { input_tokens: 1 }, { output_tokens: 1 },
              { input_tokens: nil, output_tokens: 1 }, { input_tokens: 1, output_tokens: nil }]
    stub_anthropic(*usages.map { |usage| [[text("Hi")], "end_turn", { usage: }] })

    usages.size.times { assert_nil(anthropic.call(messages: hello).usage) }
  end

  def test_a_reply_has_no_model_when_the_response_does_not_name_one
    stub_anthropic([[text("Hi")], "end_turn", { model: nil }], [[text("Hi")], "end_turn", { model: :absent }])

    2.times { assert_nil(anthropic.call(messages: hello).model) }
  end

  class City < Anthropic::BaseModel
    required :name, String
  end

  def test_leaves_out_what_the_gem_adds_to_a_reply
    stub_anthropic([[text('{"name":"Tokyo"}')], "end_turn"])

    reply = anthropic(output_config: { format: City }).call(messages: hello)

    assert_equal([%i[text type]], reply.message[:content].map { |block| block.keys.sort })
  end

  def test_makes_a_client_from_the_environment
    key = ENV.fetch("ANTHROPIC_API_KEY", nil)
    ENV["ANTHROPIC_API_KEY"] = "from-env"
    stub_anthropic([[text("Hi")], "end_turn"])

    SmartGraph::Models::Anthropic.new.call(messages: hello)

    # The gem picks the header for the key.
    assert_requested(:post, URL) { |request| request.headers.values.any? { |value| value.include?("from-env") } }
  ensure
    ENV["ANTHROPIC_API_KEY"] = key
  end

  def test_tells_how_to_add_the_anthropic_gem_when_it_is_missing
    output = without_gems(<<~RUBY)
      require "smart_graph"
      begin
        SmartGraph::Models::Anthropic.new
      rescue LoadError => error
        print error.message
      end
    RUBY

    assert_match("SmartGraph::Models::Anthropic needs the anthropic gem: bundle add anthropic", output)
  end

  def test_requiring_the_library_does_not_load_the_anthropic_gem
    assert_equal("nil", without_gems('require "smart_graph"; print defined?(::Anthropic).inspect'))
  end

  PERSON = { type: "object", properties: { name: { type: "string" } }, required: ["name"],
             additionalProperties: false, description: "Who" }.freeze

  def test_sends_the_schema_as_the_output_format
    bodies = stub_anthropic([[text('{"name":"Ana"}')], "end_turn"])

    anthropic.call(messages: hello, schema: PERSON)

    format = { "type" => "json_schema", "schema" => JSON.parse(JSON.generate(PERSON)) }
    assert_equal({ "format" => format }, bodies.first["output_config"])
  end

  def test_the_schema_keeps_the_effort_and_wins_over_a_format_of_the_options
    bodies = stub_anthropic([[text('{"name":"Ana"}')], "end_turn"], [[text('{"name":"Ana"}')], "end_turn"],
                            [[text('{"name":"Ana"}')], "end_turn"])
    other = { type: "json_schema", schema: { type: "object" } }
    configs = [{ effort: "high", format_: other }, { "effort" => "high", "format" => other },
               Anthropic::OutputConfig.new(effort: :high, format_: other)]

    configs.each { |output_config| anthropic(output_config:).call(messages: hello, schema: PERSON) }

    format = { "type" => "json_schema", "schema" => JSON.parse(JSON.generate(PERSON)) }
    assert_equal([{ "effort" => "high", "format" => format }] * 3, bodies.map { |body| body["output_config"] })
  end

  def test_returns_the_parsed_value_of_the_reply_as_its_data
    stub_anthropic([[text('{"name":'), text('"Ana"}')], "end_turn"], [[text("Hi")], "end_turn"])

    assert_equal({ name: "Ana" }, anthropic.call(messages: hello, schema: PERSON).data)
    assert_nil(anthropic.call(messages: hello).data)
  end

  def test_checks_the_final_reply_only
    asking = [text("Let me see."), { type: "tool_use", id: "toolu_1", name: "w", input: {} }]
    stub_anthropic([asking, "tool_use"], [[text("I ca")], "max_tokens"], [[text("Sure!")], "end_turn"])
    call = -> { anthropic.call(messages: hello, schema: PERSON) }

    assert_nil(call.call.data)
    assert_raise(SmartGraph::IncompleteReplyError) { call.call }
    assert_equal("Sure!", assert_raise(SmartGraph::InvalidReplyError) { call.call }.text)
  end

  def test_a_schema_that_is_not_supported_sends_nothing
    assert_raise(ArgumentError) { anthropic.call(messages: hello, schema: { minimum: 1 }) }

    assert_not_requested(:post, URL)
  end

  def test_the_error_of_a_reply_that_is_not_complete_tells_its_usage_and_model
    stub_anthropic([[text("I ca")], "max_tokens"], [[], "refusal", { usage: :absent, model: :absent }])

    errors = Array.new(2) { assert_raise(SmartGraph::IncompleteReplyError) { anthropic.call(messages: hello) } }

    assert_equal([[SmartGraph::Usage.new(input_tokens: 1, output_tokens: 1), "claude-opus-5-6"], [nil, nil]],
                 errors.map { |error| [error.usage, error.model] })
  end

  def test_the_error_of_a_reply_that_does_not_match_tells_its_usage_and_model
    stub_anthropic([[text("Sure!")], "end_turn"])

    error = assert_raise(SmartGraph::InvalidReplyError) { anthropic.call(messages: hello, schema: PERSON) }

    assert_equal([SmartGraph::Usage.new(input_tokens: 1, output_tokens: 1), "claude-opus-5-6"],
                 [error.usage, error.model])
  end
end
