# smart_graph

A small Ruby SDK to build AI automation as graphs. A step is any Ruby object with a `call` method, a graph connects steps,
and a graph is itself a step. Everything else, agents included, is made of those.

## Installation

```sh
bundle add smart_graph
bundle add anthropic # only to use Claude
```

It needs Ruby 3.4 or newer, and has no runtime dependencies.

## Example

An agent that uses Claude, with `ANTHROPIC_API_KEY` set, and a tool:

```ruby
require "smart_graph"

weather = SmartGraph::Tool.new(
  "get_weather",
  description: "Get the current weather in a city",
  parameters: { city: { type: "string", description: "The city, as in Tokyo" } }
) { |city:| "Sunny in #{city}" }

agent = SmartGraph.agent(model: SmartGraph::Claude.new, tools: [weather])

agent.call(messages: [{ role: "user", content: "How is the weather in Tokyo?" }])[:answer]
```

## Documentation

- [Usage](doc/USAGE.md): a practical guide to graphs, agents, tools and testing.
- [Reference](doc/REFERENCE.md): every class, method and error, in depth.

## Development

```sh
bundle install
bundle exec rake # tests and lint
```

Merging a new version in `lib/smart_graph/version.rb` to `master` publishes the gem.

## License

[BSD-3-Clause](LICENSE)
