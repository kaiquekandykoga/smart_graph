# frozen_string_literal: true

require "test_helper"
require "openai"

class OpenAITest < Test::Unit::TestCase
  include WithoutGems

  URL = "https://api.openai.com/v1/chat/completions"

  def openai(model: "gpt-test", **)
    SmartGraph::Models::OpenAI.new(model:, client: OpenAI::Client.new(api_key: "test", max_retries: 0), **)
  end

  # Answers every request with the next of the replies, and keeps the bodies that were sent. A reply may end with
  # fields that change those of the response, or leave them out with :absent.
  def stub_openai(*replies, url: URL)
    bodies = []
    stub_request(:post, url).to_return do |request|
      bodies << JSON.parse(request.body)
      message, finish_reason, fields = replies.shift
      completion = { id: "chatcmpl_1", object: "chat.completion", created: 0, model: "gpt-test",
                     choices: [{ index: 0, message:, finish_reason: }], **fields }
      body = JSON.generate(completion.reject { |_, value| value == :absent })
      { status: 200, headers: { "content-type" => "application/json" }, body: }
    end
    bodies
  end

  def assistant(content, **) = { role: "assistant", content:, ** }

  def hello = [{ role: "user", content: "Hello" }]

  def test_sends_the_model_and_the_messages_and_returns_a_reply
    bodies = stub_openai([assistant("Hi"), "stop"], [assistant(nil), "stop"])

    reply = openai.call(messages: hello)

    assert_equal([{ "model" => "gpt-test", "messages" => [{ "role" => "user", "content" => "Hello" }] }], bodies)
    assert_equal("Hi", reply.text)
    assert_equal([], reply.tool_calls)
    assert_equal("Hi", reply.message[:content])
    assert_equal("", openai.call(messages: hello).text)
  end

  def weather = SmartGraph::Tool.new("w", description: "Weather", parameters: { city: { type: "string" } }) { nil }

  def test_sends_the_system_prompt_the_tools_and_other_options
    bodies = stub_openai([assistant("Hi"), "stop"])

    openai(temperature: 0, num_ctx: 5).call(messages: hello, tools: [weather], system: "Be brief.")

    body = bodies.first
    assert_equal([{ "role" => "system", "content" => "Be brief." }, { "role" => "user", "content" => "Hello" }],
                 body["messages"])
    schema = { "type" => "object", "properties" => { "city" => { "type" => "string" } }, "required" => ["city"],
               "additionalProperties" => false }
    function = { "name" => "w", "description" => "Weather", "parameters" => schema }
    assert_equal([{ "type" => "function", "function" => function }], body["tools"])
    assert_equal([0, 5], body.values_at("temperature", "num_ctx"))
  end

  def test_tells_the_model_and_the_options_without_the_client_and_the_request_options
    model = openai(temperature: 0, request_options: { extra_headers: { "x-key" => "secret" } })

    assert_equal({ model: "gpt-test", options: { temperature: 0 } }, model.trace_details)
  end

  def test_tells_no_options_when_there_are_none
    assert_equal({ model: "gpt-test", options: {} }, openai.trace_details)
  end

  def test_sends_no_tools_and_no_system_prompt_when_there_are_none
    bodies = stub_openai([assistant("Hi"), "stop"])

    openai.call(messages: hello, tools: [], system: nil)

    assert_equal(%w[messages model], bodies.first.keys.sort)
  end

  def tool_call(id, name, arguments) = { id:, type: "function", function: { name:, arguments: } }

  def test_returns_the_tool_calls_of_the_reply
    calls = [tool_call("call_1", "w", '{"city":"Tokyo"}'), tool_call("call_2", "now", "")]
    stub_openai([assistant(nil, tool_calls: calls), "tool_calls"])

    reply = openai.call(messages: hello)

    assert_equal([SmartGraph::ToolCall.new(id: "call_1", name: "w", input: { "city" => "Tokyo" }),
                  SmartGraph::ToolCall.new(id: "call_2", name: "now", input: {})], reply.tool_calls)
    assert_equal("", reply.text)
  end

  def test_returns_the_tool_calls_of_a_reply_that_says_it_stopped
    stub_openai([assistant(nil, tool_calls: [tool_call("call_1", "w", "{}")]), "stop"])

    assert_equal(["call_1"], openai.call(messages: hello).tool_calls.map(&:id))
  end

  def test_an_agent_sends_back_what_it_received_and_the_results_of_the_tools
    first = assistant("Let me see.", reasoning_content: "Look it up.",
                                     tool_calls: [tool_call("call_1", "w", '{"city":"Tokyo"}'),
                                                  tool_call("call_2", "nope", "{}")])
    bodies = stub_openai([first, "tool_calls"], [assistant("Sunny."), "stop"])
    tool = SmartGraph::Tool.new("w", description: "Weather", parameters: { city: {} }) { |city:| "Sunny in #{city}" }
    agent = SmartGraph.agent(model: openai, tools: [tool])

    result = agent.call(messages: hello)

    assert_equal([{ "role" => "user", "content" => "Hello" },
                  JSON.parse(JSON.generate(first)),
                  { "role" => "tool", "tool_call_id" => "call_1", "content" => "Sunny in Tokyo" },
                  { "role" => "tool", "tool_call_id" => "call_2", "content" => "Unknown tool: nope" }],
                 bodies.last["messages"])
    assert_equal("Sunny.", result[:answer])
  end

  def test_returns_the_usage_of_the_reply
    usage = { prompt_tokens: 125, completion_tokens: 7, total_tokens: 132,
              prompt_tokens_details: { cached_tokens: 100 } }
    stub_openai([assistant("Hi"), "stop", { usage: }])

    assert_equal(SmartGraph::Usage.new(input_tokens: 125, output_tokens: 7, cache_read_tokens: 100),
                 openai.call(messages: hello).usage)
  end

  def test_tells_the_tokens_read_from_and_written_to_the_cache
    details = [{ cached_tokens: 100, cache_write_tokens: 20 }, { cached_tokens: 0, cache_write_tokens: 0 }]
    stub_openai(*details.map do |prompt_tokens_details|
      [assistant("Hi"), "stop", { usage: { prompt_tokens: 125, completion_tokens: 7, prompt_tokens_details: } }]
    end)

    assert_equal(SmartGraph::Usage.new(input_tokens: 125, output_tokens: 7, cache_read_tokens: 100,
                                       cache_write_tokens: 20), openai.call(messages: hello).usage)
    assert_equal(SmartGraph::Usage.new(input_tokens: 125, output_tokens: 7, cache_read_tokens: 0,
                                       cache_write_tokens: 0), openai.call(messages: hello).usage)
  end

  def test_a_usage_has_no_cached_tokens_when_the_response_does_not_tell_them
    usage = { prompt_tokens: 125, completion_tokens: 7 }
    usages = [usage, *[nil, {}].map { |prompt_tokens_details| usage.merge(prompt_tokens_details:) }]
    stub_openai(*usages.map { |told| [assistant("Hi"), "stop", { usage: told }] })
    expected = SmartGraph::Usage.new(input_tokens: 125, output_tokens: 7)

    usages.size.times { assert_equal(expected, openai.call(messages: hello).usage) }
  end

  def test_returns_the_model_that_the_response_names
    stub_openai([assistant("Hi"), "stop", { model: "gpt-test-2026-01-01" }])

    assert_equal("gpt-test-2026-01-01", openai.call(messages: hello).model)
  end

  def test_a_reply_has_no_usage_when_the_response_does_not_tell_both_counts
    usages = [:absent, nil, {}, { prompt_tokens: 1 }, { completion_tokens: 1 },
              { prompt_tokens: nil, completion_tokens: 1 }, { prompt_tokens: 1, completion_tokens: nil }]
    stub_openai(*usages.map { |usage| [assistant("Hi"), "stop", { usage: }] })

    usages.size.times { assert_nil(openai.call(messages: hello).usage) }
  end

  def test_a_reply_has_no_model_when_the_response_does_not_name_one
    stub_openai([assistant("Hi"), "stop", { model: nil }], [assistant("Hi"), "stop", { model: :absent }])

    2.times { assert_nil(openai.call(messages: hello).model) }
  end

  class City < OpenAI::BaseModel
    required :name, String
  end

  def test_the_message_of_a_reply_has_only_what_the_api_takes_back
    stub_openai([assistant('{"name":"Tokyo"}'), "stop"])

    reply = openai(response_format: City).call(messages: hello)

    assert_equal({ role: "assistant", content: '{"name":"Tokyo"}' }, reply.message)
  end

  def incomplete_reason = assert_raise(SmartGraph::IncompleteReplyError) { openai.call(messages: hello) }.reason

  def test_a_reply_that_is_not_complete_raises
    stub_openai([assistant("I ca"), "length"], [assistant(nil), "content_filter"])

    assert_equal(:length, incomplete_reason)
    assert_equal(:content_filter, incomplete_reason)
  end

  def test_a_refusal_raises
    stub_openai([assistant(nil, refusal: "I cannot help with that."), "stop"],
                [assistant("Hi", refusal: nil), "stop"], [assistant("Hi", refusal: ""), "stop"])

    assert_equal(:refusal, incomplete_reason)
    assert_equal("Hi", openai.call(messages: hello).text)
    assert_equal("Hi", openai.call(messages: hello).text)
  end

  def test_arguments_that_are_not_a_json_object_stay_a_string
    calls = [tool_call("call_1", "w", '{"city":'), tool_call("call_2", "w", '["Tokyo"]')]
    stub_openai([assistant(nil, tool_calls: calls), "tool_calls"])

    assert_equal(['{"city":', '["Tokyo"]'], openai.call(messages: hello).tool_calls.map(&:input))
  end

  def test_an_agent_tells_the_model_that_the_arguments_are_not_a_json_object
    first = assistant(nil, tool_calls: [tool_call("call_1", "w", '{"city":')])
    bodies = stub_openai([first, "tool_calls"], [assistant("Sorry."), "stop"])
    agent = SmartGraph.agent(model: openai, tools: [weather])

    result = agent.call(messages: hello)

    content = 'ArgumentError: the arguments are not a JSON object: "{\"city\":"'
    assert_equal({ "role" => "tool", "tool_call_id" => "call_1", "content" => content }, bodies.last["messages"].last)
    assert_equal("Sorry.", result[:answer])
  end

  # Sets the variables of the environment while the block runs, a nil one is unset.
  def with_env(variables)
    before = variables.to_h { |name, _| [name, ENV.fetch(name, nil)] }
    ENV.update(variables)
    yield
  ensure
    ENV.update(before)
  end

  def test_makes_a_client_from_the_environment
    stub_openai([assistant("Hi"), "stop"])

    with_env("OPENAI_API_KEY" => "from-env", "OPENAI_BASE_URL" => nil) do
      SmartGraph::Models::OpenAI.new(model: "gpt-test").call(messages: hello)
    end

    assert_requested(:post, URL) { |request| request.headers["Authorization"] == "Bearer from-env" }
  end

  LOCAL = "http://localhost:11434/v1"

  def test_a_base_url_needs_no_key
    stub_openai([assistant("Hi"), "stop"], url: "#{LOCAL}/chat/completions")

    with_env("OPENAI_API_KEY" => nil, "OPENAI_ADMIN_KEY" => nil) do
      assert_equal("Hi", SmartGraph::Models::OpenAI.new(model: "llama", base_url: LOCAL).call(messages: hello).text)
    end
  end

  def test_a_base_url_is_not_sent_the_credentials_of_the_environment
    stub_openai([assistant("Hi"), "stop"], url: "#{LOCAL}/chat/completions")
    secrets = { "OPENAI_API_KEY" => "secret-key", "OPENAI_ORG_ID" => "secret-org",
                "OPENAI_PROJECT_ID" => "secret-project" }

    with_env(secrets) { SmartGraph::Models::OpenAI.new(model: "llama", base_url: LOCAL).call(messages: hello) }

    assert_requested(:post, "#{LOCAL}/chat/completions") do |request|
      secrets.values.none? { |secret| request.headers.values.any? { |value| value.include?(secret) } }
    end
  end

  def test_takes_a_client_or_a_base_url_but_not_both
    client = OpenAI::Client.new(api_key: "test")

    error = assert_raise(ArgumentError) { SmartGraph::Models::OpenAI.new(model: "llama", base_url: LOCAL, client:) }

    assert_match("either client or base_url", error.message)
  end

  def test_tells_how_to_add_the_openai_gem_when_it_is_missing
    output = without_gems(<<~RUBY)
      require "smart_graph"
      begin
        SmartGraph::Models::OpenAI.new(model: "gpt-test")
      rescue LoadError => error
        print error.message
      end
    RUBY

    assert_match("SmartGraph::Models::OpenAI needs the openai gem: bundle add openai", output)
  end

  def test_requiring_the_library_does_not_load_the_openai_gem
    assert_equal("nil", without_gems('require "smart_graph"; print defined?(::OpenAI).inspect'))
  end

  PERSON = { type: "object", properties: { name: { type: "string" } }, required: ["name"],
             additionalProperties: false, description: "Who" }.freeze

  def test_sends_the_schema_as_a_strict_response_format
    bodies = stub_openai([assistant('{"name":"Ana"}'), "stop"])

    openai.call(messages: hello, schema: PERSON)

    json_schema = { "name" => "reply", "schema" => JSON.parse(JSON.generate(PERSON)), "strict" => true }
    assert_equal({ "type" => "json_schema", "json_schema" => json_schema }, bodies.first["response_format"])
  end

  def test_the_schema_wins_over_a_response_format_of_the_options
    bodies = stub_openai([assistant('{"name":"Ana"}'), "stop"])

    openai(response_format: { type: "json_object" }, temperature: 0).call(messages: hello, schema: PERSON)

    assert_equal(["json_schema", 0], [bodies.first["response_format"]["type"], bodies.first["temperature"]])
  end

  def test_returns_the_parsed_value_of_the_reply_as_its_data
    stub_openai([assistant('{"name":"Ana"}'), "stop"], [assistant("Hi"), "stop"])

    reply = openai.call(messages: hello, schema: PERSON)

    assert_equal({ name: "Ana" }, reply.data)
    assert_equal("gpt-test", reply.model)
    assert_nil(openai.call(messages: hello).data)
  end

  def test_checks_the_final_reply_only
    asking = assistant("Let me see.", tool_calls: [tool_call("call_1", "w", "{}")])
    stub_openai([asking, "tool_calls"], [assistant('{"na'), "length"], [assistant('{"name":1}'), "stop"])
    call = -> { openai.call(messages: hello, schema: PERSON) }

    assert_nil(call.call.data)
    assert_raise(SmartGraph::IncompleteReplyError) { call.call }
    error = assert_raise(SmartGraph::InvalidReplyError) { call.call }
    assert_equal("the reply does not match the schema: $.name has to be a string", error.message)
  end

  def test_a_schema_that_is_not_supported_sends_nothing
    assert_raise(ArgumentError) { openai.call(messages: hello, schema: { minimum: 1 }) }

    assert_not_requested(:post, URL)
  end

  def test_the_same_schema_gives_the_same_data_with_either_provider
    require "anthropic"
    stub_openai([assistant('{"name":"Ana"}'), "stop"])
    message = { id: "msg_1", type: "message", role: "assistant", model: "claude-opus-5-6", stop_reason: "end_turn",
                content: [{ type: "text", text: '{"name":"Ana"}' }], usage: { input_tokens: 1, output_tokens: 1 } }
    stub_request(:post, "https://api.anthropic.com/v1/messages")
      .to_return_json(body: message)
    claude = SmartGraph::Models::Anthropic.new(client: Anthropic::Client.new(api_key: "test", max_retries: 0))

    data = [openai, claude].map { |model| SmartGraph.agent(model:, schema: PERSON).call(messages: hello)[:data] }

    assert_equal([{ name: "Ana" }] * 2, data)
  end

  def test_the_error_of_a_reply_that_is_not_complete_tells_its_usage_and_model
    usage = { prompt_tokens: 3, completion_tokens: 4, total_tokens: 7 }
    stub_openai([assistant("I ca"), "length", { usage: }], [assistant(nil, refusal: "No."), "stop", { usage: }],
                [assistant("I ca"), "length", { model: :absent }])

    errors = Array.new(3) { assert_raise(SmartGraph::IncompleteReplyError) { openai.call(messages: hello) } }

    told = [SmartGraph::Usage.new(input_tokens: 3, output_tokens: 4), "gpt-test"]
    assert_equal([told, told, [nil, nil]], errors.map { |error| [error.usage, error.model] })
  end

  def test_the_error_of_a_reply_that_does_not_match_tells_its_usage_and_model
    stub_openai([assistant("Sure!"), "stop", { usage: { prompt_tokens: 3, completion_tokens: 4, total_tokens: 7 } }])

    error = assert_raise(SmartGraph::InvalidReplyError) { openai.call(messages: hello, schema: PERSON) }

    assert_equal([SmartGraph::Usage.new(input_tokens: 3, output_tokens: 4), "gpt-test"], [error.usage, error.model])
  end
end
