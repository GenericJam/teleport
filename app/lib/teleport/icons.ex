defmodule Teleport.Icons.Svg do
  @moduledoc false
  # Compile-time SVG → polyline converter backing `Teleport.Icons`. Only the
  # subset the icon set uses is accepted; anything else raises so a typo in an
  # icon source fails the build instead of rendering a broken glyph.

  # Max distance (viewBox units) between a flattened curve and the true curve.
  # 0.025 of a 24-unit box is ~0.07 px at 64 px, below what a 2-unit stroke shows.
  @tolerance 0.025

  @element_attrs %{
    "circle" => ~w(cx cy r),
    "rect" => ~w(x y width height rx ry),
    "path" => ~w(d stroke-dasharray)
  }

  @command_chars ~c"MmLlHhVvCcSsQqTtAaZz"
  @number_chars ~c"+-.0123456789"
  @number_re ~r/\A[+-]?(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?/

  @type point :: {float(), float()}
  @type shape ::
          {:circle, float(), float(), float()}
          | {:rect, float(), float(), float(), float(), float()}
          | {:path, [point()], boolean(), [float()] | nil}

  @spec compile(String.t()) :: [shape()]
  def compile(markup) do
    element_re = ~r/<(\w+)((?:\s+[\w-]+="[^"]*")*)\s*\/>/
    leftover = markup |> String.replace(element_re, "") |> String.trim()

    if leftover != "" do
      raise ArgumentError, "unparseable SVG markup: #{inspect(leftover)}"
    end

    element_re
    |> Regex.scan(markup, capture: :all_but_first)
    |> Enum.flat_map(fn [tag, attr_src] -> element(tag, attributes(tag, attr_src)) end)
  end

  @doc """
  Rotates shapes about the viewBox centre, then shrinks them about the centre
  if the rotated ink would leave the box: the mockup's CSS rotation is free to
  overflow the element, but a native canvas may clip at its bounds.
  """
  @spec rotate([shape()], number(), number()) :: [shape()]
  def rotate(shapes, degrees, viewbox) do
    c = viewbox / 2
    rad = degrees * :math.pi() / 180
    {cos, sin} = {:math.cos(rad), :math.sin(rad)}

    rotated =
      map_points(shapes, fn {x, y} ->
        {dx, dy} = {x - c, y - c}
        {c + dx * cos - dy * sin, c + dx * sin + dy * cos}
      end)

    # Leaves room for half of the default 2-unit stroke.
    limit = c - 1
    extent = rotated |> Enum.map(&extent(&1, c)) |> Enum.max()

    if extent > limit do
      k = limit / extent
      rotated |> map_points(fn {x, y} -> {c + (x - c) * k, c + (y - c) * k} end) |> scale_radii(k)
    else
      rotated
    end
  end

  defp map_points(shapes, fun) do
    Enum.map(shapes, fn
      {:circle, cx, cy, r} ->
        {x, y} = fun.({cx, cy})
        {:circle, round4(x), round4(y), r}

      {:path, points, closed, dash} ->
        {:path, Enum.map(points, &round_point(fun.(&1))), closed, dash}

      {:rect, _, _, _, _, _} ->
        raise ArgumentError, "transforming a rect is unsupported; draw it as a path"
    end)
  end

  defp scale_radii(shapes, k) do
    Enum.map(shapes, fn
      {:circle, x, y, r} -> {:circle, x, y, round4(r * k)}
      other -> other
    end)
  end

  defp extent({:circle, x, y, r}, c), do: max(abs(x - c), abs(y - c)) + r

  defp extent({:path, points, _, _}, c),
    do: points |> Enum.map(fn {x, y} -> max(abs(x - c), abs(y - c)) end) |> Enum.max()

  # ── Elements ───────────────────────────────────────────────────────────

  defp attributes(tag, src) do
    allowed =
      Map.get(@element_attrs, tag) || raise ArgumentError, "unsupported SVG element <#{tag}>"

    ~r/([\w-]+)="([^"]*)"/
    |> Regex.scan(src, capture: :all_but_first)
    |> Map.new(fn [name, value] ->
      if name not in allowed do
        raise ArgumentError, "unsupported attribute #{name} on <#{tag}>"
      end

      {name, value}
    end)
  end

  defp element("circle", a), do: [{:circle, num(a, "cx"), num(a, "cy"), num(a, "r")}]

  defp element("rect", a) do
    radius = num(a, "rx", num(a, "ry", 0.0))
    [{:rect, num(a, "x", 0.0), num(a, "y", 0.0), num(a, "width"), num(a, "height"), radius}]
  end

  defp element("path", a) do
    d = Map.get(a, "d") || raise ArgumentError, "<path> without d"
    dash = a |> Map.get("stroke-dasharray") |> dash_array()

    for {points, closed} <- parse_path(d), do: {:path, points, closed, dash}
  end

  defp dash_array(nil), do: nil

  defp dash_array(src) do
    src
    |> String.split([" ", ","], trim: true)
    |> Enum.map(&parse_number!/1)
  end

  defp num(attrs, name) do
    case Map.fetch(attrs, name) do
      {:ok, value} -> parse_number!(value)
      :error -> raise ArgumentError, "missing attribute #{name}"
    end
  end

  defp num(attrs, name, default) do
    case Map.fetch(attrs, name) do
      {:ok, value} -> parse_number!(value)
      :error -> default
    end
  end

  defp parse_number!(src) do
    case read_number(String.trim(src)) do
      {n, ""} -> n
      _ -> raise ArgumentError, "invalid number #{inspect(src)}"
    end
  end

  # ── Path data tokenizer ────────────────────────────────────────────────

  @doc "Parses SVG path data into `{points, closed?}` polylines, one per subpath."
  @spec parse_path(String.t()) :: [{[point()], boolean()}]
  def parse_path(d) do
    d
    |> tokenize(nil, [])
    |> Enum.reduce(%{cur: {0.0, 0.0}, start: {0.0, 0.0}, pts: [], subs: [], ctrl: nil}, &step/2)
    |> flush(false)
    |> Map.fetch!(:subs)
    |> Enum.reverse()
  end

  defp tokenize(src, prev, acc) do
    case skip_separators(src) do
      "" ->
        Enum.reverse(acc)

      <<c, rest::binary>> when c in @command_chars ->
        {args, rest} = read_args(rest, arg_kinds(c))
        tokenize(rest, c, [{c, args} | acc])

      <<c, _::binary>> = rest when c in @number_chars and prev not in [nil, ?Z, ?z] ->
        cmd = repeat_command(prev)
        {args, rest} = read_args(rest, arg_kinds(cmd))
        tokenize(rest, cmd, [{cmd, args} | acc])

      rest ->
        raise ArgumentError, "unsupported path command at #{inspect(rest)}"
    end
  end

  defp repeat_command(?M), do: ?L
  defp repeat_command(?m), do: ?l
  defp repeat_command(c), do: c

  defp arg_kinds(c) do
    case String.upcase(<<c>>) do
      "Z" -> []
      h when h in ["H", "V"] -> [:num]
      p when p in ["M", "L", "T"] -> [:num, :num]
      s when s in ["S", "Q"] -> List.duplicate(:num, 4)
      "C" -> List.duplicate(:num, 6)
      "A" -> [:num, :num, :num, :flag, :flag, :num, :num]
    end
  end

  defp read_args(src, kinds) do
    {args, rest} =
      Enum.map_reduce(kinds, src, fn kind, acc ->
        acc |> skip_separators() |> read_arg(kind)
      end)

    {args, rest}
  end

  # Flags are a single digit so `a2 2 0 110 4` style packing parses.
  defp read_arg(<<f, rest::binary>>, :flag) when f in [?0, ?1], do: {f == ?1, rest}

  defp read_arg(src, :num) do
    case read_number(src) do
      {n, rest} -> {n, rest}
      nil -> raise ArgumentError, "expected a number in path data at #{inspect(src)}"
    end
  end

  defp read_arg(src, :flag), do: raise(ArgumentError, "expected an arc flag at #{inspect(src)}")

  defp read_number(src) do
    case Regex.run(@number_re, src) do
      [token] ->
        {value, ""} = Float.parse(normalize_float(token))
        {value, binary_part(src, byte_size(token), byte_size(src) - byte_size(token))}

      nil ->
        nil
    end
  end

  # Float.parse rejects ".3", "-.3" and "3." forms that SVG allows.
  defp normalize_float(token) do
    token
    |> String.replace(~r/^([+-]?)\./, "\\g{1}0.")
    |> String.replace(~r/\.(?=[eE]|$)/, ".0")
  end

  defp skip_separators(<<c, rest::binary>>) when c in [?\s, ?\t, ?\n, ?\r, ?,],
    do: skip_separators(rest)

  defp skip_separators(src), do: src

  # ── Path tracing ───────────────────────────────────────────────────────

  defp step({c, args}, %{cur: cur} = state) when c in ?a..?z do
    step({c - 32, absolute(c, args, cur)}, state)
  end

  defp step({?M, [x, y]}, state) do
    p = {x, y}
    %{flush(state, false) | cur: p, start: p, pts: [p], ctrl: nil}
  end

  defp step({?L, [x, y]}, state), do: extend(state, [{x, y}], nil)
  defp step({?H, [x]}, %{cur: {_, y}} = state), do: extend(state, [{x, y}], nil)
  defp step({?V, [y]}, %{cur: {x, _}} = state), do: extend(state, [{x, y}], nil)

  defp step({?C, [x1, y1, x2, y2, x, y]}, state) do
    extend(state, cubic(state.cur, {x1, y1}, {x2, y2}, {x, y}), {:cubic, {x2, y2}})
  end

  defp step({?S, [x2, y2, x, y]}, state) do
    c1 = reflect(state, :cubic)
    extend(state, cubic(state.cur, c1, {x2, y2}, {x, y}), {:cubic, {x2, y2}})
  end

  defp step({?Q, [x1, y1, x, y]}, state) do
    extend(state, quadratic(state.cur, {x1, y1}, {x, y}), {:quad, {x1, y1}})
  end

  defp step({?T, [x, y]}, state) do
    c = reflect(state, :quad)
    extend(state, quadratic(state.cur, c, {x, y}), {:quad, c})
  end

  defp step({?A, [rx, ry, phi, large, sweep, x, y]}, state) do
    extend(state, arc(state.cur, {x, y}, {rx, ry}, phi, large, sweep), nil)
  end

  defp step({?Z, []}, state) do
    %{flush(state, true) | cur: state.start, pts: [state.start], ctrl: nil}
  end

  defp absolute(c, args, {cx, cy}) do
    case {c, args} do
      {?h, [x]} -> [x + cx]
      {?v, [y]} -> [y + cy]
      {?a, [rx, ry, phi, large, sweep, x, y]} -> [rx, ry, phi, large, sweep, x + cx, y + cy]
      {_, pairs} -> offset_pairs(pairs, cx, cy)
    end
  end

  defp offset_pairs([x, y | rest], cx, cy), do: [x + cx, y + cy | offset_pairs(rest, cx, cy)]
  defp offset_pairs([], _, _), do: []

  defp reflect(%{ctrl: {kind, {px, py}}, cur: {x, y}}, kind), do: {2 * x - px, 2 * y - py}
  defp reflect(%{cur: cur}, _kind), do: cur

  defp extend(state, points, ctrl) do
    pts = Enum.reduce(points, state.pts, &push/2)
    %{state | pts: pts, cur: List.last(points, state.cur), ctrl: ctrl}
  end

  defp push(p, []), do: [p]
  defp push(p, [last | _] = pts), do: if(same?(p, last), do: pts, else: [p | pts])

  defp flush(%{pts: pts} = state, closed) do
    case pts |> Enum.reverse() |> drop_closing_duplicate(closed) |> Enum.map(&round_point/1) do
      [_, _ | _] = points -> %{state | subs: [{points, closed} | state.subs], pts: []}
      _ -> %{state | pts: []}
    end
  end

  defp drop_closing_duplicate([first, _, _ | _] = points, true) do
    if same?(first, List.last(points)), do: Enum.drop(points, -1), else: points
  end

  defp drop_closing_duplicate(points, _closed), do: points

  defp same?({x1, y1}, {x2, y2}), do: abs(x1 - x2) < 1.0e-9 and abs(y1 - y2) < 1.0e-9

  # ── Curve flattening ───────────────────────────────────────────────────

  # Segment counts come from Wang's formula, which bounds the chord error of
  # a uniformly subdivided Bézier by @tolerance.
  defp cubic({x0, y0} = p0, {x1, y1}, {x2, y2}, {x3, y3} = p3) do
    m = max(norm(x0 - 2 * x1 + x2, y0 - 2 * y1 + y2), norm(x1 - 2 * x2 + x3, y1 - 2 * y2 + y3))

    sample(segments(0.75 * m), p0, p3, fn t ->
      u = 1 - t
      a = u * u * u
      b = 3 * u * u * t
      c = 3 * u * t * t
      d = t * t * t
      {a * x0 + b * x1 + c * x2 + d * x3, a * y0 + b * y1 + c * y2 + d * y3}
    end)
  end

  defp quadratic({x0, y0} = p0, {x1, y1}, {x2, y2} = p2) do
    m = norm(x0 - 2 * x1 + x2, y0 - 2 * y1 + y2)

    sample(segments(0.25 * m), p0, p2, fn t ->
      u = 1 - t
      {u * u * x0 + 2 * u * t * x1 + t * t * x2, u * u * y0 + 2 * u * t * y1 + t * t * y2}
    end)
  end

  defp segments(scaled_m), do: max(1, ceil(:math.sqrt(scaled_m / @tolerance)))

  # The final point is the exact endpoint so float drift never opens a seam.
  defp sample(n, _from, to, fun) do
    Enum.map(1..n, fn
      ^n -> to
      i -> fun.(i / n)
    end)
  end

  # SVG 1.1 F.6.5: endpoint parameterisation → centre parameterisation.
  defp arc(p1, p2, _radii, _phi, _large, _sweep) when p1 == p2, do: []

  defp arc(_p1, p2, {rx, ry}, _phi, _large, _sweep) when rx == 0 or ry == 0, do: [p2]

  defp arc({x1, y1}, {x2, y2} = p2, {rx, ry}, phi_deg, large, sweep) do
    phi = phi_deg * :math.pi() / 180
    {cos, sin} = {:math.cos(phi), :math.sin(phi)}
    hx = (x1 - x2) / 2
    hy = (y1 - y2) / 2
    x1p = cos * hx + sin * hy
    y1p = -sin * hx + cos * hy

    {rx, ry} = fit_radii(abs(rx), abs(ry), x1p, y1p)

    num = rx * rx * ry * ry - rx * rx * y1p * y1p - ry * ry * x1p * x1p
    den = rx * rx * y1p * y1p + ry * ry * x1p * x1p
    sign = if large == sweep, do: -1, else: 1
    coef = sign * :math.sqrt(max(0.0, num / den))
    cxp = coef * rx * y1p / ry
    cyp = -coef * ry * x1p / rx
    cx = cos * cxp - sin * cyp + (x1 + x2) / 2
    cy = sin * cxp + cos * cyp + (y1 + y2) / 2

    ux = (x1p - cxp) / rx
    uy = (y1p - cyp) / ry
    delta = sweep_delta(angle(ux, uy, (-x1p - cxp) / rx, (-y1p - cyp) / ry), sweep)
    theta1 = angle(1.0, 0.0, ux, uy)

    sample(arc_segments(max(rx, ry), delta), {x1, y1}, p2, fn t ->
      theta = theta1 + delta * t
      {ct, st} = {:math.cos(theta), :math.sin(theta)}
      {cx + rx * ct * cos - ry * st * sin, cy + rx * ct * sin + ry * st * cos}
    end)
  end

  # Out-of-range radii are scaled up just enough to reach the endpoint (F.6.6).
  defp fit_radii(rx, ry, x1p, y1p) do
    lambda = x1p * x1p / (rx * rx) + y1p * y1p / (ry * ry)
    if lambda > 1, do: {rx * :math.sqrt(lambda), ry * :math.sqrt(lambda)}, else: {rx, ry}
  end

  defp sweep_delta(delta, false) when delta > 0, do: delta - 2 * :math.pi()
  defp sweep_delta(delta, true) when delta < 0, do: delta + 2 * :math.pi()
  defp sweep_delta(delta, _sweep), do: delta

  # Step angle whose chord sagitta r·(1 − cos(θ/2)) equals @tolerance.
  defp arc_segments(r, delta) do
    step = if r <= @tolerance, do: :math.pi() / 2, else: 2 * :math.acos(1 - @tolerance / r)
    max(1, ceil(abs(delta) / step))
  end

  defp angle(ux, uy, vx, vy), do: :math.atan2(ux * vy - uy * vx, ux * vx + uy * vy)

  defp norm(x, y), do: :math.sqrt(x * x + y * y)

  defp round_point({x, y}), do: {round4(x), round4(y)}

  defp round4(v), do: Float.round(v * 1.0, 4)
