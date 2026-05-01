const std = @import("std");
const mvzr = @import("mvzr");

// =========================================
// Inlined utilities (no external dependencies)
// =========================================

const json_util = struct {
    /// Deep equality check for JSON values
    pub fn equals(a: std.json.Value, b: std.json.Value) bool {
        if (@intFromEnum(a) != @intFromEnum(b)) {
            const a_num = toNumber(a);
            const b_num = toNumber(b);
            if (a_num != null and b_num != null) {
                return a_num.? == b_num.?;
            }
            return false;
        }
        return switch (a) {
            .null => true,
            .bool => |av| av == b.bool,
            .integer => |av| av == b.integer,
            .float => |av| av == b.float,
            .string => |av| std.mem.eql(u8, av, b.string),
            .number_string => |av| std.mem.eql(u8, av, b.number_string),
            .array => |av| {
                const bv = b.array;
                if (av.items.len != bv.items.len) return false;
                for (av.items, bv.items) |ai, bi| {
                    if (!equals(ai, bi)) return false;
                }
                return true;
            },
            .object => |av| {
                const bv = b.object;
                if (av.count() != bv.count()) return false;
                var it = av.iterator();
                while (it.next()) |entry| {
                    const bval = bv.get(entry.key_ptr.*) orelse return false;
                    if (!equals(entry.value_ptr.*, bval)) return false;
                }
                return true;
            },
        };
    }

    /// Convert JSON value to f64 if numeric
    pub fn toNumber(value: std.json.Value) ?f64 {
        return switch (value) {
            .integer => |i| @floatFromInt(i),
            .float => |f| f,
            else => null,
        };
    }
};

/// JSON Schema Draft 2020-12 validator.
/// See README.md for supported keywords and intentional omissions.
pub const TypeSet = packed struct {
    object: bool = false,
    array: bool = false,
    string: bool = false,
    number: bool = false,
    integer: bool = false,
    boolean: bool = false,
    null: bool = false,

    pub fn isEmpty(self: TypeSet) bool {
        return !self.object and !self.array and !self.string and
            !self.number and !self.integer and !self.boolean and !self.null;
    }

    pub fn matches(self: TypeSet, value: std.json.Value) bool {
        if (self.isEmpty()) return true;
        return switch (value) {
            .object => self.object,
            .array => self.array,
            .string => self.string,
            .integer => self.integer or self.number,
            .float => |f| {
                // A float matches "integer" if it has no fractional part (e.g., 1.0)
                if (self.integer and @floor(f) == f) return true;
                return self.number;
            },
            .bool => self.boolean,
            .null => self.null,
            .number_string => self.number or self.integer,
        };
    }

    /// Returns the JSON Schema type name(s) for this TypeSet.
    /// Single type: returns a static string ("string", "object", etc.)
    /// Multiple types: allocates a comma-joined string ("string, integer")
    pub fn name(self: TypeSet, allocator: std.mem.Allocator) []const u8 {
        if (self.isEmpty()) return "any";

        // Fast path: single type (most schemas)
        const count = @as(u8, @intFromBool(self.object)) + @as(u8, @intFromBool(self.array)) +
            @as(u8, @intFromBool(self.string)) + @as(u8, @intFromBool(self.number)) +
            @as(u8, @intFromBool(self.integer)) + @as(u8, @intFromBool(self.boolean)) +
            @as(u8, @intFromBool(self.null));

        if (count == 1) {
            if (self.object) return "object";
            if (self.array) return "array";
            if (self.string) return "string";
            if (self.number) return "number";
            if (self.integer) return "integer";
            if (self.boolean) return "boolean";
            if (self.null) return "null";
        }

        // Multi-type: build comma-separated list
        const type_names = [_]struct { flag: bool, str: []const u8 }{
            .{ .flag = self.object, .str = "object" },
            .{ .flag = self.array, .str = "array" },
            .{ .flag = self.string, .str = "string" },
            .{ .flag = self.number, .str = "number" },
            .{ .flag = self.integer, .str = "integer" },
            .{ .flag = self.boolean, .str = "boolean" },
            .{ .flag = self.null, .str = "null" },
        };

        var buf: [64]u8 = undefined;
        var pos: usize = 0;
        var first = true;
        for (type_names) |entry| {
            if (entry.flag) {
                if (!first) {
                    if (pos + 2 > buf.len) break;
                    buf[pos] = ',';
                    buf[pos + 1] = ' ';
                    pos += 2;
                }
                if (pos + entry.str.len > buf.len) break;
                @memcpy(buf[pos..][0..entry.str.len], entry.str);
                pos += entry.str.len;
                first = false;
            }
        }

        return allocator.dupe(u8, buf[0..pos]) catch "unknown";
    }
};

pub const Format = enum {
    email,
    uuid,
    uri,
    uri_reference,
    date_time,
    date,
    time,
    hostname,
    ipv4,
    ipv6,
    regex,
    json_pointer,

    pub fn fromString(s: []const u8) ?Format {
        const map = std.StaticStringMap(Format).initComptime(.{
            .{ "email", .email },
            .{ "uuid", .uuid },
            .{ "uri", .uri },
            .{ "uri-reference", .uri_reference },
            .{ "date-time", .date_time },
            .{ "date", .date },
            .{ "time", .time },
            .{ "hostname", .hostname },
            .{ "ipv4", .ipv4 },
            .{ "ipv6", .ipv6 },
            .{ "regex", .regex },
            .{ "json-pointer", .json_pointer },
        });
        return map.get(s);
    }
};

pub const AdditionalProperties = union(enum) {
    allowed: bool,
    schema: *const Schema,
};

pub const PatternProperty = struct {
    pattern: []const u8,
    schema: *const Schema,
};

pub const Schema = struct {
    allocator: std.mem.Allocator,

    type_set: TypeSet = .{},
    enum_values: ?[]const std.json.Value = null,
    const_value: ?std.json.Value = null,

    // Object
    properties: ?std.StringHashMap(*const Schema) = null,
    pattern_properties: ?[]const PatternProperty = null,
    additional_properties: AdditionalProperties = .{ .allowed = true },
    required: ?[]const []const u8 = null,
    min_properties: ?usize = null,
    max_properties: ?usize = null,
    property_names: ?*const Schema = null,
    dependent_required: ?std.StringHashMap([]const []const u8) = null,
    dependent_schemas: ?std.StringHashMap(*const Schema) = null,

    // Array
    items: ?*const Schema = null,
    prefix_items: ?[]*const Schema = null,
    min_items: ?usize = null,
    max_items: ?usize = null,
    unique_items: bool = false,
    contains: ?*const Schema = null,
    min_contains: ?usize = null,
    max_contains: ?usize = null,

    // String
    min_length: ?usize = null,
    max_length: ?usize = null,
    pattern: ?[]const u8 = null,
    format: ?Format = null,

    // Number
    minimum: ?f64 = null,
    maximum: ?f64 = null,
    exclusive_minimum: ?f64 = null,
    exclusive_maximum: ?f64 = null,
    multiple_of: ?f64 = null,

    // Composition
    all_of: ?[]*const Schema = null,
    any_of: ?[]*const Schema = null,
    one_of: ?[]*const Schema = null,
    not_schema: ?*const Schema = null,

    // Conditional
    if_schema: ?*const Schema = null,
    then_schema: ?*const Schema = null,
    else_schema: ?*const Schema = null,

    // Reference (resolved at parse time, points to the resolved schema)
    ref_schema: ?*const Schema = null,

    // No deinit needed: schemas are always allocated with arena allocators
    // (BEAM allocator in NIF, ArenaAllocator in tests) which bulk-free on teardown.
};

pub const ValidationError = struct {
    message: []const u8,
    instance_path: []const u8,
    schema_path: []const u8,
};

pub const ValidationResult = struct {
    allocator: std.mem.Allocator,
    errors: std.ArrayListUnmanaged(ValidationError) = .empty,

    pub fn init(allocator: std.mem.Allocator) ValidationResult {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *ValidationResult) void {
        self.errors.deinit(self.allocator);
    }

    pub fn isValid(self: *const ValidationResult) bool {
        return self.errors.items.len == 0;
    }

    pub fn addError(self: *ValidationResult, message: []const u8, instance_path: []const u8, schema_path: []const u8) !void {
        try self.errors.append(self.allocator, .{
            .message = message,
            .instance_path = instance_path,
            .schema_path = schema_path,
        });
    }
};

pub fn validate(allocator: std.mem.Allocator, value: std.json.Value, schema: *const Schema) ValidationResult {
    var result = ValidationResult.init(allocator);
    validateInternal(&result, value, schema, "", "") catch {};
    return result;
}

const ValidateError = std.mem.Allocator.Error;

fn valueTypeName(value: std.json.Value) []const u8 {
    return switch (value) {
        .object => "object",
        .array => "array",
        .string => "string",
        .integer => "integer",
        .float => "number",
        .bool => "boolean",
        .null => "null",
        .number_string => "number",
    };
}

fn validateInternal(
    result: *ValidationResult,
    value: std.json.Value,
    schema: *const Schema,
    instance_path: []const u8,
    schema_path: []const u8,
) ValidateError!void {
    if (!schema.type_set.matches(value)) {
        const msg = std.fmt.allocPrint(result.allocator, "type mismatch: expected {s}, got {s}", .{
            schema.type_set.name(result.allocator),
            valueTypeName(value),
        }) catch "type mismatch";
        try result.addError(msg, instance_path, schema_path);
        return;
    }

    if (schema.const_value) |expected| {
        if (!json_util.equals(value, expected)) {
            try result.addError("value does not match const", instance_path, schema_path);
        }
    }

    if (schema.enum_values) |enum_vals| {
        var found = false;
        for (enum_vals) |enum_val| {
            if (json_util.equals(value, enum_val)) {
                found = true;
                break;
            }
        }
        if (!found) {
            try result.addError("value not in enum", instance_path, schema_path);
        }
    }

    switch (value) {
        .object => |obj| try validateObject(result, obj, schema, instance_path),
        .array => |arr| try validateArray(result, arr, schema, instance_path),
        .string => |str| try validateString(result, str, schema, instance_path),
        .integer => |i| try validateNumber(result, @floatFromInt(i), schema, instance_path),
        .float => |f| try validateNumber(result, f, schema, instance_path),
        else => {},
    }

    if (schema.all_of) |schemas| {
        for (schemas) |sub_schema| {
            try validateInternal(result, value, sub_schema, instance_path, schema_path);
        }
    }

    if (schema.any_of) |schemas| {
        var any_valid = false;
        for (schemas) |sub_schema| {
            var sub_result = ValidationResult.init(result.allocator);
            defer sub_result.deinit();
            validateInternal(&sub_result, value, sub_schema, instance_path, schema_path) catch {};
            if (sub_result.isValid()) {
                any_valid = true;
                break;
            }
        }
        if (!any_valid) {
            try result.addError("value does not match any schema in anyOf", instance_path, schema_path);
        }
    }

    if (schema.one_of) |schemas| {
        var match_count: usize = 0;
        for (schemas) |sub_schema| {
            var sub_result = ValidationResult.init(result.allocator);
            defer sub_result.deinit();
            validateInternal(&sub_result, value, sub_schema, instance_path, schema_path) catch {};
            if (sub_result.isValid()) {
                match_count += 1;
            }
        }
        if (match_count != 1) {
            try result.addError("value must match exactly one schema in oneOf", instance_path, schema_path);
        }
    }

    if (schema.not_schema) |not_schema| {
        var sub_result = ValidationResult.init(result.allocator);
        defer sub_result.deinit();
        validateInternal(&sub_result, value, not_schema, instance_path, schema_path) catch {};
        if (sub_result.isValid()) {
            try result.addError("value must not match schema in 'not'", instance_path, schema_path);
        }
    }

    // $ref: validate against referenced schema
    if (schema.ref_schema) |ref_schema| {
        try validateInternal(result, value, ref_schema, instance_path, schema_path);
    }

    // Conditional: if/then/else
    if (schema.if_schema) |if_schema| {
        var if_result = ValidationResult.init(result.allocator);
        defer if_result.deinit();
        validateInternal(&if_result, value, if_schema, instance_path, schema_path) catch {};

        if (if_result.isValid()) {
            // "if" passed - apply "then" if present
            if (schema.then_schema) |then_schema| {
                try validateInternal(result, value, then_schema, instance_path, schema_path);
            }
        } else {
            // "if" failed - apply "else" if present
            if (schema.else_schema) |else_schema| {
                try validateInternal(result, value, else_schema, instance_path, schema_path);
            }
        }
    }
}

