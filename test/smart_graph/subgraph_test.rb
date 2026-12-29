# frozen_string_literal: true

require "test_helper"

class SubgraphTest < Test::Unit::TestCase
  def test_a_graph_is_a_node_and_only_what_it_wrote_goes_back
    child = SmartGraph::Graph.new do |g|
      g.node(:find) { |state| { notes: "about #{state[:topic]}" } }
    end
    parent = SmartGraph::Graph.new { |g| g.node :research, child }
    updates = nil

    result = parent.call(topic: "Ruby") { |step| updates = step.updates }

    assert_equal({ topic: "Ruby", notes: "about Ruby" }, result)
    assert_equal({ research: { notes: "about Ruby" } }, updates)
  end

  def appending(&block)
    SmartGraph::Graph.new do |g|
      g.merge(:list) { |old, new| old + new }
      block.call(g)
    end
  end

  def two_appends
    appending do |g|
      g.node(:b) { { list: ["b"] } }
      g.node(:c) { { list: ["c"] } }
      g.edge :b, :c
    end
  end

  def test_a_key_that_both_graphs_merge_is_not_merged_twice
    child = two_appends
    parent = appending { |g| g.node :child, child }

    assert_equal({ list: %w[a b c] }, parent.call(list: ["a"]))
  end

  def test_a_key_that_only_the_child_merges_gets_its_final_value
    child = two_appends
    parent = SmartGraph::Graph.new { |g| g.node :child, child }

    assert_equal({ list: %w[a b c] }, parent.call(list: ["a"]))
  end

  def test_a_key_that_only_the_parent_merges_gets_what_the_child_wrote
    child = SmartGraph::Graph.new { |g| g.node(:b) { { list: ["b"] } } }
    parent = appending { |g| g.node :child, child }

    assert_equal({ list: %w[a b] }, parent.call(list: ["a"]))
  end

  def test_merged_keys_stay_right_two_levels_deep
    grandchild = two_appends
    child = appending { |g| g.node :grandchild, grandchild }
    parent = appending { |g| g.node :child, child }

    assert_equal({ list: %w[a b c] }, parent.call(list: ["a"]))
  end
end
