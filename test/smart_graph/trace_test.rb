# frozen_string_literal: true

require "test_helper"

class TraceTest < Test::Unit::TestCase
  def test_the_start_and_the_end_of_a_graph
    graph = SmartGraph::Graph.new { |g| g.node(:greet) { { text: "Hi" } } }
    before = Time.now
    value, events = traced { graph.call(name: "Ada") }
    first, last = events.select { |event| event.type == :graph }

    assert_equal({ name: "Ada", text: "Hi" }, value)
    assert_equal([:start, "SmartGraph::Graph", nil, { name: "Ada" }, nil, nil],
                 [first.phase, first.name, first.parent_id, first.input, first.output, first.error])
    assert_equal([:end, "SmartGraph::Graph", nil, nil, value, nil],
                 [last.phase, last.name, last.parent_id, last.input, last.output, last.error])
    assert_match(/\A\h{16}\z/, first.id)
    assert_equal(first.id, last.id)
    assert(first.time.between?(before, last.time))
    assert(last.time.between?(first.time, Time.now))
  end

  def test_nodes_are_inside_their_graph
    graph = SmartGraph::Graph.new do |g|
      g.node(:greet) { { text: "Hi" } }
      g.node(:rest) { nil }
      g.edge :greet, :rest
    end

    _, events = traced { graph.call(name: "Ada") }
    outer = events.first
    nodes = events.select { |event| event.type == :node }

    assert_equal([%i[greet start], %i[greet end], %i[rest start], %i[rest end]],
                 nodes.map { |event| [event.name, event.phase] })
    assert_equal([outer.id], nodes.map(&:parent_id).uniq)
    assert_equal([{ name: "Ada" }, { text: "Hi" }, { name: "Ada", text: "Hi" }, {}],
                 nodes.map { |event| event.input || event.output })
    assert_equal(3, events.map(&:id).uniq.size)
  end

  def test_a_graph_as_a_node_is_inside_the_node
    child = SmartGraph::Graph.new { |g| g.node(:find) { { notes: "x" } } }
    parent = SmartGraph::Graph.new { |g| g.node :research, child }

    _, events = traced { parent.call }
    graph, node, inner, leaf = events.select { |event| event.phase == :start }

    assert_equal([%i[graph node graph node], [nil, graph.id, node.id, inner.id]],
                 [[graph, node, inner, leaf].map(&:type), [graph, node, inner, leaf].map(&:parent_id)])
    assert_equal(8, events.size)
  end

  def test_parallel_nodes_are_inside_the_graph_and_what_they_run_is_inside_them
    threads = Queue.new
    graph = parallel_graph(threads)

    _, events = traced { graph.call }
    starts = events.select { |event| event.phase == :start }
    outer = starts.first
    left, right = %i[left right].map { |name| starts.find { |event| event.name == name } }
    inner = starts.select { |event| event.type == :graph && event != outer }

    assert_equal([outer.id, outer.id], [left.parent_id, right.parent_id])
    assert_equal([left.id, right.id].sort, inner.map(&:parent_id).sort)
    starts.select { |event| event.name == :find }.each do |leaf|
      assert_includes(inner.map(&:id), leaf.parent_id)
    end
    assert_equal(2, Array.new(threads.size) { threads.pop }.uniq.size)
  end

  def test_a_named_graph_has_its_name_in_its_events
    graph = SmartGraph::Graph.new(name: "research") { |g| g.node(:greet) { nil } }

    _, events = traced { graph.call }

    assert_equal([[:start, "research"], [:end, "research"]], graph_names(events))
  end

  def test_a_symbol_name_is_a_string_in_the_events
    graph = SmartGraph::Graph.new(name: :research) { |g| g.node(:greet) { nil } }

    _, events = traced { graph.call }

    assert_equal([[:start, "research"], [:end, "research"]], graph_names(events))
  end

  def test_named_graphs_in_each_other_keep_their_names_and_the_node_its_own
    child = SmartGraph::Graph.new(name: "search") { |g| g.node(:find) { nil } }
    parent = SmartGraph::Graph.new(name: "research") { |g| g.node :look_up, child }

    _, events = traced { parent.call }
    starts = events.select { |event| event.phase == :start }

    assert_equal(["research", :look_up, "search", :find], starts.map(&:name))
  end

  def test_a_named_agent_has_its_name_in_its_events
    agent = SmartGraph.agent(model: model_that_calls("greet"), tools: [tool("greet") { "Hello" }], name: :greeter)

    _, events = traced { agent.call(messages: question) }

    assert_equal([[:start, "greeter"], [:end, "greeter"]], graph_names(events))
  end

  def test_a_name_has_to_be_a_string_or_a_symbol
    message = "name has to be a String or a Symbol, not 42"

    assert_equal(message, assert_raise(ArgumentError) { SmartGraph::Graph.new(name: 42) }.message)
    assert_equal(message, assert_raise(ArgumentError) { SmartGraph.agent(model: ->(**) {}, name: 42) }.message)
  end

  def test_changing_the_given_name_does_not_change_the_graph
    name = +"research"
    graph = SmartGraph::Graph.new(name:) { |g| g.node(:greet) { nil } }
    name << " changed"

    _, events = traced { graph.call }

    assert_equal([[:start, "research"], [:end, "research"]], graph_names(events))
    assert_false(name.frozen?)
  end

  def test_trace_needs_a_hook_that_responds_to_call_and_a_block
    assert_equal("the hook has to respond to call: nil",
                 assert_raise(ArgumentError) { SmartGraph.trace(nil) { nil } }.message)
    assert_equal("trace needs a block", assert_raise(ArgumentError) { SmartGraph.trace(->(_) {}) }.message)
  end

  def test_there_are_no_events_after_the_block_also_when_it_raised
    graph = SmartGraph::Graph.new { |g| g.node(:greet) { nil } }
    events = []
    hook = events.method(:push)

    SmartGraph.trace(hook) { graph.call }
    assert_raise(RuntimeError) { SmartGraph.trace(hook) { raise "stop" } }
    graph.call

    assert_equal(4, events.size)
  end

  def test_a_trace_inside_another_takes_its_place_until_its_block_is_done
    graph = SmartGraph::Graph.new { |g| g.node(:greet) { nil } }
    inner = nil

    _, outer = traced do
      SmartGraph::Graph.new do |g|
        g.node(:traced) { (_, inner = traced { graph.call }) && nil }
        g.node(:after) { nil }
        g.edge :traced, :after
      end.call
    end

    assert_equal([4, nil], [inner.size, inner.first.parent_id])
    assert_equal(%i[traced traced after after], outer.select { |event| event.type == :node }.map(&:name))
    assert_equal(6, outer.size)
  end

  def test_the_models_of_an_agent_are_inside_its_model_node
    replies = []
    scripted = model_that_calls("greet")
    model = ->(**request) { scripted.call(**request).tap { |reply| replies << reply } }
    agent = SmartGraph.agent(model:, system: "Be brief.", tools: [tool("greet") { "Hello" }])

    _, events = traced { agent.call(messages: question) }
    first, last = events.select { |event| event.type == :model }
    node = events.find { |event| event.name == :model }

    assert_equal(["Proc", node.id, { messages: question, tools: first.input[:tools], system: "Be brief." }],
                 [first.name, first.parent_id, first.input])
    assert_equal(["greet"], first.input[:tools].map(&:name))
    assert_equal([:end, first.id, replies.first], [last.phase, last.id, last.output])
  end

  def test_the_start_of_a_model_tells_which_model_and_its_options_and_the_model_does_not_get_them
    model = described_model({ model: "gpt-test", options: { temperature: 0 } })
    agent = SmartGraph.agent(model:, system: "Be brief.")

    _, events = traced { agent.call(messages: question) }
    start = events.find { |event| event.type == :model }

    assert_equal({ messages: question, tools: [], system: "Be brief.", model: "gpt-test", options: { temperature: 0 } },
                 start.input)
    assert_equal([%i[messages tools system]], model.requests.map(&:keys))
  end

  def test_the_start_of_a_model_of_ask_tells_which_model_also_when_the_call_raises
    model = ->(**) { raise IOError, "down" }
    model.define_singleton_method(:trace_details) { { model: "gpt-test", options: {} } }
    events = []

    assert_raise(IOError) do
      SmartGraph.trace(events.method(:push)) { SmartGraph.ask(model:, messages: question) }
    end

    assert_equal([%i[start error], { messages: question, tools: [], system: nil, model: "gpt-test", options: {} }],
                 [events.map(&:phase), events.first.input])
  end

  def test_only_the_model_and_the_options_of_the_details_are_in_the_start_event
    model = described_model({ model: "gpt-test", options: {}, messages: [], api_key: "secret" })

    _, events = traced { SmartGraph.ask(model:, messages: question) }

    assert_equal({ messages: question, tools: [], system: nil, model: "gpt-test", options: {} }, events.first.input)
  end

  def test_without_a_trace_the_model_is_not_asked_for_its_details
    asked = 0
    model = described_model { { model: (asked += 1) } }

    SmartGraph.ask(model:, messages: question)
    SmartGraph.agent(model:).call(messages: question)

    assert_equal(0, asked)
  end

  def test_a_model_that_raises_when_asked_for_its_details_is_warned_about_and_the_run_goes_on
    model = described_model { raise IOError, "not\ntoday" }

    result, events, warnings = traced_with_warnings { SmartGraph.ask(model:, messages: question) }

    assert_equal("Hi", result.text)
    assert_equal({ messages: question, tools: [], system: nil }, events.first.input)
    assert_equal("SmartGraph: the trace details of the model failed: IOError: not today\n", warnings)
  end

  def test_a_model_whose_details_are_no_hash_is_warned_about_and_the_run_goes_on
    model = described_model(nil)

    result, events, warnings = traced_with_warnings { SmartGraph.ask(model:, messages: question) }

    assert_equal("Hi", result.text)
    assert_equal({ messages: question, tools: [], system: nil }, events.first.input)
    assert_match(/\ASmartGraph: the trace details of the model failed: NoMethodError: .+\n\z/, warnings)
  end

  def test_the_usage_of_the_calls_of_an_agent_can_be_summed
    scripted = model_that_calls("greet")
    usage = SmartGraph::Usage.new(input_tokens: 3, output_tokens: 4)
    model = ->(**request) { scripted.call(**request).with(usage:) }
    agent = SmartGraph.agent(model:, tools: [tool("greet") { "Hello" }])

    _, events = traced { agent.call(messages: question) }
    ends = events.select { |event| event.type == :model && event.phase == :end }

    assert_equal([2, 6], [ends.size, ends.sum { |event| event.output.usage.input_tokens }])
  end

  def test_the_tools_of_an_agent_are_inside_its_tools_node_and_what_they_run_is_inside_them
    child = SmartGraph::Graph.new { |g| g.node(:find) { nil } }
    greet = tool("greet") { |name:| child.call && { hello: name } }
    agent = SmartGraph.agent(model: model_that_calls("greet", name: "Ada"), tools: [greet])

    _, events = traced { agent.call(messages: question) }
    start, last = events.select { |event| event.type == :tool }
    node = events.find { |event| event.name == :tools }
    graph = events.find { |event| event.type == :graph && event.parent_id == start.id }

    assert_equal(["greet", node.id, { name: "Ada" }], [start.name, start.parent_id, start.input])
    assert_equal([:end, start.id, { hello: "Ada" }], [last.phase, last.id, last.output])
    assert_not_nil(graph)
  end

  def test_a_node_that_fails_gives_an_error_as_does_its_graph_and_the_error_is_raised
    graph = SmartGraph::Graph.new { |g| g.node(:boom) { raise ArgumentError, "bad" } }
    events = []

    error = assert_raise(SmartGraph::NodeError) { SmartGraph.trace(events.method(:push)) { graph.call } }

    assert_equal([%i[graph start], %i[node start], %i[node error], %i[graph error]],
                 events.map { |event| [event.type, event.phase] })
    assert_equal([error, error], events.last(2).map(&:error))
    assert_equal("bad", error.cause.message)
    assert_equal([events[1].id, events[0].id], events.last(2).map(&:id))
  end

  def test_an_error_that_is_not_a_standard_error_gives_an_error_too
    graph = SmartGraph::Graph.new { |g| g.node(:boom) { raise NotImplementedError, "later" } }
    events = []

    error = assert_raise(NotImplementedError) { SmartGraph.trace(events.method(:push)) { graph.call } }

    assert_equal([[:node, error], [:graph, error]], events.last(2).map { |event| [event.type, event.error] })
  end

  def test_a_tool_that_fails_gives_an_error_and_the_agent_goes_on
    broken = tool("broken") { raise ArgumentError, "bad city" }
    agent = SmartGraph.agent(model: model_that_calls("broken"), tools: [broken])

    result, events = traced { agent.call(messages: question) }
    failed = events.select { |event| event.type == :tool }

    assert_equal([%i[start error], "bad city"], [failed.map(&:phase), failed.last.error.message])
    assert_equal("ArgumentError: bad city", result[:messages][2][:results].first[:content])
    assert_equal("Hi", result[:answer])
  end

  def test_an_unknown_tool_gives_no_event
    agent = SmartGraph.agent(model: model_that_calls("missing"))

    _, events = traced { agent.call(messages: question) }

    assert_empty(events.select { |event| event.type == :tool })
  end

  def test_a_model_that_returns_no_reply_gives_an_error
    agent = SmartGraph.agent(model: ->(**) { "Hi" })
    events = []

    assert_raise(SmartGraph::NodeError) do
      SmartGraph.trace(events.method(:push)) { agent.call(messages: question) }
    end
    failed = events.select { |event| event.type == :model }

    assert_equal([%i[start error], TypeError], [failed.map(&:phase), failed.last.error.class])
  end

  def test_a_hook_that_raises_is_warned_about_and_the_run_goes_on
    graph = SmartGraph::Graph.new { |g| g.node(:greet) { { text: "Hi" } } }
    phases = []
    hook = lambda do |event|
      phases << event.phase
      raise IOError, "closed\nfor good"
    end

    result = nil
    warnings = capture_warnings { result = SmartGraph.trace(hook) { graph.call } }

    assert_equal({ text: "Hi" }, result)
    assert_equal(%i[start start end end], phases)
    assert_equal("SmartGraph: the trace hook failed: IOError: closed for good\n" * 4, warnings)
  end

  def test_a_hook_that_raises_does_not_reach_the_model_as_an_error_of_the_tool
    agent = SmartGraph.agent(model: model_that_calls("greet"), tools: [tool("greet") { "Hello" }])
    hook = ->(event) { raise IOError, "closed" if event.type == :tool }

    result = nil
    capture_warnings { result = SmartGraph.trace(hook) { agent.call(messages: question) } }

    assert_equal([{ id: "1", content: "Hello", error: false }], result[:messages][2][:results])
  end

  def test_an_error_of_the_hook_that_is_not_a_standard_error_passes_through
    graph = SmartGraph::Graph.new { |g| g.node(:greet) { nil } }

    assert_raise(NotImplementedError) { SmartGraph.trace(->(_) { raise NotImplementedError }) { graph.call } }
  end

  def test_a_span_in_a_node_gives_its_start_and_end_and_returns_the_value_of_the_block
    value = nil
    graph = SmartGraph::Graph.new do |g|
      g.node(:check) { (value = SmartGraph.span("run_tests", { project: "x" }) { "passed" }) && nil }
    end

    _, events = traced { graph.call }
    first, last = events.select { |event| event.type == :span }
    node = events.find { |event| event.type == :node }

    assert_equal("passed", value)
    assert_equal([:start, "run_tests", node.id, { project: "x" }, nil],
                 [first.phase, first.name, first.parent_id, first.input, first.output])
    assert_equal([:end, "run_tests", node.id, first.id, "passed"],
                 [last.phase, last.name, last.parent_id, last.id, last.output])
  end

  def test_a_span_has_no_input_unless_given_and_keeps_its_name_as_a_frozen_string
    name = +"run_tests"

    _, events = traced do
      SmartGraph.span(name) { nil }
      SmartGraph.span(:lint) { nil }
    end
    name << " changed"

    assert_equal(%w[run_tests run_tests lint lint], events.map(&:name))
    assert_equal([nil], events.map(&:input).uniq)
    assert(events.all? { |event| event.name.frozen? })
    assert_false(name.frozen?)
  end

  def test_what_runs_in_a_span_is_inside_it_and_what_runs_after_it_is_not
    graph = SmartGraph::Graph.new { |g| g.node(:greet) { nil } }

    _, events = traced do
      SmartGraph.span("outer") do
        SmartGraph.span("first") do
          graph.call
          SmartGraph.ask(model: described_model({}), messages: question)
          SmartGraph.span("inner") { nil }
        end
        SmartGraph.span("sibling") { nil }
      end
    end
    starts = events.select { |event| event.phase == :start }
    outer, first, run, node, model, inner, sibling = starts

    assert_equal(%i[span span graph node model span span], starts.map(&:type))
    assert_equal([outer.id, first.id, run.id, first.id, first.id, outer.id],
                 [first, run, node, model, inner, sibling].map(&:parent_id))
  end

  def test_a_span_that_raises_gives_an_error_and_the_error_is_raised_as_it_is
    failure = IOError.new("down")
    events = []

    raised = assert_raise(IOError) do
      SmartGraph.trace(events.method(:push)) { SmartGraph.span("fetch") { raise failure } }
    end

    assert_same(failure, raised)
    assert_equal([%i[span start], %i[span error]], events.map { |event| [event.type, event.phase] })
    assert_same(failure, events.last.error)
  end

  def test_without_a_trace_a_span_only_runs_its_block
    assert_equal("passed", SmartGraph.span("run_tests") { "passed" })
  end

  def test_a_span_directly_inside_a_trace_has_no_parent
    _, events = traced { SmartGraph.span("run_tests") { nil } }

    assert_equal([[:start, nil], [:end, nil]], events.map { |event| [event.phase, event.parent_id] })
  end

  def test_a_span_needs_a_string_or_symbol_name_and_a_block_also_without_a_trace
    [42, nil].each do |name|
      error = assert_raise(ArgumentError) { SmartGraph.span(name) { nil } }

      assert_equal("name has to be a String or a Symbol, not #{name.inspect}", error.message)
    end
    assert_equal("span needs a block", assert_raise(ArgumentError) { SmartGraph.span("run_tests") }.message)
    assert_equal("span needs a block",
                 assert_raise(ArgumentError) { traced { SmartGraph.span("run_tests") } }.message)
  end

  def test_what_a_node_annotates_is_in_the_details_of_its_end_event_only
    value = :unset
    graph = SmartGraph::Graph.new do |g|
      g.node(:check) { (value = SmartGraph.annotate(level: "WARNING")) && nil }
    end

    result, events = traced { graph.call(name: "Ada") }

    assert_nil(value)
    assert_equal({ name: "Ada" }, result)
    assert_equal([[:graph, :start, {}], [:node, :start, {}], [:node, :end, { level: "WARNING" }], [:graph, :end, {}]],
                 events.map { |event| [event.type, event.phase, event.details] })
    assert(events.all? { |event| event.details.frozen? })
  end

  def test_annotations_of_one_run_are_merged_and_the_last_one_wins_for_a_key
    _, events = traced do
      SmartGraph.span("check") do
        SmartGraph.annotate(level: "DEFAULT", log: { lines: 1 })
        SmartGraph.annotate(level: "WARNING", log: { errors: 2 })
        SmartGraph.annotate(message: "2 tests failed")
      end
    end

    assert_equal({ level: "WARNING", log: { errors: 2 }, message: "2 tests failed" }, events.last.details)
  end

  def test_what_was_annotated_before_a_raise_is_in_the_error_event
    graph = SmartGraph::Graph.new do |g|
      g.node(:boom) do
        SmartGraph.annotate(level: "ERROR")
        raise "bad"
      end
    end
    events = []

    assert_raise(SmartGraph::NodeError) { SmartGraph.trace(events.method(:push)) { graph.call } }

    assert_equal([[:node, { level: "ERROR" }], [:graph, {}]],
                 events.last(2).map { |event| [event.type, event.details] })
    assert(events.all? { |event| event.details.frozen? })
  end

  def test_annotations_belong_to_the_innermost_of_what_is_running
    greet = tool("greet") { SmartGraph.annotate(of: "tool") && "Hello" }
    scripted = model_that_calls("greet")
    model = lambda do |**request|
      SmartGraph.annotate(of: "model")
      scripted.call(**request)
    end
    agent = SmartGraph.agent(model:, tools: [greet])
    graph = SmartGraph::Graph.new do |g|
      g.node(:check) do
        SmartGraph.annotate(before: "node")
        SmartGraph.span("run_tests") { SmartGraph.annotate(of: "span") }
        SmartGraph.ask(model: ->(**) { SmartGraph.annotate(of: "ask") || scripted.call(messages: [{ role: "tool" }]) },
                       messages: question)
        agent.call(messages: question)
        SmartGraph.annotate(after: "node")
        nil
      end
    end

    _, events = traced { graph.call }
    annotated = events.reject { |event| event.details.empty? }

    assert_equal([[:span, { of: "span" }], [:model, { of: "ask" }], [:model, { of: "model" }],
                  [:tool, { of: "tool" }], [:model, { of: "model" }], [:node, { before: "node", after: "node" }]],
                 annotated.map { |event| [event.type, event.details] })
  end

  def test_parallel_nodes_each_keep_their_own_annotations
    ready = Queue.new
    graph = SmartGraph::Graph.new do |g|
      g.node(:plan) { nil }
      %i[left right].each do |name|
        g.node(name) do
          SmartGraph.annotate(side: name)
          ready << true
          limit = Time.now + 5
          Thread.pass until ready.size == 2 || Time.now > limit
          raise "the nodes do not run in parallel" if ready.size < 2

          nil
        end
      end
      g.edge :plan, :left, :right
    end

    _, events = traced { graph.call }
    ends = events.select { |event| event.type == :node && event.phase == :end }

    assert_equal({ plan: {}, left: { side: :left }, right: { side: :right } },
                 ends.to_h { |event| [event.name, event.details] })
  end

  def test_the_threads_of_a_node_add_to_its_details_and_none_is_lost
    graph = SmartGraph::Graph.new do |g|
      g.node(:check) do
        Array.new(50) { |i| Thread.new { 20.times { |j| SmartGraph.annotate("#{i}-#{j}": i) } } }.each(&:join)
        nil
      end
    end

    _, events = traced { graph.call }
    node = events.find { |event| event.type == :node && event.phase == :end }

    assert_equal(1000, node.details.size)
  end

  def test_what_a_thread_adds_after_its_node_ended_changes_no_event
    release = Queue.new
    thread = nil
    graph = SmartGraph::Graph.new do |g|
      g.node(:check) do
        SmartGraph.annotate(level: "DEFAULT")
        thread = Thread.new { release.pop && SmartGraph.annotate(level: "ERROR", late: true) }
        nil
      end
    end

    _, events = traced { graph.call }
    release << true

    assert_not_nil(thread.join(5))
    assert_nil(thread.value)
    assert_equal([{}, {}, { level: "DEFAULT" }, {}], events.map(&:details))
  end

  def test_outside_a_trace_and_directly_inside_one_annotate_does_nothing
    assert_nil(SmartGraph.annotate(level: "WARNING"))

    value, events = traced { SmartGraph.annotate(level: "WARNING") }

    assert_nil(value)
    assert_empty(events)
  end

  def test_what_a_router_annotates_goes_to_the_event_of_the_graph
    graph = SmartGraph::Graph.new do |g|
      g.node(:check) { nil }
      g.node(:done) { nil }
      g.edge(:check) do
        SmartGraph.annotate(route: "done")
        :done
      end
    end

    _, events = traced { graph.call }

    assert_equal([[:graph, :end, { route: "done" }]],
                 events.reject { |event| event.details.empty? }.map { |e| [e.type, e.phase, e.details] })
  end

  private

  # The value of the block, and the events of what ran in it. Parallel nodes call the hook from their threads.
  def traced(&)
    queue = Queue.new
    value = SmartGraph.trace(queue.method(:push), &)
    [value, Array.new(queue.size) { queue.pop }]
  end

  def traced_with_warnings(&)
    result = events = nil
    warnings = capture_warnings { result, events = traced(&) }
    [result, events, warnings]
  end

  def graph_names(events)
    events.select { |event| event.type == :graph }.map { |event| [event.phase, event.name] }
  end

  def capture_warnings
    stderr = $stderr
    $stderr = StringIO.new
    yield
    $stderr.string
  ensure
    $stderr = stderr
  end

  # A model that answers, keeps the requests it got, and tells the given details of itself, or what the block does.
  def described_model(details = nil, &describe)
    requests = []
    model = lambda do |**request|
      requests << request
      SmartGraph::Reply.new(message: { role: "assistant", content: "Hi" }, text: "Hi", tool_calls: [])
    end
    describe ||= -> { details }
    model.define_singleton_method(:trace_details, &describe)
    model.define_singleton_method(:requests) { requests }
    model
  end

  # A model that asks once for the tool, then answers.
  def model_that_calls(name, **input)
    lambda do |messages:, **|
      calls = messages.last[:role] == "tool" ? [] : [SmartGraph::ToolCall.new(id: "1", name:, input:)]
      SmartGraph::Reply.new(message: { role: "assistant", content: "Hi" }, text: "Hi", tool_calls: calls)
    end
  end

  def tool(name, &) = SmartGraph::Tool.new(name, description: name, parameters: {}, &)

  def question = [{ role: "user", content: "Go" }]

  # Two nodes of one step, which each call a graph, and only go on once both are running.
  def parallel_graph(threads)
    child = SmartGraph::Graph.new { |g| g.node(:find) { nil } }
    ready = Queue.new
    search = lambda do |_state|
      threads << Thread.current
      ready << true
      limit = Time.now + 5
      Thread.pass until ready.size == 2 || Time.now > limit
      raise "the nodes do not run in parallel" if ready.size < 2

      child.call
      nil
    end
    SmartGraph::Graph.new do |g|
      g.node(:plan) { nil }
      g.node :left, search
      g.node :right, search
      g.edge :plan, :left, :right
    end
  end
end