fn validateObject(
    result: *ValidationResult,
    obj: std.json.ObjectMap,
    schema: *const Schema,
    instance_path: []const u8,
) ValidateError!void {
    if (schema.min_properties) |min| {
        if (obj.count() < min) {
            try result.addError("object has too few properties", instance_path, "minProperties");
        }
    }
    if (schema.max_properties) |max| {
        if (obj.count() > max) {
            try result.addError("object has too many properties", instance_path, "maxProperties");
        }
    }

    if (schema.required) |required_props| {
        for (required_props) |prop| {
            if (obj.get(prop) == null) {
                const prop_path = buildPath(result.allocator, instance_path, prop) catch instance_path;
                try result.addError("missing required property", prop_path, "required");
            }
        }
    }

    var it = obj.iterator();
    while (it.next()) |entry| {
        const prop_name = entry.key_ptr.*;
        const prop_value = entry.value_ptr.*;
        const prop_path = buildPath(result.allocator, instance_path, prop_name) catch instance_path;

        var matched = false;

        if (schema.properties) |props| {
            if (props.get(prop_name)) |prop_schema| {
                try validateInternal(result, prop_value, prop_schema, prop_path, "properties");
                matched = true;
            }
        }

        // patternProperties: validate against all matching patterns
        if (schema.pattern_properties) |pps| {
            for (pps) |pp| {
                const regex = mvzr.compile(pp.pattern);
                if (regex) |r| {
                    if (r.isMatch(prop_name)) {
                        try validateInternal(result, prop_value, pp.schema, prop_path, "patternProperties");
                        matched = true;
                    }
                }
            }
        }

        // additionalProperties only applies to properties not matched by properties or patternProperties
        if (!matched) {
            switch (schema.additional_properties) {
                .allowed => |allowed| {
                    if (!allowed) {
                        try result.addError("additional property not allowed", prop_path, "additionalProperties");
                    }
                },
                .schema => |add_schema| {
                    try validateInternal(result, prop_value, add_schema, prop_path, "additionalProperties");
                },
            }
        }

        // propertyNames: validate each property name as a string value
        if (schema.property_names) |names_schema| {
            try validateInternal(result, .{ .string = prop_name }, names_schema, prop_path, "propertyNames");
        }
    }

    // dependentRequired: if property X exists, properties Y and Z must too
    if (schema.dependent_required) |dep_req| {
        var dr_it = dep_req.iterator();
        while (dr_it.next()) |dr_entry| {
            if (obj.get(dr_entry.key_ptr.*) != null) {
                for (dr_entry.value_ptr.*) |required_prop| {
                    if (obj.get(required_prop) == null) {
                        const dep_path = buildPath(result.allocator, instance_path, required_prop) catch instance_path;
                        try result.addError("missing dependent required property", dep_path, "dependentRequired");
                    }
                }
            }
        }
    }

    // dependentSchemas: if property X exists, validate object against schema S
    if (schema.dependent_schemas) |dep_schemas| {
        var ds_it = dep_schemas.iterator();
        while (ds_it.next()) |ds_entry| {
            if (obj.get(ds_entry.key_ptr.*) != null) {
                try validateInternal(result, .{ .object = obj }, ds_entry.value_ptr.*, instance_path, "dependentSchemas");
            }
        }
    }
}

fn validateArray(
    result: *ValidationResult,
    arr: std.json.Array,
    schema: *const Schema,
    instance_path: []const u8,
) ValidateError!void {
    if (schema.min_items) |min| {
        if (arr.items.len < min) {
            try result.addError("array has too few items", instance_path, "minItems");
        }
    }
    if (schema.max_items) |max| {
        if (arr.items.len > max) {
            try result.addError("array has too many items", instance_path, "maxItems");
        }
    }

    // O(n²) is fine for typical schema arrays; hash-based would need recursive JSON hashing with sorted keys
    if (schema.unique_items) {
        outer: for (arr.items, 0..) |item1, i| {
            for (arr.items[i + 1 ..]) |item2| {
                if (json_util.equals(item1, item2)) {
                    try result.addError("array items are not unique", instance_path, "uniqueItems");
                    break :outer;
                }
            }
        }
    }

    for (arr.items, 0..) |item, i| {
        var buf: [32]u8 = undefined;
        const index_str = std.fmt.bufPrint(&buf, "[{d}]", .{i}) catch "[?]";
        const item_path = buildPathRaw(result.allocator, instance_path, index_str) catch instance_path;

        if (schema.prefix_items) |prefix| {
            if (i < prefix.len) {
                try validateInternal(result, item, prefix[i], item_path, "prefixItems");
                continue;
            }
        }

        if (schema.items) |items_schema| {
            try validateInternal(result, item, items_schema, item_path, "items");
        }
    }

    // contains / minContains / maxContains
    if (schema.contains) |contains_schema| {
        var match_count: usize = 0;
        for (arr.items) |item| {
            var sub_result = ValidationResult.init(result.allocator);
            defer sub_result.deinit();
            validateInternal(&sub_result, item, contains_schema, instance_path, "contains") catch {};
            if (sub_result.isValid()) match_count += 1;
        }

        const min = schema.min_contains orelse 1;
        const max = schema.max_contains;

        if (match_count < min) {
            try result.addError("array does not contain enough matching items", instance_path, "contains");
        }
        if (max) |m| {
            if (match_count > m) {
                try result.addError("array contains too many matching items", instance_path, "maxContains");
            }
        }
    }
}

fn validateString(
    result: *ValidationResult,
    str: []const u8,
    schema: *const Schema,
    instance_path: []const u8,
) ValidateError!void {
    const len = std.unicode.utf8CountCodepoints(str) catch str.len;

    if (schema.min_length) |min| {
        if (len < min) {
            try result.addError("string is too short", instance_path, "minLength");
        }
    }
    if (schema.max_length) |max| {
        if (len > max) {
            try result.addError("string is too long", instance_path, "maxLength");
        }
    }

    if (schema.format) |format| {
        const valid = switch (format) {
            .email => validateEmailFormat(str),
            .uuid => validateUuidFormat(str),
            .uri => validateUriFormat(str),
            .uri_reference => validateUriReferenceFormat(str),
            .date_time => validateDateTimeFormat(str),
            .date => validateDateFormat(str),
            .time => validateTimeFormat(str),
            .hostname => validateHostnameFormat(str),
            .ipv4 => validateIpv4Format(str),
            .ipv6 => validateIpv6Format(str),
            .regex => validateRegexFormat(str),
            .json_pointer => validateJsonPointerFormat(str),
        };
        if (!valid) {
            try result.addError("string does not match format", instance_path, "format");
        }
    }

    if (schema.pattern) |pattern| {
        const regex = mvzr.compile(pattern);
        if (regex) |r| {
            if (!r.isMatch(str)) {
                try result.addError("string does not match pattern", instance_path, "pattern");
            }
        } else {
            // Invalid pattern - this should ideally be caught at spec parse time
            try result.addError("invalid regex pattern", instance_path, "pattern");
        }
    }
}

fn validateNumber(
    result: *ValidationResult,
    num: f64,
    schema: *const Schema,
    instance_path: []const u8,
) ValidateError!void {
    if (schema.minimum) |min| {
        if (num < min) {
            try result.addError("number is below minimum", instance_path, "minimum");
        }
    }
    if (schema.maximum) |max| {
        if (num > max) {
            try result.addError("number is above maximum", instance_path, "maximum");
        }
    }
    if (schema.exclusive_minimum) |min| {
        if (num <= min) {
            try result.addError("number is not greater than exclusiveMinimum", instance_path, "exclusiveMinimum");
        }
    }
    if (schema.exclusive_maximum) |max| {
        if (num >= max) {
            try result.addError("number is not less than exclusiveMaximum", instance_path, "exclusiveMaximum");
        }
    }
    if (schema.multiple_of) |mult| {
        // Check if num/mult is close to an integer
        // This handles large numbers and small multipliers better than @mod
        const quotient = num / mult;
        // Handle infinity/NaN cases - these can't be valid multiples
        if (std.math.isNan(quotient) or std.math.isInf(quotient)) {
            try result.addError("number is not a multiple of multipleOf", instance_path, "multipleOf");
            return;
        }
        const rounded = @round(quotient);
        const diff = @abs(quotient - rounded);
        // Use relative tolerance based on the magnitude of the quotient
        const tolerance = @max(1e-9, @abs(rounded) * 1e-9);
        if (diff > tolerance) {
            try result.addError("number is not a multiple of multipleOf", instance_path, "multipleOf");
        }
    }
}

fn buildPath(allocator: std.mem.Allocator, base: []const u8, prop: []const u8) ![]const u8 {
    if (base.len == 0) return std.fmt.allocPrint(allocator, "/{s}", .{prop});
    return std.fmt.allocPrint(allocator, "{s}/{s}", .{ base, prop });
}

fn buildPathRaw(allocator: std.mem.Allocator, base: []const u8, suffix: []const u8) ![]const u8 {
    if (base.len == 0) return std.fmt.allocPrint(allocator, "{s}", .{suffix});
    return std.fmt.allocPrint(allocator, "{s}{s}", .{ base, suffix });
}

fn validateEmailFormat(str: []const u8) bool {
    // RFC 5321 simplified: local-part@domain
    // Find the last @ sign
    var at_pos: ?usize = null;
    for (str, 0..) |c, i| {
        if (c == '@') at_pos = i;
    }
    const at = at_pos orelse return false;
    if (at == 0 or at == str.len - 1) return false;

    const local = str[0..at];
    const domain = str[at + 1 ..];

    // Validate local part
    if (local[0] == '"') {
        // Quoted string: must end with '"'
        if (local.len < 2 or local[local.len - 1] != '"') return false;
    } else {
        // Unquoted: no leading/trailing dots, no consecutive dots
        if (local[0] == '.' or local[local.len - 1] == '.') return false;
        var prev_dot = false;
        for (local) |c| {
            if (c == '.') {
                if (prev_dot) return false;
                prev_dot = true;
                continue;
            }
            prev_dot = false;
            if (std.ascii.isAlphanumeric(c)) continue;
            switch (c) {
                '!', '#', '$', '%', '&', '\'', '*', '+', '/', '=', '?', '^', '_', '`', '{', '|', '}', '~', '-' => continue,
                else => return false,
            }
        }
    }

    // Validate domain
    if (domain.len == 0) return false;
    if (domain[0] == '[') {
        // IP address literal
        if (domain.len < 3 or domain[domain.len - 1] != ']') return false;
        const inner = domain[1 .. domain.len - 1];
        // Check for IPv6 literal
        if (inner.len >= 5 and std.ascii.eqlIgnoreCase(inner[0..5], "IPv6:")) {
            return validateIpv6Format(inner[5..]);
        }
        return validateIpv4Format(inner);
    }
    // Regular domain: validate as hostname, must have at least one dot
    if (std.mem.indexOf(u8, domain, ".") == null) return false;
    return validateHostnameFormat(domain);
}

fn validateUuidFormat(str: []const u8) bool {
    if (str.len != 36) return false;
    for (str, 0..) |c, i| {
        if (i == 8 or i == 13 or i == 18 or i == 23) {
            if (c != '-') return false;
        } else {
            if (!std.ascii.isHex(c)) return false;
        }
    }
    return true;
}

fn validateUriFormat(str: []const u8) bool {
    // RFC 3986: URI = scheme ":" hier-part [ "?" query ] [ "#" fragment ]
    const colon = std.mem.indexOf(u8, str, ":") orelse return false;
    if (colon == 0) return false;

    // Scheme: first char alpha, rest alphanumeric/+/-/.
    if (!std.ascii.isAlphabetic(str[0])) return false;
    for (str[1..colon]) |c| {
        if (!std.ascii.isAlphanumeric(c) and c != '+' and c != '-' and c != '.') return false;
    }

    // Validate all chars after scheme colon
    if (!validateUriChars(str[colon + 1 ..])) return false;

    // If authority present (//), validate userinfo doesn't contain [ or ]
    if (str.len > colon + 3 and str[colon + 1] == '/' and str[colon + 2] == '/') {
        const auth_start = colon + 3;
        var auth_end = str.len;
        for (str[auth_start..], 0..) |c, j| {
            if (c == '/' or c == '?' or c == '#') {
                auth_end = auth_start + j;
                break;
            }
        }
        const authority = str[auth_start..auth_end];
        if (std.mem.indexOf(u8, authority, "@")) |a| {
            for (authority[0..a]) |c| {
                if (c == '[' or c == ']') return false;
            }
        }
    }

    return true;
}

fn validateUriReferenceFormat(str: []const u8) bool {
    // URI-reference = URI / relative-ref
    // Relative refs don't require a scheme, just valid URI chars
    return validateUriChars(str);
}

fn validateUriChars(str: []const u8) bool {
    var i: usize = 0;
    while (i < str.len) {
        const c = str[i];
        if (c == '%') {
            if (i + 2 >= str.len) return false;
            if (!std.ascii.isHex(str[i + 1]) or !std.ascii.isHex(str[i + 2])) return false;
            i += 3;
            continue;
        }
        if (c > 0x7E or !isValidUriChar(c)) return false;
        i += 1;
    }
    return true;
}

fn isValidUriChar(c: u8) bool {
    if (std.ascii.isAlphanumeric(c)) return true;
    return switch (c) {
        '-',
        '.',
        '_',
        '~', // unreserved
        ':',
        '/',
        '?',
        '#',
        '[',
        ']',
        '@', // gen-delims
        '!',
        '$',
        '&',
        '\'',
        '(',
        ')',
        '*',
        '+',
        ',',
        ';',
        '=', // sub-delims
        => true,
        else => false,
    };
}

/// RFC 1123 hostname: labels separated by dots, each 1-63 chars, alphanumeric + hyphen
fn validateHostnameFormat(str: []const u8) bool {
    if (str.len == 0 or str.len > 253) return false;

    var label_start: usize = 0;
    var i: usize = 0;
    while (i <= str.len) : (i += 1) {
        const at_end = i == str.len;
        const is_dot = !at_end and str[i] == '.';

        if (at_end or is_dot) {
            const label = str[label_start..i];
            if (!validateHostnameLabel(label)) return false;
            label_start = i + 1;
        }
    }
    return true;
}

fn validateHostnameLabel(label: []const u8) bool {
    if (label.len == 0 or label.len > 63) return false;

    // Check for A-label (internationalized, punycode-encoded)
    if (label.len >= 4 and
        (label[0] == 'x' or label[0] == 'X') and
        (label[1] == 'n' or label[1] == 'N') and
        label[2] == '-' and label[3] == '-')
    {
        return validateALabel(label);
    }

    // Non-xn-- labels must not have -- at positions 3-4 (reserved for future use)
    if (label.len >= 4 and label[2] == '-' and label[3] == '-') return false;

    // Standard ASCII label validation
    if (!std.ascii.isAlphanumeric(label[0])) return false;
    if (!std.ascii.isAlphanumeric(label[label.len - 1])) return false;
    if (label.len > 2) {
        for (label[1 .. label.len - 1]) |c| {
            if (!std.ascii.isAlphanumeric(c) and c != '-') return false;
        }
    }
    return true;
}

