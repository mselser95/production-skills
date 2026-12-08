defmodule Service.Core.Event do
  @moduledoc """
  One ledger command with a caller-chosen id: the id makes a re-delivery harmless.
  An event is admissible when its id is a bounded non-empty binary and its amount a positive integer.
  """

  @max_id_length 64

  @enforce_keys [:id, :kind, :amount]
  defstruct [:id, :kind, :amount]

  @type kind :: :deposit | :withdraw
  @type t :: %__MODULE__{id: String.t(), kind: kind(), amount: integer()}

  @spec max_id_length() :: pos_integer()
  def max_id_length, do: @max_id_length

  @spec valid?(term()) :: boolean()
  def valid?(%__MODULE__{id: id, kind: kind, amount: amount})
      when is_binary(id) and kind in [:deposit, :withdraw] and is_integer(amount) do
    id != "" and byte_size(id) <= @max_id_length and amount > 0
  end

  def valid?(_other), do: false
end
