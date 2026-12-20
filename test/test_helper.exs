# Run the local TypeScript SDK tests with Deno on PATH.
#     mix test --include external test/pea/mcp/sdk_test.exs
# The live Linear tests require LINEAR_API_KEY.
#     mix test --include external test/pea/mcp/linear_test.exs
ExUnit.start(exclude: [:external])
