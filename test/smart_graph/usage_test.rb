# frozen_string_literal: true

require "test_helper"
require "json"
require "net/http"

# A custom model, for the server of llama.cpp, with no gem.
class LlamaCpp
  def initialize(base_url:)
    @uri = URI("#{base_url}/v1/chat/completions")
  end

  def call(messages:, tools: [], system: nil)
    messages = messages.flat_map { |message| encode(message) }
    messages.unshift({ role: "system", content: system }) if system
    body = { messages: }
    body[:tools] = tools.map { |tool| definition(tool) } unless tools.empty?
    choice = post(body)[:choices].first
    reason = choice[:finish_reason].to_sym
    raise SmartGraph::IncompleteReplyError, reason unless %i[stop tool_calls].include?(reason)

    reply(choice[:message])
  end

  private

  def post(body)
    # A local model can take minutes to answer.
    options = { use_ssl: @uri.scheme == "https", read_timeout: 600 }
    response = Net::HTTP.start(@uri.host, @uri.port, **options) do |http|
      http.post(@uri.path, JSON.generate(body), "content-type" => "application/json")
    end
    raise "llama.cpp answered #{response.code}: #{response.body}" unless response.is_a?(Net::HTTPSuccess)

    JSON.parse(response.body, symbolize_names: true)
  end

  # The server takes one message for each result of the tools.
  def encode(message)
    return message unless message[:role] == "tool"

    message[:results].map { |result| { role: "tool", tool_call_id: result[:id], content: result[:content] } }
  end

  def definition(tool)
    { type: "function", function: { name: tool.name, description: tool.description, parameters: tool.input_schema } }
  end

  def reply(message)
    tool_calls = message[:tool_calls].to_a.map do |call|
      name, arguments = call[:function].values_at(:name, :arguments)
      SmartGraph::ToolCall.new(id: call[:id], name:, input: input(arguments))
    end
    SmartGraph::Reply.new(message:, text: message[:content].to_s, tool_calls:)
  end

  # Arguments that are not JSON stay a String, so the agent tells the model.
  def input(arguments)
    arguments.empty? ? {} : JSON.parse(arguments)
  rescue JSON::ParserError
    arguments
  end
end

# The hook of the tracing example, which collects the lines in place of printing them.
class Timer
  attr_reader :lines

  def initialize
    @starts = {}
    @lines = []
  end

  def call(event)
    return @starts[event.id] = event.time if event.phase == :start

    seconds = event.time - @starts.delete(event.id)
    lines << "#{event.type} #{event.name}: #{event.phase} after #{seconds.round(3)}s"
  end
end

