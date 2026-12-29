# frozen_string_literal: true

module SmartGraph
  # What a model returns: the message for the conversation, its text, the tools it asks for, the parsed value of the
  # text, when a schema asked for one, and the tokens used and the model that answered, when the response tells them.
  Reply = Data.define(:message, :text, :tool_calls, :data, :usage, :model) do
    def initialize(message:, text:, tool_calls: [], data: nil, usage: nil, model: nil)
      super
    end
  end

  # The tokens of one call of a model. +input_tokens+ counts all of the input, also what was cached.
  # +cache_read_tokens+ and +cache_write_tokens+ are the parts of +input_tokens+ read from and written to a cache, nil
  # when the server does not tell.
  Usage = Data.define(:input_tokens, :output_tokens, :cache_read_tokens, :cache_write_tokens) do
    def initialize(input_tokens:, output_tokens:, cache_read_tokens: nil, cache_write_tokens: nil)
      super
    end
  end

  # A request of the model to run a tool. +input+ is a Hash, or the String that the model wrote if it is not a JSON
  # object.
  ToolCall = Data.define(:id, :name, :input)
end
