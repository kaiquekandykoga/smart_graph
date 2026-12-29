# frozen_string_literal: true

module SmartGraph
  # What a model returns: the message for the conversation, its text, the tools it asks for, and the parsed value of the
  # text, when a schema asked for one.
  Reply = Data.define(:message, :text, :tool_calls, :data) do
    def initialize(message:, text:, tool_calls: [], data: nil)
      super
    end
  end

  # A request of the model to run a tool. +input+ is a Hash, or the String that the model wrote if it is not a JSON
  # object.
  ToolCall = Data.define(:id, :name, :input)
end
