# frozen_string_literal: true

module SmartGraph
  # What Graph#call yields after every step: its number, from 1, the updates by node name, and the state after it.
  Step = Data.define(:number, :updates, :state)
end
