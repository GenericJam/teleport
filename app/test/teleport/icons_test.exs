defmodule Teleport.IconsTest do
  use ExUnit.Case, async: true

  alias Teleport.Icons
  alias Teleport.Icons.Svg

  defp coordinates(%{op: :path, points: points}), do: List.flatten(points)
  defp coordinates(%{op: :circle, x: x, y: y, r: r}), do: [x - r, x + r, y - r, y + r]
  defp coordinates(%{op: :rect, x: x, y: y, w: w, h: h}), do: [x, y, x + w, y + h]

  test "every icon yields ops" do
    for name <- Icons.names() do
      assert [_ | _] = Icons.ops(name, 24, :primary), "#{name} has no ops"
    end
  end

  for size <- [24, 64] do
    test "every icon stays inside a #{size} box" do
      size = unquote(size)

      for name <- Icons.names(), op <- Icons.ops(name, size, :primary), c <- coordinates(op) do
        assert c >= -0.5 and c <= size + 0.5, "#{name} #{op.op} coordinate #{c} outside #{size}"
      end
    end
  end

  test "check is the three-point polyline" do
    assert [%{op: :path, points: [[5.0, 12.0], [10.0, 17.0], [20.0, 7.0]], closed: false} = op] =
             Icons.ops(:check, 24, :primary)

    assert %{width: 2.0, cap: :round, join: :round, color: :primary} = op
  end

  test "stroke scales with the icon and can be overridden" do
    assert [%{width: 5.333}] = Icons.ops(:check, 64, :primary)
    assert [%{width: 2.4}] = Icons.ops(:check, 24, :primary, stroke: 2.4)
  end

  test "the settings gear outline is a closed, finely flattened path" do
    assert [%{op: :circle}, %{op: :path, closed: true, points: points}] =
             Icons.ops(:settings, 24, :primary)

    assert Enum.count_until(points, 101) > 100
  end

  test "phone_end is the phone rotated" do
    assert Icons.ops(:phone_end, 24, :primary) != Icons.ops(:phone, 24, :primary)
  end

  test "circles keep their centre and radius when scaled" do
    assert [%{op: :circle, x: 12.0, y: 12.0, r: 10.0} | _] = Icons.ops(:alert, 24, :primary)
    assert [%{op: :circle, x: 32.0, y: 32.0, r: 26.667} | _] = Icons.ops(:alert, 64, :primary)
  end

  test "rounded rects carry their corner radius" do
    assert [%{op: :rect, x: 4.0, y: 11.0, w: 16.0, h: 10.0, radius: 2.0} | _] =
             Icons.ops(:lock, 24, :primary)
  end

  test "the logo's connector is dashed in its 28-unit viewBox" do
    assert [_, _, %{op: :path, dash: [4.0, 4.0], points: [[22.0, 28.0], [34.0, 28.0]]}] =
             Icons.ops(:logo, 56, :primary)
  end

  test "arcs follow the circle they describe" do
    [_, %{points: points}] = Icons.ops(:user, 24, :primary)

    for [x, y] <- points do
      assert_in_delta :math.sqrt((x - 12) ** 2 + (y - 21) ** 2), 8, 0.01
    end
  end

  test "canvas wraps the ops in a sized Canvas node" do
    assert %{type: :canvas, props: %{width: 32, height: 32, draw: draw}, children: []} =
             Icons.canvas(:x, 32, :on_surface)

    assert draw == Icons.ops(:x, 32, :on_surface)
  end

  test "unsupported path commands fail at compile time" do
    assert_raise ArgumentError, ~r/unsupported path command/, fn ->
      Svg.compile(~S|<path d="M1 1B2 2"/>|)
    end

    assert_raise ArgumentError, ~r/unsupported SVG element/, fn ->
      Svg.compile(~S|<ellipse cx="1"/>|)
    end
  end

  test "compact number and flag forms parse" do
    assert Svg.parse_path("M0 0l.3-1.5.7.5") ==
             [{[{0.0, 0.0}, {0.3, -1.5}, {1.0, -1.0}], false}]

    assert [{points, false}] = Svg.parse_path("M0 0a1 1 0 110 2")
    assert List.last(points) == {0.0, 2.0}
    assert Enum.count_until(points, 6) > 5
  end
end
