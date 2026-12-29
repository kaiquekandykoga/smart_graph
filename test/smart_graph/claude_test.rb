# frozen_string_literal: true

require "test_helper"
require "anthropic"

class ClaudeTest < Test::Unit::TestCase
  URL = "https://api.anthropic.com/v1/messages"

  def claude(**)
    SmartGraph::Claude.new(client: Anthropic::Client.new(api_key: "test", max_retries: 0), **)
  end

  # Answers every request with the next of the replies, and keeps the bodies that were sent.
  def stub_claude(*replies)
    bodies = []
    stub_request(:post, URL).to_return do |request|
      bodies << JSON.parse(request.body)
      content, stop_reason = replies.shift
      message = { id: "msg_1", type: "message", role: "assistant", model: "claude-opus-5-6", content:, stop_reason:,
                  stop_sequence: nil, usage: { input_tokens: 1, output_tokens: 1 } }
      { status: 200, headers: { "content-type" => "application/json" }, body: JSON.generate(message) }
    end
    bodies
  end

  def text(value) = { type: "text", text: value }

  def hello = [{ role: "user", content: "Hello" }]

  def test_sends_the_conversation_with_the_defaults_and_returns_a_reply
    bodies = stub_claude([[text("Hi "), text("there")], "end_turn"])

    reply = claude.call(messages: hello)

    assert_equal([{ "model" => "claude-opus-5-6", "max_tokens" => 16_000,
                    "messages" => [{ "role" => "user", "content" => "Hello" }] }], bodies)
    assert_equal("Hi there", reply.text)
    assert_equal([], reply.tool_calls)
    assert_equal("assistant", reply.message[:role])
    assert_equal(JSON.parse(JSON.generate([text("Hi "), text("there")])),
                 JSON.parse(JSON.generate(reply.message[:content])))
  end

  def test_sends_the_system_prompt_the_tools_and_other_options
    bodies = stub_claude([[text("Hi")], "end_turn"])
    tool = SmartGraph::Tool.new("w", description: "Weather", parameters: { city: { type: "string" } }) { nil }
    model = claude(model: "claude-test", max_tokens: 10, output_config: { effort: "high" })

    model.call(messages: hello, tools: [tool], system: "Be brief.")

    body = bodies.first
    assert_equal(["claude-test", 10, "Be brief.", { "effort" => "high" }],
                 body.values_at("model", "max_tokens", "system", "output_config"))
    schema = { "type" => "object", "properties" => { "city" => { "type" => "string" } }, "required" => ["city"],
               "additionalProperties" => false }
    assert_equal([{ "name" => "w", "description" => "Weather", "input_schema" => schema }], body["tools"])
  end

  def test_sends_no_tools_when_there_are_none
    bodies = stub_claude([[text("Hi")], "end_turn"])

    claude.call(messages: hello, tools: [], system: nil)

    assert_equal(%w[max_tokens messages model], bodies.first.keys.sort)
  end

  def test_returns_the_tool_calls_of_the_reply
    stub_claude([[{ type: "tool_use", id: "toolu_1", name: "w", input: { city: "Tokyo" } }], "tool_use"])

    reply = claude.call(messages: hello)

    assert_equal([SmartGraph::ToolCall.new(id: "toolu_1", name: "w", input: { city: "Tokyo" })], reply.tool_calls)
    assert_equal("", reply.text)
  end

  def test_an_agent_sends_back_what_it_received_and_the_results_of_the_tools
    first = [{ type: "thinking", thinking: "Look it up.", signature: "sig==" }, text("Let me see."),
             { type: "tool_use", id: "toolu_1", name: "w", input: { city: "Tokyo" }, caller: { type: "direct" } },
             { type: "tool_use", id: "toolu_2", name: "nope", input: {} }]
    bodies = stub_claude([first, "tool_use"], [[text("Sunny.")], "end_turn"])
    tool = SmartGraph::Tool.new("w", description: "Weather", parameters: { city: {} }) { |city:| "Sunny in #{city}" }
    agent = SmartGraph.agent(model: claude, tools: [tool])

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
    stub_claude([[text("I ca")], "max_tokens"], [[], "refusal"])

    assert_equal(:max_tokens, assert_raise(SmartGraph::IncompleteReplyError) { claude.call(messages: hello) }.reason)
    assert_equal(:refusal, assert_raise(SmartGraph::IncompleteReplyError) { claude.call(messages: hello) }.reason)
  end

  def test_a_reply_that_ends_at_a_stop_sequence_is_complete
    stub_claude([[text("Hi")], "stop_sequence"])

    assert_equal("Hi", claude(stop_sequences: ["."]).call(messages: hello).text)
  end

  class City < Anthropic::BaseModel
    required :name, String
  end

  def test_leaves_out_what_the_gem_adds_to_a_reply
    stub_claude([[text('{"name":"Tokyo"}')], "end_turn"])

    reply = claude(output_config: { format: City }).call(messages: hello)

    assert_equal([%i[text type]], reply.message[:content].map { |block| block.keys.sort })
  end

  def test_makes_a_client_from_the_environment
    key = ENV.fetch("ANTHROPIC_API_KEY", nil)
    ENV["ANTHROPIC_API_KEY"] = "from-env"
    stub_claude([[text("Hi")], "end_turn"])

    SmartGraph::Claude.new.call(messages: hello)

    # The gem picks the header for the key.
    assert_requested(:post, URL) { |request| request.headers.values.any? { |value| value.include?("from-env") } }
  ensure
    ENV["ANTHROPIC_API_KEY"] = key
  end

  # Runs the code in a Ruby that has this library, but no gems.
  def without_gems(code)
    lib = File.expand_path("../../lib", __dir__)
    env = { "RUBYOPT" => nil, "RUBYLIB" => nil, "BUNDLE_GEMFILE" => nil }
    IO.popen(env, [RbConfig.ruby, "--disable-gems", "-I", lib, "-e", code], &:read)
  end

  def test_tells_how_to_add_the_anthropic_gem_when_it_is_missing
    output = without_gems(<<~RUBY)
      require "smart_graph"
      begin
        SmartGraph::Claude.new
      rescue LoadError => error
        print error.message
      end
    RUBY

    assert_match("bundle add anthropic", output)
  end

  def test_requiring_the_library_does_not_load_the_anthropic_gem
    assert_equal("nil", without_gems('require "smart_graph"; print defined?(Anthropic).inspect'))
  end
end