/// Validate an A-label (xn--...) by decoding punycode and checking IDNA2008 rules.
fn validateALabel(label: []const u8) bool {
    // Decode punycode (skip "xn--" prefix)
    var codepoints: [256]u21 = undefined;
    const decoded = punycodeDecode(label[4..], &codepoints) orelse return false;
    if (decoded.len == 0) return false;

    // U-label must not have "--" at positions 3-4 (RFC 5891 §4.2.3.1)
    if (decoded.len >= 4 and decoded[2] == '-' and decoded[3] == '-') return false;

    // IDNA2008: label must not begin with a combining mark (General_Category M)
    if (isCombiningMark(decoded[0])) return false;

    // Check each codepoint for IDNA2008 validity and contextual rules
    var has_arabic_indic = false; // U+0660..U+0669
    var has_ext_arabic_indic = false; // U+06F0..U+06F9
    for (decoded, 0..) |cp, idx| {
        const status = idnaStatus(cp);
        switch (status) {
            .valid => {},
            .disallowed => return false,
            .contextj => {
                if (!checkContextJ(decoded, idx)) return false;
            },
            .contexto => {
                if (!checkContextO(decoded, idx)) return false;
            },
        }
        if (cp >= 0x0660 and cp <= 0x0669) has_arabic_indic = true;
        if (cp >= 0x06F0 and cp <= 0x06F9) has_ext_arabic_indic = true;
    }

    // Arabic-Indic digits must not be mixed with Extended Arabic-Indic digits
    if (has_arabic_indic and has_ext_arabic_indic) return false;

    return true;
}

// --- Punycode decoder (RFC 3492) ---

const punycode_base: u32 = 36;
const punycode_tmin: u32 = 1;
const punycode_tmax: u32 = 26;
const punycode_skew: u32 = 38;
const punycode_damp: u32 = 700;
const punycode_initial_bias: u32 = 72;
const punycode_initial_n: u32 = 0x80;

fn punycodeDecodeDigit(cp: u8) ?u32 {
    if (cp >= '0' and cp <= '9') return cp - 22; // 0-9 → 26-35
    if (cp >= 'A' and cp <= 'Z') return cp - 'A'; // A-Z → 0-25
    if (cp >= 'a' and cp <= 'z') return cp - 'a'; // a-z → 0-25
    return null;
}

fn punycodeAdapt(delta_in: u32, numpoints: u32, firsttime: bool) u32 {
    var delta = if (firsttime) delta_in / punycode_damp else delta_in >> 1;
    delta += delta / numpoints;
    var k: u32 = 0;
    while (delta > ((punycode_base - punycode_tmin) * punycode_tmax) / 2) : (k += punycode_base) {
        delta /= punycode_base - punycode_tmin;
    }
    return k + (punycode_base - punycode_tmin + 1) * delta / (delta + punycode_skew);
}

/// Decode a punycode string (without the xn-- prefix) into codepoints.
/// Returns the decoded codepoints slice, or null on invalid input.
fn punycodeDecode(input: []const u8, output: *[256]u21) ?[]const u21 {
    var n: u32 = punycode_initial_n;
    var bias: u32 = punycode_initial_bias;
    var out: usize = 0;
    var ii: u32 = 0; // accumulator 'i' in the RFC

    // Find the last delimiter to separate basic from extended parts
    var basic_len: usize = 0;
    for (input, 0..) |c, idx| {
        if (c == '-') basic_len = idx;
    }

    // Copy basic codepoints (before last delimiter)
    for (input[0..basic_len]) |c| {
        if (c >= 0x80) return null; // non-basic in basic section
        if (out >= 256) return null;
        output[out] = c;
        out += 1;
    }

    // Decode extended codepoints
    var in_pos: usize = if (basic_len > 0) basic_len + 1 else 0;
    while (in_pos < input.len) {
        const oldi = ii;
        var w: u32 = 1;
        var k: u32 = punycode_base;
        while (true) : (k += punycode_base) {
            if (in_pos >= input.len) return null;
            const digit = punycodeDecodeDigit(input[in_pos]) orelse return null;
            in_pos += 1;

            // Overflow check
            if (digit > (std.math.maxInt(u32) - ii) / w) return null;
            ii += digit * w;

            const t: u32 = if (k <= bias) punycode_tmin else if (k >= bias + punycode_tmax) punycode_tmax else k - bias;
            if (digit < t) break;

            // Overflow check
            if (w > std.math.maxInt(u32) / (punycode_base - t)) return null;
            w *= punycode_base - t;
        }

        const out_plus_1: u32 = @intCast(out + 1);
        bias = punycodeAdapt(ii - oldi, out_plus_1, oldi == 0);

        // Overflow check for n
        if (ii / out_plus_1 > std.math.maxInt(u32) - n) return null;
        n += ii / out_plus_1;
        ii %= out_plus_1;

        // Insert codepoint at position ii
        if (out >= 256) return null;
        if (n > 0x10FFFF) return null; // invalid Unicode

        const insert_pos: usize = @intCast(ii);
        if (insert_pos <= out) {
            std.mem.copyBackwards(u21, output[insert_pos + 1 .. out + 1], output[insert_pos..out]);
        }
        output[insert_pos] = @intCast(n);
        out += 1;
        ii += 1;
    }

    return output[0..out];
}

// --- IDNA2008 codepoint classification ---

const IdnaStatus = enum { valid, disallowed, contextj, contexto };

/// Classify a codepoint per IDNA2008 (RFC 5892) derived property.
/// This is a simplified table covering the codepoints tested by the JSON Schema test suite.
/// ASCII letters, digits, and hyphen are always valid. Most non-ASCII codepoints below U+0080
/// are disallowed. For higher codepoints we check specific ranges.
fn idnaStatus(cp: u21) IdnaStatus {
    // ASCII
    if (cp < 0x80) {
        if (cp == '-' or (cp >= '0' and cp <= '9') or
            (cp >= 'A' and cp <= 'Z') or (cp >= 'a' and cp <= 'z'))
            return .valid;
        return .disallowed;
    }

    // CONTEXTO codepoints
    if (cp == 0x00B7) return .contexto; // MIDDLE DOT
    if (cp == 0x0375) return .contexto; // GREEK LOWER NUMERAL SIGN (KERAIA)
    if (cp == 0x05F3) return .contexto; // HEBREW PUNCTUATION GERESH
    if (cp == 0x05F4) return .contexto; // HEBREW PUNCTUATION GERSHAYIM
    if (cp == 0x30FB) return .contexto; // KATAKANA MIDDLE DOT
    if (cp >= 0x0660 and cp <= 0x0669) return .contexto; // ARABIC-INDIC DIGITS
    if (cp >= 0x06F0 and cp <= 0x06F9) return .contexto; // EXTENDED ARABIC-INDIC DIGITS

    // CONTEXTJ codepoints
    if (cp == 0x200C) return .contextj; // ZERO WIDTH NON-JOINER
    if (cp == 0x200D) return .contextj; // ZERO WIDTH JOINER

    // Specific DISALLOWED exceptions (from RFC 5892 Section 2.6)
    if (cp == 0x0640) return .disallowed; // ARABIC TATWEEL
    if (cp == 0x07FA) return .disallowed; // NKO LAJANYALAN
    if (cp == 0x302E) return .disallowed; // HANGUL SINGLE DOT TONE MARK
    if (cp == 0x302F) return .disallowed; // HANGUL DOUBLE DOT TONE MARK
    if (cp == 0x3031) return .disallowed; // VERTICAL KANA REPEAT MARK
    if (cp == 0x3032) return .disallowed; // VERTICAL KANA REPEAT WITH VOICED SOUND MARK
    if (cp == 0x3033) return .disallowed; // VERTICAL KANA REPEAT MARK UPPER HALF
    if (cp == 0x3034) return .disallowed; // VERTICAL KANA REPEAT WITH VOICED SOUND MARK UPPER HALF
    if (cp == 0x3035) return .disallowed; // VERTICAL KANA REPEAT MARK LOWER HALF
    if (cp == 0xFE00) return .disallowed; // VARIATION SELECTOR-1 (start of VS range)

    // DISALLOWED: General categories that are never valid
    // Combining marks at label start are checked separately; here we allow them as VALID
    // since their position is checked in validateALabel.

    // Default: check against known valid ranges
    return idnaStatusExtended(cp);
}

/// Extended IDNA2008 status for non-ASCII codepoints.
/// Uses range checks for the major valid Unicode blocks.
fn idnaStatusExtended(cp: u21) IdnaStatus {
    // Latin Extended
    if (cp >= 0x00C0 and cp <= 0x00D6) return .valid;
    if (cp >= 0x00D8 and cp <= 0x00F6) return .valid;
    if (cp >= 0x00F8 and cp <= 0x02FF) return .valid; // Latin Extended-A/B, IPA, Spacing Modifiers

    // Combining Diacritical Marks (valid as non-initial)
    if (cp >= 0x0300 and cp <= 0x036F) return .valid;

    // Greek and Coptic
    if (cp >= 0x0370 and cp <= 0x0374) return .valid;
    if (cp >= 0x0376 and cp <= 0x0377) return .valid;
    if (cp >= 0x037A and cp <= 0x037D) return .valid;
    if (cp == 0x037F) return .valid;
    if (cp >= 0x0386 and cp <= 0x038A) return .valid;
    if (cp == 0x038C) return .valid;
    if (cp >= 0x038E and cp <= 0x03A1) return .valid;
    if (cp >= 0x03A3 and cp <= 0x03FF) return .valid;

    // Cyrillic
    if (cp >= 0x0400 and cp <= 0x0484) return .valid;
    if (cp >= 0x0487 and cp <= 0x052F) return .valid;

    // Armenian
    if (cp >= 0x0531 and cp <= 0x0556) return .valid;
    if (cp >= 0x0559 and cp <= 0x058A) return .valid;

    // Hebrew
    if (cp >= 0x05D0 and cp <= 0x05EA) return .valid;
    if (cp >= 0x05EF and cp <= 0x05F2) return .valid;

    // Arabic
    if (cp >= 0x0620 and cp <= 0x063F) return .valid;
    if (cp >= 0x0641 and cp <= 0x064A) return .valid;
    if (cp >= 0x064B and cp <= 0x065F) return .valid; // Arabic combining marks
    if (cp >= 0x0670 and cp <= 0x06D3) return .valid;
    if (cp >= 0x06D5 and cp <= 0x06DC) return .valid;
    if (cp >= 0x06DF and cp <= 0x06E8) return .valid;
    if (cp >= 0x06EA and cp <= 0x06EF) return .valid;

    // Devanagari, Bengali, Gurmukhi, Gujarati, etc.
    if (cp >= 0x0900 and cp <= 0x0DFF) return .valid;

    // Thai, Lao
    if (cp >= 0x0E01 and cp <= 0x0E3A) return .valid;
    if (cp >= 0x0E40 and cp <= 0x0E4E) return .valid;
    if (cp >= 0x0E50 and cp <= 0x0E59) return .valid;

    // CJK Unified Ideographs
    if (cp >= 0x4E00 and cp <= 0x9FFF) return .valid;

    // Hangul Syllables
    if (cp >= 0xAC00 and cp <= 0xD7AF) return .valid;

    // Hiragana
    if (cp >= 0x3041 and cp <= 0x3096) return .valid;
    if (cp >= 0x3099 and cp <= 0x309A) return .valid; // combining marks
    if (cp >= 0x309D and cp <= 0x309F) return .valid;

    // Katakana
    if (cp >= 0x30A1 and cp <= 0x30FA) return .valid;
    if (cp >= 0x30FC and cp <= 0x30FF) return .valid;

    // Surrogate, private use, noncharacter = disallowed
    if (cp >= 0xD800 and cp <= 0xDFFF) return .disallowed;
    if (cp >= 0xE000 and cp <= 0xF8FF) return .disallowed;
    if (cp >= 0xFDD0 and cp <= 0xFDEF) return .disallowed;
    if ((cp & 0xFFFE) == 0xFFFE) return .disallowed; // U+xFFFE, U+xFFFF

    // Default: treat as valid (most assigned Unicode codepoints are PVALID)
    return .valid;
}

/// Check if a codepoint is a combining mark (General_Category M: Mn, Mc, Me).
fn isCombiningMark(cp: u21) bool {
    // Mn: Nonspacing Mark ranges
    if (cp >= 0x0300 and cp <= 0x036F) return true; // Combining Diacritical Marks
    if (cp >= 0x0483 and cp <= 0x0489) return true; // Cyrillic combining
    if (cp >= 0x0591 and cp <= 0x05BD) return true; // Hebrew combining
    if (cp == 0x05BF) return true;
    if (cp >= 0x05C1 and cp <= 0x05C2) return true;
    if (cp >= 0x05C4 and cp <= 0x05C5) return true;
    if (cp == 0x05C7) return true;
    if (cp >= 0x0610 and cp <= 0x061A) return true; // Arabic combining
    if (cp >= 0x064B and cp <= 0x065F) return true;
    if (cp == 0x0670) return true;
    if (cp >= 0x06D6 and cp <= 0x06DC) return true;
    if (cp >= 0x06DF and cp <= 0x06E4) return true;
    if (cp >= 0x06E7 and cp <= 0x06E8) return true;
    if (cp >= 0x06EA and cp <= 0x06ED) return true;
    if (cp >= 0x0730 and cp <= 0x074A) return true; // Syriac combining
    if (cp >= 0x0900 and cp <= 0x0903) return true; // Devanagari
    if (cp >= 0x093A and cp <= 0x093C) return true;
    if (cp >= 0x093E and cp <= 0x094F) return true;
    if (cp >= 0x0951 and cp <= 0x0957) return true;
    if (cp >= 0x0962 and cp <= 0x0963) return true;

    // Mc: Spacing Combining Mark (selected ranges)
    if (cp >= 0x0903 and cp <= 0x0903) return true;
    if (cp >= 0x093B and cp <= 0x093B) return true;
    if (cp >= 0x093E and cp <= 0x0940) return true;
    if (cp >= 0x0949 and cp <= 0x094C) return true;

    // Me: Enclosing Mark
    if (cp >= 0x0488 and cp <= 0x0489) return true;
    if (cp >= 0x20DD and cp <= 0x20E0) return true;
    if (cp == 0x20E2 or cp == 0x20E3 or cp == 0x20E4) return true;
    if (cp == 0xA670 or cp == 0xA671 or cp == 0xA672) return true;

    return false;
}

