// JSON Schema Test Suite harness
// Runs the official JSON Schema Draft 2020-12 test suite
// See: https://github.com/json-schema-org/JSON-Schema-Test-Suite

const std = @import("std");
const jsonschema = @import("jsonschema");

const TestCase = struct {
    description: []const u8,
    data: std.json.Value,
    valid: bool,
};

const TestGroup = struct {
    description: []const u8,
    schema: std.json.Value,
    tests: []const TestCase,
};

const SuiteResults = struct {
    passed: usize = 0,
    failed: usize = 0,
    skipped: usize = 0,

    fn add(self: *SuiteResults, other: SuiteResults) void {
        self.passed += other.passed;
        self.failed += other.failed;
        self.skipped += other.skipped;
    }
};

fn runSuite(comptime name: []const u8, comptime json_bytes: []const u8) SuiteResults {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    const parsed = std.json.parseFromSlice(std.json.Value, allocator, json_bytes, .{}) catch {
        std.debug.print("  {s}: PARSE ERROR\n", .{name});
        return .{ .skipped = 1 };
    };

    const groups = switch (parsed.value) {
        .array => |arr| arr.items,
        else => {
            std.debug.print("  {s}: INVALID FORMAT\n", .{name});
            return .{ .skipped = 1 };
        },
    };

    var results = SuiteResults{};

    for (groups) |group_val| {
        const group = parseGroup(allocator, group_val) catch {
            results.skipped += 1;
            continue;
        };

        // Try to parse the schema
        const schema = jsonschema.parseSchema(allocator, group.schema) catch |err| {
            // UnsupportedKeyword or InvalidRef means we skip this group
            switch (err) {
                error.UnsupportedKeyword, error.InvalidRef, error.CyclicRef => {
                    results.skipped += group.tests.len;
                    continue;
                },
                error.OutOfMemory => {
                    std.debug.print("  {s}/{s}: OOM\n", .{ name, group.description });
                    results.skipped += group.tests.len;
                    continue;
                },
            }
        };

        // Run each test case
        for (group.tests) |tc| {
            var result = jsonschema.validate(allocator, tc.data, schema);
            defer result.deinit();

            const actual_valid = result.isValid();
            if (actual_valid == tc.valid) {
                results.passed += 1;
            } else {
                results.failed += 1;
                std.debug.print("  FAIL: {s} / {s} / {s}\n", .{ name, group.description, tc.description });
                std.debug.print("    expected valid={}, got valid={}\n", .{ tc.valid, actual_valid });
            }
        }
    }

    return results;
}

fn parseGroup(allocator: std.mem.Allocator, val: std.json.Value) !TestGroup {
    const obj = switch (val) {
        .object => |o| o,
        else => return error.InvalidFormat,
    };

    const desc = switch (obj.get("description") orelse return error.InvalidFormat) {
        .string => |s| s,
        else => return error.InvalidFormat,
    };

    const schema = obj.get("schema") orelse return error.InvalidFormat;

    const tests_arr = switch (obj.get("tests") orelse return error.InvalidFormat) {
        .array => |a| a.items,
        else => return error.InvalidFormat,
    };

    var tests: std.ArrayListUnmanaged(TestCase) = .empty;
    for (tests_arr) |t| {
        const tc = parseTestCase(t) catch continue;
        tests.append(allocator, tc) catch continue;
    }

    return .{
        .description = desc,
        .schema = schema,
        .tests = tests.items,
    };
}

fn parseTestCase(val: std.json.Value) !TestCase {
    const obj = switch (val) {
        .object => |o| o,
        else => return error.InvalidFormat,
    };

    const desc = switch (obj.get("description") orelse return error.InvalidFormat) {
        .string => |s| s,
        else => return error.InvalidFormat,
    };

    const data = obj.get("data") orelse return error.InvalidFormat;

    const valid = switch (obj.get("valid") orelse return error.InvalidFormat) {
        .bool => |b| b,
        else => return error.InvalidFormat,
    };

    return .{
        .description = desc,
        .data = data,
        .valid = valid,
    };
}

