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

  def appending_from(initial, &block)
    SmartGraph::Graph.new do |g|
      g.merge(:list, initial:) { |old, new| old + new }
      block.call(g)
    end
  end

  def test_an_initial_value_that_the_child_never_writes_does_not_go_back
    child = appending_from(["initial"]) { |g| g.node(:b) { nil } }
    parent = SmartGraph::Graph.new { |g| g.node :child, child }

    assert_equal({}, parent.call)
  end

  def test_only_what_the_child_added_goes_back_not_its_initial_value
    child = appending_from(["initial"]) { |g| g.node(:b) { { list: ["b"] } } }
    parent = appending { |g| g.node :child, child }

    assert_equal({ list: ["b"] }, parent.call)
  end

  def test_the_child_sees_the_value_of_the_parent_in_place_of_its_initial_one
    seen = nil
    child = appending_from(["child"]) do |g|
      g.node(:b) { |state| (seen = state[:list]) && { list: ["b"] } }
    end
    parent = appending_from(["parent"]) { |g| g.node :child, child }

    assert_equal({ list: %w[parent b] }, parent.call)
    assert_equal(["parent"], seen)
  end

  def test_a_key_that_only_the_child_merges_goes_back_with_its_initial_value
    child = appending_from(["initial"]) { |g| g.node(:b) { { list: ["b"] } } }
    parent = SmartGraph::Graph.new { |g| g.node :child, child }

    assert_equal({ list: %w[initial b] }, parent.call)
  end

  def failing_three_deep(error)
    grandchild = SmartGraph::Graph.new { |g| g.node(:clone) { raise error } }
    child = SmartGraph::Graph.new { |g| g.node :b, grandchild }
    parent = SmartGraph::Graph.new { |g| g.node :a, child }

    assert_raise(SmartGraph::NodeError) { parent.call }
  end

  def test_the_path_of_a_nested_error_has_the_node_of_each_graph
    error = failing_three_deep(RuntimeError.new("gh failed: x"))

    assert_equal(%i[a b clone], error.path)
  end

  def test_the_root_cause_of_a_nested_error_is_the_original_error
    original = RuntimeError.new("gh failed: x")

    assert_same(original, failing_three_deep(original).root_cause)
  end

  def test_the_message_of_a_nested_error_names_each_node_once
    error = failing_three_deep(RuntimeError.new("gh failed: x"))

    assert_equal("node :a > :b > :clone failed: RuntimeError: gh failed: x", error.message)
  end

  def test_each_level_of_a_nested_error_keeps_its_node_and_cause
    original = RuntimeError.new("gh failed: x")
    outer = failing_three_deep(original)
    middle = outer.cause
    inner = middle.cause

    assert_equal(%i[a b clone], [outer.node, middle.node, inner.node])
    assert_instance_of(SmartGraph::NodeError, middle)
    assert_instance_of(SmartGraph::NodeError, inner)
    assert_same(original, inner.cause)
  end

  def test_an_error_that_a_node_raises_for_the_one_of_its_graph_is_the_root_cause
    child = SmartGraph::Graph.new { |g| g.node(:clone) { raise "gh failed: x" } }
    own = ArgumentError.new("no repository")
    wrapping = SmartGraph::Graph.new do |g|
      g.node(:fetch) do
        child.call
      rescue SmartGraph::NodeError
        raise own
      end
    end
    parent = SmartGraph::Graph.new { |g| g.node :a, wrapping }

    error = assert_raise(SmartGraph::NodeError) { parent.call }
    assert_same(own, error.root_cause)
    assert_equal(%i[a fetch], error.path)
  end
end