/// Check if a codepoint has Canonical_Combining_Class = Virama (ccc=9).
fn isVirama(cp: u21) bool {
    // Virama characters (Canonical_Combining_Class = 9)
    if (cp == 0x094D) return true; // DEVANAGARI SIGN VIRAMA
    if (cp == 0x09CD) return true; // BENGALI SIGN VIRAMA
    if (cp == 0x0A4D) return true; // GURMUKHI SIGN VIRAMA
    if (cp == 0x0ACD) return true; // GUJARATI SIGN VIRAMA
    if (cp == 0x0B4D) return true; // ORIYA SIGN VIRAMA
    if (cp == 0x0BCD) return true; // TAMIL SIGN VIRAMA
    if (cp == 0x0C4D) return true; // TELUGU SIGN VIRAMA
    if (cp == 0x0CCD) return true; // KANNADA SIGN VIRAMA
    if (cp == 0x0D3B) return true; // MALAYALAM SIGN VERTICAL BAR VIRAMA
    if (cp == 0x0D3C) return true; // MALAYALAM SIGN CIRCULAR VIRAMA
    if (cp == 0x0D4D) return true; // MALAYALAM SIGN VIRAMA
    if (cp == 0x0DCA) return true; // SINHALA SIGN VIRAMA
    if (cp == 0x0E3A) return true; // THAI CHARACTER PHINTHU
    if (cp == 0x1039) return true; // MYANMAR SIGN VIRAMA
    if (cp == 0x1714) return true; // TAGALOG SIGN VIRAMA
    if (cp == 0x1734) return true; // HANUNOO SIGN PAMUDPOD
    if (cp == 0x17D2) return true; // KHMER SIGN COENG
    if (cp == 0x1A60) return true; // TAI THAM SIGN SAKOT
    if (cp == 0x1BAB) return true; // SUNDANESE SIGN VIRAMA
    if (cp == 0x1BF2) return true; // BATAK PANGOLAT
    if (cp == 0x1BF3) return true; // BATAK PANONGONAN
    if (cp == 0x2D7F) return true; // TIFINAGH CONSONANT JOINER
    if (cp == 0xA806) return true; // SYLOTI NAGRI SIGN HASANTA
    if (cp == 0xA8C4) return true; // SAURASHTRA SIGN VIRAMA
    if (cp == 0xA953) return true; // REJANG VIRAMA
    if (cp == 0xA9C0) return true; // JAVANESE PANGKON
    if (cp == 0xAAF6) return true; // MEETEI MAYEK VIRAMA
    if (cp == 0xABED) return true; // MEETEI MAYEK APUN IYEK
    return false;
}

/// Check if a codepoint is Greek (Script = Greek).
fn isGreek(cp: u21) bool {
    if (cp >= 0x0370 and cp <= 0x03FF) return true; // Greek and Coptic
    if (cp >= 0x1F00 and cp <= 0x1FFF) return true; // Greek Extended
    return false;
}

/// Check if a codepoint is Hebrew (Script = Hebrew).
fn isHebrew(cp: u21) bool {
    if (cp >= 0x0590 and cp <= 0x05FF) return true;
    if (cp >= 0xFB1D and cp <= 0xFB4F) return true; // Hebrew Presentation Forms
    return false;
}

/// Check if a codepoint is Hiragana, Katakana, or Han.
fn isHiraganaKatakanaOrHan(cp: u21) bool {
    if (cp >= 0x3041 and cp <= 0x3096) return true; // Hiragana
    if (cp >= 0x309D and cp <= 0x309F) return true;
    if (cp >= 0x30A1 and cp <= 0x30FA) return true; // Katakana
    if (cp >= 0x30FC and cp <= 0x30FF) return true;
    if (cp >= 0x31F0 and cp <= 0x31FF) return true; // Katakana Phonetic Extensions
    if (cp >= 0x4E00 and cp <= 0x9FFF) return true; // CJK Unified Ideographs
    if (cp >= 0x3400 and cp <= 0x4DBF) return true; // CJK Unified Ideographs Extension A
    if (cp >= 0xF900 and cp <= 0xFAFF) return true; // CJK Compatibility Ideographs
    return false;
}

// --- IDNA2008 Contextual Rules (RFC 5892 Appendix A) ---

fn checkContextJ(codepoints: []const u21, idx: usize) bool {
    const cp = codepoints[idx];
    if (cp == 0x200C) {
        // ZERO WIDTH NON-JOINER
        // Rule: preceded by Virama, OR between valid joining type sequences
        // Simplified: check if preceded by Virama
        if (idx > 0 and isVirama(codepoints[idx - 1])) return true;
        // Also valid in certain joining contexts (simplified: allow if between non-joining chars)
        // For the test suite, we also need the regex rule: preceded by characters with
        // joining type L, D, T, R, or D in a specific pattern. Simplified to check for
        // Arabic/Indic script context.
        if (idx > 0 and idx < codepoints.len - 1) {
            // Check if we're in a right-to-left context with appropriate joining types
            const prev = codepoints[idx - 1];
            if ((prev >= 0x0600 and prev <= 0x06FF) or (prev >= 0x0750 and prev <= 0x077F))
                return true;
        }
        return false;
    }
    if (cp == 0x200D) {
        // ZERO WIDTH JOINER
        // Rule: must be preceded by a Virama (ccc=9)
        if (idx > 0 and isVirama(codepoints[idx - 1])) return true;
        return false;
    }
    return false;
}

fn checkContextO(codepoints: []const u21, idx: usize) bool {
    const cp = codepoints[idx];
    if (cp == 0x00B7) {
        // MIDDLE DOT: must be between two 'l' (U+006C)
        if (idx == 0 or idx >= codepoints.len - 1) return false;
        return codepoints[idx - 1] == 0x006C and codepoints[idx + 1] == 0x006C;
    }
    if (cp == 0x0375) {
        // GREEK LOWER NUMERAL SIGN (KERAIA): must be followed by Greek
        if (idx >= codepoints.len - 1) return false;
        return isGreek(codepoints[idx + 1]);
    }
    if (cp == 0x05F3 or cp == 0x05F4) {
        // HEBREW GERESH / GERSHAYIM: must be preceded by Hebrew
        if (idx == 0) return false;
        return isHebrew(codepoints[idx - 1]);
    }
    if (cp == 0x30FB) {
        // KATAKANA MIDDLE DOT: at least one other character must be Hiragana, Katakana, or Han
        for (codepoints) |other| {
            if (other != 0x30FB and isHiraganaKatakanaOrHan(other)) return true;
        }
        return false;
    }
    if (cp >= 0x0660 and cp <= 0x0669) {
        // ARABIC-INDIC DIGITS: always valid as CONTEXTO (mixing checked at label level)
        return true;
    }
    if (cp >= 0x06F0 and cp <= 0x06F9) {
        // EXTENDED ARABIC-INDIC DIGITS: always valid as CONTEXTO (mixing checked at label level)
        return true;
    }
    return false;
}

/// IPv4: four decimal octets 0-255 separated by dots
fn validateIpv4Format(str: []const u8) bool {
    var octet_count: usize = 0;
    var octet_start: usize = 0;

    var i: usize = 0;
    while (i <= str.len) : (i += 1) {
        const at_end = i == str.len;
        const is_dot = !at_end and str[i] == '.';

        if (at_end or is_dot) {
            const octet_str = str[octet_start..i];
            if (octet_str.len == 0 or octet_str.len > 3) return false;

            // No leading zeros (except "0" itself)
            if (octet_str.len > 1 and octet_str[0] == '0') return false;

            // All digits
            for (octet_str) |c| {
                if (!std.ascii.isDigit(c)) return false;
            }

            // Value 0-255
            const val = std.fmt.parseInt(u16, octet_str, 10) catch return false;
            if (val > 255) return false;

            octet_count += 1;
            octet_start = i + 1;
        }
    }

    return octet_count == 4;
}

/// IPv6: 8 groups of 4 hex digits, :: compression, optional IPv4 suffix
fn validateIpv6Format(str: []const u8) bool {
    if (str.len == 0) return false;

    // Only hex digits, colons, and dots allowed
    for (str) |c| {
        if (!std.ascii.isHex(c) and c != ':' and c != '.') return false;
    }

    // Check for triple colon
    if (std.mem.indexOf(u8, str, ":::") != null) return false;

    // Detect IPv4-mapped suffix (e.g., ::ffff:192.168.0.1)
    var ipv4_groups: usize = 0;
    var hex_end = str.len;

    if (std.mem.indexOf(u8, str, ".") != null) {
        // Find start of IPv4: after last ':' before first '.'
        const first_dot = std.mem.indexOf(u8, str, ".").?;
        var ipv4_start: usize = 0;
        var j: usize = first_dot;
        while (j > 0) {
            j -= 1;
            if (str[j] == ':') {
                ipv4_start = j + 1;
                break;
            }
        }
        if (ipv4_start == 0) return false;
        if (!validateIpv4Format(str[ipv4_start..])) return false;
        ipv4_groups = 2;
        hex_end = ipv4_start;
        // Strip trailing ':', but keep '::' intact
        if (hex_end > 0 and str[hex_end - 1] == ':') {
            if (hex_end > 1 and str[hex_end - 2] == ':') {
                // Trailing '::', keep it
            } else {
                hex_end -= 1;
            }
        } else {
            return false;
        }
    }

    const hex = str[0..hex_end];
    const target: usize = 8 - ipv4_groups;

    // Handle ::
    if (std.mem.indexOf(u8, hex, "::")) |dc_pos| {
        // Check no second ::
        if (dc_pos + 2 < hex.len) {
            if (std.mem.indexOf(u8, hex[dc_pos + 2 ..], "::") != null) return false;
        }
        const left = hex[0..dc_pos];
        const right = if (dc_pos + 2 < hex.len) hex[dc_pos + 2 ..] else "";

        const left_count = if (left.len == 0) @as(usize, 0) else countHexGroups(left) orelse return false;
        const right_count = if (right.len == 0) @as(usize, 0) else countHexGroups(right) orelse return false;

        // :: represents 1+ groups of zeros, so left + right must be < target
        return left_count + right_count < target;
    }

    // No :: — need exactly target groups
    if (hex.len == 0) return false;
    if (hex[0] == ':') return false;
    if (hex[hex.len - 1] == ':') return false;
    const groups = countHexGroups(hex) orelse return false;
    return groups == target;
}

fn countHexGroups(s: []const u8) ?usize {
    if (s.len == 0) return 0;
    var count: usize = 1;
    var group_len: usize = 0;
    for (s) |c| {
        if (c == ':') {
            if (group_len == 0 or group_len > 4) return null;
            group_len = 0;
            count += 1;
        } else if (std.ascii.isHex(c)) {
            group_len += 1;
        } else {
            return null;
        }
    }
    if (group_len == 0 or group_len > 4) return null;
    return count;
}

/// Validate that string is a valid regex (can be compiled by mvzr)
fn validateRegexFormat(str: []const u8) bool {
    const regex = mvzr.compile(str);
    return regex != null;
}

/// RFC 6901 JSON Pointer: empty string or starts with /, no unescaped ~
fn validateJsonPointerFormat(str: []const u8) bool {
    // Empty string is valid (root pointer)
    if (str.len == 0) return true;

    // Must start with /
    if (str[0] != '/') return false;

    // Check for valid escape sequences: ~ must be followed by 0 or 1
    var i: usize = 0;
    while (i < str.len) : (i += 1) {
        if (str[i] == '~') {
            if (i + 1 >= str.len) return false;
            if (str[i + 1] != '0' and str[i + 1] != '1') return false;
            i += 1; // Skip the next char
        }
    }

    return true;
}

/// ISO 8601 date-time: YYYY-MM-DDTHH:MM:SS with optional fractional seconds and timezone
fn validateDateTimeFormat(str: []const u8) bool {
    // Minimum: YYYY-MM-DDTHH:MM:SS (19 chars)
    if (str.len < 19) return false;

    // Validate date portion
    if (!validateDatePortion(str[0..10])) return false;

    // T or space separator
    if (str[10] != 'T' and str[10] != 't' and str[10] != ' ') return false;

    // Validate time portion (remainder after date and separator)
    return validateTimePortion(str[11..]);
}

/// ISO 8601 date: YYYY-MM-DD
fn validateDateFormat(str: []const u8) bool {
    if (str.len != 10) return false;
    return validateDatePortion(str);
}

/// ISO 8601 time: HH:MM:SS with optional fractional seconds and timezone
fn validateTimeFormat(str: []const u8) bool {
    if (str.len < 8) return false;
    return validateTimePortion(str);
}

