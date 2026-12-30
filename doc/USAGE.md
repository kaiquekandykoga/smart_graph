# Usage

A practical guide to `smart_graph`, from a first graph to an agent inside a larger flow. For every class, method and
error, see the [reference](REFERENCE.md).

- [A first graph](#a-first-graph)
- [Choosing the next node](#choosing-the-next-node)
- [Running nodes in parallel](#running-nodes-in-parallel)
- [Graphs inside graphs](#graphs-inside-graphs)
- [Following a run](#following-a-run)
- [Tracing](#tracing)
- [Handling errors](#handling-errors)
- [Agents](#agents)
- [Structured output](#structured-output)
- [Asking a model once](#asking-a-model-once)
- [Choosing a model](#choosing-a-model)
- [Agents inside graphs](#agents-inside-graphs)
- [Testing](#testing)

## A first graph

A graph has nodes, which do the work, and edges, which tell what runs next. All nodes share a state, which is a hash
with symbol keys.

```ruby
require "smart_graph"

graph = SmartGraph::Graph.new do |g|
  g.node(:clean) { |state| { text: state[:text].strip } }
  g.node(:count) { |state| { words: state[:text].split.size } }

  g.edge :clean, :count
end

graph.call(text: "  Hello from Ruby ")
# => { text: "Hello from Ruby", words: 3 }
```

A node gets the state and returns only what changes, or `nil` when nothing does. The state is frozen, so return new
values rather than changing the ones in it.

The graph starts at its first node, and ends when no node is left to run.

A node can also be any object with a `call` method, which is handy when it grows or needs its own settings:

```ruby
class Truncate
  def initialize(size) = @size = size

  def call(state) = { text: state[:text][0, @size] }
end

graph = SmartGraph::Graph.new { |g| g.node :truncate, Truncate.new(5) }

graph.call(text: "Hello from Ruby")
# => { text: "Hello" }
```

## Choosing the next node

Give `edge` a block to pick the next node from the state. Going back to an earlier node makes a loop, and
`SmartGraph::FINISH` ends the path:

```ruby
graph = SmartGraph::Graph.new do |g|
  g.node(:draft) { |state| { text: "About #{state[:topic]}", drafts: state.fetch(:drafts, 0) + 1 } }
  g.node(:review) { |state| { approved: state[:drafts] >= 2 } }

  g.edge :draft, :review
  g.edge(:review) { |state| state[:approved] ? SmartGraph::FINISH : :draft }
end

graph.call(topic: "Ruby")
# => { topic: "Ruby", text: "About Ruby", drafts: 2, approved: true }
```

When a node or a router reads what earlier rounds left, give the key a `merge` with an initial value, so that it is there
in the first round too:

```ruby
graph = SmartGraph::Graph.new do |g|
  g.merge(:attempts, initial: []) { |old, new| old + new }

  g.node(:try) { |state| { attempts: ["try #{state[:attempts].size + 1}"] } }

  g.edge(:try) { |state| state[:attempts].size < 3 ? :try : SmartGraph::FINISH }
end

graph.call
# => { attempts: ["try 1", "try 2", "try 3"] }
```

The block of `merge` tells how to combine the value in the state with a new one. A value in the input takes the place of
the initial one: `graph.call(attempts: ["try 0"])` goes on from there.

A loop that never ends is stopped after 100 steps. Change the limit with `SmartGraph::Graph.new(max_steps: 20)`.

## Running nodes in parallel

Nodes that are reached together run in parallel, in threads. The next step starts when all of them are done:

```ruby
research_graph = SmartGraph::Graph.new do |g|
  g.merge(:notes) { |old, new| old + new }

  g.node(:plan) { { notes: [] } }
  g.node(:web) { { notes: ["from the web"] } }
  g.node(:docs) { { notes: ["from the docs"] } }
  g.node(:write) { |state| { text: state[:notes].join(", ") } }

  g.edge :plan, :web, :docs
  g.edge :web, :write
  g.edge :docs, :write
end

research_graph.call(topic: "Ruby")[:text]
# => "from the web, from the docs"
```

A new value replaces the old one, unless `merge` tells how to combine them. Two parallel nodes that write the same key
need a `merge` for it. Otherwise, let each write a key of its own.

A node that is reached by branches of different lengths runs once for each step that reaches it. To wait for a longer
branch, make that branch a graph of its own.

## Graphs inside graphs

A graph has a `call` method too, so it can be a node. It gets the whole state, and what it wrote goes back:

```ruby
article_graph = SmartGraph::Graph.new do |g|
  g.node :research, research_graph
  g.node(:publish) { |state| { article: "#{state[:topic]}: #{state[:text]}" } }

  g.edge :research, :publish
end

article_graph.call(topic: "Ruby")[:article]
# => "Ruby: from the web, from the docs"
```

Use a block to choose what goes in and out:

```ruby
graph = SmartGraph::Graph.new do |g|
  g.node(:research) { |state| { notes: research_graph.call(topic: state[:topic])[:notes] } }
end

graph.call(topic: "Ruby")
# => { topic: "Ruby", notes: ["from the web", "from the docs"] }
```

When graphs add to the same key, as to a list, give its `merge` in each of them, the ones in between included.

## Following a run

Give `call` a block to run something after every step, such as a log, a progress bar or saving the state:

```ruby
research_graph.call(topic: "Ruby") do |step|
  puts "#{step.number}: #{step.updates.keys.join(", ")}" # step.state has the whole state
end
# 1: plan
# 2: web, docs
# 3: write
```

## Tracing

To see more than the steps, as how long each node takes, or what is sent to the model, run the graph inside
`SmartGraph.trace`. The hook, any object with a `call` method, gets an event when a graph, a node, a model or a tool
starts, and another when it ends or fails:

```ruby
timer = lambda do |event|
  puts "#{event.type} #{event.name}: #{event.phase} after #{event.duration.round(3)}s" unless event.phase == :start
end

SmartGraph.trace(timer) { research_graph.call(topic: "Ruby") }
# node plan: end after 0.0s
# node web: end after 0.0s
# node docs: end after 0.0s
# node write: end after 0.0s
# graph SmartGraph::Graph: end after 0.001s
```

It reaches the graphs and agents that run inside the block, however deep, but not a model that your code calls with
`model.call`. Use [`SmartGraph.ask`](#asking-a-model-once) for that. `event.parent_id` is the `id` of what the event
happened in, and `event.trace_id` is the same for all that runs in the block, which is what tools such as Langfuse and
[OpenTelemetry](#sending-traces-to-opentelemetry) need to build a tree.

Every graph is a `SmartGraph::Graph` in the events, and so is every agent. Give them a name to tell them apart:

```ruby
SmartGraph::Graph.new(name: "research") { |g| ... }
SmartGraph.agent(name: "summarizer", model:)
```

When a model starts, the input of its event also has the `model` that is asked and its `options`, which tell what a call
that fails was for:

```ruby
model = SmartGraph::Models::OpenAI.new(model: "qwen3", base_url: "http://localhost:11434/v1", temperature: 0)
hook = ->(event) { p event.input.slice(:model, :options) if event.type == :model && event.phase == :start }

SmartGraph.trace(hook) { SmartGraph.ask(model:, messages: [{ role: "user", content: "Hello" }]) }
# {model: "qwen3", options: {temperature: 0}}
```

[Your own model](#your-own-model) can tell them too.

Other work inside a node, such as a command or a request, gives no events. Put `SmartGraph.span` around it, with a name
and, if it helps, an input:

```ruby
g.node(:check_all) do |state|
  results = state[:projects].map do |project|
    SmartGraph.span("run_tests", { project: }) { run_tests(project) }
  end
  { results: }
end
```

Each project then has its own events, of the type `:span`, with what the block returned as the output, or its error. A
graph or a `SmartGraph.ask` that runs in the block has the span as its parent. Outside a trace, only the block runs.

To tell the hook something that does not belong in the state, such as a log or a failure that the node handled, use
`SmartGraph.annotate`:

```ruby
g.node(:run_tests) do |state|
  run = run_tests(state[:directory])
  SmartGraph.annotate(level: "WARNING", message: "2 tests failed", log: run.log) unless run.passed?
  { passed: run.passed? }
end
```

The event for the end of the node, or for its error, then has them in `event.details`. The keys are your own, and mean
only what the hook makes of them. In a tool, a model or a span, they go to its event instead. Outside a trace, nothing
happens.

- Parallel nodes call the hook from their own threads, so it has to be safe to use from several.
- The run waits for the hook, so do slow work, such as sending events over the network, in the background.
- An error in the hook does not stop the run, it is only printed as a warning.
- Events have the whole state and conversation. Remove what is private before sending them elsewhere.

The reference has [all that an event tells](REFERENCE.md#smartgraphevent).

### Counting tokens

When a model ends, its event has the reply, which tells the tokens that it used and the model that answered. This adds
them up for every [agent](#agents) and [`SmartGraph.ask`](#asking-a-model-once) that runs in the block:

```ruby
class TokenCounter
  attr_reader :totals

  def initialize
    @totals = Hash.new(0)
    @mutex = Mutex.new
  end

  def call(event)
    return unless event.type == :model && event.phase != :start

    reply = event.output || event.error # an error of a reply tells them too
    return unless reply.respond_to?(:usage) && reply.usage

    @mutex.synchronize do
      @totals[[reply.model, :input]] += reply.usage.input_tokens
      @totals[[reply.model, :output]] += reply.usage.output_tokens
    end
  end
end

counter = TokenCounter.new
SmartGraph.trace(counter) { agent.call(messages: [{ role: "user", content: "How is the weather in Tokyo?" }]) }
counter.totals # => { ["claude-opus-5-6", :input] => 1240, ["claude-opus-5-6", :output] => 85 }
```

`usage` is `nil` when the server does not tell it. Providers also charge for a reply that was cut off or does not match
the schema, so `IncompleteReplyError` and `InvalidReplyError` have the `usage` and the `model` as well. Other errors, as
those of the network, do not.

`input_tokens` counts all of the input. The parts of it that were read from a cache and written to one, which have other
prices, are `cache_read_tokens` and `cache_write_tokens`. Each is `nil` when the server does not tell it:

```ruby
usage = reply.usage
usage # => #<data SmartGraph::Usage input_tokens=1200, output_tokens=80, cache_read_tokens=1000, cache_write_tokens=nil>
uncached = usage.input_tokens - usage.cache_read_tokens.to_i - usage.cache_write_tokens.to_i # => 200
```

### Continuing a trace

Threads that a node starts are traced, but not those that were already running, as in a thread pool, nor a job in
another process. Give them `SmartGraph.trace_context`, and continue the trace there:

```ruby
g.node(:index) do |state|
  context = SmartGraph.trace_context # => { trace_id: "4bf9...", parent_id: "00f0..." }
  pool.post { SmartGraph.trace(hook, **context) { index_graph.call(state) } }
  nil
end
```

It is `nil` outside a trace. The `trace_id` in it is also handy in your logs, to find the trace of a line. To use an id
that your app already has, as the one of a request, give it to the trace:

```ruby
SmartGraph.trace(hook, trace_id: request_id) { graph.call(state) }
```

### Sending traces to OpenTelemetry

This hook makes a span for everything that runs, for any backend that takes OpenTelemetry. It needs the
`opentelemetry-sdk` gem, and an exporter such as `opentelemetry-exporter-otlp`:

```ruby
class OpenTelemetryHook
  def initialize(tracer = OpenTelemetry.tracer_provider.tracer("smart_graph"))
    @tracer = tracer
    @running = {}
    @mutex = Mutex.new
  end

  def call(event) = event.phase == :start ? start(event) : finish(event)

  private

  def start(event)
    # A parallel node runs in a thread of its own, where OpenTelemetry does not know the parent.
    parent, = @mutex.synchronize { @running[event.parent_id] }
    current = OpenTelemetry::Context.current
    current = OpenTelemetry::Trace.context_with_span(parent, parent_context: current) if parent
    span = @tracer.start_span("#{event.type} #{event.name}", with_parent: current, start_timestamp: event.time)
    span.set_attribute("gen_ai.request.model", event.input[:model].to_s) if event.type == :model && event.input[:model]
    # What runs inside, as a request of an instrumented HTTP client, gets this span as its parent.
    token = OpenTelemetry::Context.attach(OpenTelemetry::Trace.context_with_span(span, parent_context: current))
    @mutex.synchronize { @running[event.id] = [span, token] }
  end

  def finish(event)
    span, token = @mutex.synchronize { @running.delete(event.id) }
    OpenTelemetry::Context.detach(token)
    add_usage(span, event.output || event.error) if event.type == :model
    event.details.each { |key, value| span.set_attribute("smart_graph.#{key}", value.to_s) }
    if event.error
      span.record_exception(event.error)
      span.status = OpenTelemetry::Trace::Status.error(event.error.message)
    end
    span.finish(end_timestamp: event.time)
  end

  def add_usage(span, reply)
    return unless reply.respond_to?(:usage)

    span.set_attribute("gen_ai.response.model", reply.model) if reply.model
    return unless reply.usage

    span.set_attribute("gen_ai.usage.input_tokens", reply.usage.input_tokens)
    span.set_attribute("gen_ai.usage.output_tokens", reply.usage.output_tokens)
  end
end

SmartGraph.trace(OpenTelemetryHook.new) { graph.call(state) }
```

- The spans go inside the current one, as that of a web request, so wrap the work in a middleware or in a job.
- One hook can serve the whole app. Give the exporter a batch span processor, so that no run waits for the network.
- The ids of the spans are those of OpenTelemetry, and not `event.id` and `event.trace_id`.
- The state and the messages are not sent, but the messages of errors and the details of `SmartGraph.annotate` are.

## Handling errors

An error in a node raises `SmartGraph::NodeError`, which tells the node and keeps the original error as its cause:

```ruby
graph = SmartGraph::Graph.new do |g|
  g.node(:parse) { |state| { number: Integer(state[:text]) } }
end

begin
  graph.call(text: "ten")
rescue SmartGraph::NodeError => e
  e.node  # => :parse
  e.cause # => #<ArgumentError: invalid value for Integer(): "ten">
end
```

When graphs are nested, `e.path` has the nodes down to the one that failed, and `e.root_cause` is the original error.

To catch every error of the gem, rescue `SmartGraph::Error`. The graph does not retry a node, so do it in the node when
it makes sense:

```ruby
graph = SmartGraph::Graph.new do |g|
  g.node(:fetch) do |state|
    attempts = 0
    begin
      attempts += 1
      { body: state[:source].call }
    rescue IOError
      retry if attempts < 3
      raise
    end
  end
end
```

## Agents

An agent is a graph in which a model and its tools take turns, until the model asks for no more tools. To use Claude,
add the `anthropic` gem and set `ANTHROPIC_API_KEY`:

```ruby
weather = SmartGraph::Tool.new(
  "get_weather",
  description: "Get the current weather in a city",
  parameters: { city: { type: "string", description: "The city, as in Tokyo" } }
) { |city:| "Sunny in #{city}" }

agent = SmartGraph.agent(
  model: SmartGraph::Models::Anthropic.new,
  system: "You are a concise assistant.",
  tools: [weather]
)

result = agent.call(messages: [{ role: "user", content: "How is the weather in Tokyo?" }])
result[:answer]   # the last text of the model
result[:messages] # the whole conversation
```

### Continuing a conversation

Send the messages back, with the new one at the end:

```ruby
result = agent.call(messages: result[:messages] + [{ role: "user", content: "And in Lima?" }])
```

### Writing tools

`parameters` has the properties of a JSON schema, and the block gets them as keyword arguments. All are required, unless
`required` names the ones that are. Give the others a default in the block:

```ruby
search = SmartGraph::Tool.new(
  "search_orders",
  description: "Search the orders of the customer",
  parameters: {
    status: { type: "string", enum: %w[open shipped] },
    limit: { type: "integer", description: "How many orders to return, 10 by default" }
  },
  required: [:status]
) { |status:, limit: 10| [{ id: 1, status: }].first(limit) }
```

- Return a string, or anything that can be turned into JSON.
- An error in a tool goes back to the model, with its message, and the model can try again.
- The model chooses the arguments, so check them in tools that do something sensitive.

## Structured output

To get data rather than text, give the agent a JSON schema. The same one works with every model:

```ruby
person = {
  type: "object",
  properties: {
    name: { type: "string" },
    role: { type: "string", enum: %w[admin member] },
    email: { type: ["string", "null"], pattern: "^[^@ ]+@[^@ ]+$" }
  },
  required: %w[name role email],
  additionalProperties: false
}

extract = SmartGraph.agent(model: SmartGraph::Models::Anthropic.new, schema: person)

result = extract.call(messages: [{ role: "user", content: "Ana (ana@example.com) runs the place." }])
result[:data]   # => { name: "Ana", role: "admin", email: "ana@example.com" }
result[:answer] # the same, as the text that the model wrote
```

The schema goes to the provider, and the reply is checked against it too, as a server may ignore it. One that is not
JSON, or does not match, raises `SmartGraph::InvalidReplyError`, as the cause of a `NodeError`:

```ruby
begin
  extract.call(messages: [{ role: "user", content: "Ana runs the place." }])
rescue SmartGraph::NodeError => e
  raise unless e.root_cause.is_a?(SmartGraph::InvalidReplyError)

  e.root_cause.message # => "the reply does not match the schema: $.name has to be a string"
  e.root_cause.text    # what the model wrote
end
```

- Providers are strict about schemas. To work with all, make the outer type an object, set `additionalProperties: false`
  in every object, and require every property. One that may be missing can have the type `["string", "null"]`.
- Only a part of JSON schema can be checked, and a schema with anything else is refused at once. The reference has
  [what is supported](REFERENCE.md#schemas).
- The agent can have tools too. Only its last reply has to match.

## Asking a model once

A node that needs one reply, and no tools to run, does not need an agent. `SmartGraph.ask` calls the model once and
returns its reply:

```ruby
model = SmartGraph::Models::Anthropic.new
label = {
  type: "object",
  properties: { label: { type: "string", enum: %w[bug question] } },
  required: %w[label],
  additionalProperties: false
}

graph = SmartGraph::Graph.new do |g|
  g.node(:classify) do |state|
    reply = SmartGraph.ask(model:, messages: [{ role: "user", content: state[:text] }], schema: label)
    reply.data # => { label: "bug" }
  end
end

graph.call(text: "It crashes when I save.")[:label] # => "bug"
```

Without a schema, use `reply.text`. It takes `system:` too, and works with [your own model](#your-own-model).

`model.call` gives a reply as well, but it is not in the [trace](#tracing), and neither are its tokens.

## Choosing a model

### Anthropic

To use Claude, add the `anthropic` gem, and set `ANTHROPIC_API_KEY`:

```ruby
SmartGraph::Models::Anthropic.new(model: "claude-opus-5-6", max_tokens: 16_000, output_config: { effort: "high" })
```

Other options go to the Messages API as they are.

### OpenAI

Add the `openai` gem, set `OPENAI_API_KEY`, and give the id of a model:

```ruby
SmartGraph::Models::OpenAI.new(model: ENV.fetch("OPENAI_MODEL"))
```

Other options go to the Chat Completions API as they are.

### Local models

Ollama, LM Studio, vLLM, llama.cpp and others have an API like the one of OpenAI. Add the `openai` gem, and give the
address of the server:

```ruby
SmartGraph::Models::OpenAI.new(model: "qwen3", base_url: "http://localhost:11434/v1", temperature: 0)
```

No key is needed, and `OPENAI_API_KEY` is not sent to that server. For one that asks for a key, give a client:

```ruby
client = OpenAI::Client.new(base_url: "https://models.example.com/v1", api_key: ENV.fetch("MODELS_API_KEY"))
SmartGraph::Models::OpenAI.new(model: "qwen3", client:)
```

An agent with tools needs a model that was trained to call them, and a server that supports it. Some servers need an
option for that, as `--enable-auto-tool-choice` in vLLM, or `--jinja` in older versions of llama.cpp.

### Your own model

A model is any object that responds to `call(messages:, tools:, system:)` and returns a `SmartGraph::Reply`. This is all
it takes to use another provider:

```ruby
model = lambda do |messages:, tools:, system:|
  SmartGraph::Reply.new(message: { role: "assistant", content: "Hi" }, text: "Hi")
end

SmartGraph.agent(model:).call(messages: [{ role: "user", content: "Hello" }])[:answer]
# => "Hi"
```

A model that supports tools also has to describe them to its provider, and to send back their results. This one talks to
the server of llama.cpp with nothing but the standard library:

```ruby
require "json"
require "net/http"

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
```

It is used as any other:

```ruby
SmartGraph.agent(model: LlamaCpp.new(base_url: "http://localhost:8080"), tools: [weather])
```

Give it the address that your server listens on. It is an example to start from: `SmartGraph::Models::OpenAI` works with
llama.cpp too, as [told above](#local-models), and is the simpler choice when you can add the `openai` gem.

For [structured output](#structured-output), a model also has to take `schema:`, and send it to its provider. It is
only given when there is one, and the gem checks the reply itself, so the models above work for plain replies as they
are.

To have the model and its options in a [trace](#tracing), add a method that tells them, without any key:

```ruby
def trace_details = { model: "qwen3", options: { temperature: 0 } }
```

The reference has [what a model gets and returns](REFERENCE.md#models), tools included.

A conversation is kept in the form of its provider, so continue it with the same kind of model.

## Agents inside graphs

An agent works on `messages`, and a graph usually has other keys. A block connects them:

```ruby
writer = SmartGraph.agent(model: SmartGraph::Models::Anthropic.new, system: "Write one short paragraph.")

graph = SmartGraph::Graph.new do |g|
  g.node(:write) do |state|
    result = writer.call(messages: [{ role: "user", content: "Write about #{state[:topic]}" }])
    { text: result[:answer] }
  end
  g.node(:count) { |state| { words: state[:text].split.size } }

  g.edge :write, :count
end

graph.call(topic: "Ruby") # => { topic: "Ruby", text: "...", words: ... }
```

## Testing

Use a lambda in place of the model, so that tests are fast and never reach the network. This one asks for a tool, and
then answers with its result:

```ruby
fake = lambda do |messages:, **|
  if messages.last[:role] == "tool"
    text = messages.last[:results].first[:content]
    next SmartGraph::Reply.new(message: { role: "assistant", content: text }, text:)
  end

  SmartGraph::Reply.new(
    message: { role: "assistant", content: "" },
    text: "",
    tool_calls: [SmartGraph::ToolCall.new(id: "1", name: "get_weather", input: { city: "Tokyo" })]
  )
end

agent = SmartGraph.agent(model: fake, tools: [weather])
agent.call(messages: [{ role: "user", content: "How is the weather in Tokyo?" }])[:answer]
# => "Sunny in Tokyo"
```

Nodes and tools are callable on their own too: `weather.call(city: "Tokyo")`.
