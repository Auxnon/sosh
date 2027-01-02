defmodule Sosh.Universe do
  @moduledoc """
  NIFs over one Rust universe (`native/universe`): its blocks and floating
  islands, crops that grow on world ticks, cows and sheep, furniture (and
  the blueprints left from before recipes), crafting and stations,
  airships, helpers, and what players hold. `Sosh.Sim` owns each universe
  and is the only caller of what takes one.

  Positions are `{x, y, z}` tuples in block coordinates (see `Sosh.World`),
  in a frame: `on` is 0 for the world, or a ship's id for that ship's own;
  bags are lists of `nil | {item, count}` (see `Sosh.Players`). Fallible
  calls return `:ok`, `{:ok, ...}` or `{:error, reason}`.
  """
  use Rustler, otp_app: :sosh, crate: "universe"

  def bigbang(_gx, _gy, _seed, _stage_ms, _land), do: err()

  @doc "Is it just as it was made? Ask after loading its chunks and state."
  def untouched(_u), do: err()
  def chunk_keys, do: err()

  # The wilderness (`wild.rs`, `sim/wilds.rs`): see `Sosh.Wilderness`.
  def wilderness(_seed, _stage_ms), do: err()
  def by_balloon(_u, _at), do: err()
  def over_nothing(_u, _at), do: err()
  def strike(_u, _user, _at, _foe, _bag), do: err()
  def catch_frog(_u, _user, _at, _frog, _bag), do: err()
  def eat(_u, _user, _item, _bag), do: err()
  def bag_after_death(_before, _now), do: err()

  def load_chunk(_u, _key, _blocks), do: err()
  def take_dirty(_u), do: err()
  def rle(_u, _key), do: err()
  def block(_u, _on, _pos), do: err()
  def world_of(_u, _on, _at), do: err()
  def save(_u, _now_ms), do: err()
  def map(_u), do: err()
  def restore(_u, _json), do: err()
  def set_open(_u, _open), do: err()
  def asleep(_u), do: err()
  def sleep(_u, _now_ms), do: err()
  def wake(_u, _now_ms), do: err()
  def ambient(_u, _now_ms), do: err()
  def spawn(_u, _user, _at), do: err()
  def spawn_cows(_u, _n), do: err()
  def spawn_sheep(_u, _n), do: err()
  def plant_aged(_u, _pos, _ago_ms), do: err()
  def plant(_u, _pos), do: err()
  def harvest(_u, _pos, _bag), do: err()
  def crop_at(_u, _pos), do: err()
  def dig(_u, _user, _on, _pos, _bag), do: err()
  def place(_u, _on, _pos, _item, _rot, _bag), do: err()
  def site_at(_u, _on, _pos), do: err()
  def furniture_at(_u, _on, _pos), do: err()
  def stash(_u, _at, _id, _bag, _slot), do: err()
  def take(_u, _at, _id, _slot, _bag), do: err()
  def grab(_u, _user, _at, _id, _bag), do: err()
  def pick_block(_u, _user, _at, _on, _pos), do: err()
  def pick_cow(_u, _user, _at, _id), do: err()
  def pick_player(_u, _user, _at, _who, _their_at), do: err()
  def wiggle(_u, _user), do: err()
  def use_door(_u, _user, _name, _at, _id), do: err()
  def put_down(_u, _user, _on, _pos, _rot), do: err()
  def release(_u, _user), do: err()
  def take_helm(_u, _user, _at), do: err()
  def leave_helm(_u, _user), do: err()
  def steer(_u, _user, _helm), do: err()
  def arrive(_u, _cargo, _from), do: err()
  def call_helper(_u, _user, _id), do: err()

  # Golems (`sim/golems.rs`): whose they are goes by player name, which
  # `keeper` ties a connection to; `take_golems` answers JSON for
  # `put_golems` in the universe their owner went to, or nil.
  def keeper(_u, _user, _name), do: err()
  def keeper_name(_u, _user), do: err()
  def has_keeper(_u, _name), do: err()
  def golem_owner(_u, _id), do: err()
  def wake_golem(_u, _name, _on, _pos, _item, _bag), do: err()
  def bid_golem(_u, _name, _at, _id, _follow), do: err()
  def pack_golem(_u, _name, _at, _id, _bag), do: err()
  def golem_pocket(_u, _name, _at, _id, _slot, _out, _bag), do: err()
  def take_golems(_u, _name), do: err()
  def put_golems(_u, _json, _at), do: err()
  def golems_unload(_u, _name), do: err()
  def tick(_u, _now_ms, _players), do: err()
  def drain(_u), do: err()
  def snapshot(_u), do: err()
  def catalog, do: err()
  def starter_bag, do: err()
  def bag_add(_bag, _item, _n), do: err()
  def bag_take(_bag, _item, _n), do: err()
  def bag_give(_bag, _item, _n), do: err()
  def bag_add_marbles(_bag, _n), do: err()
  def bag_arrange(_bag, _from, _to), do: err()
  def bag_split(_bag, _slot, _n, _to), do: err()
  def drop_stack(_u, _on, _pos, _bag, _slot), do: err()

  # Crafting (`native/universe/src/recipes.rs`): `craft` needs no universe
  # (hand steps, or station steps with the stations given); `craft_at`
  # finishes heavy furniture in the world, `how` nil, `{:place, on, {x, y,
  # z}, rot}` or `{:carry, on, {x, y, z}}`.
  def craft(_step, _stroke, _stations, _bag), do: err()
  def craft_at(_u, _user, _step, _stroke, _stations, _how, _bag), do: err()
  def stations_near(_u, _on, _at), do: err()
  def access(_u, _user), do: err()
  def pinned(_u, _user), do: err()
  def break_furniture(_u, _user, _on, _at, _target, _bag), do: err()
  def paint(_u, _on, _at, _id, _of, _live), do: err()
  def shrink_picture(_data, _side), do: err()
  def shear(_u, _at, _sheep, _bag), do: err()

  # Passwords (Argon2id, on dirty CPU schedulers): see `Sosh.Accounts`.
  def hash_password(_password), do: err()
  def verify_password(_password, _hash), do: err()
  def no_user_verify(_password), do: err()

  defp err, do: :erlang.nif_error(:nif_not_loaded)
end
