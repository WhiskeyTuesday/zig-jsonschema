const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const mvzr = b.dependency("mvzr", .{
        .target = target,
        .optimize = optimize,
    });

    const jsonschema_module = b.addModule("jsonschema", .{
        .root_source_file = b.path("src/jsonschema.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "mvzr", .module = mvzr.module("mvzr") },
        },
    });

    const c_lib_module = b.createModule(.{
        .root_source_file = b.path("src/c_api.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "mvzr", .module = mvzr.module("mvzr") },
        },
        .link_libc = true,
    });

    const static_lib = b.addLibrary(.{
        .linkage = .static,
        .name = "jsonschema",
        .root_module = c_lib_module,
    });
    b.installArtifact(static_lib);

    static_lib.installHeader(b.path("src/jsonschema.h"), "jsonschema.h");

    const unit_test_module = b.createModule(.{
        .root_source_file = b.path("src/jsonschema.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "mvzr", .module = mvzr.module("mvzr") },
        },
    });

    const unit_tests = b.addTest(.{
        .root_module = unit_test_module,
    });

    const run_unit_tests = b.addRunArtifact(unit_tests);

    const suite_test_module = b.createModule(.{
        .root_source_file = b.path("test/suite_test.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "jsonschema", .module = jsonschema_module },
        },
    });

    const suite_tests = b.addTest(.{
        .root_module = suite_test_module,
    });

    const run_suite_tests = b.addRunArtifact(suite_tests);

    const test_step = b.step("test", "Run all tests");
    test_step.dependOn(&run_unit_tests.step);
    test_step.dependOn(&run_suite_tests.step);

    const unit_step = b.step("test-unit", "Run unit tests only");
    unit_step.dependOn(&run_unit_tests.step);

    const suite_step = b.step("test-suite", "Run JSON Schema Test Suite");
    suite_step.dependOn(&run_suite_tests.step);
}
