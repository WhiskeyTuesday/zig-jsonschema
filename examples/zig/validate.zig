const std = @import("std");
const jsonschema = @import("jsonschema");

pub fn main() !void {
    // Schema parsing and validation allocate; separate arenas bound their
    // lifetimes and reclaim paths and error messages along with each result.
    var schema_arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer schema_arena.deinit();
    const schema_alloc = schema_arena.allocator();

    const schema_json =
        \\{
        \\  "type": "object",
        \\  "properties": {
        \\    "name": { "type": "string", "minLength": 1 },
        \\    "age": { "type": "integer", "minimum": 0 },
        \\    "email": { "type": "string", "format": "email" }
        \\  },
        \\  "required": ["name", "email"]
        \\}
    ;

    const parsed_schema = try std.json.parseFromSlice(
        std.json.Value,
        schema_alloc,
        schema_json,
        .{},
    );

    const schema = try jsonschema.parseSchema(schema_alloc, parsed_schema.value);

    // Valid data
    {
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer arena.deinit();
        const alloc = arena.allocator();

        const good =
            \\{"name": "Alice", "age": 30, "email": "alice@example.com"}
        ;
        const parsed = try std.json.parseFromSlice(std.json.Value, alloc, good, .{});
        var result = jsonschema.validate(alloc, parsed.value, schema);
        defer result.deinit();
        std.debug.print("valid input: {}\n", .{result.isValid()}); // true
    }

    // Invalid data — missing required field, bad email
    {
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer arena.deinit();
        const alloc = arena.allocator();

        const bad =
            \\{"age": -5, "email": "not-an-email"}
        ;
        const parsed = try std.json.parseFromSlice(std.json.Value, alloc, bad, .{});
        var result = jsonschema.validate(alloc, parsed.value, schema);
        defer result.deinit();
        std.debug.print("invalid input: {}\n", .{result.isValid()}); // false
        for (result.errors.items) |err| {
            std.debug.print("  {s}: {s}\n", .{ err.instance_path, err.message });
        }
    }
}
