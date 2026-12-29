# frozen_string_literal: true

require "test_helper"

# The examples of the README, as they are there, with a model in place of Claude.
class ReadmeTest < Test::Unit::TestCase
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

  private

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
