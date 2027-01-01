defmodule Sosh.Character do
  @moduledoc """
  What someone looks like, as kept on their account (`users.character`)
  and drawn by every client (`client/scripts/character.lua`, the Android
  creator).

    * `height` - 0.85..1.2, the body stretched along its bones
    * `skin`, and a colour for each piece below: hex `"RRGGBB"`
    * `hair` - a head piece or `"none"`, with `hair_color`
    * `face` - a picture on the front of the head (`faces/0`, each a
      `client/faces/<name>.png`). It was once a list of sprites: a saved one
      becomes the first face
    * `top`, `bottom`, `shoes`, `hat` - clothes (`clothes/0`) or `"none"`,
      each with a `_color`. Clothes are skinned with the body's own weights,
      so they move with it
    * `hand` - an item held in the right hand, or nil

  `clean/1` takes anything and returns a valid character, filling what's
  missing from `default/0`; clients only ever get cleaned ones.
  """

  @faces ~w(smirk angry sad happy deadpan)
  @hair ~w(none short tuft bob spikes long)
  @clothes %{
    "top" => ~w(none tee jacket sweater),
    "bottom" => ~w(none pants shorts skirt),
    "shoes" => ~w(none shoes boots),
    "hat" => ~w(none cap beanie tophat)
  }
  def faces, do: @faces
  def hair, do: @hair
  def clothes, do: @clothes

  @doc "Everything a creator offers, for clients."
  def catalog do
    %{
      faces: @faces,
      hair: @hair,
      clothes: @clothes,
      height: [0.85, 1.2],
      # Android apps from before faces were pictures look for these
      heads: ["round"],
      parts: %{},
      max_face: 0
    }
  end

  def default do
    %{
      "v" => 2,
      "height" => 1.0,
      "skin" => "E8B796",
      "hair" => "short",
      "hair_color" => "4A3020",
      "face" => "smirk",
      "top" => "tee",
      "top_color" => "4F7FC0",
      "bottom" => "pants",
      "bottom_color" => "40404A",
      "shoes" => "shoes",
      "shoes_color" => "6A4A30",
      "hat" => "none",
      "hat_color" => "C04040",
      "hand" => nil
    }
  end

  @doc "A valid character from anything, keeping what's valid in `c`."
  def clean(c) when is_map(c) do
    d = default()
    c = Map.new(c, fn {k, v} -> {to_string(k), v} end)

    %{
      "v" => 2,
      "height" => num(c["height"], 0.85, 1.2, d["height"]),
      "skin" => color(c["skin"], d["skin"]),
      "hair" => one_of(c["hair"], @hair, d["hair"]),
      "hair_color" => color(c["hair_color"], d["hair_color"]),
      "face" => one_of(c["face"], @faces, d["face"]),
      "hand" => hand(c["hand"])
    }
    |> Map.merge(
      Map.new(@clothes, fn {slot, options} -> {slot, one_of(c[slot], options, d[slot])} end)
    )
    |> Map.merge(
      Map.new(Map.keys(@clothes), fn slot ->
        k = slot <> "_color"
        {k, color(c[k], d[k])}
      end)
    )
  end

  def clean(_), do: default()

  defp hand(item) when is_binary(item) and byte_size(item) <= 32, do: item
  defp hand(_), do: nil

  defp num(v, lo, hi, _) when is_number(v), do: (v * 1.0) |> max(lo) |> min(hi) |> Float.round(3)
  defp num(_, _, _, d), do: d

  defp one_of(v, options, d), do: if(v in options, do: v, else: d)

  defp color(v, d) when is_binary(v) do
    v = String.trim_leading(v, "#") |> String.upcase()
    if String.match?(v, ~r/^[0-9A-F]{6}$/), do: v, else: d
  end

  defp color(_, d), do: d
end
