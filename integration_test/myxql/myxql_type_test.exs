defmodule Ecto.Integration.MyXQLTypeTest do
  use Ecto.Integration.Case, async: Application.compile_env(:ecto, :async_integration_tests, true)
  alias Ecto.Integration.TestRepo
  import Ecto.Query

  defmodule Bool do
    use Ecto.Schema

    schema "bits" do
      field :bit, :boolean
    end
  end

  test "bit" do
    TestRepo.insert_all("bits", [[bit: <<1::1>>], [bit: <<0::1>>]])

    assert TestRepo.all(from(b in "bits", select: b.bit, order_by: [desc: :bit])) == [
             <<1::1>>,
             <<0::1>>
           ]
  end

  test "bit as boolean" do
    TestRepo.insert_all("bits", [[bit: <<1::1>>], [bit: <<0::1>>]])

    assert TestRepo.all(from(b in Bool, select: b.bit, order_by: [desc: :bit])) == [
             true,
             false
           ]
  end

  test "cast to binary and time_usec" do
    TestRepo.insert!(%Ecto.Integration.Post{title: "hello"})
    time = ~T[01:02:03.123456]

    query =
      from p in Ecto.Integration.Post, select: {type(p.title, :binary), type(^time, :time_usec)}

    assert TestRepo.all(query) == [{"hello", time}]
  end

  @tag :values_list
  test "values list with boolean, binary and time_usec" do
    types = %{bool: :boolean, bin: :binary, time: :time_usec}

    values = [
      %{bool: true, bin: <<0, 255>>, time: ~T[01:02:03.123456]},
      %{bool: false, bin: "", time: ~T[00:00:00.000000]},
      %{bool: nil, bin: "a", time: nil}
    ]

    assert TestRepo.all(from(v in values(values, types))) == values
  end
end
