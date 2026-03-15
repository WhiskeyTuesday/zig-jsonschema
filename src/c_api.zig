// C API for zig-jsonschema
// Provides string-in/string-out interface for C consumers.

const std = @import("std");
const jsonschema = @import("jsonschema.zig");

const allocator = std.heap.c_allocator;

// =========================================
// Opaque handles
// =========================================

const SchemaHandle = opaque {};
const ResultHandle = opaque {};

// =========================================
// Arena-backed schema context
// =========================================

const SchemaContext = struct {
    arena: std.heap.ArenaAllocator,
    schema: *const jsonschema.Schema,
};

const ResultContext = struct {
    arena: std.heap.ArenaAllocator,
    result: jsonschema.ValidationResult,
    /// Cached JSON output for jsonschema_result_error_json
    cached_json: ?[]const u8 = null,
};

// =========================================
// Schema parsing
// =========================================

/// Parse a JSON Schema from a JSON string.
/// Returns an opaque handle on success, null on failure.
/// The caller must free the handle with jsonschema_free_schema().
export fn jsonschema_parse(
    schema_json: [*]const u8,
    schema_len: usize,
) ?*SchemaHandle {
    var ctx = allocator.create(SchemaContext) catch return null;
    ctx.arena = std.heap.ArenaAllocator.init(allocator);
    const arena_alloc = ctx.arena.allocator();

    const json_str = schema_json[0..schema_len];

    const parsed = std.json.parseFromSlice(std.json.Value, arena_alloc, json_str, .{}) catch {
        ctx.arena.deinit();
        allocator.destroy(ctx);
        return null;
    };

    ctx.schema = jsonschema.parseSchema(arena_alloc, parsed.value) catch {
        ctx.arena.deinit();
        allocator.destroy(ctx);
        return null;
    };

    return @ptrCast(ctx);
}

/// Free a schema handle.
export fn jsonschema_free_schema(handle: ?*SchemaHandle) void {
    const ctx: *SchemaContext = @ptrCast(@alignCast(handle orelse return));
    ctx.arena.deinit();
    allocator.destroy(ctx);
}

// =========================================
// Validation
// =========================================

/// Validate a JSON value against a parsed schema.
/// Returns a result handle. The caller must free it with jsonschema_free_result().
export fn jsonschema_validate(
    schema_handle: ?*SchemaHandle,
    data_json: [*]const u8,
    data_len: usize,
) ?*ResultHandle {
    const schema_ctx: *SchemaContext = @ptrCast(@alignCast(schema_handle orelse return null));

    var rctx = allocator.create(ResultContext) catch return null;
    rctx.arena = std.heap.ArenaAllocator.init(allocator);
    rctx.cached_json = null;
    const arena_alloc = rctx.arena.allocator();

    const json_str = data_json[0..data_len];

    const parsed = std.json.parseFromSlice(std.json.Value, arena_alloc, json_str, .{}) catch {
        rctx.arena.deinit();
        allocator.destroy(rctx);
        return null;
    };

    rctx.result = jsonschema.validate(arena_alloc, parsed.value, schema_ctx.schema);

    return @ptrCast(rctx);
}

/// Returns 1 if valid, 0 if invalid.
export fn jsonschema_result_is_valid(handle: ?*ResultHandle) c_int {
    const ctx: *ResultContext = @ptrCast(@alignCast(handle orelse return 0));
    return if (ctx.result.isValid()) 1 else 0;
}

/// Returns the number of validation errors.
export fn jsonschema_result_error_count(handle: ?*ResultHandle) usize {
    const ctx: *ResultContext = @ptrCast(@alignCast(handle orelse return 0));
    return ctx.result.errors.items.len;
}

/// Get a specific error's message. Returns null if index is out of bounds.
/// The returned pointer is valid until jsonschema_free_result() is called.
export fn jsonschema_result_error_message(handle: ?*ResultHandle, index: usize, out_len: *usize) ?[*]const u8 {
    const ctx: *ResultContext = @ptrCast(@alignCast(handle orelse return null));
    if (index >= ctx.result.errors.items.len) return null;
    const msg = ctx.result.errors.items[index].message;
    out_len.* = msg.len;
    return msg.ptr;
}

/// Get a specific error's instance path. Returns null if index is out of bounds.
export fn jsonschema_result_error_path(handle: ?*ResultHandle, index: usize, out_len: *usize) ?[*]const u8 {
    const ctx: *ResultContext = @ptrCast(@alignCast(handle orelse return null));
    if (index >= ctx.result.errors.items.len) return null;
    const path = ctx.result.errors.items[index].instance_path;
    out_len.* = path.len;
    return path.ptr;
}

/// Free a result handle.
export fn jsonschema_free_result(handle: ?*ResultHandle) void {
    const ctx: *ResultContext = @ptrCast(@alignCast(handle orelse return));
    ctx.result.deinit();
    ctx.arena.deinit();
    allocator.destroy(ctx);
}
