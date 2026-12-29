# frozen_string_literal: true

require "test_helper"

class AgentTest < Test::Unit::TestCase
  def test_a_reply_asks_for_no_tools_unless_told
    reply = SmartGraph::Reply.new(message: { role: "assistant", content: "Hi" }, text: "Hi")
    call = SmartGraph::ToolCall.new(id: "1", name: "w", input: {})

    assert_equal([], reply.tool_calls)
    assert_equal(["1", "w", {}], [call.id, call.name, call.input])
  end

  def test_answers_with_the_text_of_the_model
    seen = []
    model = lambda do |messages:, tools:, system:|
      seen << [messages, tools, system]
      reply("Hi")
    end
    agent = SmartGraph.agent(model:, system: "Be brief.")

    result = agent.call(messages: [user("Hello")])

    assert_equal("Hi", result[:answer])
    assert_equal([user("Hello"), { role: "assistant", content: "Hi" }], result[:messages])
    assert_equal([[[user("Hello")], [], "Be brief."]], seen)
  end

  def test_a_model_that_does_not_respond_to_call_is_refused_at_once
    error = assert_raise(ArgumentError) { SmartGraph.agent(model: SmartGraph::Models::Anthropic) }

    assert_equal("the model has to respond to call: SmartGraph::Models::Anthropic", error.message)
  end

  def test_a_model_has_to_return_a_reply
    agent = SmartGraph.agent(model: ->(**) { "Hi" })

    error = assert_raise(SmartGraph::NodeError) { agent.call(messages: [user("Hello")]) }

    assert_equal(:model, error.node)
    assert_equal(TypeError, error.cause.class)
    assert_equal("the model has to return a SmartGraph::Reply, not a String", error.cause.message)
  end

  def user(content) = { role: "user", content: }

  def reply(text, *tool_calls)
    SmartGraph::Reply.new(message: { role: "assistant", content: text }, text:, tool_calls:)
  end

  # A model that asks for the calls of each turn, and answers once they are used up.
  def scripted(*turns)
    lambda do |messages:, **|
      calls = turns.shift
      calls ? reply("Working", *calls) : reply("Done after #{messages.size}")
    end
  end

  def call_of(name, id = name, **input) = SmartGraph::ToolCall.new(id:, name:, input:)

  def tool(name, &) = SmartGraph::Tool.new(name, description: name, parameters: {}, &)

  def test_runs_the_tools_and_sends_all_results_in_one_message
    ran = []
    text = tool("text") { ran.push("text") && "plain" }
    data = tool("data") { ran.push("data") && { degrees: [1, 2] } }
    agent = SmartGraph.agent(model: scripted([call_of("text"), call_of("data")]), tools: [text, data])

    result = agent.call(messages: [user("Go")])

    assert_equal(%w[text data], ran)
    results = [{ id: "text", content: "plain", error: false },
               { id: "data", content: '{"degrees":[1,2]}', error: false }]
    assert_equal([user("Go"), { role: "assistant", content: "Working" }, { role: "tool", results: },
                  { role: "assistant", content: "Done after 3" }], result[:messages])
    assert_equal("Done after 3", result[:answer])
    assert_equal([], result[:tool_calls])
  end

  def test_errors_of_tools_and_unknown_tools_go_back_to_the_model
    broken = tool("broken") { raise ArgumentError, "bad city" }
    agent = SmartGraph.agent(model: scripted([call_of("broken"), call_of("missing")]), tools: [broken])

    result = agent.call(messages: [user("Go")])

    assert_equal([{ id: "broken", content: "ArgumentError: bad city", error: true },
                  { id: "missing", content: "Unknown tool: missing", error: true }],
                 result[:messages][2][:results])
    assert_equal("Done after 3", result[:answer])
  end

  def test_two_tools_cannot_have_the_same_name
    tools = [tool("a") { nil }, tool("a") { nil }]

    assert_raise(ArgumentError) { SmartGraph.agent(model: scripted, tools:) }
  end

  def test_a_conversation_is_continued_by_passing_its_messages_again
    agent = SmartGraph.agent(model: scripted)
    first = agent.call(messages: [user("One")])

    second = agent.call(messages: first[:messages] + [user("Two")])

    assert_equal("Done after 3", second[:answer])
    assert_equal(4, second[:messages].size)
  end

  def test_max_steps_limits_an_agent_that_does_not_stop
    model = ->(**) { reply("Again", call_of("a")) }
    agent = SmartGraph.agent(model:, tools: [tool("a") { "ok" }], max_steps: 4)

    assert_raise(SmartGraph::StepLimitError) { agent.call(messages: [user("Go")]) }
  end

  def test_a_reply_has_no_data_unless_told
    message = { role: "assistant", content: "Hi" }

    assert_equal(nil, SmartGraph::Reply.new(message:, text: "Hi").data)
    assert_equal({ a: 1 }, SmartGraph::Reply.new(message:, text: "Hi", data: { a: 1 }).data)
  end

  def test_a_usage_has_no_cached_tokens_unless_told
    usage = SmartGraph::Usage.new(input_tokens: 3, output_tokens: 4)

    assert_equal([nil, nil], [usage.cache_read_tokens, usage.cache_write_tokens])
  end

  def test_a_reply_has_no_usage_and_no_model_unless_told
    message = { role: "assistant", content: "Hi" }
    plain = SmartGraph::Reply.new(message:, text: "Hi")
    usage = SmartGraph::Usage.new(input_tokens: 3, output_tokens: 4)
    told = SmartGraph::Reply.new(message:, text: "Hi", usage:, model: "m")

    assert_equal([nil, nil], [plain.usage, plain.model])
    assert_equal([usage, "m"], [told.usage, told.model])
  end

  CITY = { type: "object", properties: { city: { type: "string" } }, required: ["city"] }.freeze

  def test_a_schema_that_is_not_supported_is_refused_at_once
    error = assert_raise(ArgumentError) { SmartGraph.agent(model: ->(**) {}, schema: { minimum: 1 }) }

    assert_equal("the schema has a keyword that is not supported: minimum", error.message)
  end

  def test_checks_the_text_of_the_final_reply_and_adds_the_data_to_the_state
    agent = SmartGraph.agent(model: ->(**) { reply('{"city":"Tokyo"}') }, schema: CITY)

    result = agent.call(messages: [user("Where?")])

    assert_equal({ city: "Tokyo" }, result[:data])
    assert_equal('{"city":"Tokyo"}', result[:answer])
  end

  def test_a_turn_that_asks_for_tools_is_not_checked
    turns = [reply("Working", call_of("w")), reply('{"city":"Tokyo"}')]
    agent = SmartGraph.agent(model: ->(**) { turns.shift }, tools: [tool("w") { "ok" }], schema: CITY)
    data = []

    result = agent.call(messages: [user("Where?")]) { |step| data << step.state[:data] if step.updates.key?(:model) }

    assert_equal([nil, { city: "Tokyo" }], data)
    assert_equal({ city: "Tokyo" }, result[:data])
  end

  def test_passes_the_schema_to_the_model_only_when_there_is_one
    seen = []
    model = lambda do |**request|
      seen << request
      reply('{"city":"Tokyo"}')
    end

    SmartGraph.agent(model:, schema: CITY).call(messages: [user("Where?")])
    plain = SmartGraph.agent(model:).call(messages: [user("Where?")])
    assert_same(CITY, seen.first[:schema])
    assert_equal(%i[messages system tools], seen.last.keys.sort)
    assert_equal(%i[answer messages tool_calls], plain.keys.sort)
    strict = ->(messages:, tools:, system:) { reply([messages.size, tools, system].inspect) }
    assert_equal("[1, [], nil]", SmartGraph.agent(model: strict).call(messages: [user("Hello")])[:answer])
  end

  def test_a_final_reply_that_does_not_match_is_an_error_of_the_model
    events = []
    agent = SmartGraph.agent(model: ->(**) { reply('{"city":1}') }, schema: CITY)

    error = SmartGraph.trace(->(event) { events << event }) do
      assert_raise(SmartGraph::NodeError) { agent.call(messages: [user("Where?")]) }
    end

    assert_equal(:model, error.node)
    assert_equal(SmartGraph::InvalidReplyError, error.cause.class)
    assert_same(error.cause, error.root_cause)
    assert_equal("the reply does not match the schema: $.city has to be a string", error.cause.message)
    model = events.select { |event| event.type == :model }
    assert_equal(%i[start error], model.map(&:phase))
    assert_same(CITY, model.first.input[:schema])
  end
end