end

defmodule Teleport.Icons do
  @moduledoc """
  Teleport's line-icon set, drawn with `Mob.Canvas` because Mob has no SVG
  and its `<Icon>` maps to filled platform glyphs rather than the design's
  2-unit stroked outlines.

  The SVG sources below are converted to canvas ops at compile time; at
  runtime an icon is only scaled from its viewBox to the requested size.
  """

  alias Mob.Canvas
  alias Teleport.Icons.Svg

  @sources [
    logo:
      {28,
       ~S|<circle cx="7" cy="14" r="4"/><circle cx="21" cy="14" r="4"/><path d="M11 14h6" stroke-dasharray="2 2"/>|},
    settings:
      {24,
       ~S|<circle cx="12" cy="12" r="3"/><path d="M19.4 15a1.7 1.7 0 0 0 .3 1.8l.1.1a2 2 0 1 1-2.8 2.8l-.1-.1a1.7 1.7 0 0 0-1.8-.3 1.7 1.7 0 0 0-1 1.5V21a2 2 0 1 1-4 0v-.1a1.7 1.7 0 0 0-1.1-1.5 1.7 1.7 0 0 0-1.8.3l-.1.1a2 2 0 1 1-2.8-2.8l.1-.1a1.7 1.7 0 0 0 .3-1.8 1.7 1.7 0 0 0-1.5-1H3a2 2 0 1 1 0-4h.1a1.7 1.7 0 0 0 1.5-1.1 1.7 1.7 0 0 0-.3-1.8l-.1-.1a2 2 0 1 1 2.8-2.8l.1.1a1.7 1.7 0 0 0 1.8.3H9a1.7 1.7 0 0 0 1-1.5V3a2 2 0 1 1 4 0v.1a1.7 1.7 0 0 0 1 1.5 1.7 1.7 0 0 0 1.8-.3l.1-.1a2 2 0 1 1 2.8 2.8l-.1.1a1.7 1.7 0 0 0-.3 1.8V9a1.7 1.7 0 0 0 1.5 1H21a2 2 0 1 1 0 4h-.1a1.7 1.7 0 0 0-1.5 1z"/>|},
    chevron_right: {24, ~S|<path d="M9 6l6 6-6 6"/>|},
    back: {24, ~S|<path d="M15 6l-6 6 6 6"/>|},
    arrow_right: {24, ~S|<path d="M5 12h14M13 6l6 6-6 6"/>|},
    lock:
      {24,
       ~S|<rect x="4" y="11" width="16" height="10" rx="2"/><path d="M8 11V7a4 4 0 0 1 8 0v4"/>|},
    copy:
      {24,
       ~S|<rect x="9" y="9" width="12" height="12" rx="2"/><path d="M5 15H4a1 1 0 0 1-1-1V4a1 1 0 0 1 1-1h10a1 1 0 0 1 1 1v1"/>|},
    share: {24, ~S|<path d="M4 12v7a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2v-7M16 6l-4-4-4 4M12 2v13"/>|},
    clipboard:
      {24,
       ~S|<rect x="8" y="2" width="8" height="4" rx="1"/><path d="M16 4h2a2 2 0 0 1 2 2v14a2 2 0 0 1-2 2H6a2 2 0 0 1-2-2V6a2 2 0 0 1 2-2h2"/>|},
    check: {24, ~S|<path d="M5 12l5 5L20 7"/>|},
    alert: {24, ~S|<circle cx="12" cy="12" r="10"/><path d="M12 8v4M12 16h.01"/>|},
    phone:
      {24,
       ~S|<path d="M22 16.9v3a2 2 0 0 1-2.2 2 19.8 19.8 0 0 1-8.6-3.1 19.5 19.5 0 0 1-6-6A19.8 19.8 0 0 1 2.1 4.2 2 2 0 0 1 4.1 2h3a2 2 0 0 1 2 1.7c.1.9.4 1.8.7 2.7a2 2 0 0 1-.5 2.1L8 9.8a16 16 0 0 0 6 6l1.3-1.3a2 2 0 0 1 2.1-.4c.9.3 1.8.6 2.7.7a2 2 0 0 1 1.7 2z"/>|},
    phone_end: {:rotate, 135, :phone},
    video:
      {24, ~S|<path d="M23 7l-7 5 7 5V7z"/><rect x="1" y="5" width="15" height="14" rx="2"/>|},
    flip_camera:
      {24,
       ~S|<path d="M20 7h-3l-2-3H9L7 7H4a2 2 0 0 0-2 2v9a2 2 0 0 0 2 2h16a2 2 0 0 0 2-2V9a2 2 0 0 0-2-2z"/><path d="M9 13a3 3 0 0 1 5.2-2M15 13a3 3 0 0 1-5.2 2M14 9v2h-2M10 17v-2h2"/>|},
    chat: {24, ~S|<path d="M21 15a2 2 0 0 1-2 2H7l-4 4V5a2 2 0 0 1 2-2h14a2 2 0 0 1 2 2z"/>|},
    send: {24, ~S|<path d="M12 19V5M5 12l7-7 7 7"/>|},
    mic:
      {24,
       ~S|<rect x="9" y="2" width="6" height="12" rx="3"/><path d="M5 11a7 7 0 0 0 14 0M12 18v4"/>|},
    mic_off:
      {24,
       ~S|<path d="M1 1l22 22"/><path d="M9 9v3a3 3 0 0 0 5.12 2.12M15 9.34V4a3 3 0 0 0-5.94-.6"/><path d="M17 16.95A7 7 0 0 1 5 12v-2m14 0v2a7 7 0 0 1-.11 1.23"/><path d="M12 19v4M8 23h8"/>|},
    speaker:
      {24, ~S|<path d="M11 5L6 9H2v6h4l5 4V5zM15.5 8.5a5 5 0 0 1 0 7M19 5a10 10 0 0 1 0 14"/>|},
    user: {24, ~S|<circle cx="12" cy="8" r="4"/><path d="M4 21a8 8 0 0 1 16 0"/>|},
    user_plus:
      {24,
       ~S|<path d="M16 21v-2a4 4 0 0 0-4-4H5a4 4 0 0 0-4 4v2"/><circle cx="8.5" cy="7" r="4"/><path d="M20 8v6M23 11h-6"/>|},
    log_in:
      {24,
       ~S|<path d="M15 3h4a2 2 0 0 1 2 2v14a2 2 0 0 1-2 2h-4"/><path d="M10 17l5-5-5-5M15 12H3"/>|},
    x: {24, ~S|<path d="M18 6L6 18M6 6l12 12"/>|},
    clock: {24, ~S|<circle cx="12" cy="12" r="9"/><path d="M12 7v5l3 2"/>|}
  ]

  @names Keyword.keys(@sources)

  @icons Enum.reduce(@sources, %{}, fn
           {name, {viewbox, markup}}, acc when is_integer(viewbox) ->
             Map.put(acc, name, {viewbox, Svg.compile(markup)})

           {name, {:rotate, degrees, base}}, acc ->
             {viewbox, shapes} = Map.fetch!(acc, base)
             Map.put(acc, name, {viewbox, Svg.rotate(shapes, degrees, viewbox)})
         end)

  @default_stroke 2

  @type name :: atom()

  @doc "All icon names, in declaration order."
  @spec names() :: [name()]
  def names, do: @names

  @doc """
  Canvas ops drawing `name` in a `size` × `size` logical-unit box.

  The stroke width is in viewBox units so it scales with the icon;
  `opts[:stroke]` overrides the default of #{@default_stroke}.
  """
  @spec ops(name(), number(), atom() | String.t(), keyword()) :: [map()]
  def ops(name, size, color, opts \\ []) do
    {viewbox, shapes} = fetch!(name)
    scale = size / viewbox
    width = Float.round(Keyword.get(opts, :stroke, @default_stroke) * scale, 3)
    Enum.map(shapes, &to_op(&1, scale, color, width))
  end

  @doc "A `<Canvas>` node sized `size` × `size` that draws `name`."
  @spec canvas(name(), number(), atom() | String.t(), keyword()) :: map()
  def canvas(name, size, color, opts \\ []) do
    Mob.UI.canvas(width: size, height: size, draw: ops(name, size, color, opts))
  end

  defp fetch!(name) do
    case Map.fetch(@icons, name) do
      {:ok, icon} -> icon
      :error -> raise ArgumentError, "unknown icon #{inspect(name)}"
    end
  end

  defp to_op({:circle, cx, cy, r}, s, color, width) do
    Canvas.circle(sc(cx, s), sc(cy, s), sc(r, s), color: color, width: width)
  end

  defp to_op({:rect, x, y, w, h, radius}, s, color, width) do
    Canvas.rect(sc(x, s), sc(y, s), sc(w, s), sc(h, s),
      color: color,
      width: width,
      radius: sc(radius, s),
      join: :round
    )
  end

  defp to_op({:path, points, closed, dash}, s, color, width) do
    base = [color: color, width: width, cap: :round, join: :round, closed: closed]
    opts = if dash, do: [{:dash, Enum.map(dash, &sc(&1, s))} | base], else: base
    Canvas.path(Enum.map(points, fn {x, y} -> {sc(x, s), sc(y, s)} end), opts)
  end

  defp sc(v, s), do: Float.round(v * s, 3)
end
