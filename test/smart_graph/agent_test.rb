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
end
