# frozen_string_literal: true

require "test_helper"

class AskTest < Test::Unit::TestCase
  CITY = { type: "object", properties: { city: { type: "string" } }, required: ["city"] }.freeze

  def test_calls_the_model_once_and_returns_its_reply
    seen = []
    answer = reply("Hi")
    model = lambda do |messages:, tools:, system:|
      seen << [messages, tools, system]
      answer
    end
    tools = [tool("greet")]

    result = SmartGraph.ask(model:, messages: question, tools:, system: "Be brief.")

    assert_same(answer, result)
    assert_equal([[question, tools, "Be brief."]], seen)
  end

  def test_passes_the_schema_to_the_model_when_given
    seen = []
    model = lambda do |**request|
      seen << request
      reply('{"city":"Tokyo"}')
    end

    SmartGraph.ask(model:, messages: question, schema: CITY)

    assert_equal([{ messages: question, tools: [], system: nil, schema: CITY }], seen)
  end

  def test_a_call_inside_a_trace_is_a_model_event
    answer = reply("Hi")
    model = ->(**) { answer }

    events = traced { SmartGraph.ask(model:, messages: question, system: "Be brief.") }
    first, last = events

    assert_equal(%i[model model], events.map(&:type))
    assert_equal([:start, "Proc", nil, { messages: question, tools: [], system: "Be brief." }],
                 [first.phase, first.name, first.parent_id, first.input])
    assert_equal([:end, first.id, answer], [last.phase, last.id, last.output])
  end

  def test_a_call_in_a_node_is_inside_the_event_of_the_node
    model = ->(**) { reply('{"city":"Tokyo"}') }
    graph = SmartGraph::Graph.new do |g|
      g.node(:think) { |state| { answer: SmartGraph.ask(model:, messages: state[:messages], schema: CITY).text } }
    end

    events = traced { graph.call(messages: question) }
    starts = events.select { |event| event.phase == :start }
    _, node, call = starts

    assert_equal([%i[graph node model], node.id], [starts.map(&:type), call.parent_id])
    assert_equal({ messages: question, tools: [], system: nil, schema: CITY }, call.input)
  end

  def test_with_a_schema_the_text_is_checked_and_the_reply_has_the_data
    model = ->(**) { reply('{"city":"Tokyo"}') }

    result = SmartGraph.ask(model:, messages: question, schema: CITY)

    assert_equal([{ city: "Tokyo" }, '{"city":"Tokyo"}'], [result.data, result.text])
  end

  def test_a_reply_that_asks_for_tools_is_not_checked_and_has_no_data
    call = SmartGraph::ToolCall.new(id: "1", name: "greet", input: {})
    model = ->(**) { reply("Working", call).with(data: { old: true }) }

    result = SmartGraph.ask(model:, messages: question, tools: [tool("greet")], schema: CITY)

    assert_equal([nil, [call]], [result.data, result.tool_calls])
  end

  def test_a_model_that_returns_no_reply_is_a_type_error
    events = []

    error = SmartGraph.trace(events.method(:push)) do
      assert_raise(TypeError) { SmartGraph.ask(model: ->(**) { "Hi" }, messages: question) }
    end

    assert_equal("the model has to return a SmartGraph::Reply, not a String", error.message)
    assert_equal([%i[start error], error], [events.map(&:phase), events.last.error])
  end

  def test_a_reply_that_does_not_match_is_raised_as_it_is
    events = []

    error = SmartGraph.trace(events.method(:push)) do
      assert_raise(SmartGraph::InvalidReplyError) do
        SmartGraph.ask(model: ->(**) { reply('{"city":1}') }, messages: question, schema: CITY)
      end
    end

    assert_equal([%i[start error], error], [events.map(&:phase), events.last.error])
  end

  def test_an_error_of_the_model_passes_through
    events = []
    failure = IOError.new("closed")

    error = SmartGraph.trace(events.method(:push)) do
      assert_raise(IOError) { SmartGraph.ask(model: ->(**) { raise failure }, messages: question) }
    end

    assert_same(failure, error)
    assert_equal([%i[start error], failure], [events.map(&:phase), events.last.error])
  end

  def test_bad_arguments_are_refused_before_the_model_is_called
    called = []
    model = ->(**) { called << true }
    refused = {
      "the model has to respond to call: nil" => { model: nil },
      "two tools are named a" => { model:, tools: [tool("a"), tool("a")] },
      "the schema has a keyword that is not supported: minimum" => { model:, schema: { minimum: 1 } }
    }

    events = traced do
      refused.each do |message, arguments|
        error = assert_raise(ArgumentError) { SmartGraph.ask(messages: question, **arguments) }
        assert_equal(message, error.message)
      end
    end

    assert_equal([[], []], [called, events])
  end

  def test_a_reply_that_does_not_match_tells_its_usage_and_model
    usage = SmartGraph::Usage.new(input_tokens: 3, output_tokens: 4)
    replies = [reply('{"city":1}'), reply("Sure!")].map { |made| made.with(usage:, model: "m-1") }
    model = ->(**) { replies.shift }

    errors = Array.new(2) do
      assert_raise(SmartGraph::InvalidReplyError) { SmartGraph.ask(model:, messages: question, schema: CITY) }
    end

    assert_equal([[usage, "m-1"]] * 2, errors.map { |error| [error.usage, error.model] })
    assert_equal([NilClass, JSON::ParserError], errors.map { |error| error.cause.class })
  end

  def test_the_errors_of_a_reply_can_be_raised_without_usage_and_model
    errors = [assert_raise(SmartGraph::IncompleteReplyError) { raise SmartGraph::IncompleteReplyError, :max_tokens },
              SmartGraph::InvalidReplyError.new("x", "is not JSON")]

    assert_equal([[nil, nil]] * 2, errors.map { |error| [error.usage, error.model] })
  end

  private

  def reply(text, *tool_calls)
    SmartGraph::Reply.new(message: { role: "assistant", content: text }, text:, tool_calls:)
  end

  def tool(name) = SmartGraph::Tool.new(name, description: name) { nil }

  def question = [{ role: "user", content: "Go" }]

  # The events of what ran in the block.
  def traced(&)
    events = []
    SmartGraph.trace(events.method(:push), &)
    events
  end
end
