# smart_graph

A small Ruby SDK to build AI automation as graphs. A step is any Ruby object with a `call` method, a graph connects steps,
and a graph is itself a step. Everything else, agents included, is made of those.

## Installation

```sh
bundle add smart_graph
bundle add anthropic # only to use Claude
```

It needs Ruby 3.4 or newer, and has no runtime dependencies.

## Graphs

```ruby
require "smart_graph"

graph = SmartGraph::Graph.new do |g|
  g.node(:draft) { |state| { text: "About #{state[:topic]}", drafts: state.fetch(:drafts, 0) + 1 } }
  g.node(:review) { |state| { approved: state[:drafts] >= 2 } }

  g.edge :draft, :review
  g.edge(:review) { |state| state[:approved] ? SmartGraph::FINISH : :draft }
end

graph.call(topic: "Ruby")
# => { topic: "Ruby", text: "About Ruby", drafts: 2, approved: true }
```

- **State** is a hash with symbol keys. Nodes get it frozen, and return a hash with only what changes, or `nil`.
- **Nodes** are a block, or any object that responds to `call(state)`: `g.node :draft, Draft.new`.
- **Edges** go to one or more nodes, or have a block that picks the next node, or an array of them, from the state.
- A graph starts at its first node, or at `g.start :name`. A path ends at a node without edges, or at
  `SmartGraph::FINISH`.

Mistakes in the graph, such as an edge to a node that does not exist, raise `SmartGraph::InvalidGraph` when it is built.
A graph does not change after that, so one can be shared between threads.

### Running nodes in parallel

Nodes that are reached together run in parallel, in threads. The next step starts when all of them are done.

```ruby
graph = SmartGraph::Graph.new do |g|
  g.merge(:notes) { |old, new| old + new }

  g.node(:plan) { { notes: [] } }
  g.node(:web) { { notes: ["from the web"] } }
  g.node(:docs) { { notes: ["from the docs"] } }
  g.node(:write) { |state| { text: state[:notes].join(", ") } }

  g.edge :plan, :web, :docs
  g.edge :web, :write
  g.edge :docs, :write
end
```

`merge` tells how to combine a new value with the one in the state. Without it, the new value replaces the old one, and
two parallel nodes that write the same key raise `SmartGraph::ConflictError`.

A node that is reached by branches of different lengths runs once for each step that reaches it. To wait for a longer
branch, make that branch a graph of its own.

### Graphs inside graphs

A graph can be a node. It gets the state, and only what it wrote goes back:

```ruby
g.node :research, research_graph
```

When graphs add to the same key, as to a list, give its `merge` in each of them, the ones in between included.

Use a block to choose what goes in and out:

```ruby
g.node(:research) { |state| { notes: research_graph.call(topic: state[:topic])[:notes] } }
```

### Following a run

`call` yields after every step, for logs, progress or saving the state:

```ruby
graph.call(topic: "Ruby") do |step|
  puts "#{step.number}: #{step.updates.keys.join(", ")}" # step.state has the whole state
end
```

An error in a node raises `SmartGraph::NodeError`, with the name in `node` and the original error in `cause`. A graph that
is still running after 100 steps raises `SmartGraph::StepLimitError`; change the limit with
`SmartGraph::Graph.new(max_steps: 20)`. Every error of the gem is a `SmartGraph::Error`.

## Agents

An agent is a graph with two nodes, `model` and `tools`, that loops until the model stops asking for tools.

```ruby
weather = SmartGraph::Tool.new(
  "get_weather",
  description: "Get the current weather in a city",
  parameters: { city: { type: "string", description: "The city, as in Tokyo" } }
) { |city:| "Sunny in #{city}" }

agent = SmartGraph.agent(
  model: SmartGraph::Claude.new,
  system: "You are a concise assistant.",
  tools: [weather]
)

result = agent.call(messages: [{ role: "user", content: "How is the weather in Tokyo?" }])
result[:answer]   # the last text of the model
result[:messages] # the whole conversation, to continue it later
```

`parameters` has the properties of a JSON schema. All are required, unless `required: [:city]` names the ones that are.
An error in a tool goes back to the model, which can try again. The model chooses the arguments, so check them in tools
that do something sensitive.

### Models

`SmartGraph::Claude` uses the official `anthropic` gem, which reads `ANTHROPIC_API_KEY`:

```ruby
SmartGraph::Claude.new(model: "claude-opus-5-6", max_tokens: 16_000, output_config: { effort: "high" })
```

Other options go to the Messages API as they are, and `client:` accepts your own `Anthropic::Client`. A reply that is not
complete, as when the model refuses or reaches `max_tokens`, raises `SmartGraph::IncompleteReplyError`, with the reason in
`reason`. In an agent it is the `cause` of the `NodeError`, as with any error in a node.

A model is any object that responds to `call(messages:, tools:, system:)` and returns a `SmartGraph::Reply`, so another
provider, or a fake one for tests, is a lambda:

```ruby
model = ->(messages:, tools:, system:) do
  SmartGraph::Reply.new(message: { role: "assistant", content: "Hi" }, text: "Hi")
end
```

`message` is added to the conversation as it is. To ask for tools, give `tool_calls:` an array of
`SmartGraph::ToolCall.new(id:, name:, input:)`. Their results come in the next call as
`{ role: "tool", results: [{ id:, content:, error: }] }`.

## Development

```sh
bundle install
bundle exec rake # tests and lint
```

Merging a new version in `lib/smart_graph/version.rb` to `master` publishes the gem.

## License

[BSD-3-Clause](LICENSE)
