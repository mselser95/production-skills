defmodule Service.Core.Ledger do
  @moduledoc """
  Units ledger: an immutable value holding only the balance. Deciding an event never mutates anything and never
  performs I/O, so the rules (conservation, no overdraft, idempotency) are testable without a process. The set of ids
  already seen is NOT held here: the caller owns that index, bounded, and passes the answer in as `already_seen`.
  The balance is capped at the signed 64-bit maximum, the range of the wire format: a deposit past it is rejected.
  """

  alias Service.Core.Event

  @max_balance 9_223_372_036_854_775_807

  defstruct balance: 0

  @type t :: %__MODULE__{balance: non_neg_integer()}
  @type outcome :: :applied | :duplicate | :rejected | :invalid

  @spec empty() :: t()
  def empty, do: %__MODULE__{}

  @spec max_balance() :: pos_integer()
  def max_balance, do: @max_balance

  @doc "Decides one event against this ledger; the ledger is the same value unless the outcome is `:applied`."
  @spec decide(t(), Event.t(), boolean()) :: {outcome(), t()}
  def decide(%__MODULE__{} = ledger, %Event{} = event, already_seen) when is_boolean(already_seen) do
    cond do
      not Event.valid?(event) -> {:invalid, ledger}
      already_seen -> {:duplicate, ledger}
      true -> apply_event(ledger, event)
    end
  end

  defp apply_event(%__MODULE__{balance: balance} = ledger, %Event{kind: :deposit, amount: amount}) do
    if balance > @max_balance - amount,
      do: {:rejected, ledger},
      else: {:applied, %__MODULE__{balance: balance + amount}}
  end

  defp apply_event(%__MODULE__{balance: balance} = ledger, %Event{kind: :withdraw, amount: amount}) do
    if balance < amount, do: {:rejected, ledger}, else: {:applied, %__MODULE__{balance: balance - amount}}
  end
end
