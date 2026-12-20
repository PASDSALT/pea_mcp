defmodule Pea.MCP.HeadersTest do
  use ExUnit.Case, async: true

  alias Pea.MCP.Headers

  doctest Headers

  defp object(properties), do: %{"type" => "object", "properties" => properties}

  describe "params/1" do
    test "accepts a nullable primitive" do
      schema = object(%{"tenant" => %{"type" => ["string", "null"], "x-mcp-header" => "Tenant"}})
      assert Headers.params(schema) == {:ok, [{["tenant"], "Tenant"}]}
    end

    test "returns params in property order" do
      schema =
        object(%{
          "b" => %{"type" => "string", "x-mcp-header" => "B"},
          "a" => %{"type" => "boolean", "x-mcp-header" => "A"}
        })

      assert Headers.params(schema) == {:ok, [{["a"], "A"}, {["b"], "B"}]}
    end

    test "ignores a property named x-mcp-header" do
      schema = object(%{"x-mcp-header" => %{"type" => "string"}})
      assert Headers.params(schema) == {:ok, []}
    end

    test "ignores x-mcp-header inside data keywords" do
      schema = object(%{"opts" => %{"type" => "object", "default" => %{"x-mcp-header" => "X"}}})
      assert Headers.params(schema) == {:ok, []}
    end

    for {name, schema} <- [
          {"an empty name", %{"type" => "string", "x-mcp-header" => ""}},
          {"a name with a space", %{"type" => "string", "x-mcp-header" => "My Header"}},
          {"a name with a newline", %{"type" => "string", "x-mcp-header" => "A\nB"}},
          {"a name that is not a string", %{"type" => "string", "x-mcp-header" => 1}},
          {"a number type", %{"type" => "number", "x-mcp-header" => "N"}},
          {"an object type", %{"type" => "object", "x-mcp-header" => "O"}},
          {"no type", %{"x-mcp-header" => "T"}},
          {"only null", %{"type" => ["null"], "x-mcp-header" => "T"}}
        ] do
      test "refuses #{name}" do
        assert {:error, _reason} = Headers.params(object(%{"p" => unquote(Macro.escape(schema))}))
      end
    end

    test "refuses names that differ only in case" do
      schema =
        object(%{
          "a" => %{"type" => "string", "x-mcp-header" => "Region"},
          "b" => %{"type" => "string", "x-mcp-header" => "REGION"}
        })

      assert Headers.params(schema) == {:error, "x-mcp-header \"region\" is used twice"}
    end

    for {name, schema} <- [
          {"anyOf",
           %{
             "anyOf" => [
               %{"properties" => %{"p" => %{"type" => "string", "x-mcp-header" => "P"}}}
             ]
           }},
          {"$defs", %{"$defs" => %{"d" => %{"type" => "string", "x-mcp-header" => "P"}}}},
          {"if",
           %{"if" => %{"properties" => %{"p" => %{"type" => "string", "x-mcp-header" => "P"}}}}}
        ] do
      test "refuses an annotation under #{name}" do
        assert {:error, _reason} = Headers.params(unquote(Macro.escape(schema)))
      end
    end
  end

  describe "param_headers/2" do
    test "sends false" do
      assert Headers.param_headers([{["dry"], "Dry-Run"}], %{"dry" => false}) ==
               [{"mcp-param-dry-run", "false"}]
    end

    test "skips a path through a non-object" do
      assert Headers.param_headers([{["a", "b"], "B"}], %{"a" => "text"}) == []
    end
  end
end