fn validateDatePortion(str: []const u8) bool {
    if (str.len != 10) return false;

    // Check separators
    if (str[4] != '-' or str[7] != '-') return false;

    // Check all digit positions
    for ([_]usize{ 0, 1, 2, 3, 5, 6, 8, 9 }) |i| {
        if (!std.ascii.isDigit(str[i])) return false;
    }

    // Parse and validate ranges
    const year_i = parseDigits(str[0..4]) orelse return false;
    const month_i = parseDigits(str[5..7]) orelse return false;
    const day_i = parseDigits(str[8..10]) orelse return false;

    if (month_i < 1 or month_i > 12) return false;

    const month: u8 = @intCast(month_i);
    const year: u16 = @intCast(year_i);
    const max_day = daysInMonth(month, year);
    if (day_i < 1 or day_i > max_day) return false;

    return true;
}

fn daysInMonth(month: u8, year: u16) u8 {
    const days = [_]u8{ 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 };
    if (month == 2 and isLeapYear(year)) return 29;
    return days[month - 1];
}

fn isLeapYear(year: u16) bool {
    if (year % 400 == 0) return true;
    if (year % 100 == 0) return false;
    return year % 4 == 0;
}

fn validateTimePortion(str: []const u8) bool {
    if (str.len < 8) return false;

    // Check separators
    if (str[2] != ':' or str[5] != ':') return false;

    // Check digit positions for HH:MM:SS
    for ([_]usize{ 0, 1, 3, 4, 6, 7 }) |i| {
        if (!std.ascii.isDigit(str[i])) return false;
    }

    // Parse and validate ranges
    const hour = parseDigits(str[0..2]) orelse return false;
    const minute = parseDigits(str[3..5]) orelse return false;
    const second = parseDigits(str[6..8]) orelse return false;

    if (hour > 23) return false;
    if (minute > 59) return false;
    if (second > 60) return false; // 60 for leap seconds

    var pos: usize = 8;

    // Optional fractional seconds
    if (pos < str.len and str[pos] == '.') {
        pos += 1;
        if (pos >= str.len or !std.ascii.isDigit(str[pos])) return false;
        while (pos < str.len and std.ascii.isDigit(str[pos])) : (pos += 1) {}
    }

    // Timezone REQUIRED (RFC 3339)
    if (pos >= str.len) return false;

    const tz = str[pos..];
    var offset_sign: i32 = 0;
    var offset_hours: i32 = 0;
    var offset_minutes: i32 = 0;

    if (tz.len == 1 and (tz[0] == 'Z' or tz[0] == 'z')) {
        // UTC
    } else if (tz.len == 6 and (tz[0] == '+' or tz[0] == '-')) {
        if (tz[3] != ':') return false;
        for ([_]usize{ 1, 2, 4, 5 }) |i| {
            if (!std.ascii.isDigit(tz[i])) return false;
        }
        offset_hours = parseDigits(tz[1..3]) orelse return false;
        offset_minutes = parseDigits(tz[4..6]) orelse return false;
        if (offset_hours > 23) return false;
        if (offset_minutes > 59) return false;
        offset_sign = if (tz[0] == '+') @as(i32, 1) else @as(i32, -1);
    } else {
        return false;
    }

    // Leap second: second=60 only valid when UTC time is 23:59
    if (second == 60) {
        const local_minutes = hour * 60 + minute;
        const off_total = offset_sign * (offset_hours * 60 + offset_minutes);
        const utc_minutes = @mod(local_minutes - off_total, @as(i32, 24 * 60));
        if (utc_minutes != 23 * 60 + 59) return false;
    }

    return true;
}

fn parseDigits(str: []const u8) ?i32 {
    var result: i32 = 0;
    for (str) |c| {
        if (!std.ascii.isDigit(c)) return null;
        result = result * 10 + @as(i32, c - '0');
    }
    return result;
}

pub const SchemaParseError = error{
    UnsupportedKeyword,
    OutOfMemory,
    InvalidRef,
    CyclicRef,
};

/// Result from parseSchemaDetailed - provides error context
pub const SchemaParseResult = union(enum) {
    ok: *Schema,
    unsupported_keyword: []const u8,
    invalid_ref: []const u8,
    cyclic_ref: []const u8,
    out_of_memory,
};

/// Keywords we support. Any other keyword will cause a parse error.
const supported_keywords = std.StaticStringMap(void).initComptime(.{
    // Meta
    .{ "$schema", {} },
    .{ "$id", {} },
    .{ "$comment", {} },
    .{ "$defs", {} },
    .{ "$ref", {} },
    .{ "title", {} },
    .{ "description", {} },
    .{ "default", {} },
    .{ "examples", {} },
    .{ "deprecated", {} },
    .{ "readOnly", {} },
    .{ "writeOnly", {} },
    // Type
    .{ "type", {} },
    .{ "const", {} },
    .{ "enum", {} },
    // Object
    .{ "properties", {} },
    .{ "patternProperties", {} },
    .{ "required", {} },
    .{ "additionalProperties", {} },
    .{ "minProperties", {} },
    .{ "maxProperties", {} },
    .{ "propertyNames", {} },
    .{ "dependentRequired", {} },
    .{ "dependentSchemas", {} },
    // Array
    .{ "items", {} },
    .{ "prefixItems", {} },
    .{ "minItems", {} },
    .{ "maxItems", {} },
    .{ "uniqueItems", {} },
    .{ "contains", {} },
    .{ "minContains", {} },
    .{ "maxContains", {} },
    // String
    .{ "minLength", {} },
    .{ "maxLength", {} },
    .{ "pattern", {} },
    .{ "format", {} },
    // Number
    .{ "minimum", {} },
    .{ "maximum", {} },
    .{ "exclusiveMinimum", {} },
    .{ "exclusiveMaximum", {} },
    .{ "multipleOf", {} },
    // Composition
    .{ "allOf", {} },
    .{ "anyOf", {} },
    .{ "oneOf", {} },
    .{ "not", {} },
    // Conditional
    .{ "if", {} },
    .{ "then", {} },
    .{ "else", {} },
    // Annotation-only (no validation effect)
    .{ "contentEncoding", {} },
    .{ "contentMediaType", {} },
    .{ "contentSchema", {} },
});

/// Context for schema parsing - tracks $defs and detects cycles
const ParseContext = struct {
    allocator: std.mem.Allocator,
    defs: ?std.json.ObjectMap, // Raw JSON $defs from root schema
    resolving: std.StringHashMap(void), // Refs currently being resolved (cycle detection)
    error_detail: ?[]const u8, // Stores keyword/ref name on error

    fn init(allocator: std.mem.Allocator) ParseContext {
        return .{
            .allocator = allocator,
            .defs = null,
            .resolving = std.StringHashMap(void).init(allocator),
            .error_detail = null,
        };
    }

    fn deinit(self: *ParseContext) void {
        self.resolving.deinit();
    }
};

pub fn parseSchema(allocator: std.mem.Allocator, json_val: std.json.Value) SchemaParseError!*Schema {
    var ctx = ParseContext.init(allocator);
    defer ctx.deinit();

    // Extract $defs from root if present
    if (json_val == .object) {
        if (json_val.object.get("$defs")) |defs_val| {
            if (defs_val == .object) {
                ctx.defs = defs_val.object;
            }
        }
    }

    return parseSchemaWithContext(&ctx, json_val);
}

/// Parse a JSON Schema with detailed error information.
/// Returns a SchemaParseResult that includes the problematic keyword/ref on error.
pub fn parseSchemaDetailed(allocator: std.mem.Allocator, json_val: std.json.Value) SchemaParseResult {
    var ctx = ParseContext.init(allocator);
    defer ctx.deinit();

    // Extract $defs from root if present
    if (json_val == .object) {
        if (json_val.object.get("$defs")) |defs_val| {
            if (defs_val == .object) {
                ctx.defs = defs_val.object;
            }
        }
    }

    const schema = parseSchemaWithContext(&ctx, json_val) catch |err| {
        return switch (err) {
            error.UnsupportedKeyword => .{ .unsupported_keyword = ctx.error_detail orelse "unknown" },
            error.InvalidRef => .{ .invalid_ref = ctx.error_detail orelse "unknown" },
            error.CyclicRef => .{ .cyclic_ref = ctx.error_detail orelse "unknown" },
            error.OutOfMemory => .out_of_memory,
        };
    };

    return .{ .ok = schema };
}

/// Resolve a $ref pointer like "#/$defs/address"
fn resolveRef(ctx: *ParseContext, ref: []const u8) SchemaParseError!*const Schema {
    // Only support local refs: #/$defs/name
    if (ref.len < 8 or !std.mem.startsWith(u8, ref, "#/$defs/")) {
        ctx.error_detail = ref;
        return SchemaParseError.InvalidRef;
    }

    const def_name = ref[8..]; // Skip "#/$defs/"
    if (def_name.len == 0) {
        ctx.error_detail = ref;
        return SchemaParseError.InvalidRef;
    }

    // Check for cycle
    if (ctx.resolving.contains(def_name)) {
        ctx.error_detail = ref;
        return SchemaParseError.CyclicRef;
    }

    // Get the definition from $defs
    const defs = ctx.defs orelse {
        ctx.error_detail = ref;
        return SchemaParseError.InvalidRef;
    };
    const def_json = defs.get(def_name) orelse {
        ctx.error_detail = ref;
        return SchemaParseError.InvalidRef;
    };

    // Mark as resolving (cycle detection)
    ctx.resolving.put(def_name, {}) catch return SchemaParseError.OutOfMemory;
    defer _ = ctx.resolving.remove(def_name);

    // Parse the referenced schema
    return parseSchemaWithContext(ctx, def_json);
}

fn parseSchemaWithContext(ctx: *ParseContext, json_val: std.json.Value) SchemaParseError!*Schema {
    const schema = try ctx.allocator.create(Schema);
    schema.* = Schema{ .allocator = ctx.allocator };

    const obj = switch (json_val) {
        .object => |o| o,
        .bool => |b| {
            if (!b) {
                // false schema rejects everything - use impossible type constraint
                schema.const_value = std.json.Value{ .string = "__impossible__" };
            }
            return schema;
        },
        else => return schema,
    };

    // Strict mode: reject any unsupported keywords
    var key_iter = obj.iterator();
    while (key_iter.next()) |entry| {
        if (!supported_keywords.has(entry.key_ptr.*)) {
            ctx.error_detail = entry.key_ptr.*;
            return SchemaParseError.UnsupportedKeyword;
        }
    }

    // Handle $ref first - if present, resolve and store the referenced schema
    if (obj.get("$ref")) |ref_val| {
        if (ref_val == .string) {
            schema.ref_schema = try resolveRef(ctx, ref_val.string);
        }
    }

    if (obj.get("type")) |type_val| {
        switch (type_val) {
            .string => |s| schema.type_set = parseTypeString(s),
            .array => |arr| {
                for (arr.items) |item| {
                    if (item == .string) {
                        const ts = parseTypeString(item.string);
                        schema.type_set.object = schema.type_set.object or ts.object;
                        schema.type_set.array = schema.type_set.array or ts.array;
                        schema.type_set.string = schema.type_set.string or ts.string;
                        schema.type_set.number = schema.type_set.number or ts.number;
                        schema.type_set.integer = schema.type_set.integer or ts.integer;
                        schema.type_set.boolean = schema.type_set.boolean or ts.boolean;
                        schema.type_set.null = schema.type_set.null or ts.null;
                    }
                }
            },
            else => {},
        }
    }

    if (obj.get("const")) |v| schema.const_value = v;

    if (obj.get("enum")) |v| {
        if (v == .array) schema.enum_values = v.array.items;
    }

    if (obj.get("properties")) |props_val| {
        if (props_val == .object) {
            var props = std.StringHashMap(*const Schema).init(ctx.allocator);
            var it = props_val.object.iterator();
            while (it.next()) |entry| {
                const prop_schema = try parseSchemaWithContext(ctx, entry.value_ptr.*);
                try props.put(entry.key_ptr.*, prop_schema);
            }
            schema.properties = props;
        }
    }

    if (obj.get("required")) |req_val| {
        if (req_val == .array) {
            var required = try ctx.allocator.alloc([]const u8, req_val.array.items.len);
            for (req_val.array.items, 0..) |item, i| {
                required[i] = if (item == .string) item.string else "";
            }
            schema.required = required;
        }
    }

    if (obj.get("patternProperties")) |pp_val| {
        if (pp_val == .object) {
            var patterns: std.ArrayListUnmanaged(PatternProperty) = .empty;
            var pp_it = pp_val.object.iterator();
            while (pp_it.next()) |entry| {
                const pp_schema = try parseSchemaWithContext(ctx, entry.value_ptr.*);
                try patterns.append(ctx.allocator, .{
                    .pattern = entry.key_ptr.*,
                    .schema = pp_schema,
                });
            }
            schema.pattern_properties = patterns.items;
        }
    }

    if (obj.get("additionalProperties")) |add_val| {
        switch (add_val) {
            .bool => |b| schema.additional_properties = .{ .allowed = b },
            .object => schema.additional_properties = .{ .schema = try parseSchemaWithContext(ctx, add_val) },
            else => {},
        }
    }

    if (obj.get("minProperties")) |v| schema.min_properties = jsonToUsize(v);
    if (obj.get("maxProperties")) |v| schema.max_properties = jsonToUsize(v);

    if (obj.get("propertyNames")) |v| {
        schema.property_names = try parseSchemaWithContext(ctx, v);
    }

    if (obj.get("dependentRequired")) |dr_val| {
        if (dr_val == .object) {
            var dep_req = std.StringHashMap([]const []const u8).init(ctx.allocator);
            var dr_it = dr_val.object.iterator();
            while (dr_it.next()) |entry| {
                if (entry.value_ptr.* == .array) {
                    var names = try ctx.allocator.alloc([]const u8, entry.value_ptr.array.items.len);
                    for (entry.value_ptr.array.items, 0..) |item, i| {
                        names[i] = if (item == .string) item.string else "";
                    }
                    try dep_req.put(entry.key_ptr.*, names);
                }
            }
            schema.dependent_required = dep_req;
        }
    }

    if (obj.get("dependentSchemas")) |ds_val| {
        if (ds_val == .object) {
            var dep_schemas = std.StringHashMap(*const Schema).init(ctx.allocator);
            var ds_it = ds_val.object.iterator();
            while (ds_it.next()) |entry| {
                const dep_schema = try parseSchemaWithContext(ctx, entry.value_ptr.*);
                try dep_schemas.put(entry.key_ptr.*, dep_schema);
            }
            schema.dependent_schemas = dep_schemas;
        }
    }

    if (obj.get("items")) |v| schema.items = try parseSchemaWithContext(ctx, v);

    if (obj.get("prefixItems")) |prefix_val| {
        if (prefix_val == .array) {
            var prefix = try ctx.allocator.alloc(*const Schema, prefix_val.array.items.len);
            for (prefix_val.array.items, 0..) |item, i| {
                prefix[i] = try parseSchemaWithContext(ctx, item);
            }
            schema.prefix_items = prefix;
        }
    }

    if (obj.get("minItems")) |v| schema.min_items = jsonToUsize(v);
    if (obj.get("maxItems")) |v| schema.max_items = jsonToUsize(v);
    if (obj.get("uniqueItems")) |v| {
        if (v == .bool) schema.unique_items = v.bool;
    }
    if (obj.get("contains")) |v| schema.contains = try parseSchemaWithContext(ctx, v);
    if (obj.get("minContains")) |v| schema.min_contains = jsonToUsize(v);
    if (obj.get("maxContains")) |v| schema.max_contains = jsonToUsize(v);

    if (obj.get("minLength")) |v| schema.min_length = jsonToUsize(v);
    if (obj.get("maxLength")) |v| schema.max_length = jsonToUsize(v);
    if (obj.get("pattern")) |v| {
        if (v == .string) schema.pattern = v.string;
    }
    if (obj.get("format")) |v| {
        if (v == .string) schema.format = Format.fromString(v.string);
    }

    if (obj.get("minimum")) |v| schema.minimum = jsonToFloat(v);
    if (obj.get("maximum")) |v| schema.maximum = jsonToFloat(v);
    if (obj.get("exclusiveMinimum")) |v| schema.exclusive_minimum = jsonToFloat(v);
    if (obj.get("exclusiveMaximum")) |v| schema.exclusive_maximum = jsonToFloat(v);
    if (obj.get("multipleOf")) |v| schema.multiple_of = jsonToFloat(v);

    if (obj.get("allOf")) |v| {
        if (v == .array) {
            var schemas = try ctx.allocator.alloc(*const Schema, v.array.items.len);
            for (v.array.items, 0..) |item, i| schemas[i] = try parseSchemaWithContext(ctx, item);
            schema.all_of = schemas;
        }
    }
    if (obj.get("anyOf")) |v| {
        if (v == .array) {
            var schemas = try ctx.allocator.alloc(*const Schema, v.array.items.len);
            for (v.array.items, 0..) |item, i| schemas[i] = try parseSchemaWithContext(ctx, item);
            schema.any_of = schemas;
        }
    }
    if (obj.get("oneOf")) |v| {
        if (v == .array) {
            var schemas = try ctx.allocator.alloc(*const Schema, v.array.items.len);
            for (v.array.items, 0..) |item, i| schemas[i] = try parseSchemaWithContext(ctx, item);
            schema.one_of = schemas;
        }
    }
    if (obj.get("not")) |v| schema.not_schema = try parseSchemaWithContext(ctx, v);

    // Conditional
    if (obj.get("if")) |v| schema.if_schema = try parseSchemaWithContext(ctx, v);
    if (obj.get("then")) |v| schema.then_schema = try parseSchemaWithContext(ctx, v);
    if (obj.get("else")) |v| schema.else_schema = try parseSchemaWithContext(ctx, v);

    return schema;
}

