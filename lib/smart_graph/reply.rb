# frozen_string_literal: true

module SmartGraph
  # What a model returns: the message for the conversation, its text, and the tools it asks for.
  Reply = Data.define(:message, :text, :tool_calls) do
    def initialize(message:, text:, tool_calls: [])
      super
    end
  end

  # A request of the model to run a tool.
  ToolCall = Data.define(:id, :name, :input)
end
