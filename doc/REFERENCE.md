# Reference

The classes and methods that an app can use. What is not here is internal, and may change. For a guide with examples,
see [usage](USAGE.md).

- [SmartGraph::Graph](#smartgraphgraph)
- [The builder](#the-builder)
- [How a graph runs](#how-a-graph-runs)
- [SmartGraph::Step](#smartgraphstep)
- [SmartGraph.trace](#smartgraphtrace)
- [SmartGraph.trace_context](#smartgraphtrace_context)
- [SmartGraph.span](#smartgraphspan)
- [SmartGraph.annotate](#smartgraphannotate)
- [SmartGraph::Event](#smartgraphevent)
- [SmartGraph.agent](#smartgraphagent)
- [SmartGraph.ask](#smartgraphask)
- [SmartGraph::Tool](#smartgraphtool)
- [Schemas](#schemas)
- [Models](#models)
- [SmartGraph::Models::Anthropic](#smartgraphmodelsanthropic)
- [SmartGraph::Models::OpenAI](#smartgraphmodelsopenai)
- [Errors](#errors)
- [Constants](#constants)

## SmartGraph::Graph

Nodes and the edges between them, over a shared state.

### `Graph.new(name: nil, max_steps: 100) { |g| ... }`

Builds a graph. The block gets [the builder](#the-builder).

| Argument | Type | Description |
| --- | --- | --- |
| `name:` | `String`, `Symbol`, `nil` | What the events of [`SmartGraph.trace`](#smartgraphtrace) call the graph, in place of its class. |
| `max_steps:` | `Integer` | How many steps a run may take. |

Raises `InvalidGraph` when the graph is not well made, and `ArgumentError` when `max_steps` is not a positive integer, or
`name` is neither a string nor a symbol.

The graph is frozen once it is built, so one can be shared between threads, as long as its nodes can.

### `graph.call(state = {}) { |step| ... }`

Runs the graph until no node is left to run, and returns the final state: a frozen hash with the input, the
initial values of the [merges](#gmergekey-initial--old-new--) and all that the nodes wrote.

| Argument | Type | Description |
| --- | --- | --- |
| `state` | `Hash` with symbol keys | The input. It is not changed. |
| block | optional | Gets a [`Step`](#smartgraphstep) after every step. |

Raises the [errors](#errors) of a run. An error raised by the block itself, or by the
block of a `merge`, passes through as it is.

## The builder

What the block of `Graph.new` gets. A mistake raises `InvalidGraph`, always before the graph runs.

### `g.node(name, callable = nil) { |state| ... }`

Adds a node, which is either a block or an object that responds to `call(state)`. Another graph is one of those.

- `name` is a symbol, used once in the graph, and not `:finish`.
- It returns a hash with symbol keys that has what changes, or `nil`.

### `g.edge(from, *to)` and `g.edge(from) { |state| ... }`

Tells what runs after the node `from`: either the nodes in `to`, or those that the block, the router, picks.

- A router returns the name of a node, `SmartGraph::FINISH`, or an array of them. An empty array ends the path.
- A router gets the state after the whole step, with the updates of the nodes that ran in parallel.
- Several edges from one node add up: all their targets run.
- An edge can name nodes that are added later in the block.

### `g.start(name)`

Starts at this node, rather than at the first one that was added. Can be given once.

### `g.merge(key, initial:) { |old, new| ... }`

Tells how to combine a new value of `key` with the one in the state. Can be given once for each key.

The block is only called when the state already has the key. Otherwise, the value is written as it is.

`initial:` is optional, and is what the state has for the key from the start of a run. The first new value is then
combined with it.

- A `key` in the input wins, even when it is `nil`. It takes the place of the initial value, and is not combined with it.
- The graph keeps a copy, frozen with all that is in it, so runs do not share a value that can change. One that cannot be
  copied and frozen, such as a proc, raises `InvalidGraph`.
- `key` has to be a symbol.

## How a graph runs

A graph runs in steps. A step runs one or more nodes, applies their updates, and then follows their edges to find the
nodes of the next one.

**State.** Nodes get the state frozen, but not the values in it, so do not change those in place. Nodes of the same step
get the same state, and do not see the updates of each other.

**Parallel nodes.** A node that is alone in its step runs in the calling thread. Otherwise each node has its own thread,
so what they share has to be safe to use from several.

- Their updates are applied in the order in which the nodes were reached, not in the one they finished in.
- Two of them can only write the same key if it has a `merge`. Otherwise the run raises `ConflictError`.
- When one fails, the others still finish, and then its error is raised. When several fail, it is the error of the first
  one in order.
- When the calling thread is interrupted, as by `Timeout`, the threads are killed.

**Reaching a node.** A node that several nodes of a step lead to runs once. One that is reached in different steps, by
branches of different lengths, runs in each of them.

**Graphs as nodes.** The inner graph gets the whole state of the outer one, and only the keys that it wrote go back.

- For a key with a `merge` in both, only what the inner graph added goes back, so nothing is merged twice.
- For a key with a `merge` only in the inner graph, its final value goes back.
- An initial value of the inner graph is not something that it wrote, so it does not go back alone. It is only used when
  the state of the outer graph does not have the key.
- The block of `call` gets the steps of the outer graph only. [`SmartGraph.trace`](#smartgraphtrace) reaches the inner
  one too.
- Each graph counts its own steps for `max_steps`.

## SmartGraph::Step

What the block of `graph.call` gets after every step.

| Attribute | Type | Description |
| --- | --- | --- |
| `number` | `Integer` | The number of the step, from 1. |
| `updates` | `Hash` | What each node returned, by the name of the node. `{}` for a node that returned `nil`. |
| `state` | `Hash` | The whole state after the step, frozen. |

## SmartGraph.trace

### `SmartGraph.trace(hook, trace_id: nil, parent_id: nil) { ... }`

Runs the block, and returns its value. Each graph, node, model, tool and [`SmartGraph.span`](#smartgraphspan) that runs
inside it gives the hook an [`Event`](#smartgraphevent) when it starts, and another when it ends or fails.

| Argument | Type | Description |
| --- | --- | --- |
| `hook` | `#call` | Gets each event, before the run goes on. |
| `trace_id:` | `String`, `nil` | The `trace_id` of the events. Without one, a new one of 32 hexadecimal digits is made. |
| `parent_id:` | `String`, `nil` | The `parent_id` of the outermost events, to continue a trace. It needs a `trace_id`. |
| block | required | What to trace. |

Raises `ArgumentError` when the hook does not respond to `call`, an id is not a string or is empty, there is a
`parent_id` and no `trace_id`, or without a block.

**Reach.** The hook and the current parent are kept in fiber storage, which new threads and fibers inherit. Work that a
node gives to a thread that was already running, as in a thread pool, is not traced, unless it
[continues the trace](#smartgraphtrace_context). Other threads of the app are not affected.

**Models and tools.** A model is reported when an agent or [`SmartGraph.ask`](#smartgraphask) calls it, and a tool when
an agent does. Those that your own code calls directly, as with `model.call`, give no event. Neither does a tool that
the model asked for and does not exist.

**Threads.** Parallel nodes call the hook from their own threads, possibly at the same time.

**Errors of the hook.** A `StandardError` that the hook raises is printed with `warn`, and the run goes on as if it had
not happened. The next events are still sent. Other errors, such as `Interrupt`, pass through.

**Traces inside traces.** The inner hook replaces the outer one until its block is done. It is a trace of its own, with
another `trace_id`, and its first events have no parent, unless it is given the ids.

## SmartGraph.trace_context

### `SmartGraph.trace_context`

Returns a frozen hash with the `trace_id` of the current trace, and as `parent_id` the `id` of the innermost graph,
node, model, tool or span that is running, or `nil` directly inside `SmartGraph.trace`. Outside a trace it returns `nil`.

Give it to [`SmartGraph.trace`](#smartgraphtrace) to continue the trace elsewhere, as in a thread pool or a job:
`SmartGraph.trace(hook, **context) { ... }`. A context that is `nil` starts a new trace.

## SmartGraph.span

### `SmartGraph.span(name, input = nil) { ... }`

Runs the block, and returns its value. Inside [`SmartGraph.trace`](#smartgraphtrace), the hook gets an
[`Event`](#smartgraphevent) of the type `:span` when the block starts, and another when it ends or fails. Outside a trace
it only runs the block.

| Argument | Type | Description |
| --- | --- | --- |
| `name` | `String`, `Symbol` | What the events call it, as a string. |
| `input` | any | The input of the `:start` event. The block does not get it. |
| block | required | What to run. |

What runs inside the block, such as a graph, [`SmartGraph.ask`](#smartgraphask) or another span, has the span as its
parent. The parent of the span is what it runs in, or `nil` directly inside `SmartGraph.trace`.

An error of the block is raised as it is. Inside a node it becomes the `cause` of a [`NodeError`](#nodeerror), as any
other.

Raises `ArgumentError` when `name` is neither a string nor a symbol, or without a block, also outside a trace.

## SmartGraph.annotate

### `SmartGraph.annotate(**details)`

Adds details to the [`Event`](#smartgraphevent) that the hook of [`SmartGraph.trace`](#smartgraphtrace) gets when what is
running ends or fails. Returns `nil`.

| Argument | Type | Description |
| --- | --- | --- |
| `**details` | any | What to add. The gem gives the keys no meaning, that is up to the hook. |

**Several calls.** They are merged, and the last one wins when they have the same key.

**Where they go.** Only to the innermost graph, node, model, tool or span that is running. A graph gets nothing from its
nodes, but a hook can follow `parent_id`. It gets what its routers and merges, and the block of `graph.call`, add, as
they run in the graph and not in a node.

**Outside a trace.** It does nothing, and neither does it directly inside `SmartGraph.trace`, where nothing is running
yet.

**Threads.** The threads that a node starts can call it too. What they add after the node ended is ignored.

## SmartGraph::Event

What the hook of [`SmartGraph.trace`](#smartgraphtrace) gets.

| Attribute | Type | Description |
| --- | --- | --- |
| `id` | `String` | The same in the events of one run of a graph, node, model, tool or span. 16 hexadecimal digits, as the id of a span in OpenTelemetry. |
| `parent_id` | `String`, `nil` | The `id` of what it runs in. `nil` for the outermost. |
| `type` | `Symbol` | `:graph`, `:node`, `:model`, `:tool` or `:span`. |
| `name` | `Symbol`, `String` | The name of the node or of the tool. For a graph, the `name:` it was given, as a string, or else the name of its class. For a model, the name of its class. For a span, the name it was given, as a string. |
| `phase` | `Symbol` | `:start`, `:end` or `:error`. |
| `time` | `Time` | When it happened. |
| `input` | | Only in `:start`. |
| `output` | | Only in `:end`. |
| `error` | `Exception` | Only in `:error`. |
| `details` | `Hash` | What [`SmartGraph.annotate`](#smartgraphannotate) added, frozen. `{}` when there is nothing, and always in `:start`. |
| `trace_id` | `String` | The same in all events of one [`SmartGraph.trace`](#smartgraphtrace). 32 hexadecimal digits, unless one was given. |
| `duration` | `Float` | How many seconds it ran, from a clock that never goes back. `nil` in `:start`. |

The input and the output depend on the type. They are the objects of the run and not copies, so do not change them.

| Type | Input | Output |
| --- | --- | --- |
| `:graph` | The state it got. | The final state. |
| `:node` | The state. | What it returned, `{}` for `nil`. |
| `:model` | A hash with `messages`, `tools` and `system`, and `schema` when there is one. Also `model` and `options`, when the model [tells them](#trace_details). | The `Reply`, with its `usage` and `model`. |
| `:tool` | The arguments from the model. | What the block returned. |
| `:span` | The input it was given, or `nil`. | What the block returned. |

- A graph that is a node gives events of both types, with the node as the parent of the graph.
- The error of a node is a [`NodeError`](#nodeerror), with the original as its `cause`. An error of a router comes after
  its node ended, so only the graph has it.
- An agent goes on after an error of a tool, so only the tool has it.
- Every `:start` gets one `:end` or `:error`. What is left with `throw`, `break` or `return`, or is killed, as parallel
  nodes are when the calling thread is interrupted, gets an `:end` with `nil` as the output. That of a killed node can
  come after the events of its graph, or after the trace is done.

## SmartGraph.agent

### `SmartGraph.agent(model:, tools: [], system: nil, schema: nil, max_steps: 100, name: nil)`

Returns a [`Graph`](#smartgraphgraph) with two nodes, `:model` and `:tools`, that take turns until the model asks for no
tool.

| Argument | Type | Description |
| --- | --- | --- |
| `model:` | `#call` | A [model](#models), such as `SmartGraph::Models::Anthropic.new`. |
| `tools:` | `Array<Tool>` | The tools the model may ask for. |
| `system:` | `String`, `nil` | The system prompt. |
| `schema:` | `Hash`, `nil` | A [JSON schema](#schemas) that the last reply has to match. |
| `max_steps:` | `Integer` | How many steps a run may take. A turn that uses tools takes two. |
| `name:` | `String`, `Symbol`, `nil` | The name of the graph in a trace, as for [`Graph.new`](#smartgraphgraph). |

Raises `ArgumentError` when the model does not respond to `call`, when two tools have the same name, when the schema is
not a supported one, or when `name` is neither a string nor a symbol.

The state of the graph has these keys:

| Key | Description |
| --- | --- |
| `messages` | The conversation. Give it to `call`, and the result has the new messages added to it. |
| `answer` | The text of the last reply of the model. |
| `data` | Only with a `schema`: the value of the last reply, parsed and checked. `nil` while tools are asked for. |
| `tool_calls` | The tools that the model asked for and did not run yet. Empty at the end. |

The tools of a reply run one after another. A result that is a string is sent to the model as it is, and any other is
turned into JSON. An unknown tool, or a `StandardError` in a tool, does not stop the agent: the model gets the class and
the message of the error, or the name of the unknown tool, as a result marked as an error.

The state does not have the tokens that the agent used. They are in the `usage` of each reply, which
[`SmartGraph.trace`](#smartgraphtrace) gives, as [usage](USAGE.md#counting-tokens) shows.

## SmartGraph.ask

### `SmartGraph.ask(model:, messages:, tools: [], system: nil, schema: nil)`

Calls a [model](#models) once, and returns its
[`Reply`](#smartgraphreplynewmessage-text-tool_calls--data-nil-usage-nil-model-nil).
It works with any model, also one of your own, and gives the `:model` events of [`SmartGraph.trace`](#smartgraphtrace),
which `model.call` alone does not.

| Argument | Type | Description |
| --- | --- | --- |
| `model:` | `#call` | A [model](#models). |
| `messages:` | `Array<Hash>` | The conversation. |
| `tools:` | `Array<Tool>` | The tools the model may ask for. They are not run: what it asks for is in `tool_calls`. |
| `system:` | `String`, `nil` | The system prompt. |
| `schema:` | `Hash`, `nil` | A [JSON schema](#schemas) that the reply has to match. |

With a `schema`, the text of the reply is parsed and checked, whatever the model did, and the value is the `data` of the
reply. A reply that asks for tools is not checked, and has no `data`.

Raises `ArgumentError` before the model is called when it does not respond to `call`, when two tools have the same name,
or when the schema is not a supported one. Raises `InvalidReplyError` when the reply does not match the schema, and
`TypeError` when the model returns something that is not a `Reply`. The errors of the model pass through. Inside a node,
all of them become the `cause` of a [`NodeError`](#nodeerror).

## SmartGraph::Tool

A function that a model may ask to run.

### `Tool.new(name, description:, parameters: {}, required: parameters.keys) { |**arguments| ... }`

| Argument | Type | Description |
| --- | --- | --- |
| `name` | `String`, `Symbol` | The name that the model uses. |
| `description:` | `String` | Tells the model what the tool does, and when to use it. |
| `parameters:` | `Hash` | The properties of a JSON schema, by name. |
| `required:` | `Array<Symbol, String>` | The parameters that have to be given. By default, all. |
| block | required | Gets the parameters as keyword arguments, and returns the result. |

Raises `ArgumentError` without a block.

The schema is for the model, and is not checked when the tool runs. Ruby itself raises `ArgumentError` for a keyword
that is missing or unknown, but types and values are up to the block.

### `tool.call(input = {})`

Runs the block with `input`, a hash with string or symbol keys, and returns its result. Raises `ArgumentError` when
`input` is not a hash.

### `tool.name`, `tool.description`, `tool.input_schema`

The name as a string, the description, and the whole JSON schema as a hash. A model needs them to describe the tool to
its provider.

## Schemas

A JSON schema, as a hash with symbol or string keys, for `SmartGraph.agent`, `SmartGraph.ask` and the `call` of a
model. It is sent to the provider as it is, and the gem checks the reply against it. Hashes in the parsed value have
symbol keys.

| Keyword | Checked |
| --- | --- |
| `type` | One of `object`, `array`, `string`, `number`, `integer`, `boolean` and `null`, or an array of them. |
| `enum`, `const` | The value is one of these, or this one. |
| `pattern` | A string matches the regular expression, anywhere in the text. |
| `properties`, `required` | Of an object. |
| `additionalProperties` | Of an object: `true`, `false` or a schema. |
| `items` | Of an array: a schema for each item. |
| `anyOf` | The value matches at least one of the schemas. |
| `title`, `description`, `default`, `examples`, `format`, `$schema`, `$comment` | Accepted, but not checked. |

Any other keyword, such as `minimum` or `$ref`, raises `ArgumentError` before anything is sent, rather than being
ignored.

In a `pattern`, `^` and `$` match only at the ends of the text, as in JSON schema, and not at every line, as in Ruby.

A provider can support less than this, and answer with an error of its own. OpenAI gets the schema with `strict: true`.

## Models

A model is any object that responds to `call(messages:, tools:, system:)` and returns a `SmartGraph::Reply`.

| Argument | Type | Description |
| --- | --- | --- |
| `messages:` | `Array<Hash>` | The conversation so far. |
| `tools:` | `Array<Tool>` | The tools it may ask for. Empty when there are none. |
| `system:` | `String`, `nil` | The system prompt. |
| `schema:` | `Hash` | The [JSON schema](#schemas) for the reply. Only given when there is one, so a model that does not support it can leave it out. |

`SmartGraph.agent` and `SmartGraph.ask` parse and check the `text` of the reply themselves, so a model only has to
ask its provider for JSON.

The conversation has the messages given to the agent, the `message` of each reply as the model returned it, and the
results of the tools, in one message for each reply that asked for them:

```ruby
{ role: "tool", results: [{ id: "1", content: "Sunny in Tokyo", error: false }] }
```

`id` is the one of the `ToolCall`, `content` is a string, and `error` tells if the tool failed. The model has to turn
this message into what its provider takes.

When a reply is cut off or refused, raise [`IncompleteReplyError`](#incompletereplyerror) with the reason, rather than
return a part of it as the answer. An agent raises `TypeError` when the model returns something that is not a `Reply`.
Like any error of a model in an agent, it is the `cause` of a [`NodeError`](#nodeerror).

[Usage](USAGE.md#your-own-model) has a complete example.

### `trace_details`

A model can also have this method, without arguments, to tell a [trace](#smartgraphtrace) what it asks for. It returns a
hash, of which these keys are added to the input of the `:start` event:

| Key | Description |
| --- | --- |
| `model` | The id of the model that is asked. The `model` of the reply is the one that answered. |
| `options` | A hash with the settings of the call, such as `temperature`. |

Do not put a key or a client in it. It is only called inside a trace. When it raises a `StandardError`, or returns
something that is not a hash, a warning is printed, and the event goes without the two keys. So do the events of a model
without the method, such as a lambda.

`SmartGraph::Models::Anthropic` and `SmartGraph::Models::OpenAI` have it, with the options that they were given. For
Claude, these include `max_tokens`. `request_options`, which the gems take for the HTTP request, are left out, as their
headers can have a key. So is the client. Any other option is there as it was given, also one with a secret in it.

### `SmartGraph::Reply.new(message:, text:, tool_calls: [], data: nil, usage: nil, model: nil)`

| Attribute | Type | Description |
| --- | --- | --- |
| `message` | `Hash` | Added to the conversation as it is, and sent back to the model in the next call. |
| `text` | `String` | The text of the reply, which becomes the `answer` of the agent. |
| `tool_calls` | `Array<ToolCall>` | The tools to run. Without any, the agent is done. |
| `data` | | The parsed value of a call with a `schema`. `nil` without one, or when the reply asks for tools. |
| `usage` | [`Usage`](#smartgraphusagenewinput_tokens-output_tokens-cache_read_tokens-nil-cache_write_tokens-nil), `nil` | The tokens of the call. `nil` when the server does not tell both counts. |
| `model` | `String`, `nil` | The model that the response names, which can differ from the one asked for. `nil` when it names none. |

A model of your own can leave out `usage` and `model`.

### `SmartGraph::Usage.new(input_tokens:, output_tokens:, cache_read_tokens: nil, cache_write_tokens: nil)`

| Attribute | Type | Description |
| --- | --- | --- |
| `input_tokens` | `Integer` | All the tokens that were sent, also those written to a cache or read from it. |
| `output_tokens` | `Integer` | The tokens that the model wrote. |
| `cache_read_tokens` | `Integer`, `nil` | The part of `input_tokens` that was read from a cache. `nil` when the server does not tell it. |
| `cache_write_tokens` | `Integer`, `nil` | The part of `input_tokens` that was written to a cache. `nil` when the server does not tell it. |

Providers have other prices for cached tokens, so the cost of a call needs these apart from the rest of the input.

### `SmartGraph::ToolCall.new(id:, name:, input:)`

| Attribute | Type | Description |
| --- | --- | --- |
| `id` | `String` | Links the call to its result. |
| `name` | `String` | The name of the tool. |
| `input` | `Hash` | The arguments, with string or symbol keys. When the model wrote something that is not a JSON object, a model can give that text, and the agent tells the model about it. |

## SmartGraph::Models::Anthropic

Claude as a [model](#models), through the official `anthropic` gem. The gem is loaded when it is first needed, so apps
that do not use Claude do not have to install it.

### `Anthropic.new(model: "claude-opus-5-6", max_tokens: 16_000, client: nil, **options)`

| Argument | Type | Description |
| --- | --- | --- |
| `model:` | `String` | The id of the Claude model. |
| `max_tokens:` | `Integer` | The most tokens a reply can have. |
| `client:` | `Anthropic::Client`, `nil` | Your own client. By default, one that reads `ANTHROPIC_API_KEY`. |
| `**options` | | Sent to the Messages API as they are, in every call. |

An option replaces what `call` would send under the same name, as `tools`, which would hide the tools of the agent.

Raises `LoadError` when there is no `client` and the `anthropic` gem is not installed.

### `anthropic.call(messages:, tools: [], system: nil, schema: nil)`

Sends the conversation and returns a `Reply`. An agent does this for you, but it also works alone. Use
[`SmartGraph.ask`](#smartgraphask) instead to have it traced:

```ruby
SmartGraph::Models::Anthropic.new.call(messages: [{ role: "user", content: "Hello" }]).text
```

Messages go to the API as they are, except for the results of tools, so `content` can be anything that the API takes,
such as an array with images.

A [`schema`](#schemas) is sent as the `format` of `output_config`, in place of one in the options. The rest of that
option, such as `effort`, is kept. The parsed value is the `data` of the reply.

The `input_tokens` of the `usage` are the sum of `input_tokens`, `cache_creation_input_tokens` and
`cache_read_input_tokens` of the API, which counts them apart. The last two are also the `cache_write_tokens` and the
`cache_read_tokens`.

Raises `ArgumentError` for a schema that is not supported, and `InvalidReplyError` when the reply does not match it.
Raises `IncompleteReplyError` when Claude stops for any reason other than `end_turn`, `stop_sequence` or `tool_use`. The
errors of the `anthropic` gem pass through.

## SmartGraph::Models::OpenAI

OpenAI, or any server with the same Chat Completions API, as a [model](#models), through the official `openai` gem. That
includes the servers of local models, such as Ollama, LM Studio, vLLM and llama.cpp. The gem is loaded when it is first
needed.

### `OpenAI.new(model:, base_url: nil, client: nil, **options)`

| Argument | Type | Description |
| --- | --- | --- |
| `model:` | `String` | The id of the model, as the server names it. |
| `base_url:` | `String`, `nil` | The address of another server, usually ending in `/v1`. |
| `client:` | `OpenAI::Client`, `nil` | Your own client, as for a server that needs a key. By default, one that reads `OPENAI_API_KEY`. |
| `**options` | | Sent to the API as they are, in every call, also the ones that only your server knows. |

With `base_url`, the key, the organization and the project of OpenAI in the environment are not sent. The headers in
`OPENAI_CUSTOM_HEADERS` are, as the gem adds them to every request.

An option replaces what `call` would send under the same name, as `tools`, which would hide the tools of the agent.

Raises `ArgumentError` with both `base_url` and `client`, and `LoadError` when there is no `client` and the `openai` gem
is not installed.

### `openai.call(messages:, tools: [], system: nil, schema: nil)`

Sends the conversation and returns a `Reply`. The system prompt goes as the first message, and other messages as they
are, except for the results of tools. The API has no mark for a result that is an error, so the model only sees its
text.

A [`schema`](#schemas) is sent as `response_format`, in place of one in the options. The parsed value is the `data` of
the reply.

The `usage` has the `prompt_tokens` and the `completion_tokens` of the API. The `cache_read_tokens` and the
`cache_write_tokens` are the `cached_tokens` and the `cache_write_tokens` of its `prompt_tokens_details`, which not all
servers send.

Raises `ArgumentError` for a schema that is not supported, and `InvalidReplyError` when the reply does not match it.
Raises `IncompleteReplyError` when the model refuses, or stops for any reason other than `stop` or `tool_calls`. The
errors of the `openai` gem pass through.

## Errors

All are a `SmartGraph::Error`, which is a `StandardError`.

| Error | Raised when |
| --- | --- |
| `InvalidGraph` | The graph is not well made, or a router returned something that is not a node. |
| `InvalidStateError` | The input, or what a node returned, is not a hash with symbol keys. |
| `ConflictError` | Two nodes of one step wrote a key that has no `merge`. |
| `NodeError` | A node, or its router, raised an error. |
| `StepLimitError` | The graph is still running after `max_steps` steps. |
| `IncompleteReplyError` | The reply of the model is not complete, as when it refused or reached the limit of tokens. |
| `InvalidReplyError` | The reply of the model is not JSON, or does not match the schema. |

Wrong arguments to `Graph.new`, `Tool.new`, `Models::OpenAI.new`, `SmartGraph.agent` and `SmartGraph.ask` raise Ruby's
`ArgumentError`, as told above.

### `NodeError`

- `node`: the name of the node, as a symbol.
- `cause`: the error that the node raised.
- `path`: the names of the nodes from the outer graph to the one that failed, as a frozen array of symbols.
- `root_cause`: the first error down the chain of causes that is not a `NodeError`.

Any error of a graph that is a node is wrapped too, so its `cause` can be another `NodeError`. The message names the
path once, and then the root cause:

```ruby
inner = SmartGraph::Graph.new { |g| g.node(:clone) { raise "gh failed: x" } }
outer = SmartGraph::Graph.new { |g| g.node :a, inner }

begin
  outer.call
rescue SmartGraph::NodeError => e
  e.message    # => "node :a > :clone failed: RuntimeError: gh failed: x"
  e.node       # => :a
  e.path       # => [:a, :clone]
  e.cause      # => the NodeError of :clone
  e.root_cause # => #<RuntimeError: gh failed: x>
end
```

When the graph is not nested, `path` has only `node`, and `root_cause` is `cause`. The errors of a model in an agent are
the `cause` of the `NodeError` of the node `:model`.

Errors that are not a `StandardError`, such as `Interrupt`, are not wrapped.

### `IncompleteReplyError`

- `reason`: why the model stopped, as a symbol, such as `:refusal`, `:max_tokens` in Claude, or `:length` in OpenAI.
- `usage`: the [`Usage`](#models) of the call, or `nil` when it is not known.
- `model`: the name of the model that answered, or `nil` when it is not known.

Your own model raises it with `IncompleteReplyError.new(reason, usage:, model:)`, where both are optional.

### `InvalidReplyError`

- `text`: the text of the reply.
- `cause`: the `JSON::ParserError`, when the text is not JSON.
- `usage` and `model`: those of the reply, as in [`IncompleteReplyError`](#incompletereplyerror).

The message tells where the first problem is, such as
`the reply does not match the schema: $.items[0].name has to be a string`.

## Constants

- `SmartGraph::FINISH`: where a path ends, for routers and edges.
- `SmartGraph::VERSION`: the version of the gem.
