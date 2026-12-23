defmodule Ecto.Adapters.MyXQLTest do
  use ExUnit.Case, async: true

  import Ecto.Query

  alias Ecto.Queryable
  alias Ecto.Adapters.MyXQL.Connection, as: SQL
  alias Ecto.Migration.Reference

  defmodule Schema do
    use Ecto.Schema

    schema "schema" do
      field :x, :integer
      field :y, :integer
      field :z, :integer
      field :meta, :map

      has_many :comments, Ecto.Adapters.MyXQLTest.Schema2,
        references: :x,
        foreign_key: :z

      has_one :permalink, Ecto.Adapters.MyXQLTest.Schema3,
        references: :y,
        foreign_key: :id
    end
  end

  defmodule Schema2 do
    use Ecto.Schema

    schema "schema2" do
      belongs_to :post, Ecto.Adapters.MyXQLTest.Schema,
        references: :x,
        foreign_key: :z
    end
  end

  defmodule Schema3 do
    use Ecto.Schema

    schema "schema3" do
      field :binary, :binary
    end
  end

  defp plan(query, operation \\ :all) do
    {query, _cast_params, _dump_params} =
      Ecto.Adapter.Queryable.plan_query(operation, Ecto.Adapters.MyXQL, query)

    query
  end

  defp all(query), do: query |> SQL.all() |> IO.iodata_to_binary()
  defp update_all(query), do: query |> SQL.update_all() |> IO.iodata_to_binary()
  defp delete_all(query), do: query |> SQL.delete_all() |> IO.iodata_to_binary()
  defp execute_ddl(query), do: query |> SQL.execute_ddl() |> Enum.map(&IO.iodata_to_binary/1)

  defp insert(prefx, table, header, rows, on_conflict, returning, opts \\ []) do
    IO.iodata_to_binary(SQL.insert(prefx, table, header, rows, on_conflict, returning, [], opts))
  end

  defp update(prefx, table, fields, filter, returning) do
    IO.iodata_to_binary(SQL.update(prefx, table, fields, filter, returning))
  end

  defp delete(prefx, table, filter, returning) do
    IO.iodata_to_binary(SQL.delete(prefx, table, filter, returning))
  end

  test "from" do
    query = Schema |> select([r], r.x) |> plan()
    assert all(query) == ~s{SELECT s0.`x` FROM `schema` AS s0}
  end

  test "from with hints" do
    query =
      Schema |> from(hints: ["USE INDEX FOO", "USE INDEX BAR"]) |> select([r], r.x) |> plan()

    assert all(query) == ~s{SELECT s0.`x` FROM `schema` AS s0 USE INDEX FOO USE INDEX BAR}
  end

  test "from without schema" do
    query = "posts" |> select([r], r.x) |> plan()
    assert all(query) == ~s{SELECT p0.`x` FROM `posts` AS p0}

    query = "posts" |> select([r], fragment("?", r)) |> plan()
    assert all(query) == ~s{SELECT p0 FROM `posts` AS p0}

    query = "Posts" |> select([:x]) |> plan()
    assert all(query) == ~s{SELECT P0.`x` FROM `Posts` AS P0}

    query = "0posts" |> select([:x]) |> plan()
    assert all(query) == ~s{SELECT t0.`x` FROM `0posts` AS t0}

    assert_raise Ecto.QueryError,
                 ~r"MySQL adapter does not support selecting all fields from `posts` without a schema",
                 fn ->
                   all(from(p in "posts", select: p) |> plan())
                 end
  end

  test "from with subquery" do
    query = subquery("posts" |> select([r], %{x: r.x, y: r.y})) |> select([r], r.x) |> plan()

    assert all(query) ==
             ~s{SELECT s0.`x` FROM (SELECT sp0.`x` AS `x`, sp0.`y` AS `y` FROM `posts` AS sp0) AS s0}

    query = subquery("posts" |> select([r], %{x: r.x, z: r.y})) |> select([r], r) |> plan()

    assert all(query) ==
             ~s{SELECT s0.`x`, s0.`z` FROM (SELECT sp0.`x` AS `x`, sp0.`y` AS `z` FROM `posts` AS sp0) AS s0}

    query =
      subquery(subquery("posts" |> select([r], %{x: r.x, z: r.y})) |> select([r], r))
      |> select([r], r)
      |> plan()

    assert all(query) ==
             ~s{SELECT s0.`x`, s0.`z` FROM (SELECT ss0.`x` AS `x`, ss0.`z` AS `z` FROM (SELECT ssp0.`x` AS `x`, ssp0.`y` AS `z` FROM `posts` AS ssp0) AS ss0) AS s0}
  end

  test "from with fragment" do
    query = from(f in fragment("select ? as x", ^"abc"), select: f.x) |> plan()
    assert all(query) == ~s{SELECT f0.`x` FROM (select ? as x) AS f0}

    query = from(fragment("select ? as x", ^"abc"), select: fragment("x")) |> plan()
    assert all(query) == ~s{SELECT x FROM (select ? as x) AS f0}

    assert_raise Ecto.QueryError,
                 ~r"MySQL adapter does not support selecting all fields from fragment",
                 fn ->
                   all(from(f in fragment("select ? as x", ^"abc"), select: f) |> plan())
                 end
  end

  test "fragment columns" do
    query = from(f in fragment("select_rows(arg)", columns: [:x]), select: f.x) |> plan()
    assert all(query) == ~s{SELECT f0.`x` FROM select_rows(arg) AS f0 (`x`)}
  end

  test "CTE" do
    initial_query =
      "categories"
      |> where([c], is_nil(c.parent_id))
      |> select([c], %{id: c.id, depth: fragment("1")})

    iteration_query =
      "categories"
      |> join(:inner, [c], t in "tree", on: t.id == c.parent_id)
      |> select([c, t], %{id: c.id, depth: fragment("? + 1", t.depth)})

    cte_query = initial_query |> union_all(^iteration_query)

    query =
      Schema
      |> recursive_ctes(true)
      |> with_cte("tree", as: ^cte_query)
      |> join(:inner, [r], t in "tree", on: t.id == r.category_id)
      |> select([r, t], %{x: r.x, category_id: t.id, depth: type(t.depth, :integer)})
      |> plan()

    assert all(query) ==
             ~s{WITH RECURSIVE `tree` AS } <>
               ~s{(SELECT sc0.`id` AS `id`, 1 AS `depth` FROM `categories` AS sc0 WHERE (sc0.`parent_id` IS NULL) } <>
               ~s{UNION ALL } <>
               ~s{(SELECT sc0.`id`, st1.`depth` + 1 FROM `categories` AS sc0 } <>
               ~s{INNER JOIN `tree` AS st1 ON st1.`id` = sc0.`parent_id`)) } <>
               ~s{SELECT s0.`x`, t1.`id`, CAST(t1.`depth` AS signed) } <>
               ~s{FROM `schema` AS s0 } <>
               ~s{INNER JOIN `tree` AS t1 ON t1.`id` = s0.`category_id`}
  end

  @raw_sql_cte """
  SELECT * FROM categories WHERE c.parent_id IS NULL
  UNION ALL
  SELECT * FROM categories AS c, category_tree AS ct WHERE ct.id = c.parent_id
  """

  test "reference CTE in union" do
    comments_scope_query =
      "comments"
      |> where([c], is_nil(c.deleted_at))
      |> select([c], %{entity_id: c.entity_id, text: c.text})

    posts_query =
      "posts"
      |> join(:inner, [p], c in "comments_scope", on: c.entity_id == p.guid)
      |> select([p, c], [p.title, c.text])

    videos_query =
      "videos"
      |> join(:inner, [v], c in "comments_scope", on: c.entity_id == v.guid)
      |> select([v, c], [v.title, c.text])

    query =
      posts_query
      |> union_all(^videos_query)
      |> with_cte("comments_scope", as: ^comments_scope_query)
      |> plan()

    assert all(query) ==
             ~s{WITH `comments_scope` AS (} <>
               ~s{SELECT sc0.`entity_id` AS `entity_id`, sc0.`text` AS `text` } <>
               ~s{FROM `comments` AS sc0 WHERE (sc0.`deleted_at` IS NULL)) } <>
               ~s{SELECT p0.`title`, c1.`text` } <>
               ~s{FROM `posts` AS p0 } <>
               ~s{INNER JOIN `comments_scope` AS c1 ON c1.`entity_id` = p0.`guid` } <>
               ~s{UNION ALL } <>
               ~s{(SELECT v0.`title`, c1.`text` } <>
               ~s{FROM `videos` AS v0 } <>
               ~s{INNER JOIN `comments_scope` AS c1 ON c1.`entity_id` = v0.`guid`)}
  end

  test "fragment CTE" do
    query =
      Schema
      |> recursive_ctes(true)
      |> with_cte("tree", as: fragment(@raw_sql_cte))
      |> join(:inner, [p], c in "tree", on: c.id == p.category_id)
      |> select([r], r.x)
      |> plan()

    assert all(query) ==
             ~s{WITH RECURSIVE `tree` AS (#{@raw_sql_cte}) } <>
               ~s{SELECT s0.`x` } <>
               ~s{FROM `schema` AS s0 } <>
               ~s{INNER JOIN `tree` AS t1 ON t1.`id` = s0.`category_id`}
  end

  test "CTE update_all" do
    cte_query =
      from(x in Schema,
        order_by: [asc: :id],
        limit: 10,
        lock: "FOR UPDATE SKIP LOCKED",
        select: %{id: x.id}
      )

    query =
      Schema
      |> with_cte("target_rows", as: ^cte_query)
      |> join(:inner, [row], target in "target_rows", on: target.id == row.id)
      |> update(set: [x: 123])
      |> plan(:update_all)

    assert update_all(query) ==
             ~s{WITH `target_rows` AS } <>
               ~s{(SELECT ss0.`id` AS `id` FROM `schema` AS ss0 ORDER BY ss0.`id` LIMIT 10 FOR UPDATE SKIP LOCKED) } <>
               ~s{UPDATE `schema` AS s0, `target_rows` AS t1 } <>
               ~s{SET s0.`x` = 123 } <>
               ~s{WHERE (t1.`id` = s0.`id`)}
  end

  test "CTE delete_all" do
    cte_query =
      from(x in Schema,
        order_by: [asc: :id],
        limit: 10,
        lock: "FOR UPDATE SKIP LOCKED",
        select: %{id: x.id}
      )

    query =
      Schema
      |> with_cte("target_rows", as: ^cte_query)
      |> join(:inner, [row], target in "target_rows", on: target.id == row.id)
      |> plan(:delete_all)

    assert delete_all(query) ==
             ~s{WITH `target_rows` AS } <>
               ~s{(SELECT ss0.`id` AS `id` FROM `schema` AS ss0 ORDER BY ss0.`id` LIMIT 10 FOR UPDATE SKIP LOCKED) } <>
               ~s{DELETE s0.* } <>
               ~s{FROM `schema` AS s0 } <>
               ~s{INNER JOIN `target_rows` AS t1 ON t1.`id` = s0.`id`}
  end

  test "parent binding subquery and CTE" do
    initial_query =
      "categories"
      |> where([c], c.id == parent_as(:parent_category).id)
      |> select([:id, :parent_id])

    iteration_query =
      "categories"
      |> join(:inner, [c], t in "tree", on: t.parent_id == c.id)
      |> select([:id, :parent_id])

    cte_query = initial_query |> union_all(^iteration_query)

    breadcrumbs_query =
      "tree"
      |> recursive_ctes(true)
      |> with_cte("tree", as: ^cte_query)
      |> select([t], %{breadcrumbs: fragment("GROUP_CONCAT(? SEPARATOR ' / ')", t.id)})

    query =
      from(c in "categories",
        as: :parent_category,
        left_lateral_join: b in subquery(breadcrumbs_query),
        on: true,
        select: %{id: c.id, breadcrumbs: b.breadcrumbs}
      )
      |> plan()

    assert all(query) ==
             ~s{SELECT c0.`id`, s1.`breadcrumbs` FROM `categories` AS c0 } <>
               ~s{LEFT OUTER JOIN LATERAL } <>
               ~s{(WITH RECURSIVE `tree` AS } <>
               ~s{(SELECT ssc0.`id` AS `id`, ssc0.`parent_id` AS `parent_id` FROM `categories` AS ssc0 WHERE (ssc0.`id` = c0.`id`) } <>
               ~s{UNION ALL } <>
               ~s{(SELECT ssc0.`id`, ssc0.`parent_id` FROM `categories` AS ssc0 } <>
               ~s{INNER JOIN `tree` AS sst1 ON sst1.`parent_id` = ssc0.`id`)) } <>
               ~s{SELECT GROUP_CONCAT(st0.`id` SEPARATOR ' / ') AS `breadcrumbs` FROM `tree` AS st0) AS s1 ON TRUE}
  end

  test "parent binding subquery and combination" do
    right_query = from(c in "right_categories", where: c.id == parent_as(:c).id, select: c.id)
    left_query = from(c in "left_categories", where: c.id == parent_as(:c).id, select: c.id)
    union_query = union(left_query, ^right_query)

    query =
      from(c in "categories", as: :c, where: c.id in subquery(union_query), select: c.id)
      |> plan()

    assert all(query) ==
             ~s{SELECT c0.`id` FROM `categories` AS c0 } <>
               ~s{WHERE (} <>
               ~s{c0.`id` IN } <>
               ~s{(SELECT sl0.`id` FROM `left_categories` AS sl0 WHERE (sl0.`id` = c0.`id`) } <>
               ~s{UNION } <>
               ~s{(SELECT sr0.`id` FROM `right_categories` AS sr0 WHERE (sr0.`id` = c0.`id`))))}
  end

  test "CTE with update statement" do
    cte_query =
      "categories"
      |> where([c], is_nil(c.parent_id))
      |> update([c], set: [desc: "Root category"])
      |> select([c], %{id: c.id, desc: c.desc})

    query =
      "update_categories"
      |> with_cte("update_categories", as: ^cte_query, operation: :update_all)
      |> select([c], %{id: c.id, desc: c.desc})
      |> plan()

    assert_raise Ecto.QueryError, ~r/MySQL adapter does not support data-modifying CTEs/, fn ->
      all(query)
    end
  end

  test "select" do
    query = Schema |> select([r], {r.x, r.y}) |> plan()
    assert all(query) == ~s{SELECT s0.`x`, s0.`y` FROM `schema` AS s0}

    query = Schema |> select([r], [r.x, r.y]) |> plan()
    assert all(query) == ~s{SELECT s0.`x`, s0.`y` FROM `schema` AS s0}

    query = Schema |> select([r], struct(r, [:x, :y])) |> plan()
    assert all(query) == ~s{SELECT s0.`x`, s0.`y` FROM `schema` AS s0}
  end

  test "aggregates" do
    query = Schema |> select(count()) |> plan()
    assert all(query) == ~s{SELECT count(*) FROM `schema` AS s0}
  end

  test "aggregate filters" do
    query = Schema |> select([r], count(r.x) |> filter(r.x > 10)) |> plan()

    assert_raise Ecto.QueryError,
                 ~r/MySQL adapter does not support aggregate filters in query/,
                 fn ->
                   all(query)
                 end
  end

  test "distinct" do
    query = Schema |> distinct([r], true) |> select([r], {r.x, r.y}) |> plan()
    assert all(query) == ~s{SELECT DISTINCT s0.`x`, s0.`y` FROM `schema` AS s0}

    query = Schema |> distinct([r], false) |> select([r], {r.x, r.y}) |> plan()
    assert all(query) == ~s{SELECT s0.`x`, s0.`y` FROM `schema` AS s0}

    query = Schema |> distinct(true) |> select([r], {r.x, r.y}) |> plan()
    assert all(query) == ~s{SELECT DISTINCT s0.`x`, s0.`y` FROM `schema` AS s0}

    query = Schema |> distinct(false) |> select([r], {r.x, r.y}) |> plan()
    assert all(query) == ~s{SELECT s0.`x`, s0.`y` FROM `schema` AS s0}

    assert_raise Ecto.QueryError,
                 ~r"to apply DISTINCT to multiple columns in MySQL, use distinct: true",
                 fn ->
                   query =
                     Schema |> distinct([r], [r.x, r.y]) |> select([r], {r.x, r.y}) |> plan()

                   all(query)
                 end

    assert_raise Ecto.QueryError,
                 ~r"to apply DISTINCT to multiple columns in MySQL, use distinct: true",
                 fn ->
                   query =
                     from(row in Schema, as: :r, select: row.x)
                     |> distinct(
                       exists(
                         from other_schema in "schema",
                           where: other_schema.x == parent_as(:r).x,
                           select: [other_schema.x]
                       )
                     )
                     |> plan()

                   all(query)
                 end
  end

  test "coalesce" do
    query = Schema |> select([s], coalesce(s.x, 5)) |> plan()
    assert all(query) == ~s{SELECT coalesce(s0.`x`, 5) FROM `schema` AS s0}
  end

  test "coalesce with subquery" do
    squery = from s in Schema, select: s.x
    query = Schema |> select([s], coalesce(subquery(squery), 5)) |> plan()

    assert all(query) ==
             ~s{SELECT coalesce((SELECT ss0.`x` AS `x` FROM `schema` AS ss0), 5) FROM `schema` AS s0}
  end

  test "where" do
    query = Schema |> where([r], r.x == 42) |> where([r], r.y != 43) |> select([r], r.x) |> plan()

    assert all(query) ==
             ~s{SELECT s0.`x` FROM `schema` AS s0 WHERE (s0.`x` = 42) AND (s0.`y` != 43)}

    query = Schema |> where([r], {r.x, r.y} > {1, 2}) |> select([r], r.x) |> plan()
    assert all(query) == ~s{SELECT s0.`x` FROM `schema` AS s0 WHERE ((s0.`x`,s0.`y`) > (1,2))}
  end

  test "or_where" do
    query =
      Schema |> or_where([r], r.x == 42) |> or_where([r], r.y != 43) |> select([r], r.x) |> plan()

    assert all(query) ==
             ~s{SELECT s0.`x` FROM `schema` AS s0 WHERE (s0.`x` = 42) OR (s0.`y` != 43)}

    query =
      Schema
      |> or_where([r], r.x == 42)
      |> or_where([r], r.y != 43)
      |> where([r], r.z == 44)
      |> select([r], r.x)
      |> plan()

    assert all(query) ==
             ~s{SELECT s0.`x` FROM `schema` AS s0 WHERE ((s0.`x` = 42) OR (s0.`y` != 43)) AND (s0.`z` = 44)}
  end

  test "order by" do
    query = Schema |> order_by([r], r.x) |> select([r], r.x) |> plan()
    assert all(query) == ~s{SELECT s0.`x` FROM `schema` AS s0 ORDER BY s0.`x`}

    query = Schema |> order_by([r], [r.x, r.y]) |> select([r], r.x) |> plan()
    assert all(query) == ~s{SELECT s0.`x` FROM `schema` AS s0 ORDER BY s0.`x`, s0.`y`}

    query = Schema |> order_by([r], asc: r.x, desc: r.y) |> select([r], r.x) |> plan()
    assert all(query) == ~s{SELECT s0.`x` FROM `schema` AS s0 ORDER BY s0.`x`, s0.`y` DESC}

    query = Schema |> order_by([r], []) |> select([r], r.x) |> plan()
    assert all(query) == ~s{SELECT s0.`x` FROM `schema` AS s0}

    for dir <- [:asc_nulls_first, :asc_nulls_last, :desc_nulls_first, :desc_nulls_last] do
      assert_raise Ecto.QueryError, ~r"#{dir} is not supported in ORDER BY in MySQL", fn ->
        Schema |> order_by([r], [{^dir, r.x}]) |> select([r], r.x) |> plan() |> all()
      end
    end

    query =
      from(row in Schema, as: :r)
      |> order_by(
        asc:
          exists(
            from other_schema in "schema",
              where: other_schema.x == parent_as(:r).x,
              select: [other_schema.x]
          )
      )
      |> select([r], r.x)
      |> plan()

    assert all(query) ==
             ~s{SELECT s0.`x` FROM `schema` AS s0 ORDER BY exists((SELECT ss0.`x` AS `result` FROM `schema` AS ss0 WHERE (ss0.`x` = s0.`x`)))}
  end

  test "union and union all" do
    base_query =
      Schema |> select([r], r.x) |> order_by(fragment("rand")) |> offset(10) |> limit(5)

    union_query1 = Schema |> select([r], r.y) |> order_by([r], r.y) |> offset(20) |> limit(40)
    union_query2 = Schema |> select([r], r.z) |> order_by([r], r.z) |> offset(30) |> limit(60)

    query = base_query |> union(^union_query1) |> union(^union_query2) |> plan()

    assert all(query) ==
             ~s{SELECT s0.`x` FROM `schema` AS s0 } <>
               ~s{UNION (SELECT s0.`y` FROM `schema` AS s0 ORDER BY s0.`y` LIMIT 40 OFFSET 20) } <>
               ~s{UNION (SELECT s0.`z` FROM `schema` AS s0 ORDER BY s0.`z` LIMIT 60 OFFSET 30) } <>
               ~s{ORDER BY rand LIMIT 5 OFFSET 10}

    query = base_query |> union_all(^union_query1) |> union_all(^union_query2) |> plan()

    assert all(query) ==
             ~s{SELECT s0.`x` FROM `schema` AS s0 } <>
               ~s{UNION ALL (SELECT s0.`y` FROM `schema` AS s0 ORDER BY s0.`y` LIMIT 40 OFFSET 20) } <>
               ~s{UNION ALL (SELECT s0.`z` FROM `schema` AS s0 ORDER BY s0.`z` LIMIT 60 OFFSET 30) } <>
               ~s{ORDER BY rand LIMIT 5 OFFSET 10}
  end

  test "except and except all" do
    base_query =
      Schema |> select([r], r.x) |> order_by(fragment("rand")) |> offset(10) |> limit(5)

    except_query1 = Schema |> select([r], r.y) |> order_by([r], r.y) |> offset(20) |> limit(40)
    except_query2 = Schema |> select([r], r.z) |> order_by([r], r.z) |> offset(30) |> limit(60)

    query = base_query |> except(^except_query1) |> except(^except_query2) |> plan()

    assert all(query) ==
             ~s{SELECT s0.`x` FROM `schema` AS s0 } <>
               ~s{EXCEPT (SELECT s0.`y` FROM `schema` AS s0 ORDER BY s0.`y` LIMIT 40 OFFSET 20) } <>
               ~s{EXCEPT (SELECT s0.`z` FROM `schema` AS s0 ORDER BY s0.`z` LIMIT 60 OFFSET 30) } <>
               ~s{ORDER BY rand LIMIT 5 OFFSET 10}

    query = base_query |> except_all(^except_query1) |> except_all(^except_query2) |> plan()

    assert all(query) ==
             ~s{SELECT s0.`x` FROM `schema` AS s0 } <>
               ~s{EXCEPT ALL (SELECT s0.`y` FROM `schema` AS s0 ORDER BY s0.`y` LIMIT 40 OFFSET 20) } <>
               ~s{EXCEPT ALL (SELECT s0.`z` FROM `schema` AS s0 ORDER BY s0.`z` LIMIT 60 OFFSET 30) } <>
               ~s{ORDER BY rand LIMIT 5 OFFSET 10}
  end

  test "intersect and intersect all" do
    base_query =
      Schema |> select([r], r.x) |> order_by(fragment("rand")) |> offset(10) |> limit(5)

    intersect_query1 = Schema |> select([r], r.y) |> order_by([r], r.y) |> offset(20) |> limit(40)
    intersect_query2 = Schema |> select([r], r.z) |> order_by([r], r.z) |> offset(30) |> limit(60)

    query = base_query |> intersect(^intersect_query1) |> intersect(^intersect_query2) |> plan()

    assert all(query) ==
             ~s{SELECT s0.`x` FROM `schema` AS s0 } <>
               ~s{INTERSECT (SELECT s0.`y` FROM `schema` AS s0 ORDER BY s0.`y` LIMIT 40 OFFSET 20) } <>
               ~s{INTERSECT (SELECT s0.`z` FROM `schema` AS s0 ORDER BY s0.`z` LIMIT 60 OFFSET 30) } <>
               ~s{ORDER BY rand LIMIT 5 OFFSET 10}

    query =
      base_query |> intersect_all(^intersect_query1) |> intersect_all(^intersect_query2) |> plan()

    assert all(query) ==
             ~s{SELECT s0.`x` FROM `schema` AS s0 } <>
               ~s{INTERSECT ALL (SELECT s0.`y` FROM `schema` AS s0 ORDER BY s0.`y` LIMIT 40 OFFSET 20) } <>
               ~s{INTERSECT ALL (SELECT s0.`z` FROM `schema` AS s0 ORDER BY s0.`z` LIMIT 60 OFFSET 30) } <>
               ~s{ORDER BY rand LIMIT 5 OFFSET 10}
  end

  test "limit and offset" do
    query = Schema |> limit([r], 3) |> select([], true) |> plan()
    assert all(query) == ~s{SELECT TRUE FROM `schema` AS s0 LIMIT 3}

    query = Schema |> offset([r], 5) |> select([], true) |> plan()
    assert all(query) == ~s{SELECT TRUE FROM `schema` AS s0 OFFSET 5}

    query = Schema |> offset([r], 5) |> limit([r], 3) |> select([], true) |> plan()
    assert all(query) == ~s{SELECT TRUE FROM `schema` AS s0 LIMIT 3 OFFSET 5}
  end

  test "limit `:with_ties` option" do
    msg = ~r"MySQL adapter does not support the `:with_ties` limit option"
    query = Schema |> limit([r], 3) |> with_ties(true) |> select([], true) |> plan()

    assert_raise Ecto.QueryError, msg, fn ->
      all(query)
    end
  end

  test "lock" do
    query = Schema |> lock("LOCK IN SHARE MODE") |> select([], true) |> plan()
    assert all(query) == ~s{SELECT TRUE FROM `schema` AS s0 LOCK IN SHARE MODE}

    query = Schema |> lock([p], fragment("UPDATE on ?", p)) |> select([], true) |> plan()
    assert all(query) == ~s{SELECT TRUE FROM `schema` AS s0 UPDATE on s0}
  end

  test "string escape" do
    query = "schema" |> where(foo: "'\\  ") |> select([], true) |> plan()
    assert all(query) == ~s{SELECT TRUE FROM `schema` AS s0 WHERE (s0.`foo` = '''\\\\  ')}

    query = "schema" |> where(foo: "'") |> select([], true) |> plan()
    assert all(query) == ~s{SELECT TRUE FROM `schema` AS s0 WHERE (s0.`foo` = '''')}
  end

  test "binary ops" do
    query = Schema |> select([r], r.x == 2) |> plan()
    assert all(query) == ~s{SELECT s0.`x` = 2 FROM `schema` AS s0}

    query = Schema |> select([r], r.x != 2) |> plan()
    assert all(query) == ~s{SELECT s0.`x` != 2 FROM `schema` AS s0}

    query = Schema |> select([r], r.x <= 2) |> plan()
    assert all(query) == ~s{SELECT s0.`x` <= 2 FROM `schema` AS s0}

    query = Schema |> select([r], r.x >= 2) |> plan()
    assert all(query) == ~s{SELECT s0.`x` >= 2 FROM `schema` AS s0}

    query = Schema |> select([r], r.x < 2) |> plan()
    assert all(query) == ~s{SELECT s0.`x` < 2 FROM `schema` AS s0}

    query = Schema |> select([r], r.x > 2) |> plan()
    assert all(query) == ~s{SELECT s0.`x` > 2 FROM `schema` AS s0}

    query = Schema |> select([r], r.x + 2) |> plan()
    assert all(query) == ~s{SELECT s0.`x` + 2 FROM `schema` AS s0}

    query = Schema |> select([r], not r.x < r.y) |> plan()
    assert all(query) == ~s{SELECT (NOT (s0.`x`)) < s0.`y` FROM `schema` AS s0}
  end

  test "is_nil" do
    query = Schema |> select([r], is_nil(r.x)) |> plan()
    assert all(query) == ~s{SELECT s0.`x` IS NULL FROM `schema` AS s0}

    query = Schema |> select([r], not is_nil(r.x)) |> plan()
    assert all(query) == ~s{SELECT NOT (s0.`x` IS NULL) FROM `schema` AS s0}

    query = "schema" |> select([r], r.x == is_nil(r.y)) |> plan()
    assert all(query) == ~s{SELECT s0.`x` = (s0.`y` IS NULL) FROM `schema` AS s0}

    query = "schema" |> select([r], is_nil(r.x and r.y)) |> plan()
    assert all(query) == ~s{SELECT (s0.`x` AND s0.`y`) IS NULL FROM `schema` AS s0}

    query = "schema" |> select([r], is_nil(not r.x)) |> plan()
    assert all(query) == ~s{SELECT (NOT (s0.`x`)) IS NULL FROM `schema` AS s0}
  end

  test "in preserves the left expression" do
    query = "schema" |> select([r], (not r.x) in [true, false]) |> plan()
    assert all(query) == ~s{SELECT (NOT (s0.`x`)) IN (TRUE,FALSE) FROM `schema` AS s0}

    query = "schema" |> select([r], (r.x == r.y) in [true, false]) |> plan()
    assert all(query) == ~s{SELECT (s0.`x` = s0.`y`) IN (TRUE,FALSE) FROM `schema` AS s0}
  end

  test "millisecond interval preserves the count expression" do
    datetime_query =
      "schema" |> select([s], datetime_add(s.foo, s.x + s.y, "millisecond")) |> plan()

    date_query = "schema" |> select([s], date_add(s.foo, s.x + s.y, "millisecond")) |> plan()

    for query <- [datetime_query, date_query] do
      assert all(query) =~ ~s{INTERVAL ((s0.`x` + s0.`y`) * 1000) microsecond}
    end
  end

  test "order_by and types" do
    query =
      "schema3"
      |> order_by([e], type(fragment("?", e.binary), ^:decimal))
      |> select(true)
      |> plan()

    assert all(query) == "SELECT TRUE FROM `schema3` AS s0 ORDER BY s0.`binary` + 0"
  end

  test "fragments" do
    query = Schema |> select([r], fragment("now")) |> plan()
    assert all(query) == ~s{SELECT now FROM `schema` AS s0}

    query = Schema |> select([r], fragment("fun(?)", r)) |> plan()
    assert all(query) == ~s{SELECT fun(s0) FROM `schema` AS s0}

    query = Schema |> select([r], fragment("lcase(?)", r.x)) |> plan()
    assert all(query) == ~s{SELECT lcase(s0.`x`) FROM `schema` AS s0}

    query = Schema |> select([r], r.x) |> where([], fragment("? = \"query\\?\"", ^10)) |> plan()
    assert all(query) == ~s{SELECT s0.`x` FROM `schema` AS s0 WHERE (? = \"query?\")}

    query = Schema |> select([r], fragment("? COLLATE ?", r.x, identifier(^"es_ES"))) |> plan()
    assert all(query) == ~s{SELECT s0.`x` COLLATE `es_ES` FROM `schema` AS s0}

    query = Schema |> select([r], r.x) |> limit(fragment("?", constant(^1))) |> plan()
    assert all(query) == ~s{SELECT s0.`x` FROM `schema` AS s0 LIMIT 1}

    query = Schema |> select(fragment("?", constant(^"let's escape"))) |> plan()
    assert all(query) == ~s{SELECT 'let''s escape' FROM `schema` AS s0}

    query =
      Schema
      |> select([r], r.x)
      |> where([r], fragment("? in (?,?,?)", r.x, ^1, splice(^[2, 3, 4]), ^5))
      |> plan()

    assert all(query) == ~s{SELECT s0.`x` FROM `schema` AS s0 WHERE (s0.`x` in (?,?,?,?,?))}

    value = 13
    query = Schema |> select([r], fragment("lcase(?, ?)", r.x, ^value)) |> plan()
    assert all(query) == ~s{SELECT lcase(s0.`x`, ?) FROM `schema` AS s0}

    query = Schema |> select([], fragment(title: 2)) |> plan()

    assert_raise Ecto.QueryError, fn ->
      all(query)
    end

    query = Schema |> select([r], fragment("CAST(? AS INT)", r.x and r.y)) |> plan()
    assert all(query) == ~s{SELECT CAST((s0.`x` AND s0.`y`) AS INT) FROM `schema` AS s0}

    query = Schema |> select([r], fragment("CAST(? AS INT)", r.x or r.y)) |> plan()
    assert all(query) == ~s{SELECT CAST((s0.`x` OR s0.`y`) AS INT) FROM `schema` AS s0}
  end

  test "literals" do
    query = "schema" |> where(foo: true) |> select([], true) |> plan()
    assert all(query) == ~s{SELECT TRUE FROM `schema` AS s0 WHERE (s0.`foo` = TRUE)}

    query = "schema" |> where(foo: false) |> select([], true) |> plan()
    assert all(query) == ~s{SELECT TRUE FROM `schema` AS s0 WHERE (s0.`foo` = FALSE)}

    query = "schema" |> where(foo: "abc") |> select([], true) |> plan()
    assert all(query) == ~s{SELECT TRUE FROM `schema` AS s0 WHERE (s0.`foo` = 'abc')}

    query = "schema" |> where(foo: 123) |> select([], true) |> plan()
    assert all(query) == ~s{SELECT TRUE FROM `schema` AS s0 WHERE (s0.`foo` = 123)}

    query = "schema" |> where(foo: 123.0) |> select([], true) |> plan()
    assert all(query) == ~s{SELECT TRUE FROM `schema` AS s0 WHERE (s0.`foo` = (0 + 123.0))}
  end

  test "aliasing a selected value with selected_as/2" do
    query = "schema" |> select([s], selected_as(s.x, :integer)) |> plan()
    assert all(query) == ~s{SELECT s0.`x` AS `integer` FROM `schema` AS s0}

    query =
      "schema" |> select([s], s.x |> coalesce(0) |> sum() |> selected_as(:integer)) |> plan()

    assert all(query) == ~s{SELECT sum(coalesce(s0.`x`, 0)) AS `integer` FROM `schema` AS s0}
  end

  test "group_by can reference the alias of a selected value with selected_as/1" do
    query =
      "schema"
      |> select([s], selected_as(s.x, :integer))
      |> group_by(selected_as(:integer))
      |> plan()

    assert all(query) == ~s{SELECT s0.`x` AS `integer` FROM `schema` AS s0 GROUP BY `integer`}
  end

  test "order_by can reference the alias of a selected value with selected_as/1" do
    query =
      "schema"
      |> select([s], selected_as(s.x, :integer))
      |> order_by(selected_as(:integer))
      |> plan()

    assert all(query) == ~s{SELECT s0.`x` AS `integer` FROM `schema` AS s0 ORDER BY `integer`}

    query =
      "schema"
      |> select([s], selected_as(s.x, :integer))
      |> order_by(desc: selected_as(:integer))
      |> plan()

    assert all(query) ==
             ~s{SELECT s0.`x` AS `integer` FROM `schema` AS s0 ORDER BY `integer` DESC}
  end

  test "having can reference the alias of a selected value with selected_as/1" do
    query =
      "schema"
      |> select([s], selected_as(s.x, :integer))
      |> group_by(selected_as(:integer))
      |> having(selected_as(:integer) > 0)
      |> plan()

    assert all(query) ==
             ~s{SELECT s0.`x` AS `integer` FROM `schema` AS s0 GROUP BY `integer` HAVING (`integer` > 0)}
  end

  test "tagged type" do
    query =
      Schema |> select([], type(^"601d74e4-a8d3-4b6e-8365-eddb4c893327", Ecto.UUID)) |> plan()

    assert all(query) == ~s{SELECT CAST(? AS binary(16)) FROM `schema` AS s0}
  end

  test "string type" do
    query = Schema |> select([], type(^"test", :string)) |> plan()
    assert all(query) == ~s{SELECT CAST(? AS char) FROM `schema` AS s0}
  end

  test "boolean type true is cast with an if" do
    query = Schema |> select([], type(^true, :boolean)) |> plan()
    assert all(query) == ~s{SELECT IF(?, TRUE, FALSE) FROM `schema` AS s0}
  end

  test "boolean type false is cast with an if" do
    query = Schema |> select([], type(^false, :boolean)) |> plan()
    assert all(query) == ~s{SELECT IF(?, TRUE, FALSE) FROM `schema` AS s0}
  end

  test "json_extract_path" do
    query = Schema |> select([s], json_extract_path(s.meta, [0, 1])) |> plan()
    assert all(query) == ~s{SELECT json_extract(s0.`meta`, '$[0][1]') FROM `schema` AS s0}

    query = Schema |> select([s], json_extract_path(s.meta, ["a", "b"])) |> plan()
    assert all(query) == ~s{SELECT json_extract(s0.`meta`, '$."a"."b"') FROM `schema` AS s0}

    query = Schema |> select([s], json_extract_path(s.meta, ["'a"])) |> plan()
    assert all(query) == ~s{SELECT json_extract(s0.`meta`, '$."''a"') FROM `schema` AS s0}

    query = Schema |> select([s], json_extract_path(s.meta, ["\"a"])) |> plan()
    assert all(query) == ~s{SELECT json_extract(s0.`meta`, '$."\\\\"a"') FROM `schema` AS s0}

    query = Schema |> select([s], json_extract_path(s.meta, ["a\\b"])) |> plan()
    assert all(query) == ~S{SELECT json_extract(s0.`meta`, '$."a\\\\b"') FROM `schema` AS s0}

    query = Schema |> select([s], json_extract_path(s.meta, ["a\\"])) |> plan()
    assert all(query) == ~S{SELECT json_extract(s0.`meta`, '$."a\\\\"') FROM `schema` AS s0}
  end

  test "nested expressions" do
    z = 123
    query = from(r in Schema, []) |> select([r], (r.x > 0 and r.y > ^(-z)) or true) |> plan()
    assert all(query) == ~s{SELECT ((s0.`x` > 0) AND (s0.`y` > ?)) OR TRUE FROM `schema` AS s0}
  end

  test "in expression" do
    query = Schema |> select([e], 1 in []) |> plan()
    assert all(query) == ~s{SELECT false FROM `schema` AS s0}

    query = Schema |> select([e], 1 in [1, e.x, 3]) |> plan()
    assert all(query) == ~s{SELECT 1 IN (1,s0.`x`,3) FROM `schema` AS s0}

    query = Schema |> select([e], 1 in ^[]) |> plan()
    assert all(query) == ~s{SELECT false FROM `schema` AS s0}

    query = Schema |> select([e], 1 in ^[1, 2, 3]) |> plan()
    assert all(query) == ~s{SELECT 1 IN (?,?,?) FROM `schema` AS s0}

    query = Schema |> select([e], 1 in [1, ^2, 3]) |> plan()
    assert all(query) == ~s{SELECT 1 IN (1,?,3) FROM `schema` AS s0}

    query = Schema |> select([e], 1 in fragment("foo")) |> plan()
    assert all(query) == ~s{SELECT 1 = ANY(foo) FROM `schema` AS s0}

    query = Schema |> select([e], e.x == ^0 or e.x in ^[1, 2, 3] or e.x == ^4) |> plan()

    assert all(query) ==
             ~s{SELECT ((s0.`x` = ?) OR (s0.`x` IN (?,?,?))) OR (s0.`x` = ?) FROM `schema` AS s0}

    query = "schema" |> select([e], e.x in [1, 2] in [true]) |> plan()
    assert all(query) == ~s{SELECT (s0.`x` IN (1,2)) IN (TRUE) FROM `schema` AS s0}

    query = "schema" |> select([e], e.x in ^[1, 2] in [true]) |> plan()
    assert all(query) == ~s{SELECT (s0.`x` IN (?,?)) IN (TRUE) FROM `schema` AS s0}
  end

  test "in subquery" do
    posts = subquery("posts" |> where(title: ^"hello") |> select([p], p.id))
    query = "comments" |> where([c], c.post_id in subquery(posts)) |> select([c], c.x) |> plan()

    assert all(query) ==
             ~s{SELECT c0.`x` FROM `comments` AS c0 } <>
               ~s{WHERE (c0.`post_id` IN (SELECT sp0.`id` FROM `posts` AS sp0 WHERE (sp0.`title` = ?)))}

    posts = subquery("posts" |> where(title: parent_as(:comment).subtitle) |> select([p], p.id))

    query =
      "comments"
      |> from(as: :comment)
      |> where([c], c.post_id in subquery(posts))
      |> select([c], c.x)
      |> plan()

    assert all(query) ==
             ~s{SELECT c0.`x` FROM `comments` AS c0 } <>
               ~s{WHERE (c0.`post_id` IN (SELECT sp0.`id` FROM `posts` AS sp0 WHERE (sp0.`title` = c0.`subtitle`)))}
  end

  test "having" do
    query = Schema |> having([p], p.x == p.x) |> select([p], p.x) |> plan()
    assert all(query) == ~s{SELECT s0.`x` FROM `schema` AS s0 HAVING (s0.`x` = s0.`x`)}

    query =
      Schema
      |> having([p], p.x == p.x)
      |> having([p], p.y == p.y)
      |> select([p], [p.y, p.x])
      |> plan()

    assert all(query) ==
             ~s{SELECT s0.`y`, s0.`x` FROM `schema` AS s0 HAVING (s0.`x` = s0.`x`) AND (s0.`y` = s0.`y`)}
  end

  test "or_having" do
    query = Schema |> or_having([p], p.x == p.x) |> select([p], p.x) |> plan()
    assert all(query) == ~s{SELECT s0.`x` FROM `schema` AS s0 HAVING (s0.`x` = s0.`x`)}

    query =
      Schema
      |> or_having([p], p.x == p.x)
      |> or_having([p], p.y == p.y)
      |> select([p], [p.y, p.x])
      |> plan()

    assert all(query) ==
             ~s{SELECT s0.`y`, s0.`x` FROM `schema` AS s0 HAVING (s0.`x` = s0.`x`) OR (s0.`y` = s0.`y`)}
  end

  test "group by" do
    query = Schema |> group_by([r], r.x) |> select([r], r.x) |> plan()
    assert all(query) == ~s{SELECT s0.`x` FROM `schema` AS s0 GROUP BY s0.`x`}

    query = Schema |> group_by([r], 2) |> select([r], r.x) |> plan()
    assert all(query) == ~s{SELECT s0.`x` FROM `schema` AS s0 GROUP BY 2}

    query = Schema |> group_by([r], [r.x, r.y]) |> select([r], r.x) |> plan()
    assert all(query) == ~s{SELECT s0.`x` FROM `schema` AS s0 GROUP BY s0.`x`, s0.`y`}

    query = Schema |> group_by([r], []) |> select([r], r.x) |> plan()
    assert all(query) == ~s{SELECT s0.`x` FROM `schema` AS s0}

    query =
      from(row in Schema, as: :r, select: row.x)
      |> group_by(
        [r],
        exists(
          from other_schema in "schema",
            where: other_schema.x == parent_as(:r).x,
            select: [other_schema.x]
        )
      )
      |> plan()

    assert all(query) ==
             ~s{SELECT s0.`x` FROM `schema` AS s0 GROUP BY exists((SELECT ss0.`x` AS `result` FROM `schema` AS ss0 WHERE (ss0.`x` = s0.`x`)))}
  end

  test "interpolated values" do
    cte1 = "schema1" |> select([m], %{id: m.id, smth: ^true}) |> where([], fragment("?", ^1))
    union = "schema1" |> select([m], {m.id, ^true}) |> where([], fragment("?", ^5))
    union_all = "schema2" |> select([m], {m.id, ^false}) |> where([], fragment("?", ^6))

    query =
      Schema
      |> with_cte("cte1", as: ^cte1)
      |> with_cte("cte2", as: fragment("SELECT * FROM schema WHERE ?", ^2))
      |> select([m], {m.id, ^0})
      |> join(:inner, [], Schema2, on: fragment("?", ^true))
      |> join(:inner, [], Schema2, on: fragment("?", ^false))
      |> where([], fragment("?", ^true))
      |> where([], fragment("?", ^false))
      |> having([], fragment("?", ^true))
      |> having([], fragment("?", ^false))
      |> group_by([], fragment("?", ^3))
      |> group_by([], fragment("?", ^4))
      |> union(^union)
      |> union_all(^union_all)
      |> order_by([], fragment("?", ^7))
      |> limit([], ^8)
      |> offset([], ^9)
      |> plan()

    result =
      "WITH `cte1` AS (SELECT ss0.`id` AS `id`, ? AS `smth` FROM `schema1` AS ss0 WHERE (?)), " <>
        "`cte2` AS (SELECT * FROM schema WHERE ?) " <>
        "SELECT s0.`id`, ? FROM `schema` AS s0 INNER JOIN `schema2` AS s1 ON ? " <>
        "INNER JOIN `schema2` AS s2 ON ? WHERE (?) AND (?) " <>
        "GROUP BY ?, ? HAVING (?) AND (?) " <>
        "UNION (SELECT s0.`id`, ? FROM `schema1` AS s0 WHERE (?)) " <>
        "UNION ALL (SELECT s0.`id`, ? FROM `schema2` AS s0 WHERE (?)) " <>
        "ORDER BY ? LIMIT ? OFFSET ?"

    assert all(query) == String.trim(result)
  end

  test "fragments allow ? to be escaped with backslash" do
    query =
      plan(
        from(e in "schema",
          where: fragment("? = \"query\\?\"", e.start_time),
          select: true
        )
      )

    result =
      "SELECT TRUE FROM `schema` AS s0 " <>
        "WHERE (s0.`start_time` = \"query?\")"

    assert all(query) == String.trim(result)
  end

  test "build_explain_query" do
    assert SQL.build_explain_query("SELECT 1", []) == "EXPLAIN SELECT 1"
    assert SQL.build_explain_query("SELECT 1", format: :map) == "EXPLAIN FORMAT=JSON SELECT 1"
  end

  ## *_all

  test "update all" do
    query = from(m in Schema, update: [set: [x: 0]]) |> plan(:update_all)

    assert update_all(query) ==
             ~s{UPDATE `schema` AS s0 SET s0.`x` = 0}

    query = from(m in Schema, update: [set: [x: 0], inc: [y: 1, z: -3]]) |> plan(:update_all)

    assert update_all(query) ==
             ~s{UPDATE `schema` AS s0 SET s0.`x` = 0, s0.`y` = s0.`y` + 1, s0.`z` = s0.`z` + -3}

    query = from(m in Schema, update: [inc: [x: m.y + m.z]]) |> plan(:update_all)
    assert update_all(query) == ~s{UPDATE `schema` AS s0 SET s0.`x` = s0.`x` + (s0.`y` + s0.`z`)}

    query = from(e in Schema, where: e.x == 123, update: [set: [x: 0]]) |> plan(:update_all)

    assert update_all(query) ==
             ~s{UPDATE `schema` AS s0 SET s0.`x` = 0 WHERE (s0.`x` = 123)}

    query = from(m in Schema, update: [set: [x: ^0]]) |> plan(:update_all)

    assert update_all(query) ==
             ~s{UPDATE `schema` AS s0 SET s0.`x` = ?}

    query =
      Schema
      |> join(:inner, [p], q in Schema2, on: p.x == q.z)
      |> update([_], set: [x: 0])
      |> plan(:update_all)

    assert update_all(query) ==
             ~s{UPDATE `schema` AS s0, `schema2` AS s1 SET s0.`x` = 0 WHERE (s0.`x` = s1.`z`)}

    query =
      from(e in Schema,
        where: e.x == 123,
        update: [set: [x: 0]],
        join: q in Schema2,
        on: e.x == q.z
      )
      |> plan(:update_all)

    assert update_all(query) ==
             ~s{UPDATE `schema` AS s0, `schema2` AS s1 } <>
               ~s{SET s0.`x` = 0 WHERE (s0.`x` = s1.`z`) AND (s0.`x` = 123)}

    assert_raise ArgumentError, ":select is not supported in update_all by MySQL", fn ->
      query = from(e in Schema, where: e.x == 123, select: e.x)
      update_all(Process.get(:unused, query))
    end
  end

  test "update all with subquery" do
    sub = from(p in Schema, where: p.x > 10)

    query =
      Schema
      |> join(:inner, [p], p2 in subquery(sub), on: p.id == p2.id)
      |> update([_], set: [x: ^100])
      |> plan(:update_all)

    assert update_all(query) ==
             ~s{UPDATE `schema` AS s0, } <>
               ~s{(SELECT ss0.`id` AS `id`, ss0.`x` AS `x`, ss0.`y` AS `y`, ss0.`z` AS `z`, ss0.`meta` AS `meta` FROM `schema` AS ss0 WHERE (ss0.`x` > 10)) AS s1 } <>
               ~s{SET s0.`x` = ? WHERE (s0.`id` = s1.`id`)}
  end

  test "update all with prefix" do
    query =
      from(m in Schema, update: [set: [x: 0]]) |> Map.put(:prefix, "prefix") |> plan(:update_all)

    assert update_all(query) == ~s{UPDATE `prefix`.`schema` AS s0 SET s0.`x` = 0}

    query =
      from(m in Schema, prefix: "first", update: [set: [x: 0]])
      |> Map.put(:prefix, "prefix")
      |> plan(:update_all)

    assert update_all(query) == ~s{UPDATE `first`.`schema` AS s0 SET s0.`x` = 0}
  end

  test "delete all" do
    query = Schema |> Queryable.to_query() |> plan()
    assert delete_all(query) == ~s{DELETE s0.* FROM `schema` AS s0}

    query = from(e in Schema, where: e.x == 123) |> plan()

    assert delete_all(query) ==
             ~s{DELETE s0.* FROM `schema` AS s0 WHERE (s0.`x` = 123)}

    query = Schema |> join(:inner, [p], q in Schema2, on: p.x == q.z) |> plan()

    assert delete_all(query) ==
             ~s{DELETE s0.* FROM `schema` AS s0 INNER JOIN `schema2` AS s1 ON s0.`x` = s1.`z`}

    query = from(e in Schema, where: e.x == 123, join: q in Schema2, on: e.x == q.z) |> plan()

    assert delete_all(query) ==
             ~s{DELETE s0.* FROM `schema` AS s0 } <>
               ~s{INNER JOIN `schema2` AS s1 ON s0.`x` = s1.`z` WHERE (s0.`x` = 123)}

    assert_raise ArgumentError, ":select is not supported in delete_all by MySQL", fn ->
      query = from(e in Schema, where: e.x == 123, select: e.x)
      delete_all(Process.get(:unused, query))
    end
  end

  test "delete all with prefix" do
    query = Schema |> Queryable.to_query() |> Map.put(:prefix, "prefix") |> plan()
    assert delete_all(query) == ~s{DELETE s0.* FROM `prefix`.`schema` AS s0}

    query = Schema |> from(prefix: "first") |> Map.put(:prefix, "prefix") |> plan()
    assert delete_all(query) == ~s{DELETE s0.* FROM `first`.`schema` AS s0}
  end

  ## Partitions and windows

  describe "windows" do
    test "one window" do
      query =
        Schema
        |> select([r], r.x)
        |> windows([r], w: [partition_by: r.x])
        |> plan

      assert all(query) ==
               ~s{SELECT s0.`x` FROM `schema` AS s0 WINDOW `w` AS (PARTITION BY s0.`x`)}
    end

    test "window with subquery" do
      query =
        from(row in Schema, as: :r)
        |> select([r], r.x)
        |> windows([r],
          w: [
            order_by:
              exists(
                from other_schema in "schema",
                  where: other_schema.x == parent_as(:r).x,
                  select: [other_schema.x]
              )
          ]
        )
        |> plan

      assert all(query) ==
               ~s{SELECT s0.`x` FROM `schema` AS s0 WINDOW `w` AS (ORDER BY exists((SELECT ss0.`x` AS `result` FROM `schema` AS ss0 WHERE (ss0.`x` = s0.`x`))))}
    end

    test "two windows" do
      query =
        Schema
        |> select([r], r.x)
        |> windows([r], w1: [partition_by: r.x], w2: [partition_by: r.y])
        |> plan()

      assert all(query) ==
               ~s{SELECT s0.`x` FROM `schema` AS s0 WINDOW `w1` AS (PARTITION BY s0.`x`), `w2` AS (PARTITION BY s0.`y`)}
    end

    test "count over window" do
      query =
        Schema
        |> windows([r], w: [partition_by: r.x])
        |> select([r], count(r.x) |> over(:w))
        |> plan()

      assert all(query) ==
               ~s{SELECT count(s0.`x`) OVER `w` FROM `schema` AS s0 WINDOW `w` AS (PARTITION BY s0.`x`)}
    end

    test "count over all" do
      query =
        Schema
        |> select([r], count(r.x) |> over)
        |> plan()

      assert all(query) == ~s{SELECT count(s0.`x`) OVER () FROM `schema` AS s0}
    end

    test "row_number over all" do
      query =
        Schema
        |> select(row_number |> over)
        |> plan()

      assert all(query) == ~s{SELECT row_number() OVER () FROM `schema` AS s0}
    end

    test "nth_value over all" do
      query =
        Schema
        |> select([r], nth_value(r.x, 42) |> over)
        |> plan()

      assert all(query) == ~s{SELECT nth_value(s0.`x`, 42) OVER () FROM `schema` AS s0}
    end

    test "lag/2 over all" do
      query =
        Schema
        |> select([r], lag(r.x, 42) |> over)
        |> plan()

      assert all(query) == ~s{SELECT lag(s0.`x`, 42) OVER () FROM `schema` AS s0}
    end

    test "custom aggregation over all" do
      query =
        Schema
        |> select([r], fragment("custom_function(?)", r.x) |> over)
        |> plan()

      assert all(query) == ~s{SELECT custom_function(s0.`x`) OVER () FROM `schema` AS s0}
    end

    test "partition by and order by on window" do
      query =
        Schema
        |> windows([r], w: [partition_by: [r.x, r.z], order_by: r.x])
        |> select([r], r.x)
        |> plan()

      assert all(query) ==
               ~s{SELECT s0.`x` FROM `schema` AS s0 WINDOW `w` AS (PARTITION BY s0.`x`, s0.`z` ORDER BY s0.`x`)}
    end

    test "partition by and order by on over" do
      query = select(Schema, [r], count(r.x) |> over(partition_by: [r.x, r.z], order_by: r.x))

      query = query |> plan()

      assert all(query) ==
               ~s{SELECT count(s0.`x`) OVER (PARTITION BY s0.`x`, s0.`z` ORDER BY s0.`x`) FROM `schema` AS s0}
    end

    test "frame clause" do
      query =
        select(
          Schema,
          [r],
          count(r.x)
          |> over(
            partition_by: [r.x, r.z],
            order_by: r.x,
            frame: fragment("ROWS BETWEEN 2 PRECEDING AND 2 FOLLOWING")
          )
        )

      query = query |> plan()

      assert all(query) ==
               ~s{SELECT count(s0.`x`) OVER (PARTITION BY s0.`x`, s0.`z` ORDER BY s0.`x` ROWS BETWEEN 2 PRECEDING AND 2 FOLLOWING) FROM `schema` AS s0}
    end
  end

  ## Joins

  test "join" do
    query =
      Schema |> join(:inner, [p], q in Schema2, on: p.x == q.z) |> select([], true) |> plan()

    assert all(query) ==
             ~s{SELECT TRUE FROM `schema` AS s0 INNER JOIN `schema2` AS s1 ON s0.`x` = s1.`z`}

    query =
      Schema
      |> join(:inner, [p], q in Schema2, on: p.x == q.z)
      |> join(:inner, [], Schema, on: true)
      |> select([], true)
      |> plan()

    assert all(query) ==
             ~s{SELECT TRUE FROM `schema` AS s0 INNER JOIN `schema2` AS s1 ON s0.`x` = s1.`z` } <>
               ~s{INNER JOIN `schema` AS s2 ON TRUE}
  end

  test "join with hints" do
    assert Schema
           |> join(:inner, [p], q in Schema2, on: true, hints: ["USE INDEX FOO", "USE INDEX BAR"])
           |> select([], true)
           |> plan()
           |> all() ==
             ~s{SELECT TRUE FROM `schema` AS s0 INNER JOIN `schema2` AS s1 USE INDEX FOO USE INDEX BAR ON TRUE}
  end

  test "join with nothing bound" do
    query = Schema |> join(:inner, [], q in Schema2, on: q.z == q.z) |> select([], true) |> plan()

    assert all(query) ==
             ~s{SELECT TRUE FROM `schema` AS s0 INNER JOIN `schema2` AS s1 ON s1.`z` = s1.`z`}
  end

  test "join without schema" do
    query =
      "posts" |> join(:inner, [p], q in "comments", on: p.x == q.z) |> select([], true) |> plan()

    assert all(query) ==
             ~s{SELECT TRUE FROM `posts` AS p0 INNER JOIN `comments` AS c1 ON p0.`x` = c1.`z`}
  end

  test "join with subquery" do
    posts = subquery("posts" |> where(title: ^"hello") |> select([r], %{x: r.x, y: r.y}))

    query =
      "comments"
      |> join(:inner, [c], p in subquery(posts), on: true)
      |> select([_, p], p.x)
      |> plan()

    assert all(query) ==
             ~s{SELECT s1.`x` FROM `comments` AS c0 } <>
               ~s{INNER JOIN (SELECT sp0.`x` AS `x`, sp0.`y` AS `y` FROM `posts` AS sp0 WHERE (sp0.`title` = ?)) AS s1 ON TRUE}

    posts = subquery("posts" |> where(title: ^"hello") |> select([r], %{x: r.x, z: r.y}))

    query =
      "comments"
      |> join(:inner, [c], p in subquery(posts), on: true)
      |> select([_, p], p)
      |> plan()

    assert all(query) ==
             ~s{SELECT s1.`x`, s1.`z` FROM `comments` AS c0 } <>
               ~s{INNER JOIN (SELECT sp0.`x` AS `x`, sp0.`y` AS `z` FROM `posts` AS sp0 WHERE (sp0.`title` = ?)) AS s1 ON TRUE}

    posts =
      subquery("posts" |> where(title: parent_as(:comment).subtitle) |> select([r], r.title))

    query =
      "comments"
      |> from(as: :comment)
      |> join(:inner, [c], p in subquery(posts), on: true)
      |> select([_, p], p)
      |> plan()

    assert all(query) ==
             "SELECT s1.`title` FROM `comments` AS c0 " <>
               "INNER JOIN (SELECT sp0.`title` AS `title` FROM `posts` AS sp0 WHERE (sp0.`title` = c0.`subtitle`)) AS s1 ON TRUE"
  end

  test "join with prefix" do
    query =
      Schema
      |> join(:inner, [p], q in Schema2, on: p.x == q.z)
      |> select([], true)
      |> Map.put(:prefix, "prefix")
      |> plan()

    assert all(query) ==
             ~s{SELECT TRUE FROM `prefix`.`schema` AS s0 INNER JOIN `prefix`.`schema2` AS s1 ON s0.`x` = s1.`z`}

    query =
      Schema
      |> from(prefix: "first")
      |> join(:inner, [p], q in Schema2, on: p.x == q.z, prefix: "second")
      |> select([], true)
      |> Map.put(:prefix, "prefix")
      |> plan()

    assert all(query) ==
             ~s{SELECT TRUE FROM `first`.`schema` AS s0 INNER JOIN `second`.`schema2` AS s1 ON s0.`x` = s1.`z`}
  end

  test "join with fragment" do
    query =
      Schema
      |> join(
        :inner,
        [p],
        q in fragment("SELECT * FROM schema2 AS s2 WHERE s2.id = ? AND s2.field = ?", p.x, ^10),
        on: true
      )
      |> select([p], {p.id, ^0})
      |> where([p], p.id > 0 and p.id < ^100)
      |> plan()

    assert all(query) ==
             ~s{SELECT s0.`id`, ? FROM `schema` AS s0 INNER JOIN } <>
               ~s{(SELECT * FROM schema2 AS s2 WHERE s2.id = s0.`x` AND s2.field = ?) AS f1 ON TRUE } <>
               ~s{WHERE ((s0.`id` > 0) AND (s0.`id` < ?))}
  end

  test "join with fragment and on defined" do
    query =
      Schema
      |> join(:inner, [p], q in fragment("SELECT * FROM schema2"), on: q.id == p.id)
      |> select([p], {p.id, ^0})
      |> plan()

    assert all(query) ==
             ~s{SELECT s0.`id`, ? FROM `schema` AS s0 INNER JOIN } <>
               ~s{(SELECT * FROM schema2) AS f1 ON f1.`id` = s0.`id`}
  end

  test "join with query interpolation" do
    inner = Ecto.Queryable.to_query(Schema2)

    query =
      from(p in Schema, left_join: c in ^inner, on: true, select: {p.id, c.id})
      |> plan()

    assert all(query) ==
             "SELECT s0.`id`, s1.`id` FROM `schema` AS s0 LEFT OUTER JOIN `schema2` AS s1 ON TRUE"
  end

  test "update all with interpolated join query" do
    inner = from(s in Schema2, where: s.z > 10)

    query =
      from(m in Schema, join: x in ^inner, on: m.x == x.z, update: [set: [x: 0]])
      |> plan(:update_all)

    assert update_all(query) ==
             ~s{UPDATE `schema` AS s0, `schema2` AS s1 SET s0.`x` = 0 WHERE ((s1.`z` > 10) AND (s0.`x` = s1.`z`))}
  end

  test "delete all with interpolated join query" do
    inner = from(s in Schema2, where: s.z > 10)
    query = from(m in Schema, join: x in ^inner, on: m.x == x.z) |> plan(:delete_all)

    assert delete_all(query) ==
             ~s{DELETE s0.* FROM `schema` AS s0 INNER JOIN `schema2` AS s1 ON (s1.`z` > 10) AND (s0.`x` = s1.`z`)}
  end

  test "lateral join with fragment" do
    query =
      Schema
      |> join(
        :inner_lateral,
        [p],
        q in fragment("SELECT * FROM schema2 AS s2 WHERE s2.id = ? AND s2.field = ?", p.x, ^10),
        on: true
      )
      |> select([p, q], {p.id, q.z})
      |> where([p], p.id > 0 and p.id < ^100)
      |> plan()

    assert all(query) ==
             ~s{SELECT s0.`id`, f1.`z` FROM `schema` AS s0 INNER JOIN LATERAL } <>
               ~s{(SELECT * FROM schema2 AS s2 WHERE s2.id = s0.`x` AND s2.field = ?) AS f1 ON TRUE } <>
               ~s{WHERE ((s0.`id` > 0) AND (s0.`id` < ?))}
  end

  test "cross lateral join with fragment" do
    query =
      Schema
      |> join(
        :cross_lateral,
        [p],
        q in fragment("SELECT * FROM schema2 AS s2 WHERE s2.id = ? AND s2.field = ?", p.x, ^10)
      )
      |> select([p, q], {p.id, q.z})
      |> where([p], p.id > 0 and p.id < ^100)
      |> plan()

    assert all(query) ==
             ~s{SELECT s0.`id`, f1.`z` FROM `schema` AS s0 CROSS JOIN LATERAL } <>
               ~s{(SELECT * FROM schema2 AS s2 WHERE s2.id = s0.`x` AND s2.field = ?) AS f1 } <>
               ~s{WHERE ((s0.`id` > 0) AND (s0.`id` < ?))}
  end

  test "cross join" do
    query = from(p in Schema, cross_join: c in Schema2, select: {p.id, c.id}) |> plan()

    assert all(query) ==
             "SELECT s0.`id`, s1.`id` FROM `schema` AS s0 CROSS JOIN `schema2` AS s1"
  end

  test "join produces correct bindings" do
    query = from(p in Schema, join: c in Schema2, on: true)
    query = from(p in query, join: c in Schema2, on: true, select: {p.id, c.id})
    query = plan(query)

    assert all(query) ==
             "SELECT s0.`id`, s2.`id` FROM `schema` AS s0 INNER JOIN `schema2` AS s1 ON TRUE INNER JOIN `schema2` AS s2 ON TRUE"
  end

  ## Associations

  test "association join belongs_to" do
    query = Schema2 |> join(:inner, [c], p in assoc(c, :post)) |> select([], true) |> plan()

    assert all(query) ==
             "SELECT TRUE FROM `schema2` AS s0 INNER JOIN `schema` AS s1 ON s1.`x` = s0.`z`"
  end

  test "association join has_many" do
    query = Schema |> join(:inner, [p], c in assoc(p, :comments)) |> select([], true) |> plan()

    assert all(query) ==
             "SELECT TRUE FROM `schema` AS s0 INNER JOIN `schema2` AS s1 ON s1.`z` = s0.`x`"
  end

  test "association join has_one" do
    query = Schema |> join(:inner, [p], pp in assoc(p, :permalink)) |> select([], true) |> plan()

    assert all(query) ==
             "SELECT TRUE FROM `schema` AS s0 INNER JOIN `schema3` AS s1 ON s1.`id` = s0.`y`"
  end

  # Schema based

  test "insert" do
    query = insert(nil, "schema", [:x, :y], [[:x, :y]], {:raise, [], []}, [])
    assert query == ~s{INSERT INTO `schema` (`x`,`y`) VALUES (?,?)}

    query = insert(nil, "schema", [:x, :y], [[:x, :y], [nil, :y]], {:raise, [], []}, [])
    assert query == ~s{INSERT INTO `schema` (`x`,`y`) VALUES (?,?),(DEFAULT,?)}

    query = insert(nil, "schema", [], [[]], {:raise, [], []}, [])
    assert query == ~s{INSERT INTO `schema` () VALUES ()}

    query = insert("prefix", "schema", [], [[]], {:raise, [], []}, [])
    assert query == ~s{INSERT INTO `prefix`.`schema` () VALUES ()}

    assert_raise ArgumentError, ":returning is not supported in insert/insert_all by MySQL", fn ->
      insert(nil, "schema", [:x, :y], [[:x, :y]], {:raise, [], []}, [:x, :y])
    end
  end

  test "insert with on duplicate key" do
    # Default :nothing uses ON DUPLICATE KEY UPDATE workaround
    query = insert(nil, "schema", [:x, :y], [[:x, :y]], {:nothing, [], []}, [])

    assert query ==
             ~s{INSERT INTO `schema` (`x`,`y`) VALUES (?,?) ON DUPLICATE KEY UPDATE `x` = `x`}

    update = from("schema", update: [set: [z: "foo"]]) |> plan(:update_all)
    query = insert(nil, "schema", [:x, :y], [[:x, :y]], {update, [], []}, [])

    assert query ==
             ~s{INSERT INTO `schema` (`x`,`y`) VALUES (?,?) ON DUPLICATE KEY UPDATE `z` = 'foo'}

    query = insert(nil, "schema", [:x, :y], [[:x, :y]], {[:x, :y], [], []}, [])

    assert query ==
             ~s{INSERT INTO `schema` (`x`,`y`) VALUES (?,?) ON DUPLICATE KEY UPDATE `x` = VALUES(`x`),`y` = VALUES(`y`)}

    assert_raise ArgumentError,
                 ":conflict_target is not supported in insert/insert_all by MySQL",
                 fn ->
                   insert(nil, "schema", [:x, :y], [[:x, :y]], {[:x, :y], [], [:x]}, [])
                 end

    assert_raise ArgumentError,
                 "Using a query with :where in combination with the :on_conflict option is not supported by MySQL",
                 fn ->
                   update =
                     from("schema", update: [set: [x: ^"foo"]], where: [z: "bar"])
                     |> plan(:update_all)

                   insert(nil, "schema", [:x, :y], [[:x, :y]], {update, [], []}, [])
                 end
  end

  test "insert with insert_mode: :ignore" do
    query =
      insert(
        nil,
        "schema",
        [:x, :y],
        [[:x, :y]],
        {:nothing, [], []},
        [],
        insert_mode: :ignore
      )

    assert query == ~s{INSERT IGNORE INTO `schema` (`x`,`y`) VALUES (?,?)}
  end

  test "insert with query" do
    select_query = from("schema", select: [:id]) |> plan(:all)

    query =
      insert(
        nil,
        "schema",
        [:x, :y, :z],
        [[:x, {select_query, 2}, :z], [nil, nil, {select_query, 1}]],
        {:raise, [], []},
        []
      )

    assert query ==
             ~s{INSERT INTO `schema` (`x`,`y`,`z`) VALUES (?,(SELECT s0.`id` FROM `schema` AS s0),?),(DEFAULT,DEFAULT,(SELECT s0.`id` FROM `schema` AS s0))}
  end

  test "insert with query as rows" do
    query = from(s in "schema", select: %{foo: fragment("3"), bar: s.bar}) |> plan(:all)
    query = insert(nil, "schema", [:foo, :bar], query, {:raise, [], []}, [])

    assert query ==
             ~s{INSERT INTO `schema` (`foo`,`bar`) (SELECT 3, s0.`bar` FROM `schema` AS s0)}
  end

  test "update" do
    query = update(nil, "schema", [:id], [x: 1, y: 2], [])
    assert query == ~s{UPDATE `schema` SET `id` = ? WHERE `x` = ? AND `y` = ?}

    query = update("prefix", "schema", [:id], [x: 1, y: 2], [])
    assert query == ~s{UPDATE `prefix`.`schema` SET `id` = ? WHERE `x` = ? AND `y` = ?}

    query = update("prefix", "schema", [:id], [x: 1, y: nil], [])
    assert query == ~s{UPDATE `prefix`.`schema` SET `id` = ? WHERE `x` = ? AND `y` IS NULL}
  end

  test "delete" do
    query = delete(nil, "schema", [x: 1, y: 2], [])
    assert query == ~s{DELETE FROM `schema` WHERE `x` = ? AND `y` = ?}

    query = delete("prefix", "schema", [x: 1, y: 2], [])
    assert query == ~s{DELETE FROM `prefix`.`schema` WHERE `x` = ? AND `y` = ?}

    query = delete(nil, "schema", [x: nil, y: 1], [])
    assert query == ~s{DELETE FROM `schema` WHERE `x` IS NULL AND `y` = ?}
  end

  # Values List

  test "values list: all" do
    uuid = Ecto.UUID.generate()
    values = [%{bid: uuid, num: 1}, %{num: 2, bid: uuid}]
    types = %{bid: Ecto.UUID, num: :integer}

    query =
      from(v1 in values(values, types),
        join: v2 in values(values, types),
        on: v1.bid == v2.bid,
        select: v2,
        where: v1.num == ^2
      )
      |> plan()
      |> all()

    cast_types = %{bid: "binary(16)", num: "signed"}
    from_values_text = values_text(values, cast_types)
    join_values_text = values_text(values, cast_types)
    select_fields = Enum.map_join(types, ", ", fn {field, _} -> "v1.`#{field}`" end)
    field_names = Enum.map_join(types, ",", fn {field, _} -> "`#{field}`" end)

    assert query ==
             ~s{SELECT #{select_fields} } <>
               ~s{FROM (#{from_values_text}) AS v0 (#{field_names}) } <>
               ~s{INNER JOIN (#{join_values_text}) AS v1 (#{field_names}) ON v0.`bid` = v1.`bid` } <>
               ~s{WHERE (v0.`num` = ?)}
  end

  test "values list: delete_all" do
    uuid = Ecto.UUID.generate()
    values = [%{bid: uuid, num: 1}, %{num: 2, bid: uuid}]
    types = %{bid: Ecto.UUID, num: :integer}

    query =
      from(s in "schema", join: v in values(values, types), on: s.x == v.num, where: v.num == ^2)
      |> plan(:delete_all)
      |> delete_all()

    cast_types = %{bid: "binary(16)", num: "signed"}
    values_text = values_text(values, cast_types)
    fields = Enum.map_join(types, ",", fn {field, _} -> "`#{field}`" end)

    assert query ==
             ~s{DELETE s0.* FROM `schema` AS s0 } <>
               ~s{INNER JOIN (#{values_text}) AS v1 (#{fields}) } <>
               ~s{ON s0.`x` = v1.`num` WHERE (v1.`num` = ?)}
  end

  test "values list: update_all" do
    uuid = Ecto.UUID.generate()
    values = [%{bid: uuid, num: 1}, %{num: 2, bid: uuid}]
    types = %{bid: Ecto.UUID, num: :integer}

    query =
      from(s in "schema",
        join: v in values(values, types),
        on: s.x == v.num,
        where: v.num == ^2,
        update: [set: [y: v.num]]
      )
      |> plan(:update_all)
      |> update_all()

    cast_types = %{bid: "binary(16)", num: "signed"}
    values_text = values_text(values, cast_types)
    fields = Enum.map_join(types, ",", fn {field, _} -> "`#{field}`" end)

    assert query ==
             ~s{UPDATE `schema` AS s0, } <>
               ~s{(#{values_text}) AS v1 (#{fields}) } <>
               ~s{SET s0.`y` = v1.`num` WHERE (s0.`x` = v1.`num`) AND (v1.`num` = ?)}
  end

  test "update_all with parameters in join sources" do
    values = [%{num: 1}]
    types = %{num: :integer}
    message = ~r"does not support fragments or values lists with parameters in update_all joins"

    # Parameters in the updates come first in the planner but last in the SQL
    query =
      from(s in "schema",
        join: v in values(values, types),
        on: s.x == v.num,
        update: [set: [y: ^1]]
      )

    assert_raise Ecto.QueryError, message, fn -> query |> plan(:update_all) |> update_all() end

    query =
      from(s in "schema",
        join: f in fragment("SELECT ? AS num", ^1),
        on: s.x == f.num,
        update: [set: [y: fragment("? + ?", s.y, type(^1, :integer))]]
      )

    assert_raise Ecto.QueryError, message, fn -> query |> plan(:update_all) |> update_all() end

    # The same for conditions of previous joins
    query =
      from(s in "schema",
        join: s2 in "schema2",
        on: s.x == s2.x and s2.y == ^1,
        join: v in values(values, types),
        on: s.x == v.num,
        update: [set: [y: v.num]]
      )

    assert_raise Ecto.QueryError, message, fn -> query |> plan(:update_all) |> update_all() end

    # Parameters in the condition of the same join and in the wheres are fine
    query =
      from(s in "schema",
        join: f in fragment("SELECT ? AS num", ^1),
        on: s.x == f.num and s.y == ^2,
        where: s.z == ^3,
        update: [set: [y: f.num]]
      )

    assert query |> plan(:update_all) |> update_all() ==
             ~s{UPDATE `schema` AS s0, (SELECT ? AS num) AS f1 SET s0.`y` = f1.`num` } <>
               ~s{WHERE ((s0.`x` = f1.`num`) AND (s0.`y` = ?)) AND (s0.`z` = ?)}

    # Empty lists have no parameters
    query =
      from(s in "schema",
        join: s2 in "schema2",
        on: s.x == s2.x and s2.y not in ^[],
        join: f in fragment("SELECT ? AS num", ^1),
        on: s.x == f.num,
        update: [set: [y: f.num]]
      )

    assert query |> plan(:update_all) |> update_all() ==
             ~s{UPDATE `schema` AS s0, `schema2` AS s1, (SELECT ? AS num) AS f2 } <>
               ~s{SET s0.`y` = f2.`num` } <>
               ~s{WHERE ((s0.`x` = s1.`x`) AND (NOT (false))) AND (s0.`x` = f2.`num`)}
  end

  defp values_text(values, types) do
    types = Map.to_list(types)

    [
      "VALUES ",
      Enum.map_intersperse(values, ?,, fn _ ->
        ["ROW(", values_expr(types), ?)]
      end)
    ]
    |> IO.iodata_to_binary()
  end

  defp values_expr(types) do
    Enum.map_intersperse(types, ?,, fn {field, _} ->
      ["CAST(", ??, " AS ", types[field], ?)]
    end)
  end

  test "field/2 with string name" do
    query = from(s in "schema", select: field(s, "x")) |> plan(:all) |> all()
    assert query == ~s{SELECT s0.`x` FROM `schema` AS s0}

    query =
      from(s in "schema", as: :schema, select: field(as(:schema), "x")) |> plan(:all) |> all()

    assert query == ~s{SELECT s0.`x` FROM `schema` AS s0}
  end

  # DDL

  import Ecto.Migration,
    only: [table: 1, table: 2, index: 2, index: 3, constraint: 2, constraint: 3]

  test "executing a string during migration" do
    assert execute_ddl("example") == ["example"]
  end

  test "create table" do
    create =
      {:create, table(:posts),
       [
         {:add, :name, :string, [default: "Untitled", size: 20, null: false]},
         {:add, :token, :binary, [size: 20, null: false]},
         {:add, :price, :numeric, [precision: 8, scale: 2, default: {:fragment, "expr"}]},
         {:add, :on_hand, :integer, [default: 0, null: true]},
         {:add, :likes, :"smallint unsigned", [default: 0, null: false]},
         {:add, :published_at, :"datetime(6)", [null: true]},
         {:add, :is_active, :boolean, [default: true]}
       ]}

    assert execute_ddl(create) == [
             """
             CREATE TABLE `posts` (`name` varchar(20) DEFAULT 'Untitled' NOT NULL,
             `token` varbinary(20) NOT NULL,
             `price` numeric(8,2) DEFAULT expr,
             `on_hand` integer DEFAULT 0 NULL,
             `likes` smallint unsigned DEFAULT 0 NOT NULL,
             `published_at` datetime(6) NULL,
             `is_active` boolean DEFAULT true) ENGINE = INNODB
             """
             |> remove_newlines
           ]
  end

  test "create empty table" do
    create = {:create, table(:posts), []}

    assert execute_ddl(create) == [
             """
             CREATE TABLE `posts` ENGINE = INNODB
             """
             |> remove_newlines
           ]
  end

  test "create table with prefix" do
    create =
      {:create, table(:posts, prefix: "foo"),
       [{:add, :category_0, %Reference{table: :categories}, []}]}

    assert execute_ddl(create) == [
             """
             CREATE TABLE `foo`.`posts` (`category_0` BIGINT UNSIGNED,
             CONSTRAINT `posts_category_0_fkey` FOREIGN KEY (`category_0`) REFERENCES `foo`.`categories`(`id`)) ENGINE = INNODB
             """
             |> remove_newlines
           ]
  end

  test "create table with comment on columns and table" do
    create =
      {:create, table(:posts, comment: "comment", prefix: "foo"),
       [
         {:add, :category_0, %Reference{table: :categories}, [comment: "column comment"]},
         {:add, :created_at, :datetime, []},
         {:add, :updated_at, :datetime, [comment: "column comment 2"]}
       ]}

    assert execute_ddl(create) == [
             """
             CREATE TABLE `foo`.`posts` (`category_0` BIGINT UNSIGNED COMMENT 'column comment',
             CONSTRAINT `posts_category_0_fkey` FOREIGN KEY (`category_0`) REFERENCES `foo`.`categories`(`id`),
             `created_at` datetime, `updated_at` datetime COMMENT 'column comment 2') COMMENT = 'comment' ENGINE = INNODB
             """
             |> remove_newlines
           ]
  end

  test "create table with engine" do
    create =
      {:create, table(:posts, engine: :myisam), [{:add, :id, :serial, [primary_key: true]}]}

    assert execute_ddl(create) ==
             [
               ~s|CREATE TABLE `posts` (`id` bigint unsigned not null auto_increment, PRIMARY KEY (`id`)) ENGINE = MYISAM|
             ]
  end

  test "create table with references" do
    create =
      {:create, table(:posts),
       [
         {:add, :id, :serial, [primary_key: true]},
         {:add, :category_0, %Reference{table: :categories}, []},
         {:add, :category_1, %Reference{table: :categories, name: :foo_bar}, []},
         {:add, :category_2, %Reference{table: :categories, on_delete: :nothing}, []},
         {:add, :category_3, %Reference{table: :categories, on_delete: :delete_all},
          [null: false]},
         {:add, :category_4, %Reference{table: :categories, on_delete: :nilify_all}, []},
         {:add, :category_5,
          %Reference{table: :categories, options: [prefix: "foo"], on_delete: :nilify_all}, []},
         {:add, :category_6,
          %Reference{table: :categories, with: [here: :there], on_delete: :nilify_all}, []}
       ]}

    assert execute_ddl(create) == [
             """
             CREATE TABLE `posts` (`id` bigint unsigned not null auto_increment,
             `category_0` BIGINT UNSIGNED,
             CONSTRAINT `posts_category_0_fkey` FOREIGN KEY (`category_0`) REFERENCES `categories`(`id`),
             `category_1` BIGINT UNSIGNED,
             CONSTRAINT `foo_bar` FOREIGN KEY (`category_1`) REFERENCES `categories`(`id`),
             `category_2` BIGINT UNSIGNED,
             CONSTRAINT `posts_category_2_fkey` FOREIGN KEY (`category_2`) REFERENCES `categories`(`id`),
             `category_3` BIGINT UNSIGNED NOT NULL,
             CONSTRAINT `posts_category_3_fkey` FOREIGN KEY (`category_3`) REFERENCES `categories`(`id`) ON DELETE CASCADE,
             `category_4` BIGINT UNSIGNED,
             CONSTRAINT `posts_category_4_fkey` FOREIGN KEY (`category_4`) REFERENCES `categories`(`id`) ON DELETE SET NULL,
             `category_5` BIGINT UNSIGNED,
             CONSTRAINT `posts_category_5_fkey` FOREIGN KEY (`category_5`) REFERENCES `foo`.`categories`(`id`) ON DELETE SET NULL,
             `category_6` BIGINT UNSIGNED,
             CONSTRAINT `posts_category_6_fkey` FOREIGN KEY (`category_6`,`here`) REFERENCES `categories`(`id`,`there`) ON DELETE SET NULL,
             PRIMARY KEY (`id`)) ENGINE = INNODB
             """
             |> remove_newlines
           ]

    create =
      {:create, table(:posts),
       [
         {:add, :category_1, %Reference{table: :categories, on_delete: {:nilify, [:category_1]}},
          []}
       ]}

    msg = "MySQL adapter does not support the `{:nilify, columns}` action for `:on_delete`"
    assert_raise ArgumentError, msg, fn -> execute_ddl(create) end

    create =
      {:create, table(:posts),
       [
         {:add, :category_1, %Reference{table: :categories, on_delete: :default_all}, []}
       ]}

    msg = "MySQL adapter does not support the `:default_all` action for `:on_delete`"
    assert_raise ArgumentError, msg, fn -> execute_ddl(create) end

    create =
      {:create, table(:posts),
       [
         {:add, :category_1, %Reference{table: :categories, on_delete: {:default, [:category_1]}},
          []}
       ]}

    msg = "MySQL adapter does not support the `{:default, columns}` action for `:on_delete`"
    assert_raise ArgumentError, msg, fn -> execute_ddl(create) end
  end

  test "create table with options" do
    create =
      {:create, table(:posts, options: "WITH FOO=BAR"),
       [{:add, :id, :serial, [primary_key: true]}, {:add, :created_at, :datetime, []}]}

    assert execute_ddl(create) ==
             [
               ~s|CREATE TABLE `posts` (`id` bigint unsigned not null auto_increment, `created_at` datetime, PRIMARY KEY (`id`)) ENGINE = INNODB WITH FOO=BAR|
             ]
  end

  test "create table with both engine and options" do
    create =
      {:create, table(:posts, engine: :myisam, options: "WITH FOO=BAR"),
       [{:add, :id, :serial, [primary_key: true]}, {:add, :created_at, :datetime, []}]}

    assert execute_ddl(create) ==
             [
               ~s|CREATE TABLE `posts` (`id` bigint unsigned not null auto_increment, `created_at` datetime, PRIMARY KEY (`id`)) ENGINE = MYISAM WITH FOO=BAR|
             ]
  end

  test "create table with modifiers" do
    create =
      {:create, table(:posts, modifiers: "TEMPORARY"),
       [
         {:add, :id, :serial, [primary_key: true]},
         {:add, :created_at, :naive_datetime, []}
       ]}

    assert execute_ddl(create) == [
             """
             CREATE TEMPORARY TABLE `posts` (`id` bigint unsigned not null auto_increment, `created_at` datetime, PRIMARY KEY (`id`)) ENGINE = INNODB
             """
             |> remove_newlines
           ]
  end

  test "create table with composite key" do
    create =
      {:create, table(:posts),
       [
         {:add, :a, :integer, [primary_key: true]},
         {:add, :b, :integer, [primary_key: true]},
         {:add, :name, :string, []}
       ]}

    assert execute_ddl(create) == [
             """
             CREATE TABLE `posts` (`a` integer, `b` integer, `name` varchar(255), PRIMARY KEY (`a`,`b`)) ENGINE = INNODB
             """
             |> remove_newlines
           ]
  end

  test "create table with generated column" do
    create =
      {:create, table(:posts),
       [
         {:add, :id, :integer, [primary_key: true]},
         {:add, :id_float, :float, [generated: ~s|(CAST(id AS double))|]}
       ]}

    assert execute_ddl(create) == [
             """
             CREATE TABLE `posts` (`id` integer, `id_float` double AS (CAST(id AS double)), PRIMARY KEY (`id`)) ENGINE = INNODB
             """
             |> remove_newlines
           ]
  end

  test "create table with a map column, and a map default with values" do
    default = %{foo: "bar", baz: "boom"}
    default_text = "'{" <> Enum.map_join(default, ",", fn {k, v} -> ~s{"#{k}":"#{v}"} end) <> "}'"

    create =
      {:create, table(:posts),
       [
         {:add, :a, :map, [default: default]}
       ]}

    assert execute_ddl(create) == [
             """
             CREATE TABLE `posts` (`a` json DEFAULT (#{default_text})) ENGINE = INNODB
             """
             |> remove_newlines
           ]
  end

  test "create table with time columns" do
    create =
      {:create, table(:posts),
       [{:add, :published_at, :time, [precision: 3]}, {:add, :submitted_at, :time, []}]}

    assert execute_ddl(create) == [
             """
             CREATE TABLE `posts`
             (`published_at` time,
             `submitted_at` time)
             ENGINE = INNODB
             """
             |> remove_newlines
           ]
  end

  test "create table with time_usec columns" do
    create =
      {:create, table(:posts),
       [{:add, :published_at, :time_usec, [precision: 3]}, {:add, :submitted_at, :time_usec, []}]}

    assert execute_ddl(create) == [
             """
             CREATE TABLE `posts`
             (`published_at` time(3),
             `submitted_at` time(6))
             ENGINE = INNODB
             """
             |> remove_newlines
           ]
  end

  test "create table with utc_datetime columns" do
    create =
      {:create, table(:posts),
       [
         {:add, :published_at, :utc_datetime, [precision: 3]},
         {:add, :submitted_at, :utc_datetime, []}
       ]}

    assert execute_ddl(create) == [
             """
             CREATE TABLE `posts`
             (`published_at` datetime,
             `submitted_at` datetime)
             ENGINE = INNODB
             """
             |> remove_newlines
           ]
  end

  test "create table with utc_datetime_usec columns" do
    create =
      {:create, table(:posts),
       [
         {:add, :published_at, :utc_datetime_usec, [precision: 3]},
         {:add, :submitted_at, :utc_datetime_usec, []}
       ]}

    assert execute_ddl(create) == [
             """
             CREATE TABLE `posts`
             (`published_at` datetime(3),
             `submitted_at` datetime(6))
             ENGINE = INNODB
             """
             |> remove_newlines
           ]
  end

  test "create table with naive_datetime columns" do
    create =
      {:create, table(:posts),
       [
         {:add, :published_at, :naive_datetime, [precision: 3]},
         {:add, :submitted_at, :naive_datetime, []}
       ]}

    assert execute_ddl(create) == [
             """
             CREATE TABLE `posts`
             (`published_at` datetime,
             `submitted_at` datetime)
             ENGINE = INNODB
             """
             |> remove_newlines
           ]
  end

  test "create table with naive_datetime_usec columns" do
    create =
      {:create, table(:posts),
       [
         {:add, :published_at, :naive_datetime_usec, [precision: 3]},
         {:add, :submitted_at, :naive_datetime_usec, []}
       ]}

    assert execute_ddl(create) == [
             """
             CREATE TABLE `posts`
             (`published_at` datetime(3),
             `submitted_at` datetime(6))
             ENGINE = INNODB
             """
             |> remove_newlines
           ]
  end

  test "create table with an unsupported type" do
    create =
      {:create, table(:posts),
       [
         {:add, :a, {:a, :b, :c}, [default: %{}]}
       ]}

    assert_raise ArgumentError,
                 "unsupported type `{:a, :b, :c}`. " <>
                   "The type can either be an atom, a string or a tuple of the form " <>
                   "`{:map, t}` where `t` itself follows the same conditions.",
                 fn -> execute_ddl(create) end
  end

  test "drop table" do
    drop = {:drop, table(:posts), :restrict}
    assert execute_ddl(drop) == [~s|DROP TABLE `posts`|]
  end

  test "drop table with prefixes" do
    drop = {:drop, table(:posts, prefix: "foo"), :restrict}
    assert execute_ddl(drop) == [~s|DROP TABLE `foo`.`posts`|]
  end

  test "alter table" do
    alter =
      {:alter, table(:posts),
       [
         {:add, :title, :string, [default: "Untitled", size: 100, null: false]},
         {:add, :author_id, %Reference{table: :author}, [after: :title]},
         {:add_if_not_exists, :subtitle, :string, [size: 100, null: false]},
         {:add_if_not_exists, :editor_id, %Reference{table: :editor}, [after: :subtitle]},
         {:modify, :price, :numeric, [precision: 8, scale: 2, null: true]},
         {:modify, :cost, :integer, [null: false, default: nil]},
         {:modify, :permalink_id, %Reference{table: :permalinks}, null: false},
         {:modify, :status, :string, from: :integer},
         {:modify, :user_id, :integer, from: %Reference{table: :users}},
         {:modify, :space_id, :integer,
          null: true, from: {%Reference{table: :author}, null: false}},
         {:modify, :group_id, %Reference{table: :groups, column: :gid},
          from: %Reference{table: :groups}},
         {:modify, :status, :string,
          [null: false, size: 100, from: {:integer, null: true, size: 50}]},
         {:remove, :summary},
         {:remove, :body, :text, []},
         {:remove, :space_id, %Reference{table: :author}, []},
         {:remove_if_exists, :body, :text},
         {:remove_if_exists, :body},
         {:remove_if_exists, :space_id, %Reference{table: :author}}
       ]}

    assert execute_ddl(alter) == [
             """
             ALTER TABLE `posts` ADD `title` varchar(100) DEFAULT 'Untitled' NOT NULL,
             ADD `author_id` BIGINT UNSIGNED AFTER `title`,
             ADD CONSTRAINT `posts_author_id_fkey` FOREIGN KEY (`author_id`) REFERENCES `author`(`id`),
             ADD IF NOT EXISTS `subtitle` varchar(100) NOT NULL,
             ADD IF NOT EXISTS `editor_id` BIGINT UNSIGNED AFTER `subtitle`,
             ADD CONSTRAINT `posts_editor_id_fkey` FOREIGN KEY IF NOT EXISTS (`editor_id`) REFERENCES `editor`(`id`),
             MODIFY `price` numeric(8,2) NULL, MODIFY `cost` integer DEFAULT NULL NOT NULL,
             MODIFY `permalink_id` BIGINT UNSIGNED NOT NULL,
             ADD CONSTRAINT `posts_permalink_id_fkey` FOREIGN KEY (`permalink_id`) REFERENCES `permalinks`(`id`),
             MODIFY `status` varchar(255),
             DROP FOREIGN KEY `posts_user_id_fkey`,
             MODIFY `user_id` integer,
             DROP FOREIGN KEY `posts_space_id_fkey`,
             MODIFY `space_id` integer NULL,
             DROP FOREIGN KEY `posts_group_id_fkey`,
             MODIFY `group_id` BIGINT UNSIGNED,
             ADD CONSTRAINT `posts_group_id_fkey` FOREIGN KEY (`group_id`) REFERENCES `groups`(`gid`),
             MODIFY `status` varchar(100) NOT NULL,
             DROP `summary`,
             DROP `body`,
             DROP FOREIGN KEY `posts_space_id_fkey`,
             DROP `space_id`,
             DROP IF EXISTS `body`,
             DROP IF EXISTS `body`,
             DROP FOREIGN KEY IF EXISTS `posts_space_id_fkey`,
             DROP IF EXISTS `space_id`
             """
             |> remove_newlines
           ]
  end

  test "alter table with comments on table and columns" do
    alter =
      {:alter, table(:posts, comment: "table comment"),
       [
         {:add, :title, :string,
          [default: "Untitled", size: 100, null: false, comment: "column comment"]},
         {:modify, :price, :numeric, [precision: 8, scale: 2, null: true]},
         {:modify, :permalink_id, %Reference{table: :permalinks},
          [null: false, comment: "column comment 2"]},
         {:remove, :summary}
       ]}

    assert execute_ddl(alter) == [
             """
             ALTER TABLE `posts`
             ADD `title` varchar(100) DEFAULT 'Untitled' NOT NULL COMMENT 'column comment',
             MODIFY `price` numeric(8,2) NULL,
             MODIFY `permalink_id` BIGINT UNSIGNED NOT NULL COMMENT 'column comment 2',
             ADD CONSTRAINT `posts_permalink_id_fkey` FOREIGN KEY (`permalink_id`) REFERENCES `permalinks`(`id`),
             DROP `summary`
             """
             |> remove_newlines,
             ~s|ALTER TABLE `posts` COMMENT 'table comment'|
           ]
  end

  test "alter table with prefix" do
    alter =
      {:alter, table(:posts, prefix: "foo"),
       [
         {:add, :author_id, %Reference{table: :author}, []},
         {:modify, :permalink_id, %Reference{table: :permalinks}, null: false}
       ]}

    assert execute_ddl(alter) == [
             """
             ALTER TABLE `foo`.`posts` ADD `author_id` BIGINT UNSIGNED,
             ADD CONSTRAINT `posts_author_id_fkey` FOREIGN KEY (`author_id`) REFERENCES `foo`.`author`(`id`),
             MODIFY `permalink_id` BIGINT UNSIGNED NOT NULL,
             ADD CONSTRAINT `posts_permalink_id_fkey` FOREIGN KEY (`permalink_id`) REFERENCES `foo`.`permalinks`(`id`)
             """
             |> remove_newlines
           ]
  end

  test "alter table add/3 with primary key" do
    alter =
      {:alter, table(:posts), [{:add, :my_pk, :serial, [primary_key: true]}]}

    assert execute_ddl(alter) == [
             """
             ALTER TABLE `posts`
             ADD `my_pk` bigint unsigned not null auto_increment,
             ADD PRIMARY KEY (`my_pk`)
             """
             |> remove_newlines
           ]
  end

  test "alter table remove/3 with primary key" do
    alter =
      {:alter, table(:posts), [{:remove, :my_pk, :serial, [primary_key: true]}]}

    assert execute_ddl(alter) == ["ALTER TABLE `posts` DROP `my_pk`" |> remove_newlines]
  end

  test "alter table with invalid reference opts" do
    alter =
      {:alter, table(:posts),
       [{:add, :author_id, %Reference{table: :author, validate: false}, []}]}

    assert_raise ArgumentError, "validate: false on references is not supported in MyXQL", fn ->
      execute_ddl(alter)
    end
  end

  test "create index" do
    create = {:create, index(:posts, [:category_id, :permalink])}

    assert execute_ddl(create) ==
             [
               ~s|CREATE INDEX `posts_category_id_permalink_index` ON `posts` (`category_id`, `permalink`)|
             ]

    create = {:create, index(:posts, ["permalink(8)"], name: "posts$main")}

    assert execute_ddl(create) ==
             [~s|CREATE INDEX `posts$main` ON `posts` (permalink(8))|]
  end

  test "create index with prefix" do
    create = {:create, index(:posts, [:category_id, :permalink], prefix: "foo")}

    assert execute_ddl(create) ==
             [
               ~s|CREATE INDEX `posts_category_id_permalink_index` ON `foo`.`posts` (`category_id`, `permalink`)|
             ]
  end

  test "create index with direction" do
    create =
      {:create, index(:posts, [:category_id, desc: :permalink])}

    assert execute_ddl(create) ==
             [
               ~s|CREATE INDEX `posts_category_id_permalink_index` ON `posts` (`category_id`, `permalink` DESC)|
             ]
  end

  test "create index with invalid direction" do
    create =
      {:create, index(:posts, [:category_id, asc_nulls_first: :permalink])}

    assert_raise ArgumentError, "asc_nulls_first is not supported in indexes in MySQL", fn ->
      execute_ddl(create)
    end
  end

  test "create unique index" do
    create = {:create, index(:posts, [:permalink], unique: true)}

    assert execute_ddl(create) ==
             [~s|CREATE UNIQUE INDEX `posts_permalink_index` ON `posts` (`permalink`)|]
  end

  test "create unique index with condition" do
    assert_raise ArgumentError, "MySQL adapter does not support where in indexes", fn ->
      create = {:create, index(:posts, [:permalink], unique: true, where: "public IS TRUE")}
      execute_ddl(create)
    end
  end

  test "create constraints" do
    create = {:create, constraint(:products, "price_must_be_positive", check: "price > 0")}

    assert execute_ddl(create) ==
             [
               ~s|ALTER TABLE `products` ADD CONSTRAINT `price_must_be_positive` CHECK (price > 0)|
             ]

    create =
      {:create,
       constraint(:products, "price_must_be_positive", check: "price > 0", prefix: "foo")}

    assert execute_ddl(create) ==
             [
               ~s|ALTER TABLE `foo`.`products` ADD CONSTRAINT `price_must_be_positive` CHECK (price > 0)|
             ]

    create =
      {:create,
       constraint(:products, "price_must_be_positive",
         check: "price > 0",
         prefix: "foo",
         validate: false
       )}

    assert execute_ddl(create) ==
             [
               ~s|ALTER TABLE `foo`.`products` ADD CONSTRAINT `price_must_be_positive` CHECK (price > 0) NOT ENFORCED|
             ]

    assert_raise ArgumentError, "MySQL adapter does not support exclusion constraints", fn ->
      create = {:create, constraint(:products, "bar", exclude: "price")}
      assert execute_ddl(create)
    end

    assert_raise ArgumentError, "MySQL adapter does not support exclusion constraints", fn ->
      create = {:create, constraint(:products, "bar", exclude: "price", validate: false)}
      assert execute_ddl(create)
    end
  end

  test "drop constraint" do
    drop = {:drop, constraint(:products, "price_must_be_positive"), :restrict}

    assert execute_ddl(drop) ==
             [~s|ALTER TABLE `products` DROP CONSTRAINT `price_must_be_positive`|]

    drop = {:drop, constraint(:products, "price_must_be_positive", prefix: "foo"), :restrict}

    assert execute_ddl(drop) ==
             [~s|ALTER TABLE `foo`.`products` DROP CONSTRAINT `price_must_be_positive`|]

    drop_cascade = {:drop, constraint(:products, "price_must_be_positive"), :cascade}

    assert_raise ArgumentError,
                 ~r/MySQL does not support `CASCADE` in `DROP CONSTRAINT` commands/,
                 fn ->
                   execute_ddl(drop_cascade)
                 end
  end

  test "drop_if_exists constraint" do
    assert_raise ArgumentError,
                 ~r/MySQL adapter does not support `drop_if_exists` for constraints/,
                 fn ->
                   execute_ddl(
                     {:drop_if_exists,
                      constraint(:products, "price_must_be_positive", prefix: "foo"), :restrict}
                   )
                 end
  end

  test "create an index using a different type" do
    create = {:create, index(:posts, [:permalink], using: :hash)}

    assert execute_ddl(create) ==
             [~s|CREATE INDEX `posts_permalink_index` ON `posts` (`permalink`) USING hash|]
  end

  test "drop index" do
    drop = {:drop, index(:posts, [:id], name: "posts$main"), :restrict}
    assert execute_ddl(drop) == [~s|DROP INDEX `posts$main` ON `posts`|]
  end

  test "drop index with prefix" do
    drop = {:drop, index(:posts, [:id], name: "posts$main", prefix: "foo"), :restrict}
    assert execute_ddl(drop) == [~s|DROP INDEX `posts$main` ON `foo`.`posts`|]
  end

  test "rename index" do
    rename = {:rename, index(:people, [:name], name: "persons_name_index"), "people_name_index"}

    assert execute_ddl(rename) == [
             ~s|ALTER TABLE `people` RENAME INDEX `persons_name_index` TO `people_name_index`|
           ]
  end

  test "rename table" do
    rename = {:rename, table(:posts), table(:new_posts)}
    assert execute_ddl(rename) == [~s|RENAME TABLE `posts` TO `new_posts`|]
  end

  test "rename table with prefix" do
    rename = {:rename, table(:posts, prefix: "foo"), table(:new_posts, prefix: "foo")}
    assert execute_ddl(rename) == [~s|RENAME TABLE `foo`.`posts` TO `foo`.`new_posts`|]
  end

  test "rename column" do
    rename = {:rename, table(:posts), :given_name, :first_name}

    assert execute_ddl(rename) == [
             ~s|ALTER TABLE `posts` RENAME COLUMN `given_name` TO `first_name`|
           ]
  end

  test "rename column in prefixed table" do
    rename = {:rename, table(:posts, prefix: "foo"), :given_name, :first_name}

    assert execute_ddl(rename) == [
             ~s|ALTER TABLE `foo`.`posts` RENAME COLUMN `given_name` TO `first_name`|
           ]
  end

  # Unsupported types and clauses

  test "arrays" do
    assert_raise Ecto.QueryError, ~r"Array type is not supported by MySQL", fn ->
      query = Schema |> select([], fragment("?", [1, 2, 3])) |> plan()
      all(query)
    end
  end

  defp remove_newlines(string) do
    string |> String.trim() |> String.replace("\n", " ")
  end
end
