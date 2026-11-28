defmodule Teleport.Route do
  @moduledoc """
  Which path a connected call's packets take, from the engine's statistics
  (`MobWebrtc.get_stats/1`, `ex_webrtc`'s map): the nominated candidate pair
  that succeeded, and its two candidates' types.

    * `:relayed`: either side's candidate is a TURN relay. The relay forwards
      encrypted packets it can't read.
    * `:local`: both candidates are host candidates (the same network).
    * `:direct`: anything else (NAT traversal through STUN).
    * `nil`: no pair has been selected yet, or its candidates can't be told.

  `ex_ice` gives each local candidate a fresh id every time it reports one
  (`CandidateBase.to_candidate/1` builds a new `ExICE.Candidate`), so a
  pair's `local_candidate_id` never names a local candidate in the same
  stats. The local candidate is found by priority instead: a pair's priority
  is a function of its two candidates' (RFC 8445 §6.1.2.3), whichever side
  controls.
  """

  import Bitwise

  @type t :: :direct | :local | :relayed | nil

  @spec from_stats(map()) :: t()
  def from_stats(stats) when is_map(stats) do
    entries = Map.values(stats)
    locals = for %{type: :local_candidate} = c <- entries, do: c
    remotes = for %{type: :remote_candidate, id: id} = c <- entries, into: %{}, do: {id, c}

    with %{} = pair <- selected_pair(entries),
         %{candidate_type: remote} = remote_candidate <- remotes[pair.remote_candidate_id],
         %{candidate_type: local} <- local_candidate(pair, remote_candidate, locals) do
      classify(local, remote)
    else
      _ -> nil
    end
  end

  def from_stats(_stats), do: nil

  # The controlling side marks the pair it nominated; the controlled side's
  # stats may not, and then the highest-priority valid pair is the one ICE
  # settles on.
  defp selected_pair(entries) do
    pairs = for %{type: :candidate_pair, state: :succeeded} = p <- entries, do: p

    case Enum.filter(pairs, & &1[:nominated]) do
      [] -> pairs |> Enum.filter(& &1[:valid]) |> Enum.max_by(& &1[:priority], fn -> nil end)
      nominated -> Enum.max_by(nominated, & &1[:priority])
    end
  end

  defp local_candidate(pair, remote, locals) do
    Enum.find(locals, &(&1.id == pair.local_candidate_id)) ||
      Enum.find(locals, fn local ->
        is_integer(local[:priority]) and is_integer(remote[:priority]) and
          pair.priority in [
            pair_priority(local.priority, remote.priority),
            pair_priority(remote.priority, local.priority)
          ]
      end)
  end

  # RFC 8445 §6.1.2.3: G is the controlling agent's candidate priority.
  defp pair_priority(g, d), do: (min(g, d) <<< 32) + 2 * max(g, d) + if(g > d, do: 1, else: 0)

  defp classify(local, remote) when :relay in [local, remote], do: :relayed
  defp classify(:host, :host), do: :local
  defp classify(_local, _remote), do: :direct
end