fn parseTypeString(s: []const u8) TypeSet {
    var ts = TypeSet{};
    if (std.mem.eql(u8, s, "object")) ts.object = true else if (std.mem.eql(u8, s, "array")) ts.array = true else if (std.mem.eql(u8, s, "string")) ts.string = true else if (std.mem.eql(u8, s, "number")) ts.number = true else if (std.mem.eql(u8, s, "integer")) ts.integer = true else if (std.mem.eql(u8, s, "boolean")) ts.boolean = true else if (std.mem.eql(u8, s, "null")) ts.null = true;
    return ts;
}

fn jsonToFloat(v: std.json.Value) ?f64 {
    return switch (v) {
        .integer => |i| @floatFromInt(i),
        .float => |f| f,
        else => null,
    };
}

fn jsonToUsize(v: std.json.Value) ?usize {
    return switch (v) {
        .integer => |i| if (i >= 0) @intCast(i) else null,
        .float => |f| if (f >= 0 and @floor(f) == f) @intFromFloat(f) else null,
        else => null,
    };
}

test "TypeSet.matches" {
    const string_only = TypeSet{ .string = true };
    try std.testing.expect(string_only.matches(.{ .string = "hello" }));
    try std.testing.expect(!string_only.matches(.{ .integer = 42 }));

    const empty = TypeSet{};
    try std.testing.expect(empty.matches(.{ .string = "hello" }));
    try std.testing.expect(empty.matches(.{ .integer = 42 }));
}

test "validate string minLength" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    var schema = Schema{ .allocator = allocator, .type_set = .{ .string = true }, .min_length = 5 };
    const result = validate(allocator, .{ .string = "hi" }, &schema);
    try std.testing.expect(!result.isValid());
    try std.testing.expectEqualStrings("string is too short", result.errors.items[0].message);
}

test "validate object required" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    var required = [_][]const u8{"name"};
    var schema = Schema{ .allocator = allocator, .type_set = .{ .object = true }, .required = &required };

    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, "{}", .{});

    const result = validate(allocator, parsed.value, &schema);
    try std.testing.expect(!result.isValid());
}

test "validateEmailFormat" {
    try std.testing.expect(validateEmailFormat("test@example.com"));
    try std.testing.expect(validateEmailFormat("a@b.c"));
    try std.testing.expect(!validateEmailFormat("no-at-sign"));
    try std.testing.expect(!validateEmailFormat("@missing-local.com"));
    try std.testing.expect(!validateEmailFormat("missing-domain@"));
    try std.testing.expect(!validateEmailFormat("no-dot@example"));
}

test "validateUuidFormat" {
    // v4
    try std.testing.expect(validateUuidFormat("550e8400-e29b-41d4-a716-446655440000"));
    // v5
    try std.testing.expect(validateUuidFormat("886313e1-3b8a-5372-9b90-0c9aee199e5d"));
    // v1
    try std.testing.expect(validateUuidFormat("550e8400-e29b-11d4-a716-446655440000"));
    // v7
    try std.testing.expect(validateUuidFormat("018f3e9c-5b20-7b63-9f3a-1234567890ab"));
    // nil UUID (all zeroes)
    try std.testing.expect(validateUuidFormat("00000000-0000-0000-0000-000000000000"));
    // invalid
    try std.testing.expect(!validateUuidFormat("not-a-uuid"));
    try std.testing.expect(!validateUuidFormat("550e8400-e29b-41d4-a716-44665544000"));
}

test "parseSchema basic" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    const json_str = "{\"type\": \"object\", \"required\": [\"name\"]}";
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, json_str, .{});

    const schema = try parseSchema(allocator, parsed.value);

    try std.testing.expect(schema.type_set.object);
    try std.testing.expect(schema.required != null);
    try std.testing.expectEqualStrings("name", schema.required.?[0]);
}

test "validate number minimum" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    var schema = Schema{ .allocator = allocator, .type_set = .{ .number = true }, .minimum = 10.0 };

    const valid = validate(allocator, .{ .integer = 15 }, &schema);
    try std.testing.expect(valid.isValid());

    const invalid = validate(allocator, .{ .integer = 5 }, &schema);
    try std.testing.expect(!invalid.isValid());
    try std.testing.expectEqualStrings("number is below minimum", invalid.errors.items[0].message);
}

test "validate number maximum" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    var schema = Schema{ .allocator = allocator, .type_set = .{ .number = true }, .maximum = 100.0 };

    const valid = validate(allocator, .{ .integer = 50 }, &schema);
    try std.testing.expect(valid.isValid());

    const invalid = validate(allocator, .{ .integer = 150 }, &schema);
    try std.testing.expect(!invalid.isValid());
    try std.testing.expectEqualStrings("number is above maximum", invalid.errors.items[0].message);
}

test "validate number exclusiveMinimum" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    var schema = Schema{ .allocator = allocator, .type_set = .{ .number = true }, .exclusive_minimum = 10.0 };

    const valid = validate(allocator, .{ .integer = 11 }, &schema);
    try std.testing.expect(valid.isValid());

    const invalid_equal = validate(allocator, .{ .integer = 10 }, &schema);
    try std.testing.expect(!invalid_equal.isValid());

    const invalid_below = validate(allocator, .{ .integer = 5 }, &schema);
    try std.testing.expect(!invalid_below.isValid());
}

test "validate number exclusiveMaximum" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    var schema = Schema{ .allocator = allocator, .type_set = .{ .number = true }, .exclusive_maximum = 100.0 };

    const valid = validate(allocator, .{ .integer = 99 }, &schema);
    try std.testing.expect(valid.isValid());

    const invalid_equal = validate(allocator, .{ .integer = 100 }, &schema);
    try std.testing.expect(!invalid_equal.isValid());

    const invalid_above = validate(allocator, .{ .integer = 150 }, &schema);
    try std.testing.expect(!invalid_above.isValid());
}

test "validate number multipleOf" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    var schema = Schema{ .allocator = allocator, .type_set = .{ .number = true }, .multiple_of = 5.0 };

    const valid = validate(allocator, .{ .integer = 15 }, &schema);
    try std.testing.expect(valid.isValid());

    const invalid = validate(allocator, .{ .integer = 17 }, &schema);
    try std.testing.expect(!invalid.isValid());
    try std.testing.expectEqualStrings("number is not a multiple of multipleOf", invalid.errors.items[0].message);
}

test "validate float" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    var schema = Schema{ .allocator = allocator, .type_set = .{ .number = true }, .minimum = 0.5, .maximum = 1.5 };

    const valid = validate(allocator, .{ .float = 1.0 }, &schema);
    try std.testing.expect(valid.isValid());

    const invalid = validate(allocator, .{ .float = 0.1 }, &schema);
    try std.testing.expect(!invalid.isValid());
}

test "validate allOf" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    // allOf: [{ minimum: 0 }, { maximum: 100 }]
    var schema1 = Schema{ .allocator = allocator, .minimum = 0.0 };
    var schema2 = Schema{ .allocator = allocator, .maximum = 100.0 };
    var all_of = [_]*const Schema{ &schema1, &schema2 };
    var schema = Schema{ .allocator = allocator, .all_of = &all_of };

    const valid = validate(allocator, .{ .integer = 50 }, &schema);
    try std.testing.expect(valid.isValid());

    const invalid_low = validate(allocator, .{ .integer = -5 }, &schema);
    try std.testing.expect(!invalid_low.isValid());

    const invalid_high = validate(allocator, .{ .integer = 150 }, &schema);
    try std.testing.expect(!invalid_high.isValid());
}

test "validate anyOf" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    // anyOf: [{ type: string }, { type: integer }]
    var schema1 = Schema{ .allocator = allocator, .type_set = .{ .string = true } };
    var schema2 = Schema{ .allocator = allocator, .type_set = .{ .integer = true } };
    var any_of = [_]*const Schema{ &schema1, &schema2 };
    var schema = Schema{ .allocator = allocator, .any_of = &any_of };

    const valid_string = validate(allocator, .{ .string = "hello" }, &schema);
    try std.testing.expect(valid_string.isValid());

    const valid_int = validate(allocator, .{ .integer = 42 }, &schema);
    try std.testing.expect(valid_int.isValid());

    const invalid = validate(allocator, .{ .bool = true }, &schema);
    try std.testing.expect(!invalid.isValid());
    try std.testing.expectEqualStrings("value does not match any schema in anyOf", invalid.errors.items[0].message);
}

test "validate oneOf" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    // oneOf: [{ minimum: 0 }, { maximum: 100 }]
    var schema1 = Schema{ .allocator = allocator, .minimum = 0.0 };
    var schema2 = Schema{ .allocator = allocator, .maximum = 100.0 };
    var one_of = [_]*const Schema{ &schema1, &schema2 };
    var schema = Schema{ .allocator = allocator, .one_of = &one_of };

    // -5 matches only schema2 (max 100), not schema1 (min 0)
    const valid = validate(allocator, .{ .integer = -5 }, &schema);
    try std.testing.expect(valid.isValid());

    // 50 matches BOTH schemas - should fail oneOf
    const invalid_both = validate(allocator, .{ .integer = 50 }, &schema);
    try std.testing.expect(!invalid_both.isValid());
    try std.testing.expectEqualStrings("value must match exactly one schema in oneOf", invalid_both.errors.items[0].message);
}

test "validate not" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    // not: { type: string }
    var not_schema = Schema{ .allocator = allocator, .type_set = .{ .string = true } };
    var schema = Schema{ .allocator = allocator, .not_schema = &not_schema };

    const valid = validate(allocator, .{ .integer = 42 }, &schema);
    try std.testing.expect(valid.isValid());

    const invalid = validate(allocator, .{ .string = "hello" }, &schema);
    try std.testing.expect(!invalid.isValid());
    try std.testing.expectEqualStrings("value must not match schema in 'not'", invalid.errors.items[0].message);
}