// Embed all test suite files
const suites = .{
    .{ "type", @embedFile("fixtures/type.json") },
    .{ "const", @embedFile("fixtures/const.json") },
    .{ "enum", @embedFile("fixtures/enum.json") },
    .{ "properties", @embedFile("fixtures/properties.json") },
    .{ "required", @embedFile("fixtures/required.json") },
    .{ "additionalProperties", @embedFile("fixtures/additionalProperties.json") },
    .{ "minProperties", @embedFile("fixtures/minProperties.json") },
    .{ "maxProperties", @embedFile("fixtures/maxProperties.json") },
    .{ "items", @embedFile("fixtures/items.json") },
    .{ "prefixItems", @embedFile("fixtures/prefixItems.json") },
    .{ "minItems", @embedFile("fixtures/minItems.json") },
    .{ "maxItems", @embedFile("fixtures/maxItems.json") },
    .{ "uniqueItems", @embedFile("fixtures/uniqueItems.json") },
    .{ "minLength", @embedFile("fixtures/minLength.json") },
    .{ "maxLength", @embedFile("fixtures/maxLength.json") },
    .{ "pattern", @embedFile("fixtures/pattern.json") },
    .{ "minimum", @embedFile("fixtures/minimum.json") },
    .{ "maximum", @embedFile("fixtures/maximum.json") },
    .{ "exclusiveMinimum", @embedFile("fixtures/exclusiveMinimum.json") },
    .{ "exclusiveMaximum", @embedFile("fixtures/exclusiveMaximum.json") },
    .{ "multipleOf", @embedFile("fixtures/multipleOf.json") },
    .{ "allOf", @embedFile("fixtures/allOf.json") },
    .{ "anyOf", @embedFile("fixtures/anyOf.json") },
    .{ "oneOf", @embedFile("fixtures/oneOf.json") },
    .{ "not", @embedFile("fixtures/not.json") },
    .{ "if-then-else", @embedFile("fixtures/if-then-else.json") },
    .{ "boolean_schema", @embedFile("fixtures/boolean_schema.json") },
    .{ "ref", @embedFile("fixtures/ref.json") },
    .{ "defs", @embedFile("fixtures/defs.json") },
    .{ "contains", @embedFile("fixtures/contains.json") },
    .{ "minContains", @embedFile("fixtures/minContains.json") },
    .{ "maxContains", @embedFile("fixtures/maxContains.json") },
    .{ "dependentRequired", @embedFile("fixtures/dependentRequired.json") },
    .{ "dependentSchemas", @embedFile("fixtures/dependentSchemas.json") },
    .{ "propertyNames", @embedFile("fixtures/propertyNames.json") },
    .{ "patternProperties", @embedFile("fixtures/patternProperties.json") },
    .{ "anchor", @embedFile("fixtures/anchor.json") },
    .{ "content", @embedFile("fixtures/content.json") },
    .{ "default", @embedFile("fixtures/default.json") },
    .{ "vocabulary", @embedFile("fixtures/vocabulary.json") },
    .{ "dynamicRef", @embedFile("fixtures/dynamicRef.json") },
    .{ "unevaluatedProperties", @embedFile("fixtures/unevaluatedProperties.json") },
    .{ "unevaluatedItems", @embedFile("fixtures/unevaluatedItems.json") },
    .{ "infinite-loop-detection", @embedFile("fixtures/infinite-loop-detection.json") },
    // Format validation (official optional tests for formats we implement)
    .{ "format/uuid", @embedFile("fixtures/format/uuid.json") },
    .{ "format/date", @embedFile("fixtures/format/date.json") },
    .{ "format/date-time", @embedFile("fixtures/format/date-time.json") },
    .{ "format/email", @embedFile("fixtures/format/email.json") },
    .{ "format/hostname", @embedFile("fixtures/format/hostname.json") },
    .{ "format/uri", @embedFile("fixtures/format/uri.json") },
    .{ "format/uri-reference", @embedFile("fixtures/format/uri-reference.json") },
    .{ "format/time", @embedFile("fixtures/format/time.json") },
    .{ "format/ipv4", @embedFile("fixtures/format/ipv4.json") },
    .{ "format/ipv6", @embedFile("fixtures/format/ipv6.json") },
    .{ "format/regex", @embedFile("fixtures/format/regex.json") },
    .{ "format/json-pointer", @embedFile("fixtures/format/json-pointer.json") },
};

test "JSON Schema Test Suite" {
    std.debug.print("\n=== JSON Schema Test Suite (Draft 2020-12) ===\n", .{});

    var total = SuiteResults{};

    inline for (suites) |suite| {
        const results = runSuite(suite[0], suite[1]);
        total.add(results);
    }

    const total_tests = total.passed + total.failed + total.skipped;
    const pass_rate = if (total.passed + total.failed > 0)
        @as(f64, @floatFromInt(total.passed)) / @as(f64, @floatFromInt(total.passed + total.failed)) * 100
    else
        0;

    std.debug.print("\n=== Summary ===\n", .{});
    std.debug.print("Total: {} tests\n", .{total_tests});
    std.debug.print("Passed: {} ({d:.1}% of run)\n", .{ total.passed, pass_rate });
    std.debug.print("Failed: {}\n", .{total.failed});
    std.debug.print("Skipped: {} (unsupported keywords/refs)\n", .{total.skipped});

    // 1 known failure:
    // - vocabulary: custom metaschema with no validation vocabulary (requires remote $schema resolution)
    const known_failures: usize = 1;
    if (total.failed != known_failures) {
        std.debug.print("Expected {} known failures, got {}\n", .{ known_failures, total.failed });
        return error.TestUnexpectedResult;
    }
}
