defmodule Ecto.Integration.PrepareTest do
  use Ecto.Integration.Case, async: true

  alias Ecto.Integration.Barebone
  alias Ecto.Integration.Post
  alias Ecto.Integration.TestRepo

  test "prepare option" do
    one = TestRepo.insert!(%Post{title: "one"})
    two = TestRepo.insert!(%Post{title: "two"})

    # Uncached
    assert TestRepo.all(Post, prepare: :unnamed) == [one, two]
    assert TestRepo.all(Post, prepare: :named) == [one, two]

    # Cached
    assert TestRepo.all(Post, prepare: :unnamed) == [one, two]
    assert TestRepo.all(Post, prepare: :named) == [one, two]
  end

  test "bounds generated statement names for long sources" do
    # Long sources that only differ after byte 63 used to share a prepared
    # statement name, letting a cached insert hit the other table. The
    # multibyte prefix also exercises truncation at an ASCII boundary.
    prefix = String.duplicate("é", 24)
    first = prefix <> "xxx_a"
    second = prefix <> "xxx_b"
    create_table(first)
    create_table(second)

    insert_barebone!(first, 1)
    insert_barebone!(second, 2)
    insert_barebone!(first, 3)
    insert_barebone!(second, 4)

    assert values(first) == [[1], [3]]
    assert values(second) == [[2], [4]]

    assert [[first_name]] = statement_names(first)
    assert [[second_name]] = statement_names(second)
    assert first_name != second_name
    assert byte_size(first_name) <= 63
    assert byte_size(second_name) <= 63

    # Explicit cache_statement wins where the name would otherwise be bounded.
    insert_barebone!(first, 5, cache_statement: "custom_statement")
    assert statement_names(first) == [["custom_statement"], [first_name]]

    # Opting out creates no prepared statement.
    insert_barebone!(second, 6, cache_statement: false)
    assert statement_names(second) == [[second_name]]
    assert values(second) == [[2], [4], [6]]

    # Names within the limit are still generated as before.
    TestRepo.insert!(%Barebone{num: 7})
    assert statement_names("barebones") == [["ecto_insert_barebones_0"]]
  end

  defp create_table(source) do
    TestRepo.query!(~s|CREATE TEMP TABLE "#{source}" (num integer)|)
  end

  defp insert_barebone!(source, value, opts \\ []) do
    %Barebone{num: value}
    |> Ecto.put_meta(source: source)
    |> TestRepo.insert!(opts)
  end

  defp values(source) do
    TestRepo.query!(~s|SELECT num FROM "#{source}" ORDER BY num|).rows
  end

  defp statement_names(source) do
    TestRepo.query!(
      "SELECT name FROM pg_prepared_statements WHERE statement LIKE $1 ORDER BY name",
      [~s|INSERT INTO "#{source}"%|]
    ).rows
  end
end
