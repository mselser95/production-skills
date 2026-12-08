defmodule Service.Arch do
  @moduledoc """
  The architecture rules, read from COMPILED code: the imports chunk of a module's BEAM file names every remote call
  target, so a call with no `import`, an alias or a macro expansion is seen too. The zone is the module name prefix
  (`Service.Core`, `Service.Orchestration`, `Service.Shell`). The same functions judge the real modules and the planted
  violations in `architecture/negative_test.exs`.

  Not seen: a call whose module is a variable (`mod.fun()`), which the BEAM resolves at run time. The core has none by
  rule (it is data and functions); the orchestration has exactly its two ports.
  """

  # modules a zone may call (beside its own zone); `:erlang` is judged function by function
  @pure [
    Access,
    Atom,
    Base,
    Enum,
    Integer,
    Kernel,
    Keyword,
    List,
    Map,
    MapSet,
    Range,
    String,
    Tuple,
    :binary,
    :lists,
    :maps,
    :queue,
    :unicode
  ]
  @orchestration_extra [GenServer]

  # `:erlang` functions with an effect or a hidden input: time, ids, messages, processes, the process dictionary, halts
  @erlang_effects [
    :apply,
    :exit,
    :halt,
    :make_ref,
    :monotonic_time,
    :now,
    :open_port,
    :put,
    :get,
    :erase,
    :send,
    :send_after,
    :spawn,
    :spawn_link,
    :spawn_monitor,
    :spawn_opt,
    :system_time,
    :time_offset,
    :unique_integer,
    :unregister,
    :register,
    :load_nif,
    :garbage_collect,
    :system_info,
    :system_flag,
    :process_flag,
    :process_info,
    :monitor,
    :link,
    :unlink,
    :timestamp,
    :universaltime,
    :localtime,
    :date,
    :time,
    :node,
    :nodes,
    :whereis,
    :registered,
    :start_timer,
    :cancel_timer,
    :read_timer,
    :binary_to_atom,
    :list_to_atom,
    :binary_to_existing_atom,
    :list_to_existing_atom,
    :function_exported,
    :statistics,
    :memory,
    :get_cookie,
    :ports
  ]

  # `:erlang` as the CORE may call it: an ALLOWLIST of pure BIFs. Arithmetic, bit and comparison operators, type guards,
  # term and tuple accessors, list and binary construction, `error` and `throw` (control flow, no I/O), the compiler's
  # `get_module_info` boilerplate and the deterministic `phash2`. What the core's compiled modules import today is a
  # subset (>=, +, -, byte_size, error, get_module_info). Everything else, and above all anything that reads the clock,
  # the node, a registry, the process dictionary or the atom table, or sends or spawns, is refused by omission.
  @core_erlang_pure [
    :+,
    :-,
    :*,
    :/,
    :div,
    :rem,
    :band,
    :bor,
    :bxor,
    :bnot,
    :bsl,
    :bsr,
    :==,
    :"/=",
    :"=<",
    :<,
    :>=,
    :>,
    :"=:=",
    :"=/=",
    :not,
    :and,
    :or,
    :xor,
    :++,
    :--,
    :abs,
    :min,
    :max,
    :trunc,
    :round,
    :float,
    :ceil,
    :floor,
    :element,
    :setelement,
    :tuple_size,
    :size,
    :byte_size,
    :bit_size,
    :map_size,
    :map_get,
    :length,
    :hd,
    :tl,
    :tuple_to_list,
    :list_to_tuple,
    :list_to_binary,
    :binary_to_list,
    :iolist_to_binary,
    :iolist_size,
    :integer_to_binary,
    :integer_to_list,
    :binary_to_integer,
    :float_to_binary,
    :atom_to_binary,
    :binary_part,
    :is_atom,
    :is_binary,
    :is_bitstring,
    :is_boolean,
    :is_float,
    :is_function,
    :is_integer,
    :is_list,
    :is_map,
    :is_map_key,
    :is_number,
    :is_tuple,
    :is_pid,
    :is_reference,
    :error,
    :throw,
    :get_module_info,
    :phash2
  ]

  # impure functions of otherwise pure modules: randomness, and the atom table (a program that makes atoms from data can
  # exhaust it, and `to_existing_atom` depends on which atoms the VM happens to hold)
  @impure_functions [
    {Enum, :random},
    {Enum, :shuffle},
    {Enum, :take_random},
    {String, :to_atom},
    {String, :to_existing_atom},
    {List, :to_atom},
    {List, :to_existing_atom}
  ]

  @env_readers [
    {System, :get_env},
    {System, :fetch_env},
    {System, :fetch_env!},
    {Application, :get_env},
    {Application, :fetch_env},
    {Application, :fetch_env!},
    {:os, :getenv}
  ]

  @type violation :: {module(), String.t()}

  @doc "Every remote call target (`{module, function, arity}`) of a compiled module."
  @spec imports(binary()) :: [{module(), atom(), non_neg_integer()}]
  def imports(beam) do
    {:ok, {_module, [imports: imports]}} = :beam_lib.chunks(beam, [:imports])
    imports
  end

  @spec zone(module()) :: :core | :orchestration | :shell | :other
  def zone(module) do
    case Module.split(module) do
      ["Service", "Core" | _] -> :core
      ["Service", "Orchestration" | _] -> :orchestration
      ["Service", "Shell" | _] -> :shell
      _other -> :other
    end
  end

  @doc "The violations of one compiled module: the zone rule, then the environment rule."
  @spec violations(module(), binary()) :: [violation()]
  def violations(module, beam) do
    calls = imports(beam)
    zone_violations(zone(module), module, calls) ++ env_violations(module, calls)
  end

  defp zone_violations(:core, module, calls) do
    for {m, f, a} <- calls,
        not allowed?(m, f, [Service.Core], @pure),
        do: {module, "core must not call #{inspect(m)}.#{f}/#{a}"}
  end

  defp zone_violations(:orchestration, module, calls) do
    allowed = @pure ++ @orchestration_extra

    for {m, f, a} <- calls, not allowed?(m, f, [Service.Core, Service.Orchestration], allowed) do
      {module, "orchestration must not call #{inspect(m)}.#{f}/#{a}"}
    end
  end

  defp zone_violations(_zone, _module, _calls), do: []

  defp allowed?(module, function, _zones, _modules) when {module, function} in @impure_functions, do: false
  defp allowed?(:erlang, function, [Service.Core], _modules), do: function in @core_erlang_pure
  defp allowed?(:erlang, function, _zones, _modules), do: function not in @erlang_effects
  # `rescue` and `raise` compile to exception constructors and a stacktrace read: data, not an effect
  defp allowed?(Exception, _function, _zones, _modules), do: true
  defp allowed?(Process, :info, zones, _modules), do: Service.Orchestration in zones
  # emitted by the compiler for a remote type in a typespec; no run-time effect
  defp allowed?(:elixir_erl_pass, :no_parens_remote, _zones, _modules), do: true
  # what `use GenServer` injects: the default child_spec and the "unexpected message" log of its default handle_info
  defp allowed?(Supervisor, :child_spec, zones, _modules), do: Service.Orchestration in zones
  defp allowed?(:logger, :error, zones, _modules), do: Service.Orchestration in zones

  defp allowed?(module, :exception, _zones, _modules) when is_atom(module),
    do: String.ends_with?(Atom.to_string(module), "Error")

  defp allowed?(module, _function, zones, modules) do
    module in modules or Enum.any?(zones, &under?(module, &1))
  end

  defp under?(module, zone),
    do: module == zone or String.starts_with?(Atom.to_string(module), Atom.to_string(zone) <> ".")

  defp env_violations(module, calls) do
    if module == Service.Shell.Config do
      []
    else
      for {m, f, a} <- calls,
          {m, f} in @env_readers,
          do: {module, "only Service.Shell.Config reads the environment, not #{inspect(m)}.#{f}/#{a}"}
    end
  end

  @doc "The BEAM binaries of every module of the application (never reads source)."
  @spec application_modules() :: [{module(), binary()}]
  def application_modules do
    Application.load(:service)
    {:ok, modules} = :application.get_key(:service, :modules)

    for module <- modules, zone(module) != :other do
      {_m, beam, _file} = :code.get_object_code(module)
      {module, beam}
    end
  end

  @doc "Compiles planted source, judges it, and unloads it again."
  @spec judge_source(String.t()) :: [violation()]
  def judge_source(source) do
    # the planted source is wrong on purpose: the compiler's diagnostics about it are not output
    {compiled, _diagnostics} = Code.with_diagnostics(fn -> Code.compile_string(source) end)

    for {module, beam} <- compiled, reduce: [] do
      acc ->
        found = violations(module, beam)
        :code.purge(module)
        :code.delete(module)
        acc ++ found
    end
  end
end
