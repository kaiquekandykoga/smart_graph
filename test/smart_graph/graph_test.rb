# frozen_string_literal: true

require "test_helper"

class GraphTest < Test::Unit::TestCase
  def test_runs_the_nodes_along_the_edges_and_returns_the_state
    graph = SmartGraph::Graph.new do |g|
      g.node(:draft) { |state| { text: "About #{state[:topic]}" } }
      g.node(:shout) { |state| { text: state[:text].upcase } }
      g.edge :draft, :shout
    end

    assert_equal({ topic: "Ruby", text: "ABOUT RUBY" }, graph.call(topic: "Ruby"))
  end

  def test_a_router_picks_the_next_node_until_finish
    graph = SmartGraph::Graph.new do |g|
      g.node(:draft) { |state| { drafts: state.fetch(:drafts, 0) + 1 } }
      g.node(:review) { |state| { approved: state[:drafts] >= 2 } }
      g.edge :draft, :review
      g.edge(:review) { |state| state[:approved] ? SmartGraph::FINISH : :draft }
    end

    assert_equal({ drafts: 2, approved: true }, graph.call)
  end

  def test_a_node_can_be_any_object_with_call
    graph = SmartGraph::Graph.new { |g| g.node :double, ->(state) { { n: state[:n] * 2 } } }

    assert_equal({ n: 4 }, graph.call(n: 2))
  end

  def test_starts_at_the_node_given_to_start
    graph = SmartGraph::Graph.new do |g|
      g.node(:first) { { first: true } }
      g.node(:second) { { second: true } }
      g.start :second
    end

    assert_equal({ second: true }, graph.call)
  end

  def test_a_node_may_return_nil
    graph = SmartGraph::Graph.new { |g| g.node(:log) { nil } }

    assert_equal({ n: 1 }, graph.call(n: 1))
  end

  def test_nodes_get_the_state_frozen_and_the_callers_hash_is_not_changed
    input = { n: 1 }
    frozen = []
    graph = SmartGraph::Graph.new do |g|
      g.node(:first) { |state| (frozen << state.frozen?) && { n: 2 } }
      g.node(:second) { |state| (frozen << state.frozen?) && nil }
      g.edge :first, :second
    end

    assert_equal({ n: 2 }, graph.call(input))
    assert_equal([true, true], frozen)
    assert_equal({ n: 1 }, input)
    assert_false(input.frozen?)
  end

  def test_the_input_and_the_updates_have_to_be_hashes_with_symbol_keys
    graph = SmartGraph::Graph.new { |g| g.node(:bad) { |state| state[:update] } }

    assert_raise(SmartGraph::InvalidStateError) { graph.call("topic") }
    assert_raise(SmartGraph::InvalidStateError) { graph.call("topic" => "Ruby") }
    error = assert_raise(SmartGraph::InvalidStateError) { graph.call(update: "text") }
    assert_match(/node :bad/, error.message)
    assert_raise(SmartGraph::InvalidStateError) { graph.call(update: { "text" => 1 }) }
  end

  def test_a_router_that_returns_no_node_or_an_unknown_one_raises
    [nil, :nowhere, [:a, "a"]].each do |choice|
      graph = SmartGraph::Graph.new do |g|
        g.node(:a) { nil }
        g.edge(:a) { choice }
      end

      error = assert_raise(SmartGraph::InvalidGraph) { graph.call }
      assert_match(/node :a/, error.message)
    end
  end

  def test_a_router_can_return_several_nodes_or_none
    graph = SmartGraph::Graph.new do |g|
      g.node(:a) { nil }
      g.node(:b) { { b: true } }
      g.edge(:a) { |state| state[:go] ? [:b, SmartGraph::FINISH] : [] }
    end

    assert_equal({ go: true, b: true }, graph.call(go: true))
    assert_equal({ go: false }, graph.call(go: false))
  end

  def test_merge_combines_the_new_value_with_the_one_in_the_state
    calls = []
    graph = SmartGraph::Graph.new do |g|
      g.merge(:notes) do |old, new|
        calls << [old, new]
        old + new
      end
      g.node(:plan) { { notes: ["plan"] } }
      g.node(:web) { { notes: ["web"] } }
      g.edge :plan, :web
    end

    assert_equal({ notes: %w[plan web] }, graph.call)
    assert_equal([[["plan"], ["web"]]], calls)
  end

  def test_nodes_of_a_step_get_the_same_state_and_updates_apply_in_order
    seen = Queue.new
    graph = SmartGraph::Graph.new do |g|
      g.merge(:notes) { |old, new| old + new }
      g.node(:plan) { { notes: [] } }
      %i[web docs].each do |name|
        g.node(name) do |state|
          seen << state[:notes]
          { notes: [name] }
        end
      end
      g.edge :plan, :web, :docs
    end

    assert_equal({ notes: %i[web docs] }, graph.call)
    assert_equal([[], []], [seen.pop, seen.pop])
  end

  def test_nodes_that_are_reached_together_run_in_parallel
    web_started = Queue.new
    docs_started = Queue.new
    graph = SmartGraph::Graph.new do |g|
      g.node(:plan) { nil }
      g.node(:web) do
        web_started << true
        { web: docs_started.pop(timeout: 2) }
      end
      g.node(:docs) do
        docs_started << true
        { docs: web_started.pop(timeout: 2) }
      end
      g.edge :plan, :web, :docs
    end

    assert_equal({ web: true, docs: true }, graph.call)
  end

  def test_a_node_that_runs_alone_runs_in_the_calling_thread
    graph = SmartGraph::Graph.new { |g| g.node(:only) { { thread: Thread.current } } }

    assert_same(Thread.current, graph.call[:thread])
  end

  def test_nodes_of_a_step_cannot_write_the_same_key_without_merge
    graph = SmartGraph::Graph.new do |g|
      g.node(:plan) { { text: "plan" } }
      g.node(:web) { { text: "web" } }
      g.node(:docs) { { text: "docs" } }
      g.edge :plan, :web, :docs
    end

    error = assert_raise(SmartGraph::ConflictError) { graph.call }
    assert_match(/:text.*:web.*:docs/, error.message)
  end

  def test_an_error_in_a_node_raises_a_node_error_with_the_original_as_cause
    graph = SmartGraph::Graph.new { |g| g.node(:boom) { raise ArgumentError, "bad" } }

    error = assert_raise(SmartGraph::NodeError) { graph.call }
    assert_equal(:boom, error.node)
    assert_equal("node :boom failed: ArgumentError: bad", error.message)
    assert_instance_of(ArgumentError, error.cause)
  end

  def test_the_path_of_a_node_error_that_is_not_nested_is_its_node
    graph = SmartGraph::Graph.new { |g| g.node(:boom) { raise ArgumentError, "bad" } }

    path = assert_raise(SmartGraph::NodeError) { graph.call }.path
    assert_equal([:boom], path)
    assert_predicate(path, :frozen?)
  end

  def test_the_root_cause_of_a_node_error_that_is_not_nested_is_its_cause
    graph = SmartGraph::Graph.new { |g| g.node(:boom) { raise ArgumentError, "bad" } }

    error = assert_raise(SmartGraph::NodeError) { graph.call }
    assert_same(error.cause, error.root_cause)
  end

  def test_an_error_in_a_router_is_an_error_of_its_node
    graph = SmartGraph::Graph.new do |g|
      g.node(:a) { nil }
      g.edge(:a) { raise "bad" }
    end

    assert_equal(:a, assert_raise(SmartGraph::NodeError) { graph.call }.node)
  end

  def test_an_error_that_is_not_a_standard_error_passes_through
    graph = SmartGraph::Graph.new { |g| g.node(:boom) { raise NotImplementedError } }

    assert_raise(NotImplementedError) { graph.call }
  end

  def test_all_nodes_of_a_step_finish_before_the_error_of_the_first_one_is_raised
    second_failed = Queue.new
    release = Queue.new
    graph = SmartGraph::Graph.new do |g|
      g.node(:plan) { nil }
      g.node(:a) do
        second_failed.pop(timeout: 2)
        raise "a"
      end
      g.node(:b) do
        second_failed << true
        raise "b"
      end
      g.node(:c) { release.pop(timeout: 5) && nil }
      g.edge :plan, :a, :b, :c
    end

    _, stderr = capture_output do
      caller = Thread.new { assert_raise(SmartGraph::NodeError) { graph.call }.node }
      assert_nil(caller.join(0.1), "did not wait for the node that is still running")
      release << true
      assert_equal(:a, caller.value)
    end
    assert_equal("", stderr)
  end

  def test_the_threads_are_killed_when_the_caller_is_interrupted
    started = Queue.new
    threads = Queue.new
    graph = SmartGraph::Graph.new do |g|
      g.node(:plan) { nil }
      %i[a b].each do |name|
        g.node(name) do
          threads << Thread.current
          started << true
          Queue.new.pop(timeout: 5)
        end
      end
      g.edge :plan, :a, :b
    end
    caller = Thread.new do
      Thread.current.report_on_exception = false
      graph.call
    end
    2.times { assert(started.pop(timeout: 2)) }
    caller.raise(Interrupt)

    assert_raise(Interrupt) { caller.join(2) }
    2.times { assert_not_nil(threads.pop.join(2), "a node is still running") }
  end

  def test_yields_every_step_with_its_updates_and_the_state_after_it
    graph = SmartGraph::Graph.new do |g|
      g.node(:plan) { { n: 1 } }
      g.node(:web) { { web: true } }
      g.node(:docs) { nil }
      g.edge :plan, :web, :docs
    end
    steps = []

    graph.call { |step| steps << step }

    assert_equal([1, 2], steps.map(&:number))
    assert_equal([{ plan: { n: 1 } }, { web: { web: true }, docs: {} }], steps.map(&:updates))
    assert_equal([{ n: 1 }, { n: 1, web: true }], steps.map(&:state))
    assert_true(steps.all? { |step| step.state.frozen? && step.updates.frozen? })
  end

  def test_raises_when_still_running_after_max_steps
    runs = 0
    graph = SmartGraph::Graph.new(max_steps: 3) do |g|
      g.node(:again) { { n: runs += 1 } }
      g.edge :again, :again
    end

    error = assert_raise(SmartGraph::StepLimitError) { graph.call }
    assert_equal("still running after 3 steps, with :again to run next", error.message)
    assert_equal(3, runs)
  end

  def test_stops_after_100_steps_by_default
    runs = 0
    graph = SmartGraph::Graph.new do |g|
      g.node(:again) { { n: runs += 1 } }
      g.edge :again, :again
    end

    assert_raise(SmartGraph::StepLimitError) { graph.call }
    assert_equal(100, runs)
  end

  def test_a_graph_may_end_at_its_last_allowed_step
    graph = SmartGraph::Graph.new(max_steps: 1) { |g| g.node(:only) { { done: true } } }

    assert_equal({ done: true }, graph.call)
  end

  def test_max_steps_has_to_be_a_positive_integer
    [0, -1, 1.5, nil].each do |max_steps|
      assert_raise(ArgumentError) { SmartGraph::Graph.new(max_steps:) { |g| g.node(:a) { nil } } }
    end
  end

  def test_a_graph_needs_nodes
    assert_raise(SmartGraph::InvalidGraph) { SmartGraph::Graph.new }
    assert_raise(SmartGraph::InvalidGraph) { SmartGraph::Graph.new { nil } }
  end

  def test_node_names_are_symbols_used_once_and_not_finish
    assert_invalid(/twice/) { |g| 2.times { g.node(:a) { nil } } }
    assert_invalid(/Symbol/) { |g| g.node("a") { nil } }
    assert_invalid(/FINISH|:finish/) { |g| g.node(SmartGraph::FINISH) { nil } }
  end

  def assert_invalid(message, &)
    error = assert_raise(SmartGraph::InvalidGraph) { SmartGraph::Graph.new(&) }
    assert_match(message, error.message)
  end

  def test_a_node_needs_one_of_a_callable_and_a_block
    assert_invalid(/node :a/) { |g| g.node(:a) }
    assert_invalid(/node :a/) { |g| g.node(:a, -> {}) { nil } }
    assert_invalid(/call/) { |g| g.node(:a, "text") }
  end

  def test_edges_and_start_have_to_name_nodes
    assert_invalid(/:nowhere/) { |g| [g.node(:a) { nil }, g.edge(:a, :nowhere)] }
    assert_invalid(/:nowhere/) { |g| [g.node(:a) { nil }, g.edge(:nowhere, :a)] }
    assert_invalid(/:nowhere/) { |g| [g.node(:a) { nil }, g.start(:nowhere)] }
    assert_invalid(/:finish/) { |g| [g.node(:a) { nil }, g.start(SmartGraph::FINISH)] }
    assert_invalid(/:finish/) { |g| [g.node(:a) { nil }, g.edge(SmartGraph::FINISH, :a)] }
  end

  def test_edges_may_name_nodes_that_are_added_later_and_add_up
    graph = SmartGraph::Graph.new do |g|
      g.edge :a, :b, SmartGraph::FINISH
      g.edge :a, :c
      g.node(:a) { nil }
      g.node(:b) { { b: true } }
      g.node(:c) { { c: true } }
    end

    assert_equal({ b: true, c: true }, graph.call)
  end

  def test_an_edge_needs_one_of_targets_and_a_router
    assert_invalid(/edge from :a/) { |g| [g.node(:a) { nil }, g.edge(:a)] }
    assert_invalid(/edge from :a/) { |g| [g.node(:a) { nil }, g.edge(:a, :a) { :a }] }
  end

  def test_start_is_given_once
    assert_invalid(/start/) do |g|
      g.node(:a) { nil }
      2.times { g.start :a }
    end
  end

  def test_merge_needs_a_block_and_is_given_once_for_a_key
    assert_invalid(/merge of :n/) { |g| [g.node(:a) { nil }, g.merge(:n)] }
    assert_invalid(/merge of :n/) do |g|
      g.node(:a) { nil }
      2.times { g.merge(:n) { |old, _| old } }
    end
  end

  def test_a_merge_with_an_initial_value_has_it_from_the_first_node_on
    seen = []
    graph = SmartGraph::Graph.new do |g|
      g.merge(:attempts, initial: [0]) { |old, new| old + new }
      g.merge(:unwritten, initial: []) { |old, new| old + new }
      g.node(:try) { |state| (seen << state[:attempts]) && { attempts: [1] } }
      g.edge(:try) { |state| (seen << state[:unwritten]) && SmartGraph::FINISH }
    end

    assert_equal({ attempts: [0, 1], unwritten: [] }, graph.call)
    assert_equal([[0], []], seen)
  end

  def test_a_value_in_the_input_replaces_the_initial_one
    graph = SmartGraph::Graph.new do |g|
      g.merge(:list, initial: ["initial"]) { |old, new| old + new }
      g.node(:add) { { list: ["added"] } }
    end
    input = { list: ["given"] }

    assert_equal({ list: %w[given added] }, graph.call(input))
    assert_equal({ list: ["given"] }, input)
  end

  def test_nil_in_the_input_replaces_the_initial_value
    graph = SmartGraph::Graph.new do |g|
      g.merge(:n, initial: 1) { |old, new| old + new }
      g.node(:a) { nil }
    end

    assert_equal({ n: nil }, graph.call(n: nil))
  end

  def test_nil_and_false_are_initial_values
    [nil, false].each do |initial|
      graph = SmartGraph::Graph.new do |g|
        g.merge(:seen, initial:) { |old, new| [old, new] }
        g.node(:a) { |state| { had: state.key?(:seen), seen: 1 } }
      end

      assert_equal({ seen: [initial, 1], had: true }, graph.call)
    end
  end

  def test_a_merge_without_an_initial_value_leaves_the_key_out_until_it_is_written
    graph = SmartGraph::Graph.new do |g|
      g.merge(:n) { |old, new| old + new }
      g.node(:a) { |state| { had: state.key?(:n) } }
    end

    assert_equal({ had: false }, graph.call)
  end

  def test_the_graph_keeps_a_frozen_copy_of_the_initial_value
    initial = [+"a"]
    graph = SmartGraph::Graph.new do |g|
      g.merge(:list, initial:) { |old, new| old + new }
      g.node(:a) { nil }
    end

    assert_false(initial.frozen?)
    assert_false(initial.first.frozen?)
    initial.first << "b"
    initial << "c"
    assert_equal({ list: ["a"] }, graph.call)
  end

  def test_a_node_cannot_change_the_initial_value_in_place
    [->(list) { list << "b" }, ->(list) { list.first << "b" }].each do |change|
      graph = SmartGraph::Graph.new do |g|
        g.merge(:list, initial: [+"a"]) { |old, new| old + new }
        g.node(:a) { |state| change.call(state[:list]) && nil }
      end

      error = assert_raise(SmartGraph::NodeError) { graph.call }
      assert_instance_of(FrozenError, error.cause)
    end
  end

  def test_an_initial_value_that_cannot_be_copied_and_frozen_makes_the_graph_invalid
    [-> {}, Hash.new { 0 }, [1.method(:to_s)], Thread::Queue.new].each do |initial|
      assert_invalid(/initial value of :attempts cannot be copied and frozen/) do |g|
        g.node(:a) { nil }
        g.merge(:attempts, initial:) { |old, _| old }
      end
    end
  end

  def test_a_key_with_an_initial_value_has_to_be_a_symbol
    assert_invalid(/"n" has to be a Symbol/) do |g|
      g.node(:a) { nil }
      g.merge("n", initial: 0) { |old, _| old }
    end
  end

  def test_the_graph_does_not_change_after_it_is_built
    builder = nil
    graph = SmartGraph::Graph.new do |g|
      builder = g
      g.node(:a) { nil }
    end

    assert_true(graph.frozen?)
    assert_raise(FrozenError) { builder.node(:b) { nil } }
    assert_raise(FrozenError) { builder.edge(:a, :a) }
    assert_raise(FrozenError) { builder.start(:a) }
    assert_raise(FrozenError) { builder.merge(:n) { |_, new| new } }
    assert_equal({}, graph.call)
  end
end