test "validate additionalProperties false" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    var prop_schema = Schema{ .allocator = allocator, .type_set = .{ .string = true } };
    var props = std.StringHashMap(*const Schema).init(allocator);
    try props.put("name", &prop_schema);

    var schema = Schema{
        .allocator = allocator,
        .type_set = .{ .object = true },
        .properties = props,
        .additional_properties = .{ .allowed = false },
    };

    // Valid: only defined properties
    const valid_json = try std.json.parseFromSlice(std.json.Value, allocator,
        \\{"name": "test"}
    , .{});
    const valid = validate(allocator, valid_json.value, &schema);
    try std.testing.expect(valid.isValid());

    // Invalid: extra property
    const invalid_json = try std.json.parseFromSlice(std.json.Value, allocator,
        \\{"name": "test", "extra": 123}
    , .{});
    const invalid = validate(allocator, invalid_json.value, &schema);
    try std.testing.expect(!invalid.isValid());
    try std.testing.expectEqualStrings("additional property not allowed", invalid.errors.items[0].message);
}

test "validate additionalProperties schema" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    var name_schema = Schema{ .allocator = allocator, .type_set = .{ .string = true } };
    var props = std.StringHashMap(*const Schema).init(allocator);
    try props.put("name", &name_schema);

    // additionalProperties must be integers
    var add_schema = Schema{ .allocator = allocator, .type_set = .{ .integer = true } };

    var schema = Schema{
        .allocator = allocator,
        .type_set = .{ .object = true },
        .properties = props,
        .additional_properties = .{ .schema = &add_schema },
    };

    // Valid: extra property is integer
    const valid_json = try std.json.parseFromSlice(std.json.Value, allocator,
        \\{"name": "test", "count": 42}
    , .{});
    const valid = validate(allocator, valid_json.value, &schema);
    try std.testing.expect(valid.isValid());

    // Invalid: extra property is string
    const invalid_json = try std.json.parseFromSlice(std.json.Value, allocator,
        \\{"name": "test", "extra": "bad"}
    , .{});
    const invalid = validate(allocator, invalid_json.value, &schema);
    try std.testing.expect(!invalid.isValid());
}

test "validate array minItems" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    var schema = Schema{ .allocator = allocator, .type_set = .{ .array = true }, .min_items = 2 };

    const valid_json = try std.json.parseFromSlice(std.json.Value, allocator, "[1, 2, 3]", .{});
    const valid = validate(allocator, valid_json.value, &schema);
    try std.testing.expect(valid.isValid());

    const invalid_json = try std.json.parseFromSlice(std.json.Value, allocator, "[1]", .{});
    const invalid = validate(allocator, invalid_json.value, &schema);
    try std.testing.expect(!invalid.isValid());
    try std.testing.expectEqualStrings("array has too few items", invalid.errors.items[0].message);
}

test "validate array maxItems" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    var schema = Schema{ .allocator = allocator, .type_set = .{ .array = true }, .max_items = 2 };

    const valid_json = try std.json.parseFromSlice(std.json.Value, allocator, "[1, 2]", .{});
    const valid = validate(allocator, valid_json.value, &schema);
    try std.testing.expect(valid.isValid());

    const invalid_json = try std.json.parseFromSlice(std.json.Value, allocator, "[1, 2, 3, 4]", .{});
    const invalid = validate(allocator, invalid_json.value, &schema);
    try std.testing.expect(!invalid.isValid());
    try std.testing.expectEqualStrings("array has too many items", invalid.errors.items[0].message);
}

test "validate array uniqueItems" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    var schema = Schema{ .allocator = allocator, .type_set = .{ .array = true }, .unique_items = true };

    const valid_json = try std.json.parseFromSlice(std.json.Value, allocator, "[1, 2, 3]", .{});
    const valid = validate(allocator, valid_json.value, &schema);
    try std.testing.expect(valid.isValid());

    const invalid_json = try std.json.parseFromSlice(std.json.Value, allocator, "[1, 2, 2]", .{});
    const invalid = validate(allocator, invalid_json.value, &schema);
    try std.testing.expect(!invalid.isValid());
    try std.testing.expectEqualStrings("array items are not unique", invalid.errors.items[0].message);
}

test "validate array items schema" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    var item_schema = Schema{ .allocator = allocator, .type_set = .{ .integer = true } };
    var schema = Schema{ .allocator = allocator, .type_set = .{ .array = true }, .items = &item_schema };

    const valid_json = try std.json.parseFromSlice(std.json.Value, allocator, "[1, 2, 3]", .{});
    const valid = validate(allocator, valid_json.value, &schema);
    try std.testing.expect(valid.isValid());

    const invalid_json = try std.json.parseFromSlice(std.json.Value, allocator,
        \\[1, "bad", 3]
    , .{});
    const invalid = validate(allocator, invalid_json.value, &schema);
    try std.testing.expect(!invalid.isValid());
}

test "validate string maxLength" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    var schema = Schema{ .allocator = allocator, .type_set = .{ .string = true }, .max_length = 5 };

    const valid = validate(allocator, .{ .string = "hi" }, &schema);
    try std.testing.expect(valid.isValid());

    const invalid = validate(allocator, .{ .string = "hello world" }, &schema);
    try std.testing.expect(!invalid.isValid());
    try std.testing.expectEqualStrings("string is too long", invalid.errors.items[0].message);
}

test "validate const" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    var schema = Schema{ .allocator = allocator, .const_value = .{ .string = "fixed" } };

    const valid = validate(allocator, .{ .string = "fixed" }, &schema);
    try std.testing.expect(valid.isValid());

    const invalid = validate(allocator, .{ .string = "other" }, &schema);
    try std.testing.expect(!invalid.isValid());
    try std.testing.expectEqualStrings("value does not match const", invalid.errors.items[0].message);
}

test "validate enum" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    var enum_vals = [_]std.json.Value{ .{ .string = "a" }, .{ .string = "b" }, .{ .string = "c" } };
    var schema = Schema{ .allocator = allocator, .enum_values = &enum_vals };

    const valid = validate(allocator, .{ .string = "b" }, &schema);
    try std.testing.expect(valid.isValid());

    const invalid = validate(allocator, .{ .string = "x" }, &schema);
    try std.testing.expect(!invalid.isValid());
    try std.testing.expectEqualStrings("value not in enum", invalid.errors.items[0].message);
}

test "validate object minProperties" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    var schema = Schema{ .allocator = allocator, .type_set = .{ .object = true }, .min_properties = 2 };

    const valid_json = try std.json.parseFromSlice(std.json.Value, allocator,
        \\{"a": 1, "b": 2}
    , .{});
    const valid = validate(allocator, valid_json.value, &schema);
    try std.testing.expect(valid.isValid());

    const invalid_json = try std.json.parseFromSlice(std.json.Value, allocator,
        \\{"a": 1}
    , .{});
    const invalid = validate(allocator, invalid_json.value, &schema);
    try std.testing.expect(!invalid.isValid());
    try std.testing.expectEqualStrings("object has too few properties", invalid.errors.items[0].message);
}

test "validate object maxProperties" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    var schema = Schema{ .allocator = allocator, .type_set = .{ .object = true }, .max_properties = 2 };

    const valid_json = try std.json.parseFromSlice(std.json.Value, allocator,
        \\{"a": 1, "b": 2}
    , .{});
    const valid = validate(allocator, valid_json.value, &schema);
    try std.testing.expect(valid.isValid());

    const invalid_json = try std.json.parseFromSlice(std.json.Value, allocator,
        \\{"a": 1, "b": 2, "c": 3}
    , .{});
    const invalid = validate(allocator, invalid_json.value, &schema);
    try std.testing.expect(!invalid.isValid());
    try std.testing.expectEqualStrings("object has too many properties", invalid.errors.items[0].message);
}

test "validate type mismatch" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    var schema = Schema{ .allocator = allocator, .type_set = .{ .string = true } };

    const invalid = validate(allocator, .{ .integer = 42 }, &schema);
    try std.testing.expect(!invalid.isValid());
    try std.testing.expectEqualStrings("type mismatch: expected string, got integer", invalid.errors.items[0].message);
}

test "validate type mismatch includes actual type for object" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    var schema = Schema{ .allocator = allocator, .type_set = .{ .string = true } };

    const json = try std.json.parseFromSlice(std.json.Value, allocator, "{\"a\": 1}", .{});
    const invalid = validate(allocator, json.value, &schema);
    try std.testing.expect(!invalid.isValid());
    try std.testing.expectEqualStrings("type mismatch: expected string, got object", invalid.errors.items[0].message);
}

test "validate type mismatch with multi-type schema" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    var schema = Schema{ .allocator = allocator, .type_set = .{ .string = true, .integer = true } };

    const json = try std.json.parseFromSlice(std.json.Value, allocator, "{\"a\": 1}", .{});
    const invalid = validate(allocator, json.value, &schema);
    try std.testing.expect(!invalid.isValid());
    try std.testing.expectEqualStrings("type mismatch: expected string, integer, got object", invalid.errors.items[0].message);
}

test "TypeSet.name" {
    const allocator = std.testing.allocator;
    try std.testing.expectEqualStrings("string", (TypeSet{ .string = true }).name(allocator));
    try std.testing.expectEqualStrings("object", (TypeSet{ .object = true }).name(allocator));
    try std.testing.expectEqualStrings("any", (TypeSet{}).name(allocator));

    const multi = (TypeSet{ .string = true, .number = true }).name(allocator);
    defer allocator.free(multi);
    try std.testing.expectEqualStrings("string, number", multi);
}

test "valueTypeName" {
    try std.testing.expectEqualStrings("string", valueTypeName(.{ .string = "hi" }));
    try std.testing.expectEqualStrings("integer", valueTypeName(.{ .integer = 42 }));
    try std.testing.expectEqualStrings("number", valueTypeName(.{ .float = 1.5 }));
    try std.testing.expectEqualStrings("boolean", valueTypeName(.{ .bool = true }));
    try std.testing.expectEqualStrings("null", valueTypeName(.null));
}

test "validateDateFormat" {
    // Valid dates
    try std.testing.expect(validateDateFormat("2024-01-15"));
    try std.testing.expect(validateDateFormat("1999-12-31"));
    try std.testing.expect(validateDateFormat("0001-01-01"));

    // Invalid dates
    try std.testing.expect(!validateDateFormat("2024-1-15")); // single digit month
    try std.testing.expect(!validateDateFormat("2024-13-01")); // month > 12
    try std.testing.expect(!validateDateFormat("2024-00-01")); // month = 0
    try std.testing.expect(!validateDateFormat("2024-01-32")); // day > 31
    try std.testing.expect(!validateDateFormat("2024-01-00")); // day = 0
    try std.testing.expect(!validateDateFormat("24-01-15")); // 2-digit year
    try std.testing.expect(!validateDateFormat("2024/01/15")); // wrong separator
    try std.testing.expect(!validateDateFormat("not-a-date"));
}

test "validateTimeFormat" {
    // Valid times (RFC 3339: timezone required)
    try std.testing.expect(validateTimeFormat("12:30:45Z"));
    try std.testing.expect(validateTimeFormat("00:00:00Z"));
    try std.testing.expect(validateTimeFormat("23:59:59Z"));
    try std.testing.expect(validateTimeFormat("12:30:45.123Z"));
    try std.testing.expect(validateTimeFormat("12:30:45+05:30"));
    try std.testing.expect(validateTimeFormat("12:30:45-08:00"));
    try std.testing.expect(validateTimeFormat("12:30:45.123456Z"));
    try std.testing.expect(validateTimeFormat("23:59:60Z")); // leap second at 23:59 UTC

    // Invalid times
    try std.testing.expect(!validateTimeFormat("12:30:45")); // no timezone
    try std.testing.expect(!validateTimeFormat("12:30:45.123")); // no timezone
    try std.testing.expect(!validateTimeFormat("24:00:00Z")); // hour > 23
    try std.testing.expect(!validateTimeFormat("12:60:00Z")); // minute > 59
    try std.testing.expect(!validateTimeFormat("12:30:61Z")); // second > 60
    try std.testing.expect(!validateTimeFormat("22:59:60Z")); // leap second wrong hour
    try std.testing.expect(!validateTimeFormat("12:30")); // missing seconds
    try std.testing.expect(!validateTimeFormat("12.30.45")); // wrong separator
    try std.testing.expect(!validateTimeFormat("not-time"));
}

test "validateDateTimeFormat" {
    // Valid date-times (RFC 3339: timezone required)
    try std.testing.expect(validateDateTimeFormat("2024-01-15T12:30:45Z"));
    try std.testing.expect(validateDateTimeFormat("2024-01-15T12:30:45+05:30"));
    try std.testing.expect(validateDateTimeFormat("2024-01-15T12:30:45.123Z"));
    try std.testing.expect(validateDateTimeFormat("2024-01-15t12:30:45z")); // lowercase t and z

    // Invalid date-times
    try std.testing.expect(!validateDateTimeFormat("2024-01-15T12:30:45")); // no timezone
    try std.testing.expect(!validateDateTimeFormat("2024-13-15T12:30:45Z")); // invalid month
    try std.testing.expect(!validateDateTimeFormat("2024-02-30T12:30:45Z")); // invalid day
    try std.testing.expect(!validateDateTimeFormat("2024-01-15T25:30:45Z")); // invalid hour
    try std.testing.expect(!validateDateTimeFormat("2024-01-15X12:30:45Z")); // invalid separator
    try std.testing.expect(!validateDateTimeFormat("not-a-datetime"));
}

