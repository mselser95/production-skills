defmodule Service.Orchestration.SeenWindow do
  @moduledoc """
  The idempotency index: the ids of the most recent `capacity` applied events, a bounded FIFO. Insertion is O(1)
  amortised; when the window is full the oldest id is forgotten, so a retry older than the window is treated as a new
  event. Size the window above your clients' maximum retry horizon (events per retry horizon, not seconds).
  A value, not a process: the single writer (`Service.Orchestration.LedgerServer`) owns it.
  """

  @enforce_keys [:capacity]
  defstruct capacity: 1, order: :queue.new(), ids: MapSet.new()

  @type t :: %__MODULE__{capacity: pos_integer(), order: :queue.queue(String.t()), ids: MapSet.t(String.t())}

  @spec new(pos_integer()) :: t()
  def new(capacity) when is_integer(capacity) and capacity >= 1, do: %__MODULE__{capacity: capacity}

  def new(_capacity), do: raise(ArgumentError, "the idempotency window must hold at least one id")

  @spec member?(t(), String.t()) :: boolean()
  def member?(%__MODULE__{ids: ids}, id), do: MapSet.member?(ids, id)

  @spec add(t(), String.t()) :: t()
  def add(%__MODULE__{} = window, id) do
    if MapSet.member?(window.ids, id) do
      window
    else
      grown = %{window | order: :queue.in(id, window.order), ids: MapSet.put(window.ids, id)}
      if MapSet.size(grown.ids) > grown.capacity, do: evict(grown), else: grown
    end
  end

  @doc """
  Adds an id the way the journal's replay sees it: an id already in the window moves to the back (the position of its
  LAST occurrence), where `add/2` leaves a member where it is. Only recovery uses it; O(n) for a re-seen id, O(1) otherwise.
  """
  @spec replay(t(), String.t()) :: t()
  def replay(%__MODULE__{} = window, id) do
    if MapSet.member?(window.ids, id) do
      add(
        %{window | order: :queue.filter(&(&1 != id), window.order), ids: MapSet.delete(window.ids, id)},
        id
      )
    else
      add(window, id)
    end
  end

  @spec size(t()) :: non_neg_integer()
  def size(%__MODULE__{ids: ids}), do: MapSet.size(ids)

  defp evict(%__MODULE__{order: order, ids: ids} = window) do
    {{:value, oldest}, rest} = :queue.out(order)
    %{window | order: rest, ids: MapSet.delete(ids, oldest)}
  end
end