# The main examples of doc/USAGE.md, with no model over the network.
class UsageTest < Test::Unit::TestCase
  LLAMA_CPP_URL = "http://localhost:8080/v1/chat/completions"

  def test_graph_with_a_loop
    graph = SmartGraph::Graph.new do |g|
      g.node(:draft) { |state| { text: "About #{state[:topic]}", drafts: state.fetch(:drafts, 0) + 1 } }
      g.node(:review) { |state| { approved: state[:drafts] >= 2 } }

      g.edge :draft, :review
      g.edge(:review) { |state| state[:approved] ? SmartGraph::FINISH : :draft }
    end

    assert_equal({ topic: "Ruby", text: "About Ruby", drafts: 2, approved: true }, graph.call(topic: "Ruby"))
  end

  def test_parallel_nodes
    assert_equal("from the web, from the docs", research_graph.call[:text])
  end

  def test_a_graph_as_a_node_and_a_block_that_chooses_what_goes_in_and_out
    child = research_graph
    as_node = SmartGraph::Graph.new { |g| g.node :research, child }
    by_block = SmartGraph::Graph.new do |g|
      g.node(:research) { |state| { notes: child.call(topic: state[:topic])[:notes] } }
    end

    assert_equal(["from the web", "from the docs"], as_node.call(topic: "Ruby")[:notes])
    assert_equal({ topic: "Ruby", notes: ["from the web", "from the docs"] }, by_block.call(topic: "Ruby"))
  end

  def test_following_a_run
    lines = []

    research_graph.call(topic: "Ruby") { |step| lines << "#{step.number}: #{step.updates.keys.join(", ")}" }

    assert_equal(["1: plan", "2: web, docs", "3: write"], lines)
  end

  def test_tracing_a_run
    timer = Timer.new

    SmartGraph.trace(timer) { research_graph.call(topic: "Ruby") }

    ended = timer.lines.map { |line| line[/\A(.*) after [\d.e-]+s\z/, 1] }
    assert_equal(["graph SmartGraph::Graph: end", "node docs: end", "node plan: end", "node web: end",
                  "node write: end"], ended.sort)
  end

  def test_agent_with_a_tool_and_a_model_that_is_a_lambda
    weather = SmartGraph::Tool.new(
      "get_weather",
      description: "Get the current weather in a city",
      parameters: { city: { type: "string", description: "The city, as in Tokyo" } }
    ) { |city:| "Sunny in #{city}" }
    model = lambda do |messages:, **|
      next reply(messages.last[:results].first[:content]) if messages.last[:role] == "tool"

      reply("", SmartGraph::ToolCall.new(id: "1", name: "get_weather", input: { city: "Tokyo" }))
    end
    agent = SmartGraph.agent(model:, system: "You are a concise assistant.", tools: [weather])

    result = agent.call(messages: [{ role: "user", content: "How is the weather in Tokyo?" }])

    assert_equal("Sunny in Tokyo", result[:answer])
    assert_equal(4, result[:messages].size)
  end

  def test_an_agent_with_a_custom_model_for_llama_cpp
    call = { id: "call_1", type: "function", function: { name: "get_weather", arguments: '{"city":"Tokyo"}' } }
    asking = { role: "assistant", content: nil, tool_calls: [call] }
    bodies = stub_llama_cpp(["tool_calls", asking], ["stop", { role: "assistant", content: "It is sunny." }])
    agent = SmartGraph.agent(model: llama_cpp, system: "Be brief.", tools: [weather])
    question = { role: "user", content: "How is the weather in Tokyo?" }

    result = agent.call(messages: [question])

    sent = [{ role: "system", content: "Be brief." }, question]
    function = { name: "get_weather", description: "Weather", parameters: weather.input_schema }
    tools = [{ type: "function", function: }]
    assert_equal(as_json({ messages: sent, tools: }), bodies.first)
    answered = [asking, { role: "tool", tool_call_id: "call_1", content: "Sunny in Tokyo" }]
    assert_equal(as_json({ messages: sent + answered, tools: }), bodies.last)
    assert_equal("It is sunny.", result[:answer])
    assert_equal(%w[user assistant tool assistant], result[:messages].map { |message| message[:role] })
  end

  def test_the_llama_cpp_model_raises_when_the_reply_is_cut_off
    stub_llama_cpp(["length", { role: "assistant", content: "I ca" }])

    error = assert_raise(SmartGraph::IncompleteReplyError) { llama_cpp.call(messages: []) }

    assert_equal(:length, error.reason)
  end

  def test_the_llama_cpp_model_raises_when_the_server_answers_with_an_error
    stub_request(:post, LLAMA_CPP_URL).to_return(status: 500, body: "model not loaded")

    error = assert_raise(RuntimeError) { llama_cpp.call(messages: []) }

    assert_equal("llama.cpp answered 500: model not loaded", error.message)
  end

  def test_the_llama_cpp_model_takes_no_arguments_as_none_and_keeps_those_that_are_not_json
    calls = ["", "{city"].map { |arguments| { id: "1", function: { name: "get_weather", arguments: } } }
    stub_llama_cpp(["tool_calls", { role: "assistant", content: nil, tool_calls: calls }])

    reply = llama_cpp.call(messages: [])

    assert_equal([{}, "{city"], reply.tool_calls.map(&:input))
  end

  def test_the_llama_cpp_model_sends_no_system_prompt_and_no_tools_when_there_are_none
    bodies = stub_llama_cpp(["stop", { role: "assistant", content: "Hi" }])

    llama_cpp.call(messages: [{ role: "user", content: "Hello" }])

    assert_equal([as_json({ messages: [{ role: "user", content: "Hello" }] })], bodies)
  end

  def test_an_agent_with_a_schema_returns_data
    person = {
      type: "object",
      properties: {
        name: { type: "string" },
        role: { type: "string", enum: %w[admin member] },
        email: { type: %w[string null], pattern: "^[^@ ]+@[^@ ]+$" }
      },
      required: %w[name role email],
      additionalProperties: false
    }
    model = ->(**) { reply('{"name":"Ana","role":"admin","email":"ana@example.com"}') }
    extract = SmartGraph.agent(model:, schema: person)

    result = extract.call(messages: [{ role: "user", content: "Ana (ana@example.com) runs the place." }])

    assert_equal({ name: "Ana", role: "admin", email: "ana@example.com" }, result[:data])
  end

  private

  def llama_cpp = LlamaCpp.new(base_url: "http://localhost:8080")

  # Answers every request with the next of the finish reasons and messages, and keeps the bodies that were sent.
  def stub_llama_cpp(*replies)
    bodies = []
    stub_request(:post, LLAMA_CPP_URL).to_return do |request|
      bodies << JSON.parse(request.body)
      finish_reason, message = replies.shift
      { status: 200, body: JSON.generate(choices: [{ finish_reason:, message: }]) }
    end
    bodies
  end

  def as_json(value) = JSON.parse(JSON.generate(value))

  def weather
    SmartGraph::Tool.new("get_weather", description: "Weather", parameters: { city: { type: "string" } }) do |city:|
      "Sunny in #{city}"
    end
  end

  def reply(text, *tool_calls)
    SmartGraph::Reply.new(message: { role: "assistant", content: text }, text:, tool_calls:)
  end

  def research_graph
    SmartGraph::Graph.new do |g|
      g.merge(:notes) { |old, new| old + new }

      g.node(:plan) { { notes: [] } }
      g.node(:web) { { notes: ["from the web"] } }
      g.node(:docs) { { notes: ["from the docs"] } }
      g.node(:write) { |state| { text: state[:notes].join(", ") } }

      g.edge :plan, :web, :docs
      g.edge :web, :write
      g.edge :docs, :write
    end
  end
end