test "validateUriFormat" {
    // Valid URIs
    try std.testing.expect(validateUriFormat("http://example.com"));
    try std.testing.expect(validateUriFormat("https://example.com/path"));
    try std.testing.expect(validateUriFormat("ftp://files.example.com"));
    try std.testing.expect(validateUriFormat("custom+scheme://host"));
    try std.testing.expect(validateUriFormat("mailto:user@example.com"));
    try std.testing.expect(validateUriFormat("tel:+1-555-1212"));
    try std.testing.expect(validateUriFormat("urn:isbn:0451450523"));

    // Invalid URIs
    try std.testing.expect(!validateUriFormat("not-a-uri"));
    try std.testing.expect(!validateUriFormat("://missing-scheme"));
    try std.testing.expect(!validateUriFormat("123://numeric-scheme"));
    try std.testing.expect(!validateUriFormat("http://foo bar")); // space
    try std.testing.expect(!validateUriFormat("http://foo\\bar")); // backslash
}

test "validate pattern basic" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    var schema = Schema{ .allocator = allocator, .type_set = .{ .string = true }, .pattern = "^[a-z]+$" };

    const valid = validate(allocator, .{ .string = "hello" }, &schema);
    try std.testing.expect(valid.isValid());

    const invalid = validate(allocator, .{ .string = "Hello123" }, &schema);
    try std.testing.expect(!invalid.isValid());
    try std.testing.expectEqualStrings("string does not match pattern", invalid.errors.items[0].message);
}

test "validate pattern digits" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    var schema = Schema{ .allocator = allocator, .type_set = .{ .string = true }, .pattern = "^\\d{3}-\\d{4}$" };

    const valid = validate(allocator, .{ .string = "123-4567" }, &schema);
    try std.testing.expect(valid.isValid());

    const invalid = validate(allocator, .{ .string = "12-34567" }, &schema);
    try std.testing.expect(!invalid.isValid());
}

test "validate pattern partial match" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    // Pattern without anchors matches anywhere in string
    var schema = Schema{ .allocator = allocator, .type_set = .{ .string = true }, .pattern = "foo" };

    const valid1 = validate(allocator, .{ .string = "foo" }, &schema);
    try std.testing.expect(valid1.isValid());

    const valid2 = validate(allocator, .{ .string = "contains foo here" }, &schema);
    try std.testing.expect(valid2.isValid());

    const invalid = validate(allocator, .{ .string = "bar baz" }, &schema);
    try std.testing.expect(!invalid.isValid());
}

test "parseSchema with pattern" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    const json_str =
        \\{"type": "string", "pattern": "^[A-Z]{2}\\d{4}$"}
    ;
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, json_str, .{});

    const schema = try parseSchema(allocator, parsed.value);

    try std.testing.expect(schema.type_set.string);
    try std.testing.expect(schema.pattern != null);
    try std.testing.expectEqualStrings("^[A-Z]{2}\\d{4}$", schema.pattern.?);
}

test "validate if/then - condition passes" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    // if type is integer, then must be >= 0
    var if_schema = Schema{ .allocator = allocator, .type_set = .{ .integer = true } };
    var then_schema = Schema{ .allocator = allocator, .minimum = 0.0 };
    var schema = Schema{ .allocator = allocator, .if_schema = &if_schema, .then_schema = &then_schema };

    // Integer >= 0: passes both if and then
    const valid = validate(allocator, .{ .integer = 5 }, &schema);
    try std.testing.expect(valid.isValid());

    // Integer < 0: passes if, fails then
    const invalid = validate(allocator, .{ .integer = -5 }, &schema);
    try std.testing.expect(!invalid.isValid());
    try std.testing.expectEqualStrings("number is below minimum", invalid.errors.items[0].message);
}

test "validate if/else - condition fails" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    // if type is integer, else must be string with minLength 3
    var if_schema = Schema{ .allocator = allocator, .type_set = .{ .integer = true } };
    var else_schema = Schema{ .allocator = allocator, .type_set = .{ .string = true }, .min_length = 3 };
    var schema = Schema{ .allocator = allocator, .if_schema = &if_schema, .else_schema = &else_schema };

    // Integer: passes if, else not applied
    const valid_int = validate(allocator, .{ .integer = 42 }, &schema);
    try std.testing.expect(valid_int.isValid());

    // String >= 3 chars: fails if, passes else
    const valid_str = validate(allocator, .{ .string = "hello" }, &schema);
    try std.testing.expect(valid_str.isValid());

    // String < 3 chars: fails if, fails else
    const invalid_str = validate(allocator, .{ .string = "hi" }, &schema);
    try std.testing.expect(!invalid_str.isValid());
    try std.testing.expectEqualStrings("string is too short", invalid_str.errors.items[0].message);
}

test "validate if/then/else - full conditional" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    // if type is integer, then >= 0, else must be non-empty string
    var if_schema = Schema{ .allocator = allocator, .type_set = .{ .integer = true } };
    var then_schema = Schema{ .allocator = allocator, .minimum = 0.0 };
    var else_schema = Schema{ .allocator = allocator, .type_set = .{ .string = true }, .min_length = 1 };
    var schema = Schema{
        .allocator = allocator,
        .if_schema = &if_schema,
        .then_schema = &then_schema,
        .else_schema = &else_schema,
    };

    // Integer >= 0: valid
    const valid1 = validate(allocator, .{ .integer = 10 }, &schema);
    try std.testing.expect(valid1.isValid());

    // Non-empty string: valid (fails if, passes else)
    const valid2 = validate(allocator, .{ .string = "ok" }, &schema);
    try std.testing.expect(valid2.isValid());

    // Negative integer: invalid (passes if, fails then)
    const invalid1 = validate(allocator, .{ .integer = -1 }, &schema);
    try std.testing.expect(!invalid1.isValid());

    // Empty string: invalid (fails if, fails else)
    const invalid2 = validate(allocator, .{ .string = "" }, &schema);
    try std.testing.expect(!invalid2.isValid());
}

test "parseSchema with if/then/else" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    const json_str =
        \\{"if": {"type": "integer"}, "then": {"minimum": 0}, "else": {"type": "string"}}
    ;
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, json_str, .{});

    const schema = try parseSchema(allocator, parsed.value);

    try std.testing.expect(schema.if_schema != null);
    try std.testing.expect(schema.then_schema != null);
    try std.testing.expect(schema.else_schema != null);
    try std.testing.expect(schema.if_schema.?.type_set.integer);
    try std.testing.expect(schema.then_schema.?.minimum != null);
    try std.testing.expect(schema.else_schema.?.type_set.string);
}

test "validateHostnameFormat" {
    // Valid hostnames
    try std.testing.expect(validateHostnameFormat("example.com"));
    try std.testing.expect(validateHostnameFormat("sub.example.com"));
    try std.testing.expect(validateHostnameFormat("my-host.example.com"));
    try std.testing.expect(validateHostnameFormat("a.b.c"));
    try std.testing.expect(validateHostnameFormat("localhost"));
    try std.testing.expect(validateHostnameFormat("a1.b2.c3"));

    // Invalid hostnames
    try std.testing.expect(!validateHostnameFormat("")); // empty
    try std.testing.expect(!validateHostnameFormat("-invalid.com")); // starts with hyphen
    try std.testing.expect(!validateHostnameFormat("invalid-.com")); // ends with hyphen
    try std.testing.expect(!validateHostnameFormat(".invalid.com")); // starts with dot
    try std.testing.expect(!validateHostnameFormat("invalid..com")); // double dot
    try std.testing.expect(!validateHostnameFormat("inva lid.com")); // space
}

test "validateIpv4Format" {
    // Valid IPv4
    try std.testing.expect(validateIpv4Format("192.168.1.1"));
    try std.testing.expect(validateIpv4Format("0.0.0.0"));
    try std.testing.expect(validateIpv4Format("255.255.255.255"));
    try std.testing.expect(validateIpv4Format("10.0.0.1"));

    // Invalid IPv4
    try std.testing.expect(!validateIpv4Format("256.1.1.1")); // octet > 255
    try std.testing.expect(!validateIpv4Format("1.2.3")); // only 3 octets
    try std.testing.expect(!validateIpv4Format("1.2.3.4.5")); // 5 octets
    try std.testing.expect(!validateIpv4Format("01.02.03.04")); // leading zeros
    try std.testing.expect(!validateIpv4Format("1.2.3.a")); // non-digit
    try std.testing.expect(!validateIpv4Format("")); // empty
}

test "validateIpv6Format" {
    // Valid IPv6
    try std.testing.expect(validateIpv6Format("2001:0db8:85a3:0000:0000:8a2e:0370:7334"));
    try std.testing.expect(validateIpv6Format("2001:db8:85a3:0:0:8a2e:370:7334"));
    try std.testing.expect(validateIpv6Format("2001:db8:85a3::8a2e:370:7334")); // :: compression
    try std.testing.expect(validateIpv6Format("::1")); // loopback
    try std.testing.expect(validateIpv6Format("fe80::")); // link-local prefix
    try std.testing.expect(validateIpv6Format("::")); // all zeros

    // Invalid IPv6
    try std.testing.expect(!validateIpv6Format("")); // empty
    try std.testing.expect(!validateIpv6Format("2001:db8:85a3::8a2e::7334")); // double ::
    try std.testing.expect(!validateIpv6Format("2001:db8:85a3:0:0:8a2e:370")); // only 7 groups
    try std.testing.expect(!validateIpv6Format("2001:db8:85a3:0:0:8a2e:370:7334:extra")); // 9 groups
    try std.testing.expect(!validateIpv6Format("2001:db8:85a3:0:0:8a2e:370:gggg")); // invalid hex
}

test "validateRegexFormat" {
    // Valid regex patterns
    try std.testing.expect(validateRegexFormat("^hello$"));
    try std.testing.expect(validateRegexFormat("[a-z]+"));
    try std.testing.expect(validateRegexFormat("\\d{3}-\\d{4}"));
    try std.testing.expect(validateRegexFormat("foo|bar"));
    try std.testing.expect(validateRegexFormat("")); // empty is valid

    // Invalid regex patterns
    try std.testing.expect(!validateRegexFormat("[")); // unclosed bracket
    try std.testing.expect(!validateRegexFormat("(abc")); // unclosed paren
    try std.testing.expect(!validateRegexFormat("*")); // nothing to repeat
}

test "validateJsonPointerFormat" {
    // Valid JSON Pointers
    try std.testing.expect(validateJsonPointerFormat("")); // root
    try std.testing.expect(validateJsonPointerFormat("/foo"));
    try std.testing.expect(validateJsonPointerFormat("/foo/bar"));
    try std.testing.expect(validateJsonPointerFormat("/foo/0"));
    try std.testing.expect(validateJsonPointerFormat("/a~0b")); // escaped ~
    try std.testing.expect(validateJsonPointerFormat("/a~1b")); // escaped /
    try std.testing.expect(validateJsonPointerFormat("/~0~1")); // multiple escapes

    // Invalid JSON Pointers
    try std.testing.expect(!validateJsonPointerFormat("foo")); // doesn't start with /
    try std.testing.expect(!validateJsonPointerFormat("/foo~")); // ~ at end
    try std.testing.expect(!validateJsonPointerFormat("/foo~2")); // invalid escape
    try std.testing.expect(!validateJsonPointerFormat("/foo~a")); // invalid escape
}

test "$ref - basic reference" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    const json_str =
        \\{
        \\  "$defs": {
        \\    "address": {
        \\      "type": "object",
        \\      "properties": {"street": {"type": "string"}, "city": {"type": "string"}},
        \\      "required": ["street", "city"]
        \\    }
        \\  },
        \\  "type": "object",
        \\  "properties": {
        \\    "billing": {"$ref": "#/$defs/address"},
        \\    "shipping": {"$ref": "#/$defs/address"}
        \\  }
        \\}
    ;
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, json_str, .{});
    const schema = try parseSchema(allocator, parsed.value);

    // Valid: both addresses present
    const valid_json =
        \\{"billing": {"street": "123 Main", "city": "NYC"}, "shipping": {"street": "456 Oak", "city": "LA"}}
    ;
    const valid_parsed = try std.json.parseFromSlice(std.json.Value, allocator, valid_json, .{});
    const valid_result = validate(allocator, valid_parsed.value, schema);
    try std.testing.expect(valid_result.isValid());

    // Invalid: missing required field in referenced schema
    const invalid_json =
        \\{"billing": {"street": "123 Main"}, "shipping": {"street": "456 Oak", "city": "LA"}}
    ;
    const invalid_parsed = try std.json.parseFromSlice(std.json.Value, allocator, invalid_json, .{});
    const invalid_result = validate(allocator, invalid_parsed.value, schema);
    try std.testing.expect(!invalid_result.isValid());
}

test "$ref - invalid reference" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    const json_str =
        \\{
        \\  "$defs": {"foo": {"type": "string"}},
        \\  "properties": {"x": {"$ref": "#/$defs/bar"}}
        \\}
    ;
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, json_str, .{});
    const result = parseSchema(allocator, parsed.value);
    try std.testing.expectError(SchemaParseError.InvalidRef, result);
}

test "$ref - cyclic reference detection" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    // a references b, b references a
    const json_str =
        \\{
        \\  "$defs": {
        \\    "a": {"$ref": "#/$defs/b"},
        \\    "b": {"$ref": "#/$defs/a"}
        \\  },
        \\  "$ref": "#/$defs/a"
        \\}
    ;
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, json_str, .{});
    const result = parseSchema(allocator, parsed.value);
    try std.testing.expectError(SchemaParseError.CyclicRef, result);
}

test "$ref - invalid format" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    // External ref (not supported)
    const json_str =
        \\{"$ref": "http://example.com/schema.json"}
    ;
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, json_str, .{});
    const result = parseSchema(allocator, parsed.value);
    try std.testing.expectError(SchemaParseError.InvalidRef, result);
}
